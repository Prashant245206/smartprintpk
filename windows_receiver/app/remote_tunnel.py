"""Remote connectivity, Windows Startup, and Firewall helpers.

Supports ALL connection modes without exposing raw HTTP port 8765 to the open internet:
1. Local LAN / Hotspot / USB tethering (direct, works offline)
2. Tailscale private encrypted mesh VPN (auto-detected via 100.64.0.0/10 interface)
3. Cloudflare Tunnel (`cloudflared`) — quick HTTPS tunnel or persistent named tunnel token
4. Custom HTTPS remote URL (Tailscale Funnel, ngrok, reverse proxy, etc.)
"""

from __future__ import annotations

import ipaddress
import logging
import os
import re
import shutil
import socket
import subprocess
import sys
import threading
import time
from pathlib import Path
from typing import Callable, Optional

import psutil

logger = logging.getLogger("smartprint.remote")

_CGNAT_NET = ipaddress.ip_network("100.64.0.0/10")
_TRYCF_RE = re.compile(r"https://(?!api\.|www\.)[a-z0-9-]{6,}\.trycloudflare\.com", re.IGNORECASE)
_RUN_KEY = r"Software\Microsoft\Windows\CurrentVersion\Run"
_RUN_VALUE_NAME = "smartprintpk"

_NET_CACHE_LOCK = threading.Lock()
_TS_IP_CACHE: tuple[float, Optional[str]] | None = None
_CF_BIN_CACHE: tuple[float, Optional[str]] | None = None
_TS_BIN_CACHE: tuple[float, Optional[str]] | None = None


def detect_tailscale_ip() -> Optional[str]:
    """Return local Tailscale IPv4 (100.64.0.0/10) if active, else None."""
    global _TS_IP_CACHE
    now = time.monotonic()
    with _NET_CACHE_LOCK:
        if _TS_IP_CACHE and (now - _TS_IP_CACHE[0]) < 4.0:
            return _TS_IP_CACHE[1]

    found_ip: Optional[str] = None
    try:
        stats = psutil.net_if_stats()
        addrs = psutil.net_if_addrs()
        for iface, iface_addrs in addrs.items():
            st = stats.get(iface)
            if st and not st.isup:
                continue
            low = iface.lower()
            for a in iface_addrs:
                if a.family != socket.AF_INET:
                    continue
                try:
                    ip = ipaddress.ip_address(a.address)
                except ValueError:
                    continue
                if ip in _CGNAT_NET and "tailscale" in low:
                    found_ip = str(ip)
                    break
            if found_ip:
                break
        if not found_ip:
            for iface, iface_addrs in addrs.items():
                st = stats.get(iface)
                if st and not st.isup:
                    continue
                for a in iface_addrs:
                    if a.family != socket.AF_INET:
                        continue
                    try:
                        ip = ipaddress.ip_address(a.address)
                        if ip in _CGNAT_NET:
                            found_ip = str(ip)
                            break
                    except ValueError:
                        continue
                if found_ip:
                    break
    except Exception:
        pass
    with _NET_CACHE_LOCK:
        _TS_IP_CACHE = (time.monotonic(), found_ip)
    return found_ip


def find_cloudflared_binary() -> Optional[str]:
    global _CF_BIN_CACHE
    now = time.monotonic()
    with _NET_CACHE_LOCK:
        if _CF_BIN_CACHE and (now - _CF_BIN_CACHE[0]) < 30.0:
            return _CF_BIN_CACHE[1]
    found = shutil.which("cloudflared")
    if not found:
        for candidate in (
            r"C:\Program Files\cloudflared\cloudflared.exe",
            r"C:\Program Files (x86)\cloudflared\cloudflared.exe",
            str(Path.home() / "cloudflared.exe"),
        ):
            if Path(candidate).exists():
                found = candidate
                break
    with _NET_CACHE_LOCK:
        _CF_BIN_CACHE = (time.monotonic(), found)
    return found


def find_tailscale_binary() -> Optional[str]:
    global _TS_BIN_CACHE
    now = time.monotonic()
    with _NET_CACHE_LOCK:
        if _TS_BIN_CACHE and (now - _TS_BIN_CACHE[0]) < 30.0:
            return _TS_BIN_CACHE[1]
    found = shutil.which("tailscale")
    if not found:
        for candidate in (
            r"C:\Program Files\Tailscale\tailscale.exe",
            r"C:\Program Files (x86)\Tailscale\tailscale.exe",
        ):
            if Path(candidate).exists():
                found = candidate
                break
    with _NET_CACHE_LOCK:
        _TS_BIN_CACHE = (time.monotonic(), found)
    return found


class RemoteTunnelManager:
    """Manages optional cloudflared tunnel for encrypted internet access."""

    def __init__(
        self,
        local_port: int,
        custom_remote_url: Optional[str] = None,
        cloudflare_token: Optional[str] = None,
        on_change: Optional[Callable[[], None]] = None,
    ) -> None:
        self.local_port = local_port
        self.custom_remote_url = (custom_remote_url or "").strip().rstrip("/") or None
        self.cloudflare_token = (cloudflare_token or "").strip() or None
        self._on_change = on_change
        self._lock = threading.RLock()
        self._proc: Optional[subprocess.Popen] = None
        self._stop_event = threading.Event()
        self._thread: Optional[threading.Thread] = None
        self._live_tunnel_url: Optional[str] = None
        self.last_error: Optional[str] = None
        self._enabled = False

    @property
    def is_running(self) -> bool:
        with self._lock:
            return self._enabled

    def update_config(
        self,
        custom_remote_url: Optional[str] = None,
        cloudflare_token: Optional[str] = None,
    ) -> None:
        with self._lock:
            self.custom_remote_url = (custom_remote_url or "").strip().rstrip("/") or None
            self.cloudflare_token = (cloudflare_token or "").strip() or None
        self._notify()

    def current_status(self) -> dict:
        ts_ip = detect_tailscale_ip()
        with self._lock:
            if self.custom_remote_url:
                return {
                    "remote_url": self.custom_remote_url,
                    "remote_active": True,
                    "tunnel_mode": "custom",
                    "tailscale_ip": ts_ip,
                    "cloudflared_installed": find_cloudflared_binary() is not None,
                    "tailscale_installed": find_tailscale_binary() is not None,
                    "last_error": self.last_error,
                }
            if self._live_tunnel_url:
                mode = "cloudflared_named" if self.cloudflare_token else "cloudflared_quick"
                return {
                    "remote_url": self._live_tunnel_url,
                    "remote_active": True,
                    "tunnel_mode": mode,
                    "tailscale_ip": ts_ip,
                    "cloudflared_installed": find_cloudflared_binary() is not None,
                    "tailscale_installed": find_tailscale_binary() is not None,
                    "last_error": self.last_error,
                }
            if ts_ip:
                return {
                    "remote_url": f"http://{ts_ip}:{self.local_port}",
                    "remote_active": True,
                    "tunnel_mode": "tailscale",
                    "tailscale_ip": ts_ip,
                    "cloudflared_installed": find_cloudflared_binary() is not None,
                    "tailscale_installed": find_tailscale_binary() is not None,
                    "last_error": self.last_error,
                }
            return {
                "remote_url": None,
                "remote_active": False,
                "tunnel_mode": "none",
                "tailscale_ip": None,
                "cloudflared_installed": find_cloudflared_binary() is not None,
                "tailscale_installed": find_tailscale_binary() is not None,
                "last_error": self.last_error,
            }

    def start(self) -> tuple[bool, str]:
        with self._lock:
            if self._thread and self._thread.is_alive():
                return True, "Remote tunnel already running."
            cf_bin = find_cloudflared_binary()
            if not cf_bin:
                self.last_error = "cloudflared not installed (install Tailscale or cloudflared for remote internet access)."
                return False, self.last_error
            self._enabled = True
            self.last_error = None
            self._stop_event.clear()
            self._thread = threading.Thread(
                target=self._run_loop, args=(cf_bin,), name="smartprint-tunnel", daemon=True
            )
            self._thread.start()
        self._notify()
        return True, "Starting Cloudflare encrypted tunnel..."

    def stop(self) -> None:
        with self._lock:
            self._enabled = False
            self._stop_event.set()
            proc = self._proc
            self._proc = None
            self._live_tunnel_url = None
        if proc is not None:
            try:
                proc.terminate()
                proc.wait(timeout=3.0)
            except Exception:
                try:
                    proc.kill()
                except Exception:
                    pass
        if self._thread and self._thread.is_alive():
            self._thread.join(timeout=2.0)
        self._thread = None
        self._notify()

    def _run_loop(self, cf_bin: str) -> None:
        self._cleanup_orphan_tunnels()
        failures = 0
        while not self._stop_event.is_set():
            with self._lock:
                token = self.cloudflare_token
            if token:
                cmd = [cf_bin, "tunnel", "--no-autoupdate", "run", "--token", token]
            else:
                cmd = [
                    cf_bin,
                    "tunnel",
                    "--no-autoupdate",
                    "--url",
                    f"http://127.0.0.1:{self.local_port}",
                ]
            creationflags = 0x08000000 if os.name == "nt" else 0  # CREATE_NO_WINDOW
            got_url = False
            try:
                proc = subprocess.Popen(
                    cmd,
                    stdout=subprocess.PIPE,
                    stderr=subprocess.STDOUT,
                    text=True,
                    encoding="utf-8",
                    errors="ignore",
                    creationflags=creationflags,
                )
                with self._lock:
                    self._proc = proc
                if proc.stdout:
                    for line in proc.stdout:
                        if self._stop_event.is_set():
                            break
                        m = _TRYCF_RE.search(line)
                        if m:
                            url = m.group(0)
                            got_url = True
                            failures = 0
                            with self._lock:
                                if self._live_tunnel_url != url:
                                    self._live_tunnel_url = url
                                    self.last_error = None
                                    logger.info("Cloudflare tunnel active: %s", url)
                                    self._notify()
                proc.wait(timeout=2.0)
            except Exception as exc:
                with self._lock:
                    self.last_error = str(exc)
                logger.warning("Tunnel process exited: %s", exc)
            finally:
                with self._lock:
                    self._proc = None
                    if not self._stop_event.is_set():
                        self._live_tunnel_url = None
            if not self._stop_event.is_set():
                if not got_url:
                    failures = min(failures + 1, 6)
                delay = min(5.0 * failures, 30.0) if not got_url else 5.0
                self._notify()
                self._stop_event.wait(delay)

    def _cleanup_orphan_tunnels(self) -> None:
        """Stop any leftover cloudflared quick-tunnel processes pointing at our port."""
        target_arg = f"http://127.0.0.1:{self.local_port}"
        own_pid = self._proc.pid if self._proc is not None else None
        try:
            for proc in psutil.process_iter(["pid", "name", "cmdline"]):
                try:
                    if own_pid is not None and proc.info.get("pid") == own_pid:
                        continue
                    name = (proc.info.get("name") or "").lower()
                    if not name.startswith("cloudflared"):
                        continue
                    cmd = " ".join(proc.info.get("cmdline") or [])
                    if target_arg in cmd:
                        proc.terminate()
                except Exception:
                    pass
        except Exception:
            pass

    def _notify(self) -> None:
        if self._on_change:
            try:
                self._on_change()
            except Exception:
                pass


# ---- Windows Startup (per-user HKCU Run key — zero admin required) ----

def get_startup_command(background: bool = True, exe_override: Optional[Path] = None) -> str:
    flag = " --background" if background else ""
    if exe_override is not None:
        return f'"{exe_override}"{flag}'
    if getattr(sys, "frozen", False):
        return f'"{sys.executable}"{flag}'
    entry = Path(__file__).resolve().parent.parent / "run_receiver.py"
    pythonw = Path(sys.executable).with_name("pythonw.exe")
    exe = pythonw if pythonw.exists() else Path(sys.executable)
    return f'"{exe}" "{entry}"{flag}'


def is_startup_enabled() -> bool:
    if os.name != "nt":
        return False
    try:
        import winreg

        with winreg.OpenKey(winreg.HKEY_CURRENT_USER, _RUN_KEY, 0, winreg.KEY_READ) as key:
            val, _ = winreg.QueryValueEx(key, _RUN_VALUE_NAME)
            return bool(val)
    except Exception:
        return False


def set_startup_enabled(enabled: bool, exe_override: Optional[Path] = None) -> bool:
    if os.name != "nt":
        return False
    try:
        import winreg

        with winreg.OpenKey(winreg.HKEY_CURRENT_USER, _RUN_KEY, 0, winreg.KEY_SET_VALUE) as key:
            if enabled:
                winreg.SetValueEx(
                    key,
                    _RUN_VALUE_NAME,
                    0,
                    winreg.REG_SZ,
                    get_startup_command(background=True, exe_override=exe_override),
                )
            else:
                try:
                    winreg.DeleteValue(key, _RUN_VALUE_NAME)
                except FileNotFoundError:
                    pass
        return True
    except Exception as exc:
        logger.warning("Failed to update startup setting: %s", exc)
        return False


# ---- Windows Firewall Check & Elevated Allow Helper ----

def _netsh_rule_allowed(rule_name: str) -> Optional[bool]:
    """Query a firewall rule via netsh (works without Administrator elevation)."""
    try:
        res = subprocess.run(
            ["netsh", "advfirewall", "firewall", "show", "rule", f"name={rule_name}"],
            capture_output=True,
            text=True,
            timeout=5,
            creationflags=0x08000000,
        )
        out = res.stdout or ""
        if res.returncode != 0 or not out.strip():
            return False
        has_yes = "Yes" in out
        has_allow = "Allow" in out
        has_block = "Block" in out
        if has_block and not has_allow:
            return False
        return has_yes and has_allow
    except Exception:
        return None


def check_firewall_rules(http_port: int = 8765, discovery_port: int = 8766) -> tuple[bool, str]:
    """Check if SmartPrint inbound firewall rules exist (safe for standard users)."""
    if os.name != "nt":
        return True, "OK"
    tcp_ok = _netsh_rule_allowed(f"SmartPrint Receiver (TCP {http_port})")
    udp_ok = _netsh_rule_allowed(f"SmartPrint Discovery (UDP {discovery_port})")
    if tcp_ok is True and udp_ok is True:
        return True, "Firewall: Allowed"
    if tcp_ok is None and udp_ok is None:
        return False, "Firewall: Unknown"
    return False, "Firewall: Blocking Mobile!"


def request_firewall_allow(http_port: int = 8765, discovery_port: int = 8766) -> bool:
    """Trigger UAC-elevated PowerShell command adding LAN/Private/Public port + exe firewall rules."""
    if os.name != "nt":
        return False
    try:
        import ctypes

        exe_rule = ""
        if getattr(sys, "frozen", False):
            exe_esc = str(Path(sys.executable).resolve()).replace("'", "''")
            exe_rule = (
                f"Get-NetFirewallRule -DisplayName 'smartprintpk App' -ErrorAction SilentlyContinue | Remove-NetFirewallRule; "
                f"Get-NetFirewallApplicationFilter -Program '{exe_esc}' -ErrorAction SilentlyContinue | Get-NetFirewallRule -ErrorAction SilentlyContinue | Where-Object {{ $_.Action -eq 'Block' }} | Remove-NetFirewallRule -ErrorAction SilentlyContinue; "
                f"New-NetFirewallRule -DisplayName 'smartprintpk App' -Direction Inbound -Action Allow -Program '{exe_esc}' -Profile Private,Domain,Public | Out-Null; "
            )

        cmd = (
            f"-NoProfile -ExecutionPolicy Bypass -Command \""
            f"Get-NetFirewallRule -DisplayName 'SmartPrint Receiver (TCP {http_port})','SmartPrint Discovery (UDP {discovery_port})' "
            f"-ErrorAction SilentlyContinue | Remove-NetFirewallRule; "
            f"New-NetFirewallRule -DisplayName 'SmartPrint Receiver (TCP {http_port})' -Direction Inbound -Action Allow -Protocol TCP -LocalPort {http_port} -Profile Private,Domain,Public | Out-Null; "
            f"New-NetFirewallRule -DisplayName 'SmartPrint Discovery (UDP {discovery_port})' -Direction Inbound -Action Allow -Protocol UDP -LocalPort {discovery_port} -Profile Private,Domain,Public | Out-Null; "
            f"{exe_rule}\""
        )
        rc = ctypes.windll.shell32.ShellExecuteW(None, "runas", "powershell.exe", cmd, None, 0)
        return int(rc) > 32
    except Exception as exc:
        logger.warning("Failed to trigger elevated firewall setup: %s", exc)
        return False
