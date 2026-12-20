"""Pydantic models for SmartPrint Windows Receiver REST API."""

from __future__ import annotations

from enum import Enum
from typing import List, Optional

from pydantic import BaseModel, Field


class JobStatus(str, Enum):
    UPLOADED = "uploaded"
    ACCEPTED = "accepted"
    SPOOLING = "spooling"
    SUBMITTED_TO_SPOOLER = "submitted_to_spooler"
    PRINTING = "printing"
    COMPLETED = "completed"
    CANCELLED = "cancelled"
    FAILED = "failed"


class VerificationLevel(str, Enum):
    NONE = "none"
    SPOOLER_ACCEPTED = "spooler_accepted"
    SPOOLER_CLEARED = "spooler_cleared"
    DRIVER_COMPLETED = "driver_completed"


class ServerStatusResponse(BaseModel):
    server_id: str
    server_name: str
    version: str
    api_version: str = "2.0"
    online: bool = True
    printer_connected: bool
    selected_printer: Optional[str] = None
    pairing_required: bool = True
    paired_device_count: int = 0
    active_job_count: int = 0
    uptime_seconds: float = 0.0
    local_ips: List[str] = Field(default_factory=list)
    mdns_host: Optional[str] = None
    tailscale_ip: Optional[str] = None
    remote_url: Optional[str] = None
    remote_active: bool = False
    tunnel_mode: str = "none"  # none | tailscale | cloudflared_quick | cloudflared_named | custom
    port: int = 8765
    discovery_port: int = 8766
    accepts_formats: List[str] = Field(default_factory=lambda: ["pdf", "jpg", "jpeg", "png"])


class ConnectInfoResponse(BaseModel):
    server_id: str
    server_name: str
    version: str
    api_version: str = "2.0"
    port: int = 8765
    discovery_port: int = 8766
    local_ips: List[str] = Field(default_factory=list)
    local_urls: List[str] = Field(default_factory=list)
    mdns_host: Optional[str] = None
    mdns_url: Optional[str] = None
    tailscale_ip: Optional[str] = None
    tailscale_url: Optional[str] = None
    remote_url: Optional[str] = None
    remote_active: bool = False
    tunnel_mode: str = "none"
    selected_printer: Optional[str] = None
    printer_connected: bool = False


class PaperSizeInfo(BaseModel):
    name: str
    id: int
    width_mm: Optional[float] = None
    height_mm: Optional[float] = None


class MediaTypeInfo(BaseModel):
    name: str
    id: int


class PaperSourceInfo(BaseModel):
    name: str
    id: int


class PrinterCapabilities(BaseModel):
    paper_sizes: List[PaperSizeInfo] = Field(default_factory=list)
    media_types: List[MediaTypeInfo] = Field(default_factory=list)
    paper_sources: List[PaperSourceInfo] = Field(default_factory=list)
    orientations: List[str] = Field(default_factory=lambda: ["portrait", "landscape"])
    max_copies: int = 1
    supports_duplex: bool = False
    duplex_modes: List[str] = Field(default_factory=lambda: ["none"])
    supports_color: bool = False
    color_modes: List[str] = Field(default_factory=lambda: ["monochrome"])
    supports_borderless: bool = True
    resolutions_dpi: List[int] = Field(default_factory=list)
    quality_modes: List[str] = Field(default_factory=lambda: ["draft", "normal", "high", "photo"])
    supports_pages_per_sheet: List[int] = Field(default_factory=lambda: [1, 2, 4])
    scaling_modes: List[str] = Field(default_factory=lambda: ["fit", "fill", "actual"])
    driver_notes: Optional[str] = None


class PrinterInfo(BaseModel):
    name: str
    driver_name: str = ""
    port_name: str = ""
    is_default: bool = False
    is_preferred_m1005: bool = False
    is_connected: bool = False
    status_code: int = 0
    status_text: str = "Unknown"
    capabilities: PrinterCapabilities = Field(default_factory=PrinterCapabilities)


class PrintersResponse(BaseModel):
    selected_printer: Optional[str] = None
    printers: List[PrinterInfo] = Field(default_factory=list)


class PairRequest(BaseModel):
    pin: str = Field(..., min_length=4, max_length=12)
    device_name: str = Field(default="Mobile Device", max_length=64)
    platform: str = Field(default="unknown", max_length=32)


class PairResponse(BaseModel):
    device_id: str
    token: str
    server_id: str
    server_name: str
    selected_printer: Optional[str] = None
    port: int = 8765
    discovery_port: int = 8766
    local_ips: List[str] = Field(default_factory=list)
    mdns_host: Optional[str] = None
    tailscale_ip: Optional[str] = None
    remote_url: Optional[str] = None
    remote_active: bool = False
    tunnel_mode: str = "none"
    api_version: str = "2.0"


class DeviceSummary(BaseModel):
    device_id: str
    device_name: str
    platform: str
    paired_at: float
    last_seen: float


class PrintJobResponse(BaseModel):
    id: str
    filename: str
    file_type: str
    file_size_bytes: int
    printer_name: str
    copies: int = 1
    paper_size: str = "A4"
    media_type: Optional[str] = None
    paper_source: Optional[str] = None
    borderless: bool = False
    margin_mm: float = 0.0
    render_dpi: Optional[int] = None
    orientation: str = "portrait"
    page_range: Optional[str] = None
    color_mode: str = "monochrome"
    quality: str = "normal"
    scaling: str = "fit"
    duplex: str = "none"
    pages_per_sheet: int = 1
    status: JobStatus
    upload_completed: bool = True
    accepted_by_windows: bool = False
    submitted_to_spooler: bool = False
    physical_completion_verified: bool = False
    verification_level: VerificationLevel = VerificationLevel.NONE
    spooler_job_id: Optional[int] = None
    total_pages: Optional[int] = None
    pages_sent: int = 0
    error_message: Optional[str] = None
    status_message: str = ""
    device_name: str = "Unknown"
    created_at: float
    updated_at: float
    completed_at: Optional[float] = None


class JobsListResponse(BaseModel):
    active_count: int
    jobs: List[PrintJobResponse]


class CancelJobResponse(BaseModel):
    id: str
    cancelled: bool
    status: JobStatus
    message: str


class SelectPrinterRequest(BaseModel):
    printer_name: str
