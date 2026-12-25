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
