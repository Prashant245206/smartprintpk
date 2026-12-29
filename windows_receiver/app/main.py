"""Entry point for SmartPrint Windows Receiver."""

from __future__ import annotations

import argparse
import ctypes
import json
import logging
import os
import signal
import subprocess
import sys
import time

from .config import APP_NAME, APP_VERSION, ConfigStore, get_app_data_dir
from .server import ReceiverRuntime, ServerController

_ERROR_ALREADY_EXISTS = 183
_SHOW_EVENT_NAME = "Local\\smartprintpkShowWindowEvent"
_EVENT_MODIFY_STATE = 0x0002


def _acquire_single_instance_mutex(name: str = "Global\\smartprintpkReceiverMutex"):
    try:
        kernel32 = ctypes.windll.kernel32
        handle = kernel32.CreateMutexW(None, False, name)
        if kernel32.GetLastError() == _ERROR_ALREADY_EXISTS:
            return None
        return handle
    except Exception:
        return True  # Non-fatal fallback


def _create_show_event():
    if sys.platform != "win32":
        return None
    try:
        return ctypes.windll.kernel32.CreateEventW(None, False, False, _SHOW_EVENT_NAME)
    except Exception:
        return None


def _write_instance_info() -> None:
    try:
        info_path = get_app_data_dir() / "instance.json"
        info_path.write_text(
            json.dumps({"pid": os.getpid(), "version": APP_VERSION}),
            encoding="utf-8",
        )
    except Exception:
        pass


def _read_running_version() -> str | None:
    try:
        info_path = get_app_data_dir() / "instance.json"
        if not info_path.exists():
            return None
        data = json.loads(info_path.read_text(encoding="utf-8"))
        return str(data.get("version") or "").strip() or None
    except Exception:
        return None


def _terminate_stale_instances() -> None:
    if sys.platform != "win32":
        return
    try:
        import psutil

        me = os.getpid()
        for proc in psutil.process_iter(["pid", "name", "cmdline"]):
            try:
                if proc.info["pid"] == me:
                    continue
                pname = (proc.info.get("name") or "").lower()
                if pname == "smartprintpk.exe":
                    proc.terminate()
                elif pname.startswith("cloudflared") and "127.0.0.1:8765" in " ".join(proc.info.get("cmdline") or []):
                    proc.terminate()
            except Exception:
                pass
        time.sleep(0.4)
        for proc in psutil.process_iter(["pid", "name"]):
            try:
                if proc.info["pid"] == me:
                    continue
                if (proc.info.get("name") or "").lower() == "smartprintpk.exe":
                    proc.kill()
            except Exception:
                pass
    except Exception:
        try:
            subprocess.run(
                ["taskkill", "/F", "/IM", "smartprintpk.exe", "/FI", f"PID ne {os.getpid()}"],
                capture_output=True,
                creationflags=0x08000000,
                timeout=4,
            )
        except Exception:
            pass


def _signal_existing_instance() -> bool:
    if sys.platform != "win32":
        return False
    try:
        kernel32 = ctypes.windll.kernel32
        ev = kernel32.OpenEventW(_EVENT_MODIFY_STATE, False, _SHOW_EVENT_NAME)
        if ev:
            try:
                return bool(kernel32.SetEvent(ev))
            finally:
                kernel32.CloseHandle(ev)
    except Exception:
        pass
    return False


def _configure_logging() -> None:
    log_file = get_app_data_dir() / "smartprintpk.log"
    handlers = [logging.FileHandler(log_file, encoding="utf-8")]
    if sys.stdout is not None:
        handlers.append(logging.StreamHandler(sys.stdout))
    logging.basicConfig(
        level=logging.INFO,
        format="%(asctime)s [%(levelname)s] %(name)s: %(message)s",
        handlers=handlers,
    )


def _enable_dpi_awareness() -> None:
    """Enable Windows Per-Monitor HiDPI awareness so GUI text & QR are razor-sharp."""
    if sys.platform != "win32":
        return
    try:
        ctypes.windll.shcore.SetProcessDpiAwareness(2)  # Per-Monitor DPI Aware v2/v1
    except Exception:
        try:
            ctypes.windll.user32.SetProcessDPIAware()
        except Exception:
            pass


def main() -> int:
    _enable_dpi_awareness()
    parser = argparse.ArgumentParser(description=f"{APP_NAME} - Lightweight Windows Print Server")
    parser.add_argument("--headless", action="store_true", help="Run server without GUI/tray icon")
    parser.add_argument("--background", action="store_true", help="Start minimized silently in Windows system tray")
    parser.add_argument("--no-install", action="store_true", help="Skip one-time permanent install & startup registration")
    parser.add_argument("--uninstall", action="store_true", help="Stop smartprintpk, disable startup, and uninstall")
    parser.add_argument("--port", type=int, default=None, help="Override HTTP listen port (default 8765)")
    parser.add_argument("--no-mdns", action="store_true", help="Disable mDNS advertisement (UDP discovery stays ON)")
    parser.add_argument("--print-pin", action="store_true", help="Print active pairing PIN to stdout (headless mode)")
    args = parser.parse_args()

    if args.uninstall:
        from .installer import uninstall_smartprintpk

        uninstall_smartprintpk(remove_data=True)
        return 0

    _configure_logging()
    mutex = _acquire_single_instance_mutex()
    if mutex is None:
        running_ver = _read_running_version()
        if not args.headless and not args.background and running_ver == APP_VERSION and _signal_existing_instance():
            logging.info("smartprintpk %s is already running; signaled GUI to foreground.", APP_VERSION)
            return 0
        if not args.headless and not args.background:
            logging.info("Replacing stale/older smartprintpk instance (running=%s, current=%s).", running_ver, APP_VERSION)
            _terminate_stale_instances()
            for _ in range(15):
                time.sleep(0.2)
                mutex = _acquire_single_instance_mutex()
                if mutex is not None:
                    break
            if mutex is None:
                return 0
        else:
            return 0

    _write_instance_info()
    show_event = None if (args.headless or os.environ.get("PYTEST_CURRENT_TEST")) else _create_show_event()

    store = ConfigStore()
    if args.port is not None:
        store.set_runtime_override("port", args.port)
    if args.no_mdns:
        store.set_runtime_override("enable_mdns", False)

    runtime = ReceiverRuntime(config_store=store)
    controller = ServerController(runtime)

    if args.headless:
        controller.start()
        if args.print_pin:
            print(f"SmartPrint running on port {store.config.port} | Pairing PIN: {store.config.pin}", flush=True)
        stop = False

        def _handle_sig(_sig, _frame):
            nonlocal stop
            stop = True

        signal.signal(signal.SIGINT, _handle_sig)
        signal.signal(signal.SIGTERM, _handle_sig)
        try:
            while not stop:
                time.sleep(0.5)
        finally:
            controller.stop()
        return 0

    from .tray_gui import MinimalTrayApp

    gui = MinimalTrayApp(
        controller,
        start_minimized=args.background,
        skip_install=args.no_install,
        show_event=show_event,
    )
    try:
        gui.run()
    finally:
        if isinstance(show_event, int) and show_event:
            try:
                ctypes.windll.kernel32.CloseHandle(show_event)
            except Exception:
                pass
        if isinstance(mutex, int) and mutex:
            try:
                ctypes.windll.kernel32.CloseHandle(mutex)
            except Exception:
                pass
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
