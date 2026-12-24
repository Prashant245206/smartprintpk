"""Official GitHub Release auto-updater for smartprintpk Windows Receiver."""

from __future__ import annotations

from dataclasses import dataclass
import logging
import os
from pathlib import Path
import subprocess
import sys
import tempfile
from typing import Callable, Optional

import httpx

from .config import APP_VERSION, get_app_data_dir

logger = logging.getLogger("smartprintpk.updater")

LATEST_RELEASE_API = "https://api.github.com/repos/Prashant245206/smartprintpk/releases/latest"


@dataclass(frozen=True)
class WindowsUpdateInfo:
    version: str
    tag_name: str
    title: str
    notes: str
    release_url: str
    exe_download_url: Optional[str]
    exe_size_bytes: Optional[int]

    @property
    def size_label(self) -> Optional[str]:
        if not self.exe_size_bytes or self.exe_size_bytes <= 0:
            return None
        return f"{self.exe_size_bytes / (1024 * 1024):.1f} MB"


def normalize_version(raw: str) -> Optional[str]:
    s = (raw or "").strip()
    if not s:
        return None
    if s[0] in ("v", "V"):
        s = s[1:].strip()
    for sep in ("+", "-"):
        if sep in s:
            s = s.split(sep, 1)[0]
    parts = s.split(".")
    if not parts or len(parts) > 4:
        return None
    for part in parts:
        if not part.isdigit():
            return None
    return ".".join(str(int(p)) for p in parts)


def is_newer_version(remote_version: str, current_version: str = APP_VERSION) -> bool:
    rn = normalize_version(remote_version)
    cn = normalize_version(current_version)
    if not rn or not cn:
        return False
    rp = [int(x) for x in rn.split(".")]
    cp = [int(x) for x in cn.split(".")]
    n = max(len(rp), len(cp))
    rp.extend([0] * (n - len(rp)))
    cp.extend([0] * (n - len(cp)))
    return tuple(rp) > tuple(cp)


def parse_release_json(data: dict) -> Optional[WindowsUpdateInfo]:
    if not isinstance(data, dict):
        return None
    if data.get("draft") or data.get("prerelease"):
        return None
    tag = str(data.get("tag_name") or "").strip()
    ver = normalize_version(tag)
    if not ver:
        return None

    exe_url: Optional[str] = None
    exe_size: Optional[int] = None
    for asset in data.get("assets") or []:
        if not isinstance(asset, dict):
            continue
        name = str(asset.get("name") or "").lower()
        url = str(asset.get("browser_download_url") or "").strip()
        if not url or not name.endswith(".exe"):
            continue
        exe_url = url
        raw_sz = asset.get("size")
        exe_size = int(raw_sz) if isinstance(raw_sz, int) else None
        if name == "smartprintpk.exe":
            break

    return WindowsUpdateInfo(
        version=ver,
        tag_name=tag,
        title=str(data.get("name") or f"smartprintpk {tag}").strip(),
        notes=str(data.get("body") or "").strip(),
        release_url=str(
            data.get("html_url")
            or "https://github.com/Prashant245206/smartprintpk/releases/latest"
        ).strip(),
        exe_download_url=exe_url,
        exe_size_bytes=exe_size,
    )


def check_for_windows_update(timeout: float = 8.0) -> Optional[WindowsUpdateInfo]:
    """Queries official GitHub Releases (never drafts/pre-releases/commits)."""
    try:
        headers = {
            "Accept": "application/vnd.github+json",
            "User-Agent": f"smartprintpk-windows/{APP_VERSION}",
        }
        with httpx.Client(timeout=timeout, follow_redirects=True) as client:
            resp = client.get(LATEST_RELEASE_API, headers=headers)
        if resp.status_code == 404:
            return None
        resp.raise_for_status()
        info = parse_release_json(resp.json())
        if info is None:
            return None
        if not is_newer_version(info.version, APP_VERSION):
            return None
        return info
    except Exception as exc:
        logger.debug("Release update check skipped/offline: %s", exc)
        return None


def download_windows_update(
    info: WindowsUpdateInfo,
    on_progress: Optional[Callable[[Optional[float], int, Optional[int]], None]] = None,
) -> Path:
    if not info.exe_download_url:
        raise RuntimeError(f"No Windows .exe asset attached to release {info.tag_name}.")

    update_dir = get_app_data_dir() / "updates"
    update_dir.mkdir(parents=True, exist_ok=True)
    for stale in update_dir.glob("smartprintpk_update_*"):
        try:
            stale.unlink()
        except OSError:
            pass

    part_path = update_dir / f"smartprintpk_update_{info.version}.exe.part"
    final_path = update_dir / f"smartprintpk_update_{info.version}.exe"
    headers = {"User-Agent": f"smartprintpk-windows/{APP_VERSION}"}

    with httpx.Client(timeout=httpx.Timeout(30.0, read=120.0), follow_redirects=True) as client:
        with client.stream("GET", info.exe_download_url, headers=headers) as resp:
            resp.raise_for_status()
            total_hdr = resp.headers.get("content-length")
            total = int(total_hdr) if total_hdr and total_hdr.isdigit() else info.exe_size_bytes
            received = 0
            with open(part_path, "wb") as fh:
                for chunk in resp.iter_bytes(chunk_size=65536):
                    if not chunk:
                        continue
                    fh.write(chunk)
                    received += len(chunk)
                    if on_progress:
                        pct = min(1.0, received / total) if total and total > 0 else None
                        on_progress(pct, received, total)

    # Sanity-check Windows PE executable header ("MZ") & reasonable minimum size
    head = part_path.read_bytes()[:2]
    size = part_path.stat().st_size
    if head != b"MZ" or size < 5 * 1024 * 1024:
        part_path.unlink(missing_ok=True)
        raise RuntimeError("Downloaded file is not a valid Windows executable.")

    if final_path.exists():
        final_path.unlink()
    part_path.replace(final_path)
    return final_path


def can_self_replace() -> bool:
    return bool(getattr(sys, "frozen", False))


def launch_self_update_installer(
    new_exe: Path,
    *,
    restart_background: bool = False,
) -> None:
    """Spawn a detached Windows batch helper that replaces running .exe & relaunches."""
    if not can_self_replace():
        raise RuntimeError("Self-replace only applies to compiled smartprintpk.exe builds.")

    current_exe = Path(sys.executable).resolve()
    pid = os.getpid()
    args = "--background" if restart_background else ""
    script_path = Path(tempfile.gettempdir()) / f"smartprintpk_apply_{pid}.cmd"

    # Batch waits for current PID exit, overwrites .exe (with UAC fallback if in Program Files), relaunches.
    script = (
        "@echo off\r\n"
        "setlocal\r\n"
        f'set "PID={pid}"\r\n'
        f'set "SRC={new_exe}"\r\n'
        f'set "DST={current_exe}"\r\n'
        f'set "ARGS={args}"\r\n'
        ":waitloop\r\n"
        'tasklist /FI "PID eq %PID%" 2>NUL | find /I "%PID%" >NUL\r\n'
        "if not errorlevel 1 (\r\n"
        "  timeout /t 1 /nobreak >NUL\r\n"
        "  goto waitloop\r\n"
        ")\r\n"
        "timeout /t 1 /nobreak >NUL\r\n"
        'copy /Y "%SRC%" "%DST%" >NUL 2>&1\r\n'
        "if errorlevel 1 (\r\n"
        '  powershell -NoProfile -Command "Start-Process -FilePath \'cmd.exe\' -ArgumentList \'/c copy /Y \\"%SRC%\\" \\"%DST%\\" && del /F /Q \\"%SRC%\\" && start \\"\\" \\"%DST%\\" %ARGS%\' -Verb RunAs -WindowStyle Hidden"\r\n'
        ") else (\r\n"
        '  del /F /Q "%SRC%" >NUL 2>&1\r\n'
        '  start "" "%DST%" %ARGS%\r\n'
        ")\r\n"
        'del /F /Q "%~f0" >NUL 2>&1\r\n'
    )
    script_path.write_text(script, encoding="utf-8")

    creationflags = 0x08000000 | 0x00000008  # CREATE_NO_WINDOW | DETACHED_PROCESS
    subprocess.Popen(
        ["cmd.exe", "/c", str(script_path)],
        creationflags=creationflags,
        close_fds=True,
    )
