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
    is_onedir = (current_exe.parent / "_internal").exists()

    if is_onedir:
        # Installed --onedir folder already includes _internal\; keep running in-place cleanly.
        exe_for_startup = current_exe
    else:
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
    set_background_startup(enable_startup, exe_override=exe_for_startup)
    _ensure_shortcuts(exe_for_startup)
    return exe_for_startup


def set_background_startup(enabled: bool, exe_override: Path | None = None) -> bool:
    """Enable or disable BOTH HKCU Run key and Task Scheduler logon auto-start."""
    if os.name != "nt":
        return False
    exe = exe_override
    if exe is None:
        installed = get_installed_exe_path()
        if installed.exists():
            exe = installed
        elif getattr(sys, "frozen", False):
            exe = Path(sys.executable).resolve()
    ok = set_startup_enabled(enabled, exe_override=exe)
    if enabled and exe is not None:
        _register_logon_task(exe)
    else:
        _remove_logon_task()
    return ok


def uninstall_smartprintpk(*, remove_data: bool = True) -> None:
    """Stop auto-start, remove shortcuts, and clean up installed files."""
    if os.name != "nt":
        return
    set_background_startup(False)

    # Delete shortcuts
    for lnk in (
        Path.home() / "Desktop" / f"{APP_NAME}.lnk",
        Path(os.environ.get("APPDATA") or str(Path.home() / "AppData" / "Roaming"))
        / "Microsoft"
        / "Windows"
        / "Start Menu"
        / "Programs"
        / f"{APP_NAME}.lnk",
    ):
        try:
            lnk.unlink(missing_ok=True)
        except OSError:
            pass

    install_dir = get_install_dir()
    local = os.environ.get("LOCALAPPDATA") or str(Path.home() / "AppData" / "Local")
    data_dir = Path(local) / APP_NAME

    # Stop any other smartprintpk.exe processes, then remove folders (deferred if self-invoked)
    if getattr(sys, "frozen", False):
        import tempfile

        pid = os.getpid()
        cmd_path = Path(tempfile.gettempdir()) / f"smartprintpk_uninstall_{pid}.cmd"
        rm_data = f'rmdir /S /Q "{data_dir}" >NUL 2>&1\r\n' if remove_data else ""
        script = (
            "@echo off\r\n"
            f'taskkill /F /FI "PID ne {pid}" /IM "{APP_NAME}.exe" >NUL 2>&1\r\n'
            ":waitloop\r\n"
            f'tasklist /FI "PID eq {pid}" 2>NUL | find /I "{pid}" >NUL\r\n'
            "if not errorlevel 1 (timeout /t 1 /nobreak >NUL & goto waitloop)\r\n"
            f'rmdir /S /Q "{install_dir}" >NUL 2>&1\r\n'
            f"{rm_data}"
            'del /F /Q "%~f0" >NUL 2>&1\r\n'
        )
        cmd_path.write_text(script, encoding="utf-8")
        subprocess.Popen(["cmd.exe", "/c", str(cmd_path)], creationflags=0x08000008, close_fds=True)
    else:
        subprocess.run(
            ["taskkill", "/F", "/IM", f"{APP_NAME}.exe"],
            capture_output=True,
            creationflags=0x08000000,
        )
        shutil.rmtree(install_dir, ignore_errors=True)
        if remove_data:
            shutil.rmtree(data_dir, ignore_errors=True)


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
