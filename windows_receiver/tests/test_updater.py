"""Unit tests for Windows Receiver auto-updater and background startup helpers."""

from __future__ import annotations

from app.installer import get_install_dir, get_installed_exe_path
from app.remote_tunnel import get_startup_command
from app.updater import (
    build_self_update_ps_script,
    clean_pyinstaller_env,
    is_newer_version,
    normalize_version,
    parse_release_json,
)


def test_version_normalization_and_comparison():
    assert normalize_version("v3.4.0") == "3.4.0"
    assert normalize_version("V3.10.2+12") == "3.10.2"
    assert normalize_version("invalid-tag") is None

    assert is_newer_version("v3.4.1", "3.4.0") is True
    assert is_newer_version("v3.10.0", "3.4.0") is True
    assert is_newer_version("v3.4.0", "3.4.0") is False
    assert is_newer_version("v3.3.9", "3.4.0") is False


def test_parse_release_json_extracts_windows_exe_and_ignores_prerelease():
    assert parse_release_json({"tag_name": "v3.5.0", "draft": True, "assets": []}) is None
    assert parse_release_json({"tag_name": "v3.5.0", "prerelease": True, "assets": []}) is None

    parsed = parse_release_json(
        {
            "tag_name": "v3.5.0",
            "name": "smartprintpk v3.5.0",
            "body": "- Windows background auto-start",
            "html_url": "https://github.com/Prashant245206/smartprintpk/releases/tag/v3.5.0",
            "draft": False,
            "prerelease": False,
            "assets": [
                {
                    "name": "smartprintpk.apk",
                    "size": 87980000,
                    "browser_download_url": "https://example.com/smartprintpk.apk",
                },
                {
                    "name": "smartprintpk.exe",
                    "size": 36000000,
                    "browser_download_url": "https://example.com/smartprintpk.exe",
                },
            ],
        }
    )
    assert parsed is not None
    assert parsed.version == "3.5.0"
    assert parsed.exe_download_url == "https://example.com/smartprintpk.exe"
    assert parsed.size_label == "34.3 MB"


def test_startup_command_uses_background_flag():
    cmd_bg = get_startup_command(background=True)
    cmd_fg = get_startup_command(background=False)
    assert "--background" in cmd_bg
    assert "--background" not in cmd_fg
    assert get_installed_exe_path().parent == get_install_dir()
    assert get_installed_exe_path().name == "smartprintpk.exe"


def test_clean_pyinstaller_env_and_ps_script():
    cleaned = clean_pyinstaller_env(
        {
            "PATH": "C:\\Windows",
            "_MEIPASS": "C:\\Temp\\_MEI123",
            "_MEIPASS2": "C:\\Temp\\_MEI123",
            "_PYI_ARCHIVE_FILE": "C:\\app.exe",
            "TCL_LIBRARY": "C:\\Temp\\_MEI123\\tcl",
            "TK_LIBRARY": "C:\\Temp\\_MEI123\\tk",
        }
    )
    assert "PATH" in cleaned
    assert "_MEIPASS" not in cleaned
    assert "_MEIPASS2" not in cleaned
    assert "_PYI_ARCHIVE_FILE" not in cleaned
    assert "TCL_LIBRARY" not in cleaned
    assert "TK_LIBRARY" not in cleaned

    from pathlib import Path

    ps = build_self_update_ps_script(
        pid=4321,
        new_exe=Path("C:/Users/Test User/AppData/Local/smartprintpk/updates/smartprintpk_update_3.4.3.exe"),
        target_exe=Path("C:/Users/Test User/Downloads/smartprintpk.exe"),
        installed_exe=Path("C:/Users/Test User/AppData/Local/Programs/smartprintpk/smartprintpk.exe"),
        log_path=Path("C:/Users/Test User/AppData/Local/smartprintpk/updater.log"),
        restart_background=False,
    )
    assert "Wait-Process -Id $waitPid" in ps
    assert "Remove-Item -Path ('Env:' + $k)" in ps
    assert "Start-Process -FilePath $launchExe" in ps
    assert "timeout /t" not in ps


def test_parse_release_json_selects_setup_or_portable_cleanly():
    payload = {
        "tag_name": "v3.5.0",
        "draft": False,
        "prerelease": False,
        "assets": [
            {"name": "smartprintpk-Setup.exe", "size": 34000000, "browser_download_url": "https://ex.com/setup.exe"},
            {"name": "smartprintpk.exe", "size": 36000000, "browser_download_url": "https://ex.com/portable.exe"},
        ],
    }
    setup_pick = parse_release_json(payload, prefer_setup=True)
    portable_pick = parse_release_json(payload, prefer_setup=False)
    assert setup_pick is not None and setup_pick.exe_download_url == "https://ex.com/setup.exe"
    assert portable_pick is not None and portable_pick.exe_download_url == "https://ex.com/portable.exe"


def test_main_and_tunnel_regex_exclude_api_trycloudflare():
    import app.main as main_mod
    from app.remote_tunnel import _TRYCF_RE

    assert hasattr(main_mod, "os")
    assert _TRYCF_RE.search("https://api.trycloudflare.com/tunnel") is None
    assert _TRYCF_RE.search("https://www.trycloudflare.com") is None
    m = _TRYCF_RE.search("INF |  https://fast-printer-demo.trycloudflare.com")
    assert m is not None and m.group(0) == "https://fast-printer-demo.trycloudflare.com"


def test_pystray_printer_menu_items_valid_signatures():
    import pystray
    from app.models import PrinterInfo
    from app.tray_gui import MinimalTrayApp

    dummy = MinimalTrayApp.__new__(MinimalTrayApp)
    dummy._ui_queue = __import__("queue").Queue()
    p1 = PrinterInfo(name="HP LaserJet M1005", driver_name="HP", port_name="USB001", is_connected=True)
    p2 = PrinterInfo(name="Microsoft Print to PDF", driver_name="MS", port_name="PORTPROMPT:", is_connected=True)
    dummy._snapshot = {"printers": [p1, p2], "selected": p1}

    items = MinimalTrayApp._build_tray_printer_menu_items(dummy)
    assert len(items) == 2
    assert all(isinstance(it, pystray.MenuItem) for it in items)
    assert items[0].checked is True
    assert items[1].checked is False


def test_network_excludes_vmware_virtual_adapters():
    from app.network import _VIRTUAL_KEYWORDS

    for name in ("VMware Network Adapter VMnet1", "VMware Network Adapter VMnet8", "VirtualBox Host-Only"):
        assert any(k in name.lower() for k in _VIRTUAL_KEYWORDS)
