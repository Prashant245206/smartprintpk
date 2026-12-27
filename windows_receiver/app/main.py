"""Entry point for SmartPrint Windows Receiver."""

from __future__ import annotations

import argparse
import ctypes
import logging
import signal
import sys
import time

from .config import APP_NAME, ConfigStore, get_app_data_dir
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
        logging.info("smartprintpk is already running; signaling existing instance.")
        if sys.platform == "win32" and not args.headless and not args.background:
            # Signal existing tray process to build & show its GUI cleanly on the Tk thread
            # (never un-hide an unbuilt withdrawn tk.Tk window via raw ShowWindow!)
            _signal_existing_instance()
        return 0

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
