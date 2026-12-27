"""Windows Print Spooler integration and GDI PDF/Photo printing engine for smartprintpk.

Supports BOTH ultra-fast monochrome laser printing (HP LaserJet M1005 GDI driver)
AND high-quality glossy/matte color photo printing (Epson, Brother, Canon, HP):
  - 100% silent printing (no Adobe/Foxit/Edge popups)
  - Real Windows driver capabilities: Paper Sizes, Media/Paper Types (Glossy, Matte,
    Photographic, Plain, Heavy, Cardstock...), Paper Sources/Trays, Color/B&W, Duplex,
    Copies, and true Resolutions (300/600/1200 DPI)
  - Quality modes: draft (150 DPI), normal (200 DPI), high (300 DPI), photo (up to 600 DPI)
  - Borderless edge-to-edge mode & configurable margin_mm
  - High-quality Lanczos image handling + EXIF auto-rotation
  - N-up (1/2/4 pages per sheet) tiling
  - Paper-free end-to-end verification via 'Microsoft Print to PDF'
"""

from __future__ import annotations

import logging
import math
import os
import subprocess
import threading
import time
from pathlib import Path
from typing import Callable, List, Optional

from PIL import Image, ImageOps, ImageWin
import win32con
import win32print
import win32ui

from .config import PREFERRED_PRINTER_KEYWORDS
from .models import MediaTypeInfo, PaperSizeInfo, PaperSourceInfo, PrinterCapabilities, PrinterInfo
from .validator import parse_page_range

logger = logging.getLogger("smartprintpk.printer")

# Standard Windows DC_* constants for DeviceCapabilities
DC_FIELDS = 1
DC_PAPERS = 2
DC_PAPERSIZE = 3
DC_BINS = 6
DC_DUPLEX = 7
DC_BINNAMES = 12
DC_ENUMRESOLUTIONS = 13
DC_PAPERNAMES = 16
DC_ORIENTATION = 17
DC_COPIES = 18
DC_COLORDEVICE = 32
DC_MEDIATYPENAMES = 34
DC_MEDIATYPES = 35

DM_MEDIATYPE = 0x02000000
PHYSICALWIDTH = 110
PHYSICALHEIGHT = 111
PHYSICALOFFSETX = 112
PHYSICALOFFSETY = 113

_MAX_BITMAP_PIXELS = 75_000_000  # ~225 MB RGB safety cap for 600 DPI large sheets

_PAPER_ID_NAMES = {
    win32con.DMPAPER_LETTER: "Letter",
    win32con.DMPAPER_LEGAL: "Legal",
    win32con.DMPAPER_EXECUTIVE: "Executive",
    win32con.DMPAPER_A3: "A3",
    win32con.DMPAPER_A4: "A4",
    win32con.DMPAPER_A5: "A5",
    win32con.DMPAPER_B5: "B5",
    win32con.DMPAPER_ENV_10: "Envelope #10",
    win32con.DMPAPER_ENV_DL: "Envelope DL",
    win32con.DMPAPER_ENV_C5: "Envelope C5",
}

_NAME_TO_PAPER_ID = {v.lower(): k for k, v in _PAPER_ID_NAMES.items()}
_NAME_TO_PAPER_ID.update({
    "a4": win32con.DMPAPER_A4,
    "a5": win32con.DMPAPER_A5,
    "letter": win32con.DMPAPER_LETTER,
    "legal": win32con.DMPAPER_LEGAL,
    "executive": win32con.DMPAPER_EXECUTIVE,
    "a3": win32con.DMPAPER_A3,
    "b5": win32con.DMPAPER_B5,
})

_STATUS_FLAGS = [
    (win32print.PRINTER_STATUS_PAUSED, "Paused"),
    (win32print.PRINTER_STATUS_ERROR, "Error"),
    (win32print.PRINTER_STATUS_PAPER_JAM, "Paper Jam"),
    (win32print.PRINTER_STATUS_PAPER_OUT, "Paper Out"),
    (win32print.PRINTER_STATUS_OFFLINE, "Offline"),
    (win32print.PRINTER_STATUS_OUT_OF_MEMORY, "Out of Memory"),
    (win32print.PRINTER_STATUS_NOT_AVAILABLE, "Not Available"),
    (win32print.PRINTER_STATUS_PRINTING, "Printing"),
    (win32print.PRINTER_STATUS_BUSY, "Busy"),
    (win32print.PRINTER_STATUS_WARMING_UP, "Warming Up"),
    (win32print.PRINTER_STATUS_TONER_LOW, "Toner Low"),
]

_DISCONNECTED_MASK = (
    win32print.PRINTER_STATUS_OFFLINE
    | win32print.PRINTER_STATUS_NOT_AVAILABLE
    | win32print.PRINTER_STATUS_ERROR
)

_PRINTER_ATTR_WORK_OFFLINE = 0x00000400

_GDI_LOCK = threading.Lock()
_CAPS_CACHE_LOCK = threading.Lock()
_CAPS_CACHE: dict[tuple[str, str], tuple[float, PrinterCapabilities]] = {}
_CAPS_CACHE_TTL_SECONDS = 300.0  # 5-minute capability cache for ultra-fast /api/printers
_PRINTER_LIST_LOCK = threading.Lock()
_PRINTER_LIST_CACHE: tuple[float, List[PrinterInfo]] | None = None
_PRINTER_LIST_TTL = 2.0


def warm_printer_caches_async(preferred_printer: Optional[str] = None) -> None:
    """Pre-warm Windows GDI capability cache for the active printer only (fast & light)."""
    def _worker():
        try:
            active = resolve_selected_printer(preferred_printer)
            if active is not None:
                _query_capabilities(active.name, active.port_name, active.driver_name)
        except Exception:
            pass

    threading.Thread(target=_worker, name="smartprintpk-warm-printers", daemon=True).start()


def _status_text_from_code(status_code: int, attributes: int = 0) -> tuple[bool, str]:
    if attributes & _PRINTER_ATTR_WORK_OFFLINE:
        return False, "Work Offline"
    if status_code == 0:
        return True, "Ready"
    labels = [label for flag, label in _STATUS_FLAGS if status_code & flag]
    connected = (status_code & _DISCONNECTED_MASK) == 0
    return connected, ", ".join(labels) if labels else "Ready"


def _is_m1005(name: str, driver: str = "") -> bool:
    combined = f"{name} {driver}".lower()
    return any(kw.lower() in combined for kw in PREFERRED_PRINTER_KEYWORDS)


def _safe_devcap(printer_name: str, port_name: str, cap_id: int):
    try:
        return win32print.DeviceCapabilities(printer_name, port_name, cap_id)
    except Exception:
        try:
            return win32print.DeviceCapabilities(printer_name, "", cap_id)
        except Exception:
            return None


def _query_capabilities(printer_name: str, port_name: str, driver_name: str = "") -> PrinterCapabilities:
    cache_key = (printer_name, driver_name)
    now = time.monotonic()
    with _CAPS_CACHE_LOCK:
        cached = _CAPS_CACHE.get(cache_key)
        if cached and (now - cached[0]) < _CAPS_CACHE_TTL_SECONDS:
            return cached[1]

    coinit_done = False
    try:
        import pythoncom

        pythoncom.CoInitialize()
        coinit_done = True
    except Exception:
        pass

    caps = PrinterCapabilities()
    notes: List[str] = []

    try:
        # Paper sizes
        papers = _safe_devcap(printer_name, port_name, DC_PAPERS) or []
        paper_names = _safe_devcap(printer_name, port_name, DC_PAPERNAMES) or []
        paper_sizes = _safe_devcap(printer_name, port_name, DC_PAPERSIZE) or []

        seen_names: set[str] = set()
        for idx, pid in enumerate(papers):
            raw_name = ""
            if idx < len(paper_names) and paper_names[idx]:
                raw_name = str(paper_names[idx]).strip("\x00 ").strip()
            friendly = _PAPER_ID_NAMES.get(int(pid), raw_name or f"Paper {pid}")
            key = friendly.lower()
            if key in seen_names:
                continue
            seen_names.add(key)
            w_mm = h_mm = None
            if idx < len(paper_sizes):
                sz = paper_sizes[idx]
                if isinstance(sz, dict):
                    w_mm = round(sz.get("x", 0) / 10.0, 1) or None
                    h_mm = round(sz.get("y", 0) / 10.0, 1) or None
                elif isinstance(sz, (tuple, list)) and len(sz) >= 2:
                    w_mm = round(sz[0] / 10.0, 1) or None
                    h_mm = round(sz[1] / 10.0, 1) or None
            caps.paper_sizes.append(
                PaperSizeInfo(name=friendly, id=int(pid), width_mm=w_mm, height_mm=h_mm)
            )

        if not caps.paper_sizes:
            caps.paper_sizes = [
                PaperSizeInfo(name="A4", id=win32con.DMPAPER_A4, width_mm=210.0, height_mm=297.0),
                PaperSizeInfo(name="A5", id=win32con.DMPAPER_A5, width_mm=148.0, height_mm=210.0),
                PaperSizeInfo(name="Letter", id=win32con.DMPAPER_LETTER, width_mm=215.9, height_mm=279.4),
            ]

        priority = {"a4": 0, "a5": 1, "letter": 2, "legal": 3, "executive": 4}
        caps.paper_sizes.sort(key=lambda p: (priority.get(p.name.lower(), 50), p.name))

        # Media / Paper types (Plain, Glossy, Matte, Photographic, Heavy, Labels...)
        mt_ids = _safe_devcap(printer_name, port_name, DC_MEDIATYPES) or []
        mt_names = _safe_devcap(printer_name, port_name, DC_MEDIATYPENAMES) or []
        seen_media: set[str] = set()
        for idx, mid in enumerate(mt_ids):
            label = ""
            if idx < len(mt_names) and mt_names[idx]:
                label = str(mt_names[idx]).strip("\x00 ").strip()
            if not label:
                label = f"Media {mid}"
            if label.lower() in seen_media:
                continue
            seen_media.add(label.lower())
            caps.media_types.append(MediaTypeInfo(name=label, id=int(mid)))

        # Paper Sources / Trays (Auto Select, Rear Feed, Multipurpose, Tray 1...)
        bin_ids = _safe_devcap(printer_name, port_name, DC_BINS) or []
        bin_names = _safe_devcap(printer_name, port_name, DC_BINNAMES) or []
        seen_bins: set[str] = set()
        for idx, bid in enumerate(bin_ids):
            label = ""
            if idx < len(bin_names) and bin_names[idx]:
                label = str(bin_names[idx]).strip("\x00 ").strip()
            if not label:
                label = f"Tray {bid}"
            if label.lower() in seen_bins:
                continue
            seen_bins.add(label.lower())
            caps.paper_sources.append(PaperSourceInfo(name=label, id=int(bid)))

        # Max Copies
        max_copies = _safe_devcap(printer_name, port_name, DC_COPIES)
        caps.max_copies = max(1, min(int(max_copies), 999)) if max_copies else 1

        # Duplex
        duplex_val = _safe_devcap(printer_name, port_name, DC_DUPLEX)
        caps.supports_duplex = bool(duplex_val and int(duplex_val) == 1)
        caps.duplex_modes = ["none", "long_edge", "short_edge"] if caps.supports_duplex else ["none"]

        # Color
        color_val = _safe_devcap(printer_name, port_name, DC_COLORDEVICE)
        caps.supports_color = bool(color_val and int(color_val) == 1)
        caps.color_modes = ["monochrome", "color"] if caps.supports_color else ["monochrome"]

        # Orientation
        orient_val = _safe_devcap(printer_name, port_name, DC_ORIENTATION)
        if orient_val is not None and int(orient_val) == 0:
            caps.orientations = ["portrait"]
        else:
            caps.orientations = ["portrait", "landscape"]

        # Resolutions (handles both 'xdpi' and 'x' dict shapes returned by pywin32!)
        res_list = _safe_devcap(printer_name, port_name, DC_ENUMRESOLUTIONS) or []
        dpis: set[int] = set()
        for r in res_list:
            val = None
            if isinstance(r, dict):
                val = r.get("xdpi") or r.get("x")
            elif isinstance(r, (tuple, list)) and len(r) >= 1:
                val = r[0]
            if val:
                try:
                    d = int(val)
                    if 72 <= d <= 4800:
                        dpis.add(d)
                except (TypeError, ValueError):
                    pass
        caps.resolutions_dpi = sorted(dpis)

        if caps.supports_color or (caps.resolutions_dpi and max(caps.resolutions_dpi) >= 600):
            caps.quality_modes = ["draft", "normal", "high", "photo"]
        else:
            caps.quality_modes = ["draft", "normal", "high"]

        caps.supports_borderless = True

        if _is_m1005(printer_name):
            caps.supports_duplex = False
            caps.duplex_modes = ["none"]
            caps.supports_color = False
            caps.color_modes = ["monochrome"]
            caps.quality_modes = ["draft", "normal", "high"]
            notes.append("HP LaserJet M1005 is monochrome single-sided (GDI host-based driver).")

        caps.driver_notes = " ".join(notes) if notes else None
    finally:
        if coinit_done:
            try:
                import pythoncom

                pythoncom.CoUninitialize()
            except Exception:
                pass

    with _CAPS_CACHE_LOCK:
        _CAPS_CACHE[cache_key] = (time.monotonic(), caps)
    return caps


def open_printer_preferences(printer_name: str) -> bool:
    """Open Windows native Printing Preferences dialog for a printer."""
    if os.name != "nt" or not printer_name:
        return False
    try:
        subprocess.Popen(["rundll32", "printui.dll,PrintUIEntry", "/e", "/n", printer_name])
        return True
    except Exception as exc:
        logger.warning("Failed to open driver preferences for %s: %s", printer_name, exc)
        return False


def list_printers(include_capabilities: bool = True) -> List[PrinterInfo]:
    """Enumerate local and connected Windows printers."""
    global _PRINTER_LIST_CACHE
    if not include_capabilities:
        now = time.monotonic()
        with _PRINTER_LIST_LOCK:
            if _PRINTER_LIST_CACHE and (now - _PRINTER_LIST_CACHE[0]) < _PRINTER_LIST_TTL:
                return list(_PRINTER_LIST_CACHE[1])

    try:
        default_name = win32print.GetDefaultPrinter()
    except Exception:
        default_name = ""

    raw_printers = win32print.EnumPrinters(
        win32print.PRINTER_ENUM_LOCAL | win32print.PRINTER_ENUM_CONNECTIONS,
        None,
        2,
    )
    items: List[PrinterInfo] = []
    for p in raw_printers:
        name = p.get("pPrinterName", "")
        if not name:
            continue
        driver = p.get("pDriverName", "") or ""
        port = p.get("pPortName", "") or ""
        status_code = int(p.get("Status", 0) or 0)
        attributes = int(p.get("Attributes", 0) or 0)
        connected, status_text = _status_text_from_code(status_code, attributes)
        caps = _query_capabilities(name, port, driver) if include_capabilities else PrinterCapabilities()
        items.append(
            PrinterInfo(
                name=name,
                driver_name=driver,
                port_name=port,
                is_default=(name.lower() == default_name.lower()),
                is_preferred_m1005=_is_m1005(name, driver),
                is_connected=connected,
                status_code=status_code,
                status_text=status_text,
                capabilities=caps,
            )
        )

    items.sort(key=lambda pr: (not pr.is_preferred_m1005, not pr.is_connected, not pr.is_default, pr.name.lower()))
    if not include_capabilities:
        with _PRINTER_LIST_LOCK:
            _PRINTER_LIST_CACHE = (time.monotonic(), list(items))
    return items


def resolve_selected_printer(preferred: Optional[str]) -> Optional[PrinterInfo]:
    printers = list_printers(include_capabilities=False)
    if not printers:
        return None
    if preferred:
        for p in printers:
            if p.name.lower() == preferred.lower():
                return p
    for p in printers:
        if p.is_preferred_m1005 and p.is_connected:
            return p
    for p in printers:
        if p.is_default and p.is_connected:
            return p
    for p in printers:
        if p.is_connected:
            return p
    return printers[0]


def find_spooler_job(printer_name: str, document_tag: str) -> Optional[dict]:
    handle = None
    try:
        handle = win32print.OpenPrinter(printer_name)
        jobs = win32print.EnumJobs(handle, 0, -1, 1)
        for j in jobs:
            doc = str(j.get("pDocument", "") or "")
            if document_tag in doc:
                return j
    except Exception:
        return None
    finally:
        if handle is not None:
            try:
                win32print.ClosePrinter(handle)
            except Exception:
                pass
    return None


def cancel_spooler_job(printer_name: str, spooler_job_id: int) -> bool:
    handle = None
    try:
        handle = win32print.OpenPrinter(
            printer_name,
            {"DesiredAccess": win32print.PRINTER_ACCESS_USE},
        )
        win32print.SetJob(handle, spooler_job_id, 0, None, win32print.JOB_CONTROL_CANCEL)
        return True
    except Exception:
        try:
            if handle is not None:
                win32print.ClosePrinter(handle)
            handle = win32print.OpenPrinter(printer_name)
            win32print.SetJob(handle, spooler_job_id, 0, None, win32print.JOB_CONTROL_CANCEL)
            return True
        except Exception as exc:
            logger.warning("Failed to cancel spooler job %s on %s: %s", spooler_job_id, printer_name, exc)
            return False
    finally:
        if handle is not None:
            try:
                win32print.ClosePrinter(handle)
            except Exception:
                pass


def _resolve_render_dpi(quality: str, dc_dpi_x: int, dc_dpi_y: int, explicit_dpi: Optional[int] = None) -> int:
    printer_dpi = max(150, min(dc_dpi_x, dc_dpi_y))
    if explicit_dpi is not None:
        return max(72, min(int(explicit_dpi), 600, printer_dpi))
    q = (quality or "normal").lower()
    if q == "draft":
        return min(150, printer_dpi)
    if q == "high":
        return min(300, printer_dpi)
    if q == "photo":
        return min(600, printer_dpi)
    return min(200, printer_dpi)


def _match_capability_id(requested: Optional[str], items: list) -> Optional[int]:
    """Match a requested media_type or paper_source name/id against driver list."""
    if not requested:
        return None
    req = requested.strip()
    if not req or req.lower() in ("auto", "default", "unspecified"):
        return None
    if req.isdigit():
        return int(req)
    low = req.lower()
    # Exact match first
    for item in items:
        if item.name.lower() == low:
            return item.id
    # Substring match (e.g. "glossy" -> "Epson Premium Glossy" / "Glossy Paper")
    for item in items:
        if low in item.name.lower():
            return item.id
    return None


def _compute_draw_rect(
    img_w: int,
    img_h: int,
    slot_x: int,
    slot_y: int,
    slot_w: int,
    slot_h: int,
    scaling: str,
    src_dpi: int,
    dc_dpi_x: int,
    dc_dpi_y: int,
) -> tuple[int, int, int, int]:
    mode = (scaling or "fit").lower()
    if img_w <= 0 or img_h <= 0:
        return (slot_x, slot_y, slot_x + slot_w, slot_y + slot_h)

    if mode == "actual":
        target_w = int(img_w * (dc_dpi_x / max(72, src_dpi)))
        target_h = int(img_h * (dc_dpi_y / max(72, src_dpi)))
    elif mode == "fill":
        scale = max(slot_w / img_w, slot_h / img_h)
        target_w = int(img_w * scale)
        target_h = int(img_h * scale)
    else:  # fit
        scale = min(slot_w / img_w, slot_h / img_h)
        target_w = int(img_w * scale)
        target_h = int(img_h * scale)

    x0 = slot_x + (slot_w - target_w) // 2
    y0 = slot_y + (slot_h - target_h) // 2
    return (x0, y0, x0 + target_w, y0 + target_h)


def _configure_devmode(
    printer_name: str,
    port_name: str,
    driver_name: str,
    copies: int,
    paper_size: str,
    orientation: str,
    color_mode: str,
    duplex: str,
    quality: str,
    media_type: Optional[str] = None,
    paper_source: Optional[str] = None,
    explicit_dpi: Optional[int] = None,
):
    handle = win32print.OpenPrinter(printer_name)
    try:
        info = win32print.GetPrinter(handle, 2)
        devmode = info.get("pDevMode")
        if devmode is None:
            return None

        caps = _query_capabilities(printer_name, port_name, driver_name)

        if copies > 1:
            devmode.Copies = max(1, min(copies, 999))
            devmode.Fields |= win32con.DM_COPIES

        # Paper size (check driver list first, then standard IDs)
        pid = _match_capability_id(paper_size, caps.paper_sizes)
        if pid is None:
            pid = _NAME_TO_PAPER_ID.get((paper_size or "a4").strip().lower())
        if pid is not None:
            devmode.PaperSize = pid
            devmode.Fields |= win32con.DM_PAPERSIZE

        # Media / Paper Type (Plain, Glossy, Matte, Photographic, Cardstock...)
        mt_id = _match_capability_id(media_type, caps.media_types)
        if mt_id is not None:
            devmode.MediaType = mt_id
            devmode.Fields |= DM_MEDIATYPE

        # Paper Source / Tray
        bin_id = _match_capability_id(paper_source, caps.paper_sources)
        if bin_id is not None:
            devmode.DefaultSource = bin_id
            devmode.Fields |= win32con.DM_DEFAULTSOURCE

        # Orientation
        if (orientation or "portrait").lower() == "landscape":
            devmode.Orientation = win32con.DMORIENT_LANDSCAPE
        else:
            devmode.Orientation = win32con.DMORIENT_PORTRAIT
        devmode.Fields |= win32con.DM_ORIENTATION

        # Color Mode
        if (color_mode or "monochrome").lower() == "color":
            devmode.Color = win32con.DMCOLOR_COLOR
        else:
            devmode.Color = win32con.DMCOLOR_MONOCHROME
        devmode.Fields |= win32con.DM_COLOR

        # Duplex
        dup = (duplex or "none").lower()
        if dup == "long_edge":
            devmode.Duplex = win32con.DMDUP_VERTICAL
        elif dup == "short_edge":
            devmode.Duplex = win32con.DMDUP_HORIZONTAL
        else:
            devmode.Duplex = win32con.DMDUP_SIMPLEX
        devmode.Fields |= win32con.DM_DUPLEX

        # Quality / DPI
        q = (quality or "normal").lower()
        if explicit_dpi and explicit_dpi > 0:
            devmode.PrintQuality = int(explicit_dpi)
            devmode.YResolution = int(explicit_dpi)
            devmode.Fields |= win32con.DM_PRINTQUALITY | win32con.DM_YRESOLUTION
        elif q == "draft":
            devmode.PrintQuality = win32con.DMRES_DRAFT
            devmode.Fields |= win32con.DM_PRINTQUALITY
        elif q == "photo":
            if caps.resolutions_dpi:
                best_dpi = max(d for d in caps.resolutions_dpi if d <= 1200) if any(d <= 1200 for d in caps.resolutions_dpi) else max(caps.resolutions_dpi)
                devmode.PrintQuality = int(best_dpi)
                devmode.YResolution = int(best_dpi)
                devmode.Fields |= win32con.DM_PRINTQUALITY | win32con.DM_YRESOLUTION
            else:
                devmode.PrintQuality = win32con.DMRES_HIGH
                devmode.Fields |= win32con.DM_PRINTQUALITY
        elif q == "high":
            devmode.PrintQuality = win32con.DMRES_HIGH
            devmode.Fields |= win32con.DM_PRINTQUALITY
        else:
            devmode.PrintQuality = win32con.DMRES_MEDIUM
            devmode.Fields |= win32con.DM_PRINTQUALITY

        try:
            win32print.DocumentProperties(
                0,
                handle,
                printer_name,
                devmode,
                devmode,
                win32con.DM_IN_BUFFER | win32con.DM_OUT_BUFFER,
            )
        except Exception:
            pass
        return devmode
    finally:
        win32print.ClosePrinter(handle)


def _create_printer_dc(printer_name: str, devmode):
    import win32gui

    if devmode is not None:
        try:
            hdc_raw = win32gui.CreateDC("WINSPOOL", printer_name, devmode)
            return win32ui.CreateDCFromHandle(hdc_raw)
        except Exception as exc:
            logger.debug("CreateDC with DEVMODE failed, falling back to default DC: %s", exc)
    dc = win32ui.CreateDC()
    dc.CreatePrinterDC(printer_name)
    return dc


def _grid_for_nup(pages_per_sheet: int, landscape: bool) -> tuple[int, int]:
    if pages_per_sheet == 2:
        return (2, 1) if landscape else (1, 2)
    if pages_per_sheet == 4:
        return (2, 2)
    return (1, 1)


def _prepare_image_for_dc(img: Image.Image, monochrome: bool) -> Image.Image:
    if monochrome:
        return img.convert("L").convert("RGB")
    if img.mode != "RGB":
        return img.convert("RGB")
    return img


def _crop_to_fill_ratio(img: Image.Image, target_w: int, target_h: int) -> Image.Image:
    """Center-crop image to match slot aspect ratio cleanly for borderless/fill printing."""
    if img.width <= 0 or img.height <= 0 or target_w <= 0 or target_h <= 0:
        return img
    src_ratio = img.width / img.height
    dst_ratio = target_w / target_h
    if abs(src_ratio - dst_ratio) < 0.01:
        return img
    if src_ratio > dst_ratio:
        new_w = int(img.height * dst_ratio)
        left = (img.width - new_w) // 2
        return img.crop((left, 0, left + new_w, img.height))
    new_h = int(img.width / dst_ratio)
    top = (img.height - new_h) // 2
    return img.crop((0, top, img.width, top + new_h))


def _safe_pdf_scale(page_w_pt: float, page_h_pt: float, desired_dpi: int) -> float:
    scale = desired_dpi / 72.0
    est_pixels = (page_w_pt * scale) * (page_h_pt * scale)
    if est_pixels > _MAX_BITMAP_PIXELS and est_pixels > 0:
        scale *= math.sqrt(_MAX_BITMAP_PIXELS / est_pixels)
    return max(0.5, scale)


def print_document_gdi(
    file_path: Path,
    file_type: str,
    printer_name: str,
    document_tag: str,
    copies: int = 1,
    paper_size: str = "A4",
    media_type: Optional[str] = None,
    paper_source: Optional[str] = None,
    borderless: bool = False,
    margin_mm: float = 0.0,
    explicit_dpi: Optional[int] = None,
    orientation: str = "portrait",
    page_range: Optional[str] = None,
    color_mode: str = "monochrome",
    quality: str = "normal",
    scaling: str = "fit",
    duplex: str = "none",
    pages_per_sheet: int = 1,
    output_file: Optional[str] = None,
    cancel_check: Optional[Callable[[], bool]] = None,
    on_progress: Optional[Callable[[int, int], None]] = None,
) -> tuple[int, int, Optional[int], int]:
    """Render and send a PDF or photo to the Windows Print Spooler.

    Returns (total_selected_pages, pages_sent, spooler_job_id, actual_render_dpi).
    """
    nup = pages_per_sheet if pages_per_sheet in (1, 2, 4) else 1
    monochrome = (color_mode or "monochrome").lower() != "color"
    is_landscape = (orientation or "portrait").lower() == "landscape"
    effective_scaling = "fill" if borderless else (scaling or "fit").lower()

    # Lookup port/driver quickly for DEVMODE capability resolution
    port_name = ""
    driver_name = ""
    try:
        hp = win32print.OpenPrinter(printer_name)
        try:
            pi = win32print.GetPrinter(hp, 2)
            port_name = pi.get("pPortName", "") or ""
            driver_name = pi.get("pDriverName", "") or ""
        finally:
            win32print.ClosePrinter(hp)
    except Exception:
        pass

    with _GDI_LOCK:
        devmode = _configure_devmode(
            printer_name=printer_name,
            port_name=port_name,
            driver_name=driver_name,
            copies=copies,
            paper_size=paper_size,
            orientation=orientation,
            color_mode=color_mode,
            duplex=duplex,
            quality=quality,
            media_type=media_type,
            paper_source=paper_source,
            explicit_dpi=explicit_dpi,
        )
        dc = _create_printer_dc(printer_name, devmode)
        spooler_job_id: Optional[int] = None
        doc_started = False
        pdf_doc = None
        src_img = None

        try:
            printable_w = dc.GetDeviceCaps(win32con.HORZRES)
            printable_h = dc.GetDeviceCaps(win32con.VERTRES)
            dc_dpi_x = dc.GetDeviceCaps(win32con.LOGPIXELSX) or 300
            dc_dpi_y = dc.GetDeviceCaps(win32con.LOGPIXELSY) or 300
            render_dpi = _resolve_render_dpi(quality, dc_dpi_x, dc_dpi_y, explicit_dpi)

            # Determine canvas region (edge-to-edge physical page if borderless)
            base_x = 0
            base_y = 0
            canvas_w = printable_w
            canvas_h = printable_h
            if borderless:
                phys_w = dc.GetDeviceCaps(PHYSICALWIDTH) or printable_w
                phys_h = dc.GetDeviceCaps(PHYSICALHEIGHT) or printable_h
                off_x = dc.GetDeviceCaps(PHYSICALOFFSETX) or 0
                off_y = dc.GetDeviceCaps(PHYSICALOFFSETY) or 0
                base_x = -off_x
                base_y = -off_y
                canvas_w = phys_w
                canvas_h = phys_h
            elif margin_mm and margin_mm > 0:
                mx = int((margin_mm / 25.4) * dc_dpi_x)
                my = int((margin_mm / 25.4) * dc_dpi_y)
                mx = min(mx, printable_w // 4)
                my = min(my, printable_h // 4)
                base_x = mx
                base_y = my
                canvas_w = max(1, printable_w - 2 * mx)
                canvas_h = max(1, printable_h - 2 * my)

            driver_copies = 1
            if devmode is not None and copies > 1:
                max_c = _safe_devcap(printer_name, port_name, DC_COPIES) or 1
                driver_copies = copies if int(max_c) >= copies else 1
            manual_copies = 1 if (driver_copies == copies and copies > 1) else max(1, copies)

            if file_type == "pdf":
                import pypdfium2 as pdfium

                pdf_doc = pdfium.PdfDocument(str(file_path))
                total_doc_pages = len(pdf_doc)
                page_indices = parse_page_range(page_range, total_doc_pages)
            else:
                src_img = ImageOps.exif_transpose(Image.open(file_path))
                page_indices = [0]

            total_selected = len(page_indices)
            if total_selected == 0:
                raise ValueError("No pages selected for printing.")

            if output_file:
                dc.StartDoc(document_tag, output_file)
            else:
                dc.StartDoc(document_tag)
            doc_started = True

            sp_job = find_spooler_job(printer_name, document_tag)
            if sp_job:
                spooler_job_id = int(sp_job.get("JobId", 0)) or None

            cols, rows = _grid_for_nup(nup, is_landscape)
            gap_x = int(canvas_w * 0.015) if nup > 1 else 0
            gap_y = int(canvas_h * 0.015) if nup > 1 else 0
            slot_w = (canvas_w - gap_x * (cols - 1)) // cols
            slot_h = (canvas_h - gap_y * (rows - 1)) // rows

            pages_sent = 0
            use_lanczos = (quality or "normal").lower() in ("high", "photo")

            for _copy in range(manual_copies):
                sheet_count = math.ceil(total_selected / nup)
                for sheet_idx in range(sheet_count):
                    if cancel_check and cancel_check():
                        dc.AbortDoc()
                        doc_started = False
                        raise InterruptedError("Print job cancelled before spooling completed.")

                    dc.StartPage()
                    chunk = page_indices[sheet_idx * nup : (sheet_idx + 1) * nup]
                    for slot_idx, page_index in enumerate(chunk):
                        col = slot_idx % cols
                        row = slot_idx // cols
                        slot_x = base_x + col * (slot_w + gap_x)
                        slot_y = base_y + row * (slot_h + gap_y)

                        if file_type == "pdf":
                            page = pdf_doc[page_index]
                            try:
                                pw_pt, ph_pt = page.get_size()
                                scale_factor = _safe_pdf_scale(pw_pt, ph_pt, render_dpi)
                                bitmap = page.render(scale=scale_factor, grayscale=monochrome)
                                try:
                                    pil_img = bitmap.to_pil()
                                finally:
                                    bitmap.close()
                            finally:
                                page.close()
                            pil_img = _prepare_image_for_dc(pil_img, monochrome)
                            if effective_scaling == "fill":
                                pil_img = _crop_to_fill_ratio(pil_img, slot_w, slot_h)
                            draw_rect = _compute_draw_rect(
                                pil_img.width,
                                pil_img.height,
                                slot_x,
                                slot_y,
                                slot_w,
                                slot_h,
                                effective_scaling,
                                render_dpi,
                                dc_dpi_x,
                                dc_dpi_y,
                            )
                            ImageWin.Dib(pil_img).draw(dc.GetHandleOutput(), draw_rect)
                            pil_img.close()
                        else:
                            assert src_img is not None
                            prepared = _prepare_image_for_dc(src_img, monochrome)
                            if effective_scaling == "fill":
                                cropped = _crop_to_fill_ratio(prepared, slot_w, slot_h)
                                if cropped is not prepared:
                                    if prepared is not src_img:
                                        prepared.close()
                                    prepared = cropped
                            img_dpi = int((src_img.info.get("dpi") or (150, 150))[0] or 150)
                            draw_rect = _compute_draw_rect(
                                prepared.width,
                                prepared.height,
                                slot_x,
                                slot_y,
                                slot_w,
                                slot_h,
                                effective_scaling,
                                img_dpi,
                                dc_dpi_x,
                                dc_dpi_y,
                            )
                            target_w = max(1, draw_rect[2] - draw_rect[0])
                            target_h = max(1, draw_rect[3] - draw_rect[1])
                            if use_lanczos and (
                                prepared.width > target_w * 1.15
                                or prepared.height > target_h * 1.15
                            ):
                                resized = prepared.resize((target_w, target_h), Image.Resampling.LANCZOS)
                                if prepared is not src_img:
                                    prepared.close()
                                prepared = resized
                            ImageWin.Dib(prepared).draw(dc.GetHandleOutput(), draw_rect)
                            if prepared is not src_img:
                                prepared.close()

                        pages_sent += 1
                        if on_progress:
                            on_progress(pages_sent, total_selected * manual_copies)

                    dc.EndPage()

            dc.EndDoc()
            doc_started = False

            if spooler_job_id is None:
                sp_job = find_spooler_job(printer_name, document_tag)
                if sp_job:
                    spooler_job_id = int(sp_job.get("JobId", 0)) or None

            return total_selected, pages_sent, spooler_job_id, render_dpi
        except Exception:
            if doc_started:
                try:
                    dc.AbortDoc()
                except Exception:
                    pass
            raise
        finally:
            if pdf_doc is not None:
                try:
                    pdf_doc.close()
                except Exception:
                    pass
            if src_img is not None:
                try:
                    src_img.close()
                except Exception:
                    pass
            try:
                dc.DeleteDC()
            except Exception:
                pass
