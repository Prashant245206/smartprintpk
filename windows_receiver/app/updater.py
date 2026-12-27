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


def is_onedir_install() -> bool:
    """True when running from the fast 1-time installed --onedir folder (with _internal)."""
    if not getattr(sys, "frozen", False):
        return False
    return (Path(sys.executable).resolve().parent / "_internal").exists()


def parse_release_json(data: dict, *, prefer_setup: Optional[bool] = None) -> Optional[WindowsUpdateInfo]:
    if not isinstance(data, dict):
        return None
    if data.get("draft") or data.get("prerelease"):
        return None
    tag = str(data.get("tag_name") or "").strip()
    ver = normalize_version(tag)
    if not ver:
        return None

    use_setup = is_onedir_install() if prefer_setup is None else prefer_setup
    setup_url: Optional[str] = None
    setup_size: Optional[int] = None
    portable_url: Optional[str] = None
    portable_size: Optional[int] = None
    fallback_url: Optional[str] = None
    fallback_size: Optional[int] = None

    for asset in data.get("assets") or []:
        if not isinstance(asset, dict):
            continue
        name = str(asset.get("name") or "").lower()
        url = str(asset.get("browser_download_url") or "").strip()
        if not url or not name.endswith(".exe"):
            continue
        raw_sz = asset.get("size")
        sz = int(raw_sz) if isinstance(raw_sz, int) else None
        if fallback_url is None:
            fallback_url, fallback_size = url, sz
        if "setup" in name:
            setup_url, setup_size = url, sz
        elif name == "smartprintpk.exe":
            portable_url, portable_size = url, sz

    if use_setup and setup_url:
        exe_url, exe_size = setup_url, setup_size
    elif portable_url:
        exe_url, exe_size = portable_url, portable_size
    elif setup_url:
        exe_url, exe_size = setup_url, setup_size
    else:
        exe_url, exe_size = fallback_url, fallback_size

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
    """Queries official GitHub Releases with web-redirect fallback on 403/rate-limits."""
    headers = {
        "Accept": "application/vnd.github+json",
        "User-Agent": f"smartprintpk-windows/{APP_VERSION}",
    }
    try:
        with httpx.Client(timeout=timeout, follow_redirects=True) as client:
            resp = client.get(LATEST_RELEASE_API, headers=headers)
        if resp.status_code == 404:
            return None
        if resp.status_code == 200:
            info = parse_release_json(resp.json())
            if info is not None and is_newer_version(info.version, APP_VERSION):
                return info
            return None
    except Exception as exc:
        logger.debug("GitHub API check failed, trying web redirect fallback: %s", exc)

    try:
        with httpx.Client(timeout=timeout, follow_redirects=False) as client:
            r = client.get(
                "https://github.com/Prashant245206/smartprintpk/releases/latest",
                headers={"User-Agent": f"smartprintpk-windows/{APP_VERSION}"},
            )
        loc = r.headers.get("location", "")
        if "/releases/tag/" in loc:
            tag = loc.split("/releases/tag/", 1)[1].split("?", 1)[0].strip("/")
            ver = normalize_version(tag)
            if ver and is_newer_version(ver, APP_VERSION):
                asset_name = "smartprintpk-Setup.exe" if is_onedir_install() else "smartprintpk.exe"
                return WindowsUpdateInfo(
                    version=ver,
                    tag_name=tag,
                    title=f"smartprintpk {tag}",
                    notes=f"Official release {tag} is ready on GitHub.",
                    release_url=f"https://github.com/Prashant245206/smartprintpk/releases/tag/{tag}",
                    exe_download_url=f"https://github.com/Prashant245206/smartprintpk/releases/download/{tag}/{asset_name}",
                    exe_size_bytes=None,
                )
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
    for stale in update_dir.glob("smartprintpk_*"):
        try:
            stale.unlink()
        except OSError:
            pass

    is_setup = "setup" in info.exe_download_url.lower()
    prefix = "smartprintpk_setup_" if is_setup else "smartprintpk_update_"
    part_path = update_dir / f"{prefix}{info.version}.exe.part"
    final_path = update_dir / f"{prefix}{info.version}.exe"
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


def clean_pyinstaller_env(base_env: Optional[dict[str, str]] = None) -> dict[str, str]:
    """Strip PyInstaller --onefile bootstrap env vars so relaunched .exe unpacks cleanly."""
    env = dict(os.environ if base_env is None else base_env)
    for key in list(env.keys()):
        if key.startswith("_MEI") or key.startswith("_PYI") or key in ("TCL_LIBRARY", "TK_LIBRARY"):
            env.pop(key, None)
    return env


def _ps_quote(value: str) -> str:
    return "'" + value.replace("'", "''") + "'"


def build_self_update_ps_script(
    *,
    pid: int,
    new_exe: Path,
    target_exe: Path,
    installed_exe: Path,
    log_path: Path,
    restart_background: bool = False,
) -> str:
    arg_expr = "@('--background')" if restart_background else "@()"
    return (
        "$ErrorActionPreference = 'Continue'\n"
        f"$waitPid = {pid}\n"
        f"$src = {_ps_quote(str(new_exe))}\n"
        f"$dst = {_ps_quote(str(target_exe))}\n"
        f"$installed = {_ps_quote(str(installed_exe))}\n"
        f"$log = {_ps_quote(str(log_path))}\n"
        "foreach ($k in @('_MEIPASS','_MEIPASS2','_PYI_APPLICATION_HOME_DIR','_PYI_ARCHIVE_FILE','_PYI_PARENT_PROCESS_LEVEL','TCL_LIBRARY','TK_LIBRARY')) {\n"
        "  Remove-Item -Path ('Env:' + $k) -ErrorAction SilentlyContinue\n"
        "}\n"
        "try { Wait-Process -Id $waitPid -Timeout 15 -ErrorAction SilentlyContinue } catch {}\n"
        "Start-Sleep -Milliseconds 500\n"
        "$copied = $false\n"
        "for ($i = 0; $i -lt 30; $i++) {\n"
        "  try {\n"
        "    Copy-Item -LiteralPath $src -Destination $dst -Force -ErrorAction Stop\n"
        "    $copied = $true\n"
        "    break\n"
        "  } catch {\n"
        "    Start-Sleep -Milliseconds 350\n"
        "  }\n"
        "}\n"
        "if (-not $copied) {\n"
        "  try {\n"
        "    $cmd = \"Copy-Item -LiteralPath '\" + ($src -replace \"'\",\"''\") + \"' -Destination '\" + ($dst -replace \"'\",\"''\") + \"' -Force\"\n"
        "    Start-Process -FilePath 'powershell.exe' -ArgumentList @('-NoProfile','-ExecutionPolicy','Bypass','-WindowStyle','Hidden','-Command',$cmd) -Verb RunAs -Wait -ErrorAction Stop\n"
        "    $copied = $true\n"
        "  } catch {\n"
        "    \"[$(Get-Date -Format o)] Copy failed: $($_.Exception.Message)\" | Out-File -FilePath $log -Append -Encoding utf8\n"
        "  }\n"
        "}\n"
        "if ($copied -and $installed -and ($installed.ToLowerInvariant() -ne $dst.ToLowerInvariant()) -and (Test-Path -LiteralPath (Split-Path -Parent $installed))) {\n"
        "  try { Copy-Item -LiteralPath $dst -Destination $installed -Force -ErrorAction SilentlyContinue } catch {}\n"
        "}\n"
        "$launchExe = if ($copied -and (Test-Path -LiteralPath $dst)) { $dst } else { $src }\n"
        f"$launchArgs = {arg_expr}\n"
        "Start-Sleep -Milliseconds 300\n"
        "try {\n"
        "  if ($launchArgs.Count -gt 0) {\n"
        "    Start-Process -FilePath $launchExe -ArgumentList $launchArgs -WorkingDirectory (Split-Path -Parent $launchExe)\n"
        "  } else {\n"
        "    Start-Process -FilePath $launchExe -WorkingDirectory (Split-Path -Parent $launchExe)\n"
        "  }\n"
        "} catch {\n"
        "  \"[$(Get-Date -Format o)] Relaunch failed: $($_.Exception.Message)\" | Out-File -FilePath $log -Append -Encoding utf8\n"
        "}\n"
        "if ($copied) { Remove-Item -LiteralPath $src -Force -ErrorAction SilentlyContinue }\n"
        "Remove-Item -LiteralPath $PSCommandPath -Force -ErrorAction SilentlyContinue\n"
    )


def launch_self_update_installer(
    new_exe: Path,
    *,
    restart_background: bool = False,
) -> None:
    """Apply downloaded update and relaunch cleanly (Inno silent setup or PowerShell swap)."""
    if not can_self_replace():
        raise RuntimeError("Self-replace only applies to compiled smartprintpk.exe builds.")

    if "setup" in new_exe.name.lower():
        launch_param = "/LAUNCHARGS=--background --no-install" if restart_background else "/LAUNCHARGS=--no-install"
        creationflags = 0x00000008  # DETACHED_PROCESS
        subprocess.Popen(
            [
                str(new_exe),
                "/VERYSILENT",
                "/SUPPRESSMSGBOXES",
                "/NORESTART",
                launch_param,
            ],
            env=clean_pyinstaller_env(),
            creationflags=creationflags,
            close_fds=True,
        )
        return

    from .installer import get_installed_exe_path

    current_exe = Path(sys.executable).resolve()
    installed_exe = get_installed_exe_path()
    pid = os.getpid()
    log_path = get_app_data_dir() / "updater.log"
    script_path = Path(tempfile.gettempdir()) / f"smartprintpk_apply_{pid}.ps1"

    script = build_self_update_ps_script(
        pid=pid,
        new_exe=new_exe,
        target_exe=current_exe,
        installed_exe=installed_exe,
        log_path=log_path,
        restart_background=restart_background,
    )
    script_path.write_text(script, encoding="utf-8")

    creationflags = 0x08000000 | 0x00000008  # CREATE_NO_WINDOW | DETACHED_PROCESS
    subprocess.Popen(
        [
            "powershell.exe",
            "-NoProfile",
            "-ExecutionPolicy",
            "Bypass",
            "-WindowStyle",
            "Hidden",
            "-File",
            str(script_path),
        ],
        env=clean_pyinstaller_env(),
        creationflags=creationflags,
        close_fds=True,
    )
