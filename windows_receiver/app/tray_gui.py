"""Crisp HiDPI modern Windows System Tray + Status & QR GUI for smartprintpk.

Design highlights:
- Per-Monitor DPI Awareness enabled so text, icons, and QR code render razor-sharp
  (zero blurry Windows bitmap stretching at 125% / 150% / 175% display scaling)
- Polished dark-navy desktop utility palette with subtle hover feedback & blue accent bar
- Strictly minimal scope (NO document editor, NO PDF viewer, NO image editor)
- Complete connectivity & printer controls:
  * Active printer selector + real driver capabilities summary + 1-click Driver Prefs
  * Local IP + smartprintpk.local + Pairing PIN + Paired Devices count
  * Remote Internet (Tailscale auto-detect / Cloudflare Tunnel / custom HTTPS URL)
  * Windows Firewall status + 1-click Allow + Start with Windows toggle
  * Razor-sharp Scan-to-Connect QR code (integer module scaling) + mode selector
"""

from __future__ import annotations

import ctypes
import logging
import queue
import sys
import threading
import tkinter as tk
from pathlib import Path
from tkinter import messagebox, simpledialog, ttk
from typing import List, Optional
from urllib.parse import quote
import webbrowser

from PIL import Image, ImageDraw, ImageTk
import pystray
import qrcode

from .config import API_VERSION, APP_NAME, APP_VERSION
from .installer import ensure_permanent_install, set_background_startup
from .printer_service import list_printers, open_printer_preferences, warm_printer_caches_async
from .remote_tunnel import (
    check_firewall_rules,
    is_startup_enabled,
    request_firewall_allow,
    set_startup_enabled,
)
from .server import ServerController
from .updater import (
    WindowsUpdateInfo,
    can_self_replace,
    check_for_windows_update,
    download_windows_update,
    launch_self_update_installer,
)

logger = logging.getLogger("smartprintpk.gui")

# Modern dark-navy palette
BG = "#0A0F1E"
CARD = "#111A2E"
CARD_ALT = "#16213A"
BORDER = "#243454"
SUBSURFACE = "#0B1224"
TEXT = "#F8FAFC"
MUTED = "#94A3B8"
DIM = "#64748B"
ACCENT = "#2563EB"
ACCENT_HOVER = "#1D4ED8"
ACCENT_BAR = "#3B82F6"
CYAN = "#38BDF8"
AMBER = "#FBBF24"
OK = "#10B981"
OK_BG = "#064E3B"
ERR = "#EF4444"
ERR_BG = "#450A0A"
BTN_DARK = "#1E293B"
BTN_DARK_HOVER = "#2A3A55"


def _asset_path(name: str) -> Optional[Path]:
    bases = []
    if getattr(sys, "frozen", False) and hasattr(sys, "_MEIPASS"):
        bases.append(Path(sys._MEIPASS) / "assets")
    bases.append(Path(__file__).resolve().parent.parent / "assets")
    for b in bases:
        p = b / name
        if p.exists():
            return p
    return None


def _get_dpi_scale(root: tk.Tk) -> float:
    """Return physical display scale factor relative to 96 DPI (clamped safely)."""
    try:
        hwnd = root.winfo_id()
        dpi = ctypes.windll.user32.GetDpiForWindow(hwnd)
        if dpi and dpi >= 96:
            return min(max(dpi / 96.0, 1.0), 2.25)
    except Exception:
        pass
    try:
        dpi = root.winfo_fpixels("1i")
        if dpi and dpi >= 96:
            return min(max(dpi / 96.0, 1.0), 2.25)
    except Exception:
        pass
    return 1.0


def _build_badge_icon(running: bool, printer_connected: bool, size: int = 64) -> Image.Image:
    img = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    draw = ImageDraw.Draw(img)
    bg = (16, 185, 129) if (running and printer_connected) else (245, 158, 11) if running else (100, 116, 139)
    draw.rounded_rectangle([4, 4, size - 4, size - 4], radius=size // 4, fill=bg)
    s = size / 64.0
    draw.rounded_rectangle([20 * s, 12 * s, 44 * s, 24 * s], radius=3 * s, fill="white")
    draw.rounded_rectangle([12 * s, 23 * s, 52 * s, 43 * s], radius=5 * s, fill="white")
    draw.rounded_rectangle(
        [19 * s, 36 * s, 45 * s, 52 * s],
        radius=3 * s,
        fill=(241, 245, 249),
        outline=bg,
        width=max(1, int(2 * s)),
    )
    draw.ellipse([42 * s, 27 * s, 47 * s, 32 * s], fill=bg)
    return img


def _render_qr_image(payload: str, target_px: int = 200) -> Image.Image:
    """Render QR using exact integer module pixels so edges never blur."""
    qr = qrcode.QRCode(
        version=None,
        error_correction=qrcode.constants.ERROR_CORRECT_M,
        box_size=1,
        border=2,
    )
    qr.add_data(payload)
    qr.make(fit=True)
    modules = qr.modules_count + 4  # border=2 on each side
    box = max(3, target_px // modules)
    qr.box_size = box
    img = qr.make_image(fill_color="#0A0F1E", back_color="#FFFFFF").convert("RGB")
    return img


def _hover_btn(parent, text, command, bg=BTN_DARK, hover_bg=BTN_DARK_HOVER, fg=TEXT, font=None, padx=12, pady=4):
    btn = tk.Button(
        parent,
        text=text,
        command=command,
        bg=bg,
        fg=fg,
        activebackground=hover_bg,
        activeforeground=fg,
        relief="flat",
        bd=0,
        highlightthickness=0,
        padx=padx,
        pady=pady,
        font=font,
        cursor="hand2",
    )
    btn.bind("<Enter>", lambda _e: btn.config(bg=hover_bg))
    btn.bind("<Leave>", lambda _e: btn.config(bg=bg))
    return btn


class MinimalTrayApp:
    """Runs crisp HiDPI tkinter mainloop on main thread and pystray icon in background."""

    def __init__(
        self,
        controller: ServerController,
        *,
        start_minimized: bool = False,
        skip_install: bool = False,
        show_event=None,
    ) -> None:
        self.controller = controller
        self.runtime = controller.runtime
        self._start_minimized = start_minimized
        self._show_event = show_event
        self._ui_queue: "queue.Queue[object]" = queue.Queue()
        self._quitting = False
        self._ui_built = False
        self._tray_icon: Optional[pystray.Icon] = None
        self._printer_names: List[str] = []
        self._last_tray_sig: tuple = ()
        self._last_qr_payload: str = ""
        self._qr_photo: Optional[ImageTk.PhotoImage] = None
        self._logo_photo: Optional[ImageTk.PhotoImage] = None
        self._firewall_ok: Optional[bool] = None
        self._firewall_text = "Firewall: Checking..."
        self._current_qr_link = ""
        self._available_update: Optional[WindowsUpdateInfo] = None
        self._checking_updates = False
        self._updating = False
        self._snapshot_inflight = False
        cfg = self.runtime.config_store.config
        self._snapshot: dict = {
            "printers": [],
            "selected": None,
            "routes": {
                "local_ips": ["127.0.0.1"],
                "local_urls": [f"http://127.0.0.1:{cfg.port}"],
                "mdns_host": None,
                "mdns_url": None,
                "tailscale_ip": None,
                "tailscale_url": None,
                "remote_url": cfg.remote_url,
                "remote_active": bool(cfg.remote_url),
                "tunnel_mode": "custom" if cfg.remote_url else "none",
            },
            "job_summary": "Starting print server...",
            "device_count": self.runtime.config_store.device_count,
        }

        self.runtime.on_state_change = self.request_refresh

        self.root = tk.Tk()
        self.root.title(f"{APP_NAME} — Print Server")
        self.root.configure(bg=BG)
        self.root.protocol("WM_DELETE_WINDOW", self.hide_window)
        self.root.bind("<Map>", self._on_root_mapped)
        if start_minimized:
            self.root.withdraw()

        self._scale = _get_dpi_scale(self.root)
        # Keep Tk logical pt-to-pixel mapping aligned with real monitor DPI
        try:
            self.root.tk.call("tk", "scaling", self._scale * 96.0 / 72.0)
        except Exception:
            pass

        # Center window & clamp cleanly to monitor bounds on 1366x768 HiDPI laptops
        self.root.update_idletasks()
        sw = self.root.winfo_screenwidth()
        sh = self.root.winfo_screenheight()
        w = min(self._px(780), max(560, sw - 40))
        h = min(self._px(548), max(420, sh - 60))
        self.root.minsize(min(self._px(740), w), min(self._px(520), h))
        cx = max(0, (sw - w) // 2)
        cy = max(0, (sh - h) // 2)
        self.root.geometry(f"{w}x{h}+{cx}+{cy}")

        ico = _asset_path("smartprintpk.ico")
        if ico:
            try:
                self.root.iconbitmap(str(ico))
            except Exception:
                pass

        if not start_minimized:
            # Build & paint widgets synchronously BEFORE starting heavy server/printer tasks
            self._ensure_ui_built()
            self._refresh_ui()
            self.root.update()

        self._start_tray()

        # Defer server startup, printer enumeration, firewall & install checks off the GUI thread
        def _bg_boot() -> None:
            if cfg.auto_start_server:
                self.controller.start()
            warm_printer_caches_async(cfg.selected_printer)
            self._trigger_snapshot_refresh()

        threading.Thread(target=_bg_boot, name="smartprintpk-boot", daemon=True).start()
        self._check_firewall_async()

        if not skip_install:
            enable_start = bool(cfg.auto_start_with_windows)
            threading.Thread(
                target=lambda: ensure_permanent_install(enable_startup=enable_start),
                name="smartprintpk-install",
                daemon=True,
            ).start()

        self.root.after(250, self._poll_ui_queue)
        self.root.after(5000, self._periodic_refresh)
        if cfg.auto_check_updates:
            self.root.after(6000, lambda: self._check_updates_async(manual=False))

    def _on_root_mapped(self, _event=None) -> None:
        """Safety guard: if Windows ever restores a hidden window, ensure widgets exist."""
        if self._quitting:
            return
        if not self._ui_built:
            self._ensure_ui_built()
            self._refresh_ui()
            self._trigger_snapshot_refresh()

    def _trigger_snapshot_refresh(self) -> None:
        if self._quitting or self._snapshot_inflight:
            return
        self._snapshot_inflight = True

        def _worker() -> None:
            try:
                printers = list_printers(include_capabilities=False)
                selected = self.runtime.current_printer()
                routes = self.runtime.connection_routes()
                snap = {
                    "printers": printers,
                    "selected": selected,
                    "routes": routes,
                    "job_summary": self.runtime.job_queue.current_status_summary(),
                    "device_count": self.runtime.config_store.device_count,
                }
                self._ui_queue.put(("snapshot", snap))
            except Exception:
                pass
            finally:
                self._snapshot_inflight = False

        threading.Thread(target=_worker, name="smartprintpk-snap", daemon=True).start()

    def _ensure_ui_built(self) -> None:
        if self._ui_built:
            return
        self._build_ui()
        self._ui_built = True
        if self._available_update is not None:
            self.update_btn.config(
                text=f"Update v{self._available_update.version}",
                bg=OK,
                activebackground="#059669",
                fg="white",
            )

    def _sync_tray_state(
        self,
        running: bool,
        selected,
        primary_ip: str,
        port: int,
        pin: str,
        *,
        refresh_menu: bool = False,
    ) -> None:
        if self._tray_icon is None:
            return
        connected = bool(selected and selected.is_connected)
        printer_name = selected.name if selected else "No printer"
        printer_state = "Ready" if connected else "Offline"
        short_printer = printer_name if len(printer_name) <= 34 else printer_name[:31] + "..."
        title = (
            f"{APP_NAME} ({'ON' if running else 'OFF'}) | "
            f"{short_printer} ({printer_state}) | {primary_ip}:{port} | PIN {pin}"
        )[:124]
        sig = (running, connected, printer_name, tuple(self._printer_names))
        try:
            self._tray_icon.icon = _build_badge_icon(running, connected)
            self._tray_icon.title = title
            if refresh_menu or sig != self._last_tray_sig:
                self._last_tray_sig = sig
                self._tray_icon.update_menu()
        except Exception:
            pass

    def _refresh_tray_only(self) -> None:
        if self._tray_icon is None:
            return
        running = self.controller.is_running
        printers = self._snapshot.get("printers") or []
        self._printer_names = [p.name for p in printers]
        selected = self._snapshot.get("selected")
        routes = self._snapshot.get("routes") or {}
        cfg = self.runtime.config_store.config
        local_ips = routes.get("local_ips") or ["127.0.0.1"]
        primary_ip = local_ips[0] if local_ips else "127.0.0.1"
        self._sync_tray_state(running, selected, primary_ip, cfg.port, cfg.pin)

    def _px(self, logical: float) -> int:
        return max(1, int(round(logical * self._scale)))

    def _font(self, family: str, size: int, weight: str = "normal"):
        # Positive pt sizes scale cleanly with tk scaling set to exact monitor DPI
        return (family, size, weight) if weight != "normal" else (family, size)

    def _card(self, parent, **pack_opts) -> tk.Frame:
        f = tk.Frame(parent, bg=CARD, highlightbackground=BORDER, highlightthickness=1)
        f.pack(**pack_opts)
        return f

    def _build_ui(self) -> None:
        style = ttk.Style(self.root)
        try:
            style.theme_use("clam")
        except Exception:
            pass
        style.configure(
            "Dark.TCombobox",
            fieldbackground=SUBSURFACE,
            background=BTN_DARK,
            foreground=TEXT,
            bordercolor=BORDER,
            lightcolor=BORDER,
            darkcolor=BORDER,
            arrowcolor=CYAN,
            padding=self._px(5),
        )
        style.map(
            "Dark.TCombobox",
            fieldbackground=[("readonly", SUBSURFACE)],
            foreground=[("readonly", TEXT)],
            selectbackground=[("readonly", SUBSURFACE)],
            selectforeground=[("readonly", TEXT)],
        )

        # Crisp top accent strip
        tk.Frame(self.root, bg=ACCENT_BAR, height=self._px(3)).pack(fill="x")

        pad_x = self._px(20)

        # ---- Header Bar ----
        hdr = tk.Frame(self.root, bg=BG)
        hdr.pack(fill="x", padx=pad_x, pady=(self._px(14), self._px(10)))

        brand_left = tk.Frame(hdr, bg=BG)
        brand_left.pack(side="left")

        png = _asset_path("smartprintpk.png")
        if png:
            try:
                lsz = self._px(40)
                logo = Image.open(png).convert("RGBA").resize((lsz, lsz), Image.Resampling.LANCZOS)
                self._logo_photo = ImageTk.PhotoImage(logo)
                tk.Label(brand_left, image=self._logo_photo, bg=BG).pack(side="left", padx=(0, self._px(12)))
            except Exception:
                pass

        title_col = tk.Frame(brand_left, bg=BG)
        title_col.pack(side="left")
        tk.Label(
            title_col,
            text=APP_NAME,
            font=self._font("Segoe UI", 16, "bold"),
            fg=TEXT,
            bg=BG,
        ).pack(anchor="w")
        tk.Label(
            title_col,
            text=f"Document & Photo Print Server  •  v{APP_VERSION}  •  API v{API_VERSION}",
            font=self._font("Segoe UI", 8),
            fg=MUTED,
            bg=BG,
        ).pack(anchor="w")

        hdr_right = tk.Frame(hdr, bg=BG)
        hdr_right.pack(side="right")

        self.server_pill = tk.Label(
            hdr_right,
            text="●  SERVER ON",
            font=self._font("Segoe UI", 8, "bold"),
            fg=OK,
            bg=OK_BG,
            padx=self._px(11),
            pady=self._px(5),
        )
        self.server_pill.pack(side="left", padx=(0, self._px(8)))

        self.toggle_btn = tk.Button(
            hdr_right,
            text="Turn OFF",
            font=self._font("Segoe UI", 9, "bold"),
            bg=ERR,
            fg="white",
            activebackground="#DC2626",
            activeforeground="white",
            relief="flat",
            bd=0,
            padx=self._px(14),
            pady=self._px(5),
            command=self._on_toggle_server,
            cursor="hand2",
        )
        self.toggle_btn.pack(side="left")

        tk.Frame(self.root, bg=BORDER, height=1).pack(fill="x", padx=pad_x, pady=(0, self._px(12)))

        # ---- Main Two-Column Body ----
        body = tk.Frame(self.root, bg=BG)
        body.pack(fill="both", expand=True, padx=pad_x)

        left = tk.Frame(body, bg=BG)
        left.pack(side="left", fill="both", expand=True, padx=(0, self._px(14)))

        qr_col_w = self._px(268)
        right = tk.Frame(body, bg=CARD, highlightbackground=BORDER, highlightthickness=1, width=qr_col_w)
        right.pack(side="right", fill="y")
        right.pack_propagate(False)

        cpx = self._px(14)

        # ---- Card 1: Active Printer + Capabilities ----
        c_pr = self._card(left, fill="x", pady=(0, self._px(10)))
        pr_top = tk.Frame(c_pr, bg=CARD)
        pr_top.pack(fill="x", padx=cpx, pady=(self._px(11), self._px(5)))

        self.printer_dot = tk.Label(pr_top, text="●", font=self._font("Segoe UI", 10), fg=MUTED, bg=CARD)
        self.printer_dot.pack(side="left")
        self.printer_status_lbl = tk.Label(
            pr_top, text="PRINTER", font=self._font("Segoe UI", 9, "bold"), fg=TEXT, bg=CARD
        )
        self.printer_status_lbl.pack(side="left", padx=(self._px(6), 0))

        _hover_btn(
            pr_top,
            text="Driver Prefs",
            command=self._on_driver_prefs,
            fg=CYAN,
            font=self._font("Segoe UI", 8, "bold"),
            padx=self._px(10),
            pady=self._px(3),
        ).pack(side="right")

        self.printer_var = tk.StringVar()
        self.printer_combo = ttk.Combobox(
            c_pr,
            textvariable=self.printer_var,
            state="readonly",
            style="Dark.TCombobox",
            font=self._font("Segoe UI", 9),
        )
        self.printer_combo.pack(fill="x", padx=cpx, pady=(self._px(2), self._px(6)))
        self.printer_combo.bind("<<ComboboxSelected>>", self._on_printer_selected)

        self.cap_lbl = tk.Label(
            c_pr,
            text="Reading driver capabilities...",
            font=self._font("Segoe UI", 8),
            fg=MUTED,
            bg=CARD,
            anchor="w",
        )
        self.cap_lbl.pack(fill="x", padx=cpx, pady=(0, self._px(11)))

        # ---- Card 2: Connection & Pairing ----
        c_net = self._card(left, fill="x", pady=(0, self._px(10)))
        tk.Label(
            c_net, text="CONNECTION & PAIRING", font=self._font("Segoe UI", 8, "bold"), fg=DIM, bg=CARD
        ).pack(anchor="w", padx=cpx, pady=(self._px(10), self._px(4)))

        r_ip = tk.Frame(c_net, bg=CARD)
        r_ip.pack(fill="x", padx=cpx, pady=self._px(2))
        tk.Label(r_ip, text="Local Address", font=self._font("Segoe UI", 9), fg=MUTED, bg=CARD).pack(side="left")
        self.ip_lbl = tk.Label(
            r_ip, text="-", font=self._font("Consolas", 10, "bold"), fg=CYAN, bg=CARD, cursor="hand2"
        )
        self.ip_lbl.pack(side="right")
        self.ip_lbl.bind("<Button-1>", lambda _e: self._copy_text(self.ip_lbl.cget("text"), "Local Address"))

        r_mdns = tk.Frame(c_net, bg=CARD)
        r_mdns.pack(fill="x", padx=cpx, pady=(0, self._px(6)))
        tk.Label(r_mdns, text="Easy Hostname", font=self._font("Segoe UI", 8), fg=DIM, bg=CARD).pack(side="left")
        self.mdns_lbl = tk.Label(
            r_mdns, text="smartprintpk.local:8765", font=self._font("Consolas", 8), fg=MUTED, bg=CARD, cursor="hand2"
        )
        self.mdns_lbl.pack(side="right")
        self.mdns_lbl.bind("<Button-1>", lambda _e: self._copy_text(self.mdns_lbl.cget("text"), "Easy Name"))

        tk.Frame(c_net, bg=BORDER, height=1).pack(fill="x", padx=cpx, pady=self._px(2))

        r_pin = tk.Frame(c_net, bg=CARD)
        r_pin.pack(fill="x", padx=cpx, pady=(self._px(6), self._px(4)))
        tk.Label(r_pin, text="Pairing PIN", font=self._font("Segoe UI", 9), fg=MUTED, bg=CARD).pack(side="left")
        pin_right = tk.Frame(r_pin, bg=CARD)
        pin_right.pack(side="right")
        self.pin_lbl = tk.Label(
            pin_right, text="------", font=self._font("Consolas", 13, "bold"), fg=AMBER, bg=CARD
        )
        self.pin_lbl.pack(side="left", padx=(0, self._px(10)))
        _hover_btn(
            pin_right,
            text="New PIN",
            command=self._on_new_pin,
            font=self._font("Segoe UI", 8, "bold"),
            padx=self._px(10),
            pady=self._px(3),
        ).pack(side="left")

        r_dev = tk.Frame(c_net, bg=CARD)
        r_dev.pack(fill="x", padx=cpx, pady=(self._px(2), self._px(10)))
        tk.Label(r_dev, text="Paired Devices", font=self._font("Segoe UI", 9), fg=MUTED, bg=CARD).pack(side="left")
        dev_right = tk.Frame(r_dev, bg=CARD)
        dev_right.pack(side="right")
        self.dev_lbl = tk.Label(dev_right, text="0", font=self._font("Segoe UI", 10, "bold"), fg=TEXT, bg=CARD)
        self.dev_lbl.pack(side="left", padx=(0, self._px(10)))
        _hover_btn(
            dev_right,
            text="Clear",
            command=self._on_clear_devices,
            font=self._font("Segoe UI", 8),
            padx=self._px(10),
            pady=self._px(3),
        ).pack(side="left")

        # ---- Card 3: Remote Internet & System ----
        c_rem = self._card(left, fill="x")
        rr1 = tk.Frame(c_rem, bg=CARD)
        rr1.pack(fill="x", padx=cpx, pady=(self._px(10), self._px(4)))
        self.remote_dot = tk.Label(rr1, text="●", font=self._font("Segoe UI", 9), fg=DIM, bg=CARD)
        self.remote_dot.pack(side="left")
        self.remote_lbl = tk.Label(
            rr1, text="REMOTE INTERNET: OFF", font=self._font("Segoe UI", 8, "bold"), fg=TEXT, bg=CARD
        )
        self.remote_lbl.pack(side="left", padx=(self._px(6), 0))

        self.tunnel_btn = tk.Button(
            rr1,
            text="Tunnel",
            font=self._font("Segoe UI", 8, "bold"),
            bg=ACCENT,
            fg="white",
            activebackground=ACCENT_HOVER,
            activeforeground="white",
            relief="flat",
            bd=0,
            padx=self._px(11),
            pady=self._px(3),
            command=self._on_toggle_tunnel,
            cursor="hand2",
        )
        self.tunnel_btn.pack(side="right", padx=(self._px(6), 0))

        _hover_btn(
            rr1,
            text="Set URL",
            command=self._on_set_remote_url,
            font=self._font("Segoe UI", 8),
            padx=self._px(10),
            pady=self._px(3),
        ).pack(side="right")

        self.remote_url_lbl = tk.Label(
            c_rem,
            text="4G/5G/other Wi-Fi: install Tailscale or click Tunnel",
            font=self._font("Consolas", 8),
            fg=MUTED,
            bg=CARD,
            anchor="w",
            cursor="hand2",
        )
        self.remote_url_lbl.pack(fill="x", padx=cpx, pady=(0, self._px(8)))
        self.remote_url_lbl.bind(
            "<Button-1>",
            lambda _e: self._copy_text((self._snapshot.get("routes") or {}).get("remote_url") or "", "Remote URL"),
        )

        tk.Frame(c_rem, bg=BORDER, height=1).pack(fill="x", padx=cpx)

        rr2 = tk.Frame(c_rem, bg=CARD)
        rr2.pack(fill="x", padx=cpx, pady=(self._px(7), self._px(9)))
        self.fw_lbl = tk.Label(rr2, text="Firewall: Checking...", font=self._font("Segoe UI", 8), fg=AMBER, bg=CARD)
        self.fw_lbl.pack(side="left")
        self.fw_btn = _hover_btn(
            rr2,
            text="Allow",
            command=self._on_allow_firewall,
            font=self._font("Segoe UI", 8),
            padx=self._px(9),
            pady=self._px(2),
        )
        self.fw_btn.pack(side="left", padx=(self._px(8), 0))

        self.startup_var = tk.BooleanVar(
            value=bool(self.runtime.config_store.config.auto_start_with_windows)
        )
        tk.Checkbutton(
            rr2,
            text="Auto-start in background",
            variable=self.startup_var,
            command=self._on_toggle_startup,
            bg=CARD,
            fg=TEXT,
            selectcolor=SUBSURFACE,
            activebackground=CARD,
            activeforeground=TEXT,
            highlightthickness=0,
            bd=0,
            font=self._font("Segoe UI", 8),
        ).pack(side="right")

        # ---- Right Column: Hero QR Card ----
        tk.Label(
            right,
            text="Scan to Connect",
            font=self._font("Segoe UI", 11, "bold"),
            fg=TEXT,
            bg=CARD,
        ).pack(pady=(self._px(14), self._px(1)))
        tk.Label(
            right,
            text="Camera: Pair or Download APK",
            font=self._font("Segoe UI", 8),
            fg=MUTED,
            bg=CARD,
        ).pack(pady=(0, self._px(8)))

        self.qr_mode_var = tk.StringVar(value=self.runtime.config_store.config.qr_mode or "auto")
        self.qr_mode_combo = ttk.Combobox(
            right,
            textvariable=self.qr_mode_var,
            state="readonly",
            style="Dark.TCombobox",
            values=["auto", "local", "mdns", "tailscale", "remote", "download apk"],
            width=18,
            font=self._font("Segoe UI", 8),
        )
        self.qr_mode_combo.pack(pady=(0, self._px(10)))
        self.qr_mode_combo.bind("<<ComboboxSelected>>", self._on_qr_mode_changed)

        qr_frame = tk.Frame(right, bg="#FFFFFF", padx=self._px(6), pady=self._px(6))
        qr_frame.pack(pady=(0, self._px(10)))
        self.qr_canvas = tk.Label(qr_frame, bg="#FFFFFF", bd=0)
        self.qr_canvas.pack()

        self.qr_url_lbl = tk.Label(
            right,
            text="",
            font=self._font("Consolas", 8),
            fg=CYAN,
            bg=CARD,
            wraplength=self._px(236),
            justify="center",
        )
        self.qr_url_lbl.pack(padx=self._px(10), pady=(0, self._px(8)))

        _hover_btn(
            right,
            text="Copy Auto-Pair Link",
            command=self._on_copy_qr_link,
            bg=ACCENT,
            hover_bg=ACCENT_HOVER,
            fg="white",
            font=self._font("Segoe UI", 9, "bold"),
            padx=self._px(16),
            pady=self._px(6),
        ).pack(pady=(0, self._px(6)))

        _hover_btn(
            right,
            text="Open Web Print Page",
            command=self._on_open_web_ui,
            font=self._font("Segoe UI", 8),
            padx=self._px(14),
            pady=self._px(4),
        ).pack(pady=(0, self._px(10)))

        # ---- Bottom Activity Bar ----
        bar = tk.Frame(self.root, bg=CARD, highlightbackground=BORDER, highlightthickness=1)
        bar.pack(fill="x", padx=pad_x, pady=(self._px(10), self._px(8)))

        self.job_lbl = tk.Label(
            bar,
            text="Idle — Ready for document & photo print jobs",
            font=self._font("Segoe UI", 9),
            fg=TEXT,
            bg=CARD,
            anchor="w",
        )
        self.job_lbl.pack(side="left", fill="x", expand=True, padx=cpx, pady=self._px(8))

        foot = tk.Frame(self.root, bg=BG)
        foot.pack(fill="x", padx=pad_x, pady=(0, self._px(12)))
        tk.Label(
            foot,
            text="Closing minimizes to system tray  •  HP LaserJet M1005 & 600 DPI glossy photo ready",
            font=self._font("Segoe UI", 8),
            fg=DIM,
            bg=BG,
        ).pack(side="left")
        _hover_btn(
            foot,
            text="Quit",
            command=self.quit_app,
            font=self._font("Segoe UI", 8, "bold"),
            padx=self._px(14),
            pady=self._px(3),
        ).pack(side="right")

        _hover_btn(
            foot,
            text="Minimize",
            command=self.hide_window,
            font=self._font("Segoe UI", 8, "bold"),
            padx=self._px(12),
            pady=self._px(3),
        ).pack(side="right", padx=(0, self._px(8)))

        self.update_btn = _hover_btn(
            foot,
            text="Check Update",
            command=self._on_update_button,
            font=self._font("Segoe UI", 8, "bold"),
            padx=self._px(12),
            pady=self._px(3),
        )
        self.update_btn.pack(side="right", padx=(0, self._px(8)))

    def _build_qr_target(self, routes: dict) -> tuple[str, str]:
        mode = (self.runtime.config_store.config.qr_mode or "auto").lower()
        if mode in ("download apk", "apk"):
            apk_url = "https://github.com/Prashant245206/smartprintpk/releases/latest/download/smartprintpk.apk"
            return "Download Android APK (latest)", apk_url

        pin = self.runtime.config_store.config.pin
        port = self.runtime.config_store.config.port
        remote_url = routes.get("remote_url")
        ts_url = routes.get("tailscale_url")
        mdns_url = routes.get("mdns_url")
        local_urls = routes.get("local_urls") or [f"http://127.0.0.1:{port}"]
        primary_local = local_urls[0]

        if mode == "remote" and remote_url:
            base = remote_url
        elif mode == "tailscale" and ts_url:
            base = ts_url
        elif mode == "mdns" and mdns_url:
            base = mdns_url
        elif mode == "local":
            base = primary_local
        else:
            base = primary_local

        payload = f"{base}/?pin={quote(pin)}"
        ips = [ip for ip in (routes.get("local_ips") or []) if ip and ip != "127.0.0.1"]
        if len(ips) > 1:
            payload += f"&ips={quote(','.join(ips[:4]), safe=',')}"
        if remote_url and remote_url != base:
            payload += f"&remote={quote(remote_url, safe='')}"
        return base, payload

    def _make_tray_select_cb(self, target: str):
        return lambda _icon, _item: self._ui_queue.put(("select_printer", target))

    def _make_tray_checked_cb(self, target: str, active_name: Optional[str]):
        return lambda _item: target == active_name

    def _build_tray_printer_menu_items(self):
        printers = self._snapshot.get("printers") or list_printers(include_capabilities=False)
        selected = self._snapshot.get("selected") or self.runtime.current_printer()
        active_name = selected.name if selected else None
        if not printers:
            return (pystray.MenuItem("No Windows printers found", lambda: None, enabled=False),)
        items = []
        for p_info in printers:
            status_tag = "Ready" if p_info.is_connected else "Offline"
            pname = p_info.name
            items.append(
                pystray.MenuItem(
                    f"{pname} ({status_tag})",
                    self._make_tray_select_cb(pname),
                    checked=self._make_tray_checked_cb(pname, active_name),
                    radio=True,
                )
            )
        return tuple(items)

    def _start_tray(self) -> None:
        menu = pystray.Menu(
            pystray.MenuItem(f"Open {APP_NAME}", lambda: self._ui_queue.put("show"), default=True),
            pystray.MenuItem(
                "Active Printer",
                pystray.Menu(self._build_tray_printer_menu_items),
            ),
            pystray.MenuItem("Open Web Print Page", lambda: self._ui_queue.put("open_web")),
            pystray.MenuItem("Toggle Server ON/OFF", lambda: self._ui_queue.put("toggle")),
            pystray.MenuItem("Regenerate PIN", lambda: self._ui_queue.put("new_pin")),
            pystray.MenuItem("Check for Updates", lambda: self._ui_queue.put("check_update")),
            pystray.Menu.SEPARATOR,
            pystray.MenuItem(f"Quit {APP_NAME}", lambda: self._ui_queue.put("quit")),
        )
        self._tray_icon = pystray.Icon(
            APP_NAME,
            _build_badge_icon(self.controller.is_running, False),
            f"{APP_NAME} Print Server",
            menu,
        )
        threading.Thread(target=self._tray_icon.run, name="smartprintpk-tray", daemon=True).start()

    def _check_firewall_async(self) -> None:
        def _worker():
            cfg = self.runtime.config_store.config
            ok, msg = check_firewall_rules(cfg.port, cfg.discovery_port)
            self._firewall_ok = ok
            self._firewall_text = msg
            self._ui_queue.put("refresh")

        threading.Thread(target=_worker, name="smartprintpk-fw-check", daemon=True).start()

    def _update_caps_summary_async(self, printer_name: str) -> None:
        def _worker():
            try:
                printers = list_printers(include_capabilities=True)
                match = next((p for p in printers if p.name == printer_name), None)
                if match and match.capabilities:
                    c = match.capabilities
                    parts = ["Color & B&W" if c.supports_color else "Mono B&W"]
                    if c.resolutions_dpi:
                        parts.append(f"up to {max(c.resolutions_dpi)} DPI")
                    if c.media_types:
                        parts.append(f"{len(c.media_types)} media types")
                    if c.supports_duplex:
                        parts.append("Duplex")
                    summary = "  •  ".join(parts)
                else:
                    summary = "Standard Windows GDI driver"
            except Exception:
                summary = "Standard Windows GDI driver"
            self.root.after(0, lambda s=summary: self.cap_lbl.config(text=s) if not self._quitting else None)

        threading.Thread(target=_worker, name="smartprintpk-caps", daemon=True).start()

    def request_refresh(self) -> None:
        self._ui_queue.put("refresh")

    def _poll_ui_queue(self) -> None:
        if self._quitting:
            return
        if self._show_event:
            try:
                if ctypes.windll.kernel32.WaitForSingleObject(self._show_event, 0) == 0:
                    self.show_window()
            except Exception:
                pass
        needs_refresh = False
        while True:
            try:
                action = self._ui_queue.get_nowait()
            except queue.Empty:
                break
            if isinstance(action, tuple) and len(action) == 2:
                kind, payload = action
                if kind == "snapshot":
                    self._snapshot = payload
                    needs_refresh = True
                elif kind == "select_printer":
                    chosen = str(payload)
                    self.runtime.config_store.set_selected_printer(chosen)
                    if self._ui_built:
                        self._update_caps_summary_async(chosen)
                    self._trigger_snapshot_refresh()
            elif action == "show":
                self.show_window()
            elif action == "open_web":
                self._on_open_web_ui()
            elif action == "toggle":
                self._on_toggle_server()
            elif action == "new_pin":
                self._on_new_pin()
            elif action == "check_update":
                self._check_updates_async(manual=True)
            elif action == "quit":
                self.quit_app()
                return
            elif action == "refresh":
                self._trigger_snapshot_refresh()
                needs_refresh = True
        if needs_refresh:
            self._refresh_ui()
        self.root.after(250, self._poll_ui_queue)

    def _periodic_refresh(self) -> None:
        if self._quitting:
            return
        self._trigger_snapshot_refresh()
        visible = self._ui_built and self.root.state() != "withdrawn"
        self.root.after(5000 if visible else 12000, self._periodic_refresh)

    def _refresh_ui(self) -> None:
        if not self._ui_built:
            self._refresh_tray_only()
            return
        running = self.controller.is_running
        if running:
            self.server_pill.config(text="●  SERVER ON", fg=OK, bg=OK_BG)
            self.toggle_btn.config(text="Turn OFF", bg=ERR, activebackground="#DC2626")
        else:
            self.server_pill.config(text="●  SERVER OFF", fg=ERR, bg=ERR_BG)
            self.toggle_btn.config(text="Turn ON", bg=OK, activebackground="#059669")

        snap = self._snapshot
        printers = snap.get("printers") or []
        names = [p.name for p in printers]
        if names != self._printer_names:
            self._printer_names = names
            self.printer_combo["values"] = names

        selected = snap.get("selected")
        connected = bool(selected and selected.is_connected)
        if selected:
            if self.printer_var.get() != selected.name:
                self.printer_var.set(selected.name)
                self._update_caps_summary_async(selected.name)
            self.printer_dot.config(fg=OK if connected else ERR)
            state = "READY" if connected else f"OFFLINE ({selected.status_text.upper()})"
            self.printer_status_lbl.config(text=f"PRINTER: {state}")
        else:
            self.printer_var.set("")
            self.printer_dot.config(fg=ERR)
            self.printer_status_lbl.config(text="PRINTER: DETECTING..." if not printers else "PRINTER: NONE FOUND")
            self.cap_lbl.config(text="Connect a printer via USB or Wi-Fi")

        routes = snap.get("routes") or {}
        cfg = self.runtime.config_store.config
        local_ips = routes.get("local_ips") or ["127.0.0.1"]
        primary_ip = local_ips[0] if local_ips else "127.0.0.1"
        self.ip_lbl.config(text=f"{primary_ip}:{cfg.port}")
        mdns_host = routes.get("mdns_host")
        self.mdns_lbl.config(text=f"{mdns_host}:{cfg.port}" if mdns_host else "mDNS Off")
        self.pin_lbl.config(text=cfg.pin)
        self.dev_lbl.config(text=str(snap.get("device_count", self.runtime.config_store.device_count)))
        self.job_lbl.config(text=snap.get("job_summary") or self.runtime.job_queue.current_status_summary())

        mode = routes.get("tunnel_mode", "none")
        if routes.get("remote_active") and routes.get("remote_url"):
            label = {
                "tailscale": "REMOTE: TAILSCALE ACTIVE",
                "cloudflared_quick": "REMOTE: CLOUDFLARE HTTPS",
                "cloudflared_named": "REMOTE: CLOUDFLARE NAMED",
                "custom": "REMOTE: CUSTOM URL ACTIVE",
            }.get(mode, "REMOTE: ACTIVE")
            self.remote_dot.config(fg=OK)
            self.remote_lbl.config(text=label)
            self.remote_url_lbl.config(text=routes["remote_url"], fg=CYAN)
        else:
            self.remote_dot.config(fg=DIM)
            self.remote_lbl.config(text="REMOTE INTERNET: OFF")
            hint = self.runtime.remote_tunnel.last_error or "4G/5G/other Wi-Fi: install Tailscale or click Tunnel"
            self.remote_url_lbl.config(text=hint[:60], fg=MUTED)

        tunnel_running = self.runtime.remote_tunnel.is_running
        self.tunnel_btn.config(
            text="Stop" if tunnel_running else "Tunnel",
            bg=ERR if tunnel_running else ACCENT,
        )

        if self._firewall_ok is True:
            self.fw_lbl.config(text="Firewall: Allowed", fg=OK)
            self.fw_btn.config(text="Re-apply", bg=BTN_DARK, fg=TEXT)
        elif self._firewall_ok is False:
            self.fw_lbl.config(text="Firewall: Blocking Mobile!", fg=AMBER)
            self.fw_btn.config(text="Fix Firewall!", bg=AMBER, fg="#000000")
        else:
            self.fw_lbl.config(text=self._firewall_text, fg=MUTED)
            self.fw_btn.config(bg=BTN_DARK, fg=TEXT)

        display_url, qr_payload = self._build_qr_target(routes)
        self._current_qr_link = qr_payload
        self.qr_url_lbl.config(text=display_url)
        if qr_payload != self._last_qr_payload:
            self._last_qr_payload = qr_payload
            try:
                pil_qr = _render_qr_image(qr_payload, target_px=self._px(196))
                self._qr_photo = ImageTk.PhotoImage(pil_qr)
                self.qr_canvas.config(image=self._qr_photo)
            except Exception as exc:
                logger.warning("QR render error: %s", exc)

        self._sync_tray_state(running, selected, primary_ip, cfg.port, cfg.pin)

    def _on_toggle_server(self) -> None:
        self.controller.toggle()
        self._refresh_ui()
        self._trigger_snapshot_refresh()

    def _on_printer_selected(self, _event=None) -> None:
        chosen = self.printer_var.get()
        if chosen:
            self.runtime.config_store.set_selected_printer(chosen)
            printers = self._snapshot.get("printers") or []
            matched = next((p for p in printers if p.name == chosen), None)
            if matched is not None:
                self._snapshot["selected"] = matched
            self._update_caps_summary_async(chosen)
            self._refresh_ui()
            self._trigger_snapshot_refresh()

    def _on_driver_prefs(self) -> None:
        chosen = self.printer_var.get()
        if chosen:
            open_printer_preferences(chosen)

    def _on_new_pin(self) -> None:
        self.runtime.config_store.rotate_pin()
        self._refresh_ui()

    def _on_clear_devices(self) -> None:
        if self.runtime.config_store.device_count == 0:
            return
        if messagebox.askyesno("Unpair Devices", "Remove all paired mobile devices?"):
            self.runtime.config_store.clear_devices()
            self._snapshot["device_count"] = 0
            self._refresh_ui()

    def _on_qr_mode_changed(self, _event=None) -> None:
        self.runtime.config_store.set_remote_settings(qr_mode=self.qr_mode_var.get())
        self._last_qr_payload = ""
        self._refresh_ui()

    def _on_set_remote_url(self) -> None:
        current = self.runtime.config_store.config.remote_url or ""
        val = simpledialog.askstring(
            "Custom Remote URL",
            "Enter a real HTTPS / Tailscale Funnel / ngrok tunnel URL\n(leave empty to clear and auto-detect):",
            initialvalue=current,
            parent=self.root,
        )
        if val is None:
            return
        cleaned = val.strip().rstrip("/")
        if cleaned and not (cleaned.startswith("https://") or cleaned.startswith("http://")):
            cleaned = "https://" + cleaned
        self.runtime.config_store.set_remote_settings(remote_url=cleaned)
        self.runtime.remote_tunnel.update_config(custom_remote_url=cleaned)
        self._last_qr_payload = ""
        self._refresh_ui()

    def _on_toggle_tunnel(self) -> None:
        if self.runtime.remote_tunnel.is_running:
            self.runtime.remote_tunnel.stop()
            self.runtime.config_store.set_remote_settings(enable_remote_tunnel=False)
        else:
            ok, msg = self.runtime.remote_tunnel.start()
            if ok:
                self.runtime.config_store.set_remote_settings(enable_remote_tunnel=True)
            else:
                messagebox.showinfo(
                    "Remote Internet Access",
                    f"{msg}\n\n"
                    "Free options for printing from 4G/5G:\n"
                    "1. Install Tailscale (free, auto-detected automatically).\n"
                    "2. Install cloudflared (`winget install Cloudflare.cloudflared`), then click Tunnel.\n"
                    "3. Or click Set URL with any running HTTPS tunnel link.",
                    parent=self.root,
                )
        self._refresh_ui()

    def _on_allow_firewall(self) -> None:
        cfg = self.runtime.config_store.config
        if request_firewall_allow(cfg.port, cfg.discovery_port):
            self.job_lbl.config(text="Approve the Windows Firewall prompt, then wait 3s...")
            self.root.after(3500, self._check_firewall_async)

    def _on_toggle_startup(self) -> None:
        desired = bool(self.startup_var.get())
        self.runtime.config_store.set_system_settings(auto_start_with_windows=desired)
        ok = set_background_startup(desired)
        if not ok:
            self.startup_var.set(is_startup_enabled())
        else:
            state = "enabled (background tray)" if desired else "disabled"
            self.job_lbl.config(text=f"Launch at Windows startup {state}.")

    def _on_update_button(self) -> None:
        if self._updating:
            return
        if self._available_update is not None:
            self._prompt_install_update(self._available_update)
        else:
            self._check_updates_async(manual=True)

    def _check_updates_async(self, *, manual: bool) -> None:
        if self._checking_updates or self._updating:
            return
        self._checking_updates = True
        if manual:
            self._ensure_ui_built()
            self.job_lbl.config(text="Checking GitHub Releases for updates...")

        def _worker():
            info = check_for_windows_update()
            self._checking_updates = False
            if self._quitting:
                return
            self.root.after(0, lambda: self._handle_update_result(info, manual=manual))

        threading.Thread(target=_worker, name="smartprintpk-update-check", daemon=True).start()

    def _handle_update_result(self, info: Optional[WindowsUpdateInfo], *, manual: bool) -> None:
        if self._quitting:
            return
        if info is None:
            if manual and self._ui_built:
                self.job_lbl.config(text=f"smartprintpk v{APP_VERSION} is up to date.")
                messagebox.showinfo(
                    "Up to Date",
                    f"smartprintpk v{APP_VERSION} is already the latest official release.",
                    parent=self.root,
                )
            return

        self._available_update = info
        if self._ui_built:
            self.update_btn.config(
                text=f"Update v{info.version}",
                bg=OK,
                activebackground="#059669",
                fg="white",
            )
            self.job_lbl.config(text=f"Release v{info.version} available — click 'Update v{info.version}' to install.")
        if self._tray_icon is not None and not manual:
            try:
                self._tray_icon.notify(
                    f"smartprintpk v{info.version} is available. Open the window to update.",
                    "smartprintpk Update Ready",
                )
            except Exception:
                pass
        if manual or (self._ui_built and self.root.state() != "withdrawn"):
            self._ensure_ui_built()
            self._prompt_install_update(info)

    def _prompt_install_update(self, info: WindowsUpdateInfo) -> None:
        size_line = f"Size: {info.size_label}\n" if info.size_label else ""
        if not info.exe_download_url:
            if messagebox.askyesno(
                "Update Available",
                f"smartprintpk v{info.version} is available (installed: v{APP_VERSION}).\n\n"
                "Open the release page in your browser?",
                parent=self.root,
            ):
                webbrowser.open(info.release_url)
            return

        if not can_self_replace():
            if messagebox.askyesno(
                "Update Available",
                f"smartprintpk v{info.version} is ready ({info.size_label or 'EXE'}).\n"
                "Running from Python source — open download page to grab smartprintpk.exe?",
                parent=self.root,
            ):
                webbrowser.open(info.exe_download_url)
            return

        notes = (info.notes[:280] + "...") if len(info.notes) > 280 else info.notes
        notes_block = f"\n\nRelease notes:\n{notes}" if notes else ""
        if not messagebox.askyesno(
            "Install smartprintpk Update",
            f"A new official release is ready: v{info.version} (current: v{APP_VERSION}).\n"
            f"{size_line}Download and restart automatically now?{notes_block}",
            parent=self.root,
        ):
            return

        self._updating = True
        self.update_btn.config(state="disabled", text="Updating...")
        self.job_lbl.config(text=f"Downloading smartprintpk v{info.version}...")

        def _dl_worker():
            try:
                def _on_prog(pct, received, total):
                    if self._quitting:
                        return
                    if pct is not None:
                        msg = f"Downloading update v{info.version}: {int(pct * 100)}%"
                    else:
                        msg = f"Downloading update v{info.version}: {received / (1024 * 1024):.1f} MB"
                    self.root.after(0, lambda m=msg: self.job_lbl.config(text=m) if not self._quitting else None)

                exe_path = download_windows_update(info, on_progress=_on_prog)
                self.root.after(0, lambda p=exe_path: self._apply_downloaded_update(p))
            except Exception as exc:
                self.root.after(0, lambda e=exc: self._on_update_failed(str(e)))

        threading.Thread(target=_dl_worker, name="smartprintpk-update-dl", daemon=True).start()

    def _apply_downloaded_update(self, exe_path: Path) -> None:
        if self._quitting:
            return
        self.job_lbl.config(text="Applying update and restarting smartprintpk...")
        try:
            # Show updated GUI right away if the user had the window open; keep background only if hidden
            keep_hidden = bool(self._start_minimized and self.root.state() == "withdrawn")
            launch_self_update_installer(exe_path, restart_background=keep_hidden)
            self.quit_app()
        except Exception as exc:
            self._on_update_failed(str(exc))

    def _on_update_failed(self, err: str) -> None:
        self._updating = False
        self.update_btn.config(state="normal")
        if self._available_update:
            self.update_btn.config(text=f"Update v{self._available_update.version}")
        else:
            self.update_btn.config(text="Check Update")
        self.job_lbl.config(text=f"Update failed: {err[:70]}")
        messagebox.showerror("Update Failed", f"Could not install update:\n{err}", parent=self.root)

    def _on_open_web_ui(self) -> None:
        port = self.runtime.config_store.config.port
        webbrowser.open(f"http://127.0.0.1:{port}/")

    def _on_copy_qr_link(self) -> None:
        if self._current_qr_link:
            self._copy_text(self._current_qr_link, "Auto-pair link")

    def _copy_text(self, text: str, label: str) -> None:
        if not text:
            return
        self.root.clipboard_clear()
        self.root.clipboard_append(text)
        self.job_lbl.config(text=f"Copied {label}: {text[:52]}")

    def show_window(self) -> None:
        self._ensure_ui_built()
        self.root.deiconify()
        self.root.lift()
        self.root.focus_force()
        self._refresh_ui()
        self.root.update()
        self._trigger_snapshot_refresh()

    def hide_window(self) -> None:
        self.root.withdraw()

    def quit_app(self) -> None:
        if self._quitting:
            return
        self._quitting = True
        self.controller.stop()
        if self._tray_icon is not None:
            try:
                self._tray_icon.stop()
            except Exception:
                pass
        self.root.destroy()

    def run(self) -> None:
        self.root.mainloop()
