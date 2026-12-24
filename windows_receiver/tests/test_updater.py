"""Unit tests for Windows Receiver auto-updater and background startup helpers."""

from __future__ import annotations

from app.installer import get_install_dir, get_installed_exe_path
from app.remote_tunnel import get_startup_command
from app.updater import is_newer_version, normalize_version, parse_release_json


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
