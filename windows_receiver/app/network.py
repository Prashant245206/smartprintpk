"""Local network interface detection, UDP broadcast discovery, and mDNS.

Designed to work cleanly without a traditional router:
- Windows 10 Mobile Hotspot (typically 192.168.137.1)
- Android USB tethering
- Local Wi-Fi / LAN
- Direct Ethernet
"""

from __future__ import annotations

import ipaddress
import json
import logging
import socket
import threading
import time
from typing import Callable, List, Optional

import psutil

from .config import APP_VERSION, DISCOVERY_MAGIC, DISCOVERY_PORT

logger = logging.getLogger("smartprint.network")

_VIRTUAL_KEYWORDS = (
    "vmware",
    "vmnet",
    "virtualbox",
    "vbox",
    "virtual",
    "vethernet",
    "loopback",
    "hyper-v",
    "wsl",
    "bluetooth",
    "tailscale",
    "npcap",
)
_CGNAT_NET = ipaddress.ip_network("100.64.0.0/10")
_IP_CACHE_LOCK = threading.Lock()
_IP_CACHE: tuple[float, List[str]] | None = None
_IP_CACHE_TTL = 3.0


def get_local_ipv4_addresses() -> List[str]:
    """Return usable LAN/Hotspot IPv4 addresses sorted with hotspot/Wi-Fi/USB first.

    Excludes loopback, APIPA (169.254.x.x), and Tailscale CGNAT (100.64.0.0/10)
    so LAN routes and remote mesh routes stay cleanly separated.
    """
    global _IP_CACHE
    now = time.monotonic()
    with _IP_CACHE_LOCK:
        if _IP_CACHE and (now - _IP_CACHE[0]) < _IP_CACHE_TTL:
            return list(_IP_CACHE[1])

    scored: list[tuple[int, str]] = []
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
                ip = a.address
                if not ip or ip.startswith("127.") or ip.startswith("169.254."):
                    continue
                try:
                    if ipaddress.ip_address(ip) in _CGNAT_NET:
                        continue
                except ValueError:
                    continue
                score = 50
                if ip.startswith("192.168.137."):  # Windows 10 Mobile Hotspot
                    score = 100
                elif "wi-fi" in low or "wlan" in low or "wireless" in low:
                    score = 90
                elif "rndis" in low or "usb" in low or "tether" in low:
                    score = 88
                elif "local area connection*" in low:  # Hotspot adapter
                    score = 85
                elif "ethernet" in low:
                    score = 75
                if any(k in low for k in _VIRTUAL_KEYWORDS):
                    continue  # Exclude VMware/VirtualBox/WSL adapters from LAN/QR/mDNS lists
                scored.append((score, ip))
    except Exception as exc:
        logger.debug("Interface enumeration failed: %s", exc)

    if not scored:
        try:
            s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
            s.connect(("8.8.8.8", 80))
            ip = s.getsockname()[0]
            s.close()
            if ip and not ip.startswith("127."):
                return [ip]
        except Exception:
            pass
        return ["127.0.0.1"]

    scored.sort(key=lambda item: (-item[0], item[1]))
    seen: set[str] = set()
    result: List[str] = []
    for _, ip in scored:
        if ip not in seen:
            seen.add(ip)
            result.append(ip)
    with _IP_CACHE_LOCK:
        _IP_CACHE = (time.monotonic(), list(result))
    return result


def get_primary_ip() -> str:
    ips = get_local_ipv4_addresses()
    return ips[0] if ips else "127.0.0.1"


class DiscoveryService:
    """Runs a tiny UDP broadcast responder (+ optional mDNS advertisement).

    Clients send UDP packet 'SMARTPRINT_DISCOVER_V1' to port 8766 (broadcast or
    unicast) and receive a JSON payload containing server details and port.
    Automatically recovers after temporary network interruptions.
    """

    def __init__(
        self,
        get_info: Callable[[], dict],
        discovery_port: int = DISCOVERY_PORT,
        enable_mdns: bool = True,
        mdns_hostname: str = "smartprint",
    ) -> None:
        self._get_info = get_info
        self._port = discovery_port
        self._enable_mdns = enable_mdns
        self._mdns_hostname = (
            "".join(c for c in mdns_hostname.lower() if c.isalnum() or c == "-").strip("-")
            or "smartprint"
        )
        self._stop_event = threading.Event()
        self._udp_thread: Optional[threading.Thread] = None
        self._mdns_zc = None
        self._mdns_info = None
        self._mdns_lock = threading.Lock()
        self._last_mdns_ips: List[str] = []

    @property
    def mdns_fqdn(self) -> Optional[str]:
        return f"{self._mdns_hostname}.local" if self._enable_mdns else None

    def start(self) -> None:
        if self._udp_thread and self._udp_thread.is_alive():
            return
        self._stop_event.clear()
        self._udp_thread = threading.Thread(
            target=self._run_udp_loop, name="smartprint-udp-discovery", daemon=True
        )
        self._udp_thread.start()
        if self._enable_mdns:
            threading.Thread(
                target=self._start_or_refresh_mdns, name="smartprint-mdns-init", daemon=True
            ).start()

    def stop(self) -> None:
        self._stop_event.set()
        if self._udp_thread:
            self._udp_thread.join(timeout=1.5)
            self._udp_thread = None
        self._stop_mdns()

    def refresh_mdns_if_needed(self) -> None:
        if not self._enable_mdns or self._stop_event.is_set():
            return
        ips = get_local_ipv4_addresses()
        if ips != self._last_mdns_ips:
            self._start_or_refresh_mdns()

    def _run_udp_loop(self) -> None:
        last_mdns_check = time.monotonic()
        while not self._stop_event.is_set():
            sock = None
            try:
                sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
                sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
                sock.setsockopt(socket.SOL_SOCKET, socket.SO_BROADCAST, 1)
                sock.bind(("0.0.0.0", self._port))
                sock.settimeout(1.0)
                logger.info("UDP discovery listening on 0.0.0.0:%d", self._port)

                while not self._stop_event.is_set():
                    now = time.monotonic()
                    if now - last_mdns_check > 15.0:
                        last_mdns_check = now
                        self.refresh_mdns_if_needed()
                    try:
                        data, addr = sock.recvfrom(512)
                    except socket.timeout:
                        continue
                    except OSError:
                        break
                    if not data:
                        continue
                    if data.strip().startswith(DISCOVERY_MAGIC) or data.strip() == b"SMARTPRINT_DISCOVER":
                        payload = self._get_info()
                        payload["version"] = APP_VERSION
                        payload["type"] = "SMARTPRINT_OFFER_V1"
                        encoded = json.dumps(payload).encode("utf-8")
                        try:
                            sock.sendto(encoded, addr)
                        except OSError:
                            pass
            except OSError as exc:
                logger.warning("UDP discovery socket error (will retry): %s", exc)
                self._stop_event.wait(2.0)
            finally:
                if sock is not None:
                    try:
                        sock.close()
                    except OSError:
                        pass

    def _start_or_refresh_mdns(self) -> None:
        with self._mdns_lock:
            self._stop_mdns_unlocked()
            try:
                from zeroconf import ServiceInfo, Zeroconf

                info_data = self._get_info()
                ips = [ip for ip in get_local_ipv4_addresses() if ip != "127.0.0.1"]
                if not ips:
                    return
                addresses = [socket.inet_aton(ip) for ip in ips[:4]]
                safe_name = "".join(c if c.isalnum() or c in "-_" else "-" for c in info_data["server_id"])
                service_name = f"SmartPrint-{safe_name}._smartprint._tcp.local."
                props = {
                    "server_id": info_data["server_id"],
                    "name": info_data["server_name"],
                    "version": APP_VERSION,
                    "printer": (info_data.get("selected_printer") or "")[:64],
                }
                zc = Zeroconf()
                svc = ServiceInfo(
                    type_="_smartprint._tcp.local.",
                    name=service_name,
                    addresses=addresses,
                    port=int(info_data["port"]),
                    properties=props,
                    server=f"{self._mdns_hostname}.local.",
                )
                try:
                    zc.register_service(svc, allow_name_change=True)
                except Exception:
                    # Fallback to unique hostname if smartprint.local collides on LAN
                    svc = ServiceInfo(
                        type_="_smartprint._tcp.local.",
                        name=service_name,
                        addresses=addresses,
                        port=int(info_data["port"]),
                        properties=props,
                        server=f"smartprint-{safe_name}.local.",
                    )
                    zc.register_service(svc, allow_name_change=True)
                self._mdns_zc = zc
                self._mdns_info = svc
                self._last_mdns_ips = ips
                logger.info("mDNS advertised %s on %s", service_name, ips)
            except Exception as exc:
                logger.debug("mDNS unavailable (UDP discovery still active): %s", exc)

    def _stop_mdns(self) -> None:
        with self._mdns_lock:
            self._stop_mdns_unlocked()

    def _stop_mdns_unlocked(self) -> None:
        if self._mdns_zc is not None:
            try:
                if self._mdns_info is not None:
                    self._mdns_zc.unregister_service(self._mdns_info)
                self._mdns_zc.close()
            except Exception:
                pass
            self._mdns_zc = None
            self._mdns_info = None
