"""One-time permanent Windows installation & resilient login auto-start."""

from __future__ import annotations

import logging
import os
from pathlib import Path
import shutil
import subprocess
import sys

from .config import APP_NAME
from .remote_tunnel import set_startup_enabled

logger = logging.getLogger("smartprintpk.installer")

_TASK_NAME = "smartprintpk_AutoStart"


def get_install_dir() -> Path:
    local = os.environ.get("LOCALAPPDATA") or str(Path.home() / "AppData" / "Local")
    return Path(local) / "Programs" / APP_NAME


def get_installed_exe_path() -> Path:
    return get_install_dir() / f"{APP_NAME}.exe"


def _same_binary(a: Path, b: Path) -> bool:
    try:
        sa, sb = a.stat(), b.stat()
        return sa.st_size == sb.st_size and int(sa.st_mtime) == int(sb.st_mtime)
    except OSError:
        return False


def ensure_permanent_install(*, enable_startup: bool = True) -> Path | None:
    """Install compiled smartprintpk.exe into %LOCALAPPDATA%\\Programs\\smartprintpk once,
    create Desktop & Start Menu shortcuts, and register HKCU Run + Task Scheduler logon task
    so it runs silently in the background after every restart or power-on.
    """
    if os.name != "nt" or not getattr(sys, "frozen", False):
        if enable_startup:
            set_startup_enabled(True)
        return None

    current_exe = Path(sys.executable).resolve()
    target_exe = get_installed_exe_path()

    try:
        target_exe.parent.mkdir(parents=True, exist_ok=True)
        if current_exe != target_exe.resolve() and not _same_binary(current_exe, target_exe):
            tmp = target_exe.with_suffix(".exe.tmp")
            shutil.copy2(current_exe, tmp)
            if target_exe.exists():
                try:
                    target_exe.unlink()
                except OSError:
                    pass
            if not target_exe.exists():
                tmp.replace(target_exe)
            else:
                tmp.unlink(missing_ok=True)
    except Exception as exc:
        logger.debug("Permanent binary copy skipped: %s", exc)
        target_exe = current_exe

    exe_for_startup = target_exe if target_exe.exists() else current_exe

    if enable_startup:
        set_startup_enabled(True, exe_override=exe_for_startup)
        _register_logon_task(exe_for_startup)
    else:
        _remove_logon_task()

    _ensure_shortcuts(exe_for_startup)
    return exe_for_startup


def _register_logon_task(exe_path: Path) -> None:
    try:
        subprocess.run(
            [
                "schtasks",
                "/Create",
                "/TN",
                _TASK_NAME,
                "/SC",
                "ONLOGON",
                "/TR",
                f'"{exe_path}" --background',
                "/RL",
                "LIMITED",
                "/F",
            ],
            capture_output=True,
            timeout=6,
            creationflags=0x08000000,
        )
    except Exception as exc:
        logger.debug("Task Scheduler logon registration skipped: %s", exc)


def _remove_logon_task() -> None:
    try:
        subprocess.run(
            ["schtasks", "/Delete", "/TN", _TASK_NAME, "/F"],
            capture_output=True,
            timeout=5,
            creationflags=0x08000000,
        )
    except Exception:
        pass


def _ensure_shortcuts(exe_path: Path) -> None:
    try:
        desktop = Path.home() / "Desktop" / f"{APP_NAME}.lnk"
        start_menu = (
            Path(os.environ.get("APPDATA") or str(Path.home() / "AppData" / "Roaming"))
            / "Microsoft"
            / "Windows"
            / "Start Menu"
            / "Programs"
            / f"{APP_NAME}.lnk"
        )
        missing = [p for p in (desktop, start_menu) if not p.exists()]
        if not missing:
            return
        ps_lines = ["$w = New-Object -ComObject WScript.Shell"]
        for lnk in missing:
            lnk.parent.mkdir(parents=True, exist_ok=True)
            p_str = str(lnk).replace("'", "''")
            t_str = str(exe_path).replace("'", "''")
            w_str = str(exe_path.parent).replace("'", "''")
            ps_lines.append(
                f"$s = $w.CreateShortcut('{p_str}'); $s.TargetPath='{t_str}'; $s.WorkingDirectory='{w_str}'; $s.Save()"
            )
        subprocess.run(
            ["powershell", "-NoProfile", "-ExecutionPolicy", "Bypass", "-Command", "; ".join(ps_lines)],
            capture_output=True,
            timeout=8,
            creationflags=0x08000000,
        )
    except Exception as exc:
        logger.debug("Shortcut creation skipped: %s", exc)
