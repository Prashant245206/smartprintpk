"""Lightweight configuration storage for SmartPrint Windows Receiver.

No database is used — only a tiny JSON file storing receiver settings,
pairing PIN, and SHA-256 hashes of paired mobile device tokens.
"""

from __future__ import annotations

import hashlib
import json
import os
import secrets
import socket
import threading
import time
from dataclasses import asdict, dataclass, field
from pathlib import Path
from typing import Dict, List, Optional

APP_NAME = "smartprintpk"
APP_VERSION = "3.4.0"
API_VERSION = "2.0"
LEGACY_APP_NAME = "SmartPrintReceiver"
DEFAULT_PORT = 8765
DISCOVERY_PORT = 8766
DISCOVERY_MAGIC = b"SMARTPRINT_DISCOVER_V1"
DEFAULT_HOST = "0.0.0.0"
PREFERRED_PRINTER_KEYWORDS = ("M1005", "LaserJet M1005", "HP LaserJet")
MAX_UPLOAD_BYTES = 50 * 1024 * 1024  # 50 MB max print-ready job
MAX_QUEUE_HISTORY = 100
TEMP_FILE_MAX_AGE_SECONDS = 1800  # 30 min fallback sweep


def get_app_data_dir() -> Path:
    base = os.environ.get("LOCALAPPDATA") or str(Path.home() / "AppData" / "Local")
    data_dir = Path(base) / APP_NAME
    data_dir.mkdir(parents=True, exist_ok=True)
    # One-time seamless migration from legacy SmartPrintReceiver config
    new_cfg = data_dir / "config.json"
    legacy_cfg = Path(base) / LEGACY_APP_NAME / "config.json"
    if not new_cfg.exists() and legacy_cfg.exists():
        try:
            data = json.loads(legacy_cfg.read_text(encoding="utf-8"))
            if str(data.get("server_name", "")).startswith("SmartPrint ("):
                data["server_name"] = f"smartprintpk ({socket.gethostname()})"
            if data.get("mdns_hostname") in (None, "", "smartprint"):
                data["mdns_hostname"] = "smartprintpk"
            new_cfg.write_text(json.dumps(data, indent=2), encoding="utf-8")
        except Exception:
            pass
    return data_dir


def get_temp_dir() -> Path:
    temp_dir = get_app_data_dir() / "spool_tmp"
    temp_dir.mkdir(parents=True, exist_ok=True)
    return temp_dir


def generate_pin(length: int = 6) -> str:
    upper = 10**length
    return f"{secrets.randbelow(upper):0{length}d}"


def hash_token(token: str) -> str:
    return hashlib.sha256(token.encode("utf-8")).hexdigest()


@dataclass
class PairedDevice:
    device_id: str
    device_name: str
    platform: str
    token_hash: str
    paired_at: float
    last_seen: float


@dataclass
class ReceiverConfig:
    server_id: str = field(default_factory=lambda: secrets.token_hex(8))
    server_name: str = field(default_factory=lambda: f"smartprintpk ({socket.gethostname()})")
    host: str = DEFAULT_HOST
    port: int = DEFAULT_PORT
    discovery_port: int = DISCOVERY_PORT
    pin: str = field(default_factory=generate_pin)
    selected_printer: Optional[str] = None
    max_upload_mb: int = 50
    auto_start_server: bool = True
    auto_start_with_windows: bool = True
    auto_check_updates: bool = True
    enable_mdns: bool = True
    mdns_hostname: str = "smartprintpk"
    remote_url: Optional[str] = None  # Custom permanent HTTPS/Tailscale Funnel/relay URL
    enable_remote_tunnel: bool = False  # Starts cloudflared tunnel if installed
    cloudflare_tunnel_token: Optional[str] = None  # Optional named Cloudflare tunnel token
    qr_mode: str = "auto"  # auto | local | mdns | tailscale | remote
    paired_devices: Dict[str, dict] = field(default_factory=dict)

    def to_dict(self) -> dict:
        return asdict(self)


class ConfigStore:
    """Thread-safe JSON config store."""

    def __init__(self, path: Optional[Path] = None) -> None:
        self.path = path or (get_app_data_dir() / "config.json")
        self._lock = threading.RLock()
        self._ephemeral_fields: Dict[str, object] = {}
        self.config = self._load()

    def set_runtime_override(self, field_name: str, value: object) -> None:
        """Apply a CLI override in memory without persisting it to config.json."""
        with self._lock:
            if field_name not in self._ephemeral_fields:
                self._ephemeral_fields[field_name] = getattr(self.config, field_name)
            setattr(self.config, field_name, value)

    def _load(self) -> ReceiverConfig:
        if self.path.exists():
            try:
                raw = json.loads(self.path.read_text(encoding="utf-8"))
                known = {f for f in ReceiverConfig.__dataclass_fields__}
                filtered = {k: v for k, v in raw.items() if k in known}
                cfg = ReceiverConfig(**filtered)
                if not cfg.pin or not cfg.pin.isdigit() or len(cfg.pin) < 4:
                    cfg.pin = generate_pin()
                return cfg
            except Exception:
                pass
        cfg = ReceiverConfig()
        self._write(cfg)
        return cfg

    def _write(self, cfg: ReceiverConfig) -> None:
        self.path.parent.mkdir(parents=True, exist_ok=True)
        data = cfg.to_dict()
        for field_name, original_val in self._ephemeral_fields.items():
            data[field_name] = original_val
        tmp = self.path.with_suffix(".tmp")
        tmp.write_text(json.dumps(data, indent=2), encoding="utf-8")
        tmp.replace(self.path)

    def save(self) -> None:
        with self._lock:
            self._write(self.config)

    def rotate_pin(self) -> str:
        with self._lock:
            self.config.pin = generate_pin()
            self._write(self.config)
            return self.config.pin

    def set_selected_printer(self, name: Optional[str]) -> None:
        with self._lock:
            self.config.selected_printer = name
            self._write(self.config)

    def set_system_settings(
        self,
        *,
        auto_start_with_windows: Optional[bool] = None,
        auto_check_updates: Optional[bool] = None,
    ) -> None:
        with self._lock:
            if auto_start_with_windows is not None:
                self.config.auto_start_with_windows = bool(auto_start_with_windows)
            if auto_check_updates is not None:
                self.config.auto_check_updates = bool(auto_check_updates)
            self._write(self.config)

    def set_remote_settings(
        self,
        *,
        remote_url: Optional[str] = None,
        enable_remote_tunnel: Optional[bool] = None,
        cloudflare_tunnel_token: Optional[str] = None,
        qr_mode: Optional[str] = None,
    ) -> None:
        with self._lock:
            if remote_url is not None:
                self.config.remote_url = remote_url.strip().rstrip("/") or None
            if enable_remote_tunnel is not None:
                self.config.enable_remote_tunnel = bool(enable_remote_tunnel)
            if cloudflare_tunnel_token is not None:
                self.config.cloudflare_tunnel_token = cloudflare_tunnel_token.strip() or None
            if qr_mode is not None:
                self.config.qr_mode = qr_mode
            self._write(self.config)

    def add_paired_device(self, device_name: str, platform: str) -> tuple[PairedDevice, str]:
        with self._lock:
            raw_token = secrets.token_urlsafe(32)
            device_id = secrets.token_hex(8)
            now = time.time()
            dev = PairedDevice(
                device_id=device_id,
                device_name=(device_name or "Mobile Device")[:64],
                platform=(platform or "unknown")[:32],
                token_hash=hash_token(raw_token),
                paired_at=now,
                last_seen=now,
            )
            self.config.paired_devices[device_id] = asdict(dev)
            self._write(self.config)
            return dev, raw_token

    def verify_token(self, raw_token: str) -> Optional[PairedDevice]:
        if not raw_token:
            return None
        digest = hash_token(raw_token)
        with self._lock:
            for dev_id, info in self.config.paired_devices.items():
                stored = info.get("token_hash", "")
                if stored and secrets.compare_digest(stored, digest):
                    info["last_seen"] = time.time()
                    return PairedDevice(**info)
        return None

    def remove_device(self, device_id: str) -> bool:
        with self._lock:
            if device_id in self.config.paired_devices:
                del self.config.paired_devices[device_id]
                self._write(self.config)
                return True
            return False

    def clear_devices(self) -> int:
        with self._lock:
            count = len(self.config.paired_devices)
            self.config.paired_devices.clear()
            self._write(self.config)
            return count

    def list_devices(self) -> List[PairedDevice]:
        with self._lock:
            return [PairedDevice(**v) for v in self.config.paired_devices.values()]

    @property
    def device_count(self) -> int:
        with self._lock:
            return len(self.config.paired_devices)

    @property
    def max_upload_bytes(self) -> int:
        return max(1, min(self.config.max_upload_mb, 200)) * 1024 * 1024
