"""FastAPI REST API server and Uvicorn lifecycle controller for SmartPrint."""

from __future__ import annotations

import logging
import os
import threading
import time
import uuid
from pathlib import Path
from typing import Callable, Optional

from fastapi import Depends, FastAPI, File, Form, HTTPException, Request, UploadFile, status
from fastapi.middleware.cors import CORSMiddleware
from fastapi.responses import HTMLResponse, JSONResponse, PlainTextResponse, Response
import uvicorn

from .config import APP_VERSION, ConfigStore, PairedDevice
from .job_queue import JobQueueManager
from .models import (
    CancelJobResponse,
    ConnectInfoResponse,
    DeviceSummary,
    JobsListResponse,
    PairRequest,
    PairResponse,
    PrintersResponse,
    PrintJobResponse,
    SelectPrinterRequest,
    ServerStatusResponse,
)
from .network import DiscoveryService, get_local_ipv4_addresses
from .printer_service import list_printers, resolve_selected_printer
from .remote_tunnel import RemoteTunnelManager
from .security import PinRateLimiter, make_auth_dependency, verify_pin
from .validator import (
    ValidationError,
    detect_file_type,
    parse_page_range,
    sanitize_filename,
    validate_saved_file,
)
from .web_ui import ICON_SVG, INDEX_HTML, WEB_MANIFEST

logger = logging.getLogger("smartprint.server")

_CHUNK_SIZE = 256 * 1024  # 256 KB async upload chunks


class ReceiverRuntime:
    """Shared state wiring config, job queue, discovery, and API together."""

    def __init__(
        self,
        config_store: Optional[ConfigStore] = None,
        job_queue: Optional[JobQueueManager] = None,
        on_state_change: Optional[Callable[[], None]] = None,
        allow_output_file: bool = False,
    ) -> None:
        self.config_store = config_store or ConfigStore()
        self.on_state_change = on_state_change
        self.job_queue = job_queue or JobQueueManager(on_change=self._emit_change)
        self.rate_limiter = PinRateLimiter()
        self.started_at = time.time()
        self.allow_output_file = allow_output_file
        self.discovery = DiscoveryService(
            get_info=self.discovery_payload,
            discovery_port=self.config_store.config.discovery_port,
            enable_mdns=self.config_store.config.enable_mdns,
            mdns_hostname=self.config_store.config.mdns_hostname,
        )
        self.remote_tunnel = RemoteTunnelManager(
            local_port=self.config_store.config.port,
            custom_remote_url=self.config_store.config.remote_url,
            cloudflare_token=self.config_store.config.cloudflare_tunnel_token,
            on_change=self._emit_change,
        )

    def _emit_change(self) -> None:
        if self.on_state_change:
            try:
                self.on_state_change()
            except Exception:
                pass

    def current_printer(self):
        return resolve_selected_printer(self.config_store.config.selected_printer)

    def connection_routes(self) -> dict:
        cfg = self.config_store.config
        ips = get_local_ipv4_addresses()
        remote = self.remote_tunnel.current_status()
        mdns_host = self.discovery.mdns_fqdn
        ts_ip = remote.get("tailscale_ip")
        return {
            "local_ips": ips,
            "local_urls": [f"http://{ip}:{cfg.port}" for ip in ips],
            "mdns_host": mdns_host,
            "mdns_url": f"http://{mdns_host}:{cfg.port}" if mdns_host else None,
            "tailscale_ip": ts_ip,
            "tailscale_url": f"http://{ts_ip}:{cfg.port}" if ts_ip else None,
            "remote_url": remote.get("remote_url"),
            "remote_active": bool(remote.get("remote_active")),
            "tunnel_mode": remote.get("tunnel_mode", "none"),
        }

    def discovery_payload(self) -> dict:
        pr = self.current_printer()
        routes = self.connection_routes()
        return {
            "server_id": self.config_store.config.server_id,
            "server_name": self.config_store.config.server_name,
            "port": self.config_store.config.port,
            "local_ips": routes["local_ips"],
            "mdns_host": routes["mdns_host"],
            "tailscale_ip": routes["tailscale_ip"],
            "remote_url": routes["remote_url"],
            "tunnel_mode": routes["tunnel_mode"],
            "selected_printer": pr.name if pr else None,
            "printer_connected": bool(pr and pr.is_connected),
            "pairing_required": True,
        }


def create_app(runtime: ReceiverRuntime) -> FastAPI:
    app = FastAPI(
        title="smartprintpk Print Server API",
        version=APP_VERSION,
        description=(
            "Lightweight local & remote REST API for smartprintpk — supports fast "
            "monochrome laser printing (HP LaserJet M1005) and high-quality 600 DPI "
            "glossy/matte color photo printing through the Windows Print Spooler."
        ),
    )

    app.add_middleware(
        CORSMiddleware,
        allow_origins=["*"],
        allow_methods=["GET", "POST", "DELETE", "OPTIONS"],
        allow_headers=["Authorization", "Content-Type", "X-SmartPrint-Token"],
    )

    require_device = make_auth_dependency(runtime.config_store)

    @app.get("/", response_class=HTMLResponse, include_in_schema=False)
    async def web_home() -> HTMLResponse:
        return HTMLResponse(content=INDEX_HTML)

    @app.get("/manifest.json", include_in_schema=False)
    async def web_manifest() -> JSONResponse:
        return JSONResponse(content=WEB_MANIFEST, media_type="application/manifest+json")

    @app.get("/icon.svg", include_in_schema=False)
    async def web_icon() -> Response:
        return Response(content=ICON_SVG, media_type="image/svg+xml")

    @app.get("/api/ping", response_class=PlainTextResponse, tags=["System"])
    async def ping() -> str:
        return "ok"

    @app.get("/api/status", response_model=ServerStatusResponse, tags=["System"])
    async def get_status() -> ServerStatusResponse:
        pr = runtime.current_printer()
        cfg = runtime.config_store.config
        routes = runtime.connection_routes()
        return ServerStatusResponse(
            server_id=cfg.server_id,
            server_name=cfg.server_name,
            version=APP_VERSION,
            api_version="2.0",
            online=True,
            printer_connected=bool(pr and pr.is_connected),
            selected_printer=pr.name if pr else None,
            pairing_required=True,
            paired_device_count=runtime.config_store.device_count,
            active_job_count=runtime.job_queue.active_count,
            uptime_seconds=round(max(0.0, time.time() - runtime.started_at), 1),
            local_ips=routes["local_ips"],
            mdns_host=routes["mdns_host"],
            tailscale_ip=routes["tailscale_ip"],
            remote_url=routes["remote_url"],
            remote_active=routes["remote_active"],
            tunnel_mode=routes["tunnel_mode"],
            port=cfg.port,
            discovery_port=cfg.discovery_port,
        )

    @app.get("/api/connect-info", response_model=ConnectInfoResponse, tags=["System"])
    async def get_connect_info(_: PairedDevice = Depends(require_device)) -> ConnectInfoResponse:
        pr = runtime.current_printer()
        cfg = runtime.config_store.config
        routes = runtime.connection_routes()
        return ConnectInfoResponse(
            server_id=cfg.server_id,
            server_name=cfg.server_name,
            version=APP_VERSION,
            api_version="2.0",
            port=cfg.port,
            discovery_port=cfg.discovery_port,
            local_ips=routes["local_ips"],
            local_urls=routes["local_urls"],
            mdns_host=routes["mdns_host"],
            mdns_url=routes["mdns_url"],
            tailscale_ip=routes["tailscale_ip"],
            tailscale_url=routes["tailscale_url"],
            remote_url=routes["remote_url"],
            remote_active=routes["remote_active"],
            tunnel_mode=routes["tunnel_mode"],
            selected_printer=pr.name if pr else None,
            printer_connected=bool(pr and pr.is_connected),
        )

    @app.post("/api/pair", response_model=PairResponse, tags=["Pairing"])
    async def pair_device(payload: PairRequest, request: Request) -> PairResponse:
        client_ip = request.client.host if request.client else "unknown"
        allowed, retry_after = runtime.rate_limiter.check_allowed(client_ip)
        if not allowed:
            raise HTTPException(
                status_code=status.HTTP_429_TOO_MANY_REQUESTS,
                detail=f"Too many incorrect PIN attempts. Try again in {retry_after}s.",
                headers={"Retry-After": str(retry_after)},
            )

        if not verify_pin(payload.pin, runtime.config_store.config.pin):
            runtime.rate_limiter.record_failure(client_ip)
            raise HTTPException(
                status_code=status.HTTP_403_FORBIDDEN,
                detail="Incorrect pairing PIN.",
            )

        runtime.rate_limiter.record_success(client_ip)
        dev, raw_token = runtime.config_store.add_paired_device(
            device_name=payload.device_name,
            platform=payload.platform,
        )
        pr = runtime.current_printer()
        routes = runtime.connection_routes()
        cfg = runtime.config_store.config
        runtime._emit_change()
        return PairResponse(
            device_id=dev.device_id,
            token=raw_token,
            server_id=cfg.server_id,
            server_name=cfg.server_name,
            selected_printer=pr.name if pr else None,
            port=cfg.port,
            discovery_port=cfg.discovery_port,
            local_ips=routes["local_ips"],
            mdns_host=routes["mdns_host"],
            tailscale_ip=routes["tailscale_ip"],
            remote_url=routes["remote_url"],
            remote_active=routes["remote_active"],
            tunnel_mode=routes["tunnel_mode"],
            api_version="2.0",
        )

    @app.get("/api/devices", response_model=list[DeviceSummary], tags=["Pairing"])
    async def list_devices(_: PairedDevice = Depends(require_device)) -> list[DeviceSummary]:
        return [
            DeviceSummary(
                device_id=d.device_id,
                device_name=d.device_name,
                platform=d.platform,
                paired_at=d.paired_at,
                last_seen=d.last_seen,
            )
            for d in runtime.config_store.list_devices()
        ]

    @app.delete("/api/devices/{device_id}", tags=["Pairing"])
    async def remove_device(device_id: str, _: PairedDevice = Depends(require_device)):
        ok = runtime.config_store.remove_device(device_id)
        if not ok:
            raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Device not found.")
        runtime._emit_change()
        return {"removed": True, "device_id": device_id}

    @app.get("/api/printers", response_model=PrintersResponse, tags=["Printers"])
    async def get_printers(_: PairedDevice = Depends(require_device)) -> PrintersResponse:
        printers = list_printers(include_capabilities=True)
        selected = resolve_selected_printer(runtime.config_store.config.selected_printer)
        return PrintersResponse(
            selected_printer=selected.name if selected else None,
            printers=printers,
        )

    @app.post("/api/printers/select", tags=["Printers"])
    async def select_printer(
        payload: SelectPrinterRequest,
        _: PairedDevice = Depends(require_device),
    ):
        printers = list_printers(include_capabilities=False)
        match = next((p for p in printers if p.name.lower() == payload.printer_name.lower()), None)
        if match is None:
            raise HTTPException(
                status_code=status.HTTP_404_NOT_FOUND,
                detail=f"Printer '{payload.printer_name}' not found on Windows.",
            )
        runtime.config_store.set_selected_printer(match.name)
        runtime._emit_change()
        return {"selected_printer": match.name, "is_connected": match.is_connected}

    @app.get("/api/printers/{printer_name}/capabilities", tags=["Printers"])
    async def get_printer_capabilities(
        printer_name: str,
        _: PairedDevice = Depends(require_device),
    ):
        printers = list_printers(include_capabilities=True)
        match = next((p for p in printers if p.name.lower() == printer_name.lower()), None)
        if match is None:
            raise HTTPException(
                status_code=status.HTTP_404_NOT_FOUND,
                detail=f"Printer '{printer_name}' not found on Windows.",
            )
        return match

    @app.post(
        "/api/print",
        response_model=PrintJobResponse,
        status_code=status.HTTP_202_ACCEPTED,
        tags=["Jobs"],
    )
    async def submit_print_job(
        file: UploadFile = File(...),
        printer_name: Optional[str] = Form(default=None),
        copies: int = Form(default=1),
        paper_size: str = Form(default="A4"),
        media_type: Optional[str] = Form(default=None),
        paper_source: Optional[str] = Form(default=None),
        borderless: bool = Form(default=False),
        margin_mm: float = Form(default=0.0),
        render_dpi: Optional[int] = Form(default=None),
        orientation: str = Form(default="portrait"),
        page_range: Optional[str] = Form(default=None),
        color_mode: str = Form(default="monochrome"),
        quality: str = Form(default="normal"),
        scaling: str = Form(default="fit"),
        duplex: str = Form(default="none"),
        pages_per_sheet: int = Form(default=1),
        output_file: Optional[str] = Form(default=None),
        device: PairedDevice = Depends(require_device),
    ) -> PrintJobResponse:
        # Resolve target printer first
        all_printers = list_printers(include_capabilities=False)
        if printer_name:
            target = next((p for p in all_printers if p.name.lower() == printer_name.lower()), None)
            if target is None:
                raise HTTPException(
                    status_code=status.HTTP_404_NOT_FOUND,
                    detail=f"Printer '{printer_name}' not found.",
                )
        else:
            target = resolve_selected_printer(runtime.config_store.config.selected_printer)
            if target is None:
                raise HTTPException(
                    status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
                    detail="No printer is installed on Windows.",
                )

        if not target.is_connected:
            raise HTTPException(
                status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
                detail=f"Printer '{target.name}' is currently {target.status_text}.",
            )

        # Normalize & validate print parameters
        copies = max(1, min(int(copies), 99))
        margin_mm = max(0.0, min(float(margin_mm or 0.0), 25.0))
        if render_dpi is not None:
            render_dpi = max(72, min(int(render_dpi), 600))
        orientation = orientation.strip().lower()
        if orientation not in ("portrait", "landscape"):
            raise HTTPException(status_code=400, detail="orientation must be 'portrait' or 'landscape'.")
        color_mode = color_mode.strip().lower()
        if color_mode not in ("monochrome", "color"):
            raise HTTPException(status_code=400, detail="color_mode must be 'monochrome' or 'color'.")
        quality = quality.strip().lower()
        if quality not in ("draft", "normal", "high", "photo"):
            raise HTTPException(
                status_code=400,
                detail="quality must be 'draft', 'normal', 'high', or 'photo'.",
            )
        scaling = scaling.strip().lower()
        if scaling not in ("fit", "fill", "actual"):
            raise HTTPException(status_code=400, detail="scaling must be 'fit', 'fill', or 'actual'.")
        duplex = duplex.strip().lower()
        if duplex not in ("none", "long_edge", "short_edge"):
            raise HTTPException(status_code=400, detail="duplex must be 'none', 'long_edge', or 'short_edge'.")
        if pages_per_sheet not in (1, 2, 4):
            raise HTTPException(status_code=400, detail="pages_per_sheet must be 1, 2, or 4.")

        safe_name = sanitize_filename(file.filename)
        max_bytes = runtime.config_store.max_upload_bytes
        tmp_path = runtime.job_queue.temp_dir / f"{uuid.uuid4().hex}.tmp"
        total_bytes = 0
        header = b""

        try:
            with open(tmp_path, "wb") as out:
                while True:
                    chunk = await file.read(_CHUNK_SIZE)
                    if not chunk:
                        break
                    if not header:
                        header = chunk[:16]
                    total_bytes += len(chunk)
                    if total_bytes > max_bytes:
                        raise HTTPException(
                            status_code=status.HTTP_413_REQUEST_ENTITY_TOO_LARGE,
                            detail=f"File exceeds {runtime.config_store.config.max_upload_mb} MB limit.",
                        )
                    out.write(chunk)

            if total_bytes == 0:
                raise HTTPException(status_code=400, detail="Uploaded file is empty.")

            file_type = detect_file_type(header, safe_name)
            total_doc_pages = validate_saved_file(tmp_path, file_type)
            selected_pages = parse_page_range(page_range, total_doc_pages)

            final_path = tmp_path.with_suffix(f".{file_type}")
            os.replace(tmp_path, final_path)
            tmp_path = final_path
        except HTTPException:
            if tmp_path.exists():
                tmp_path.unlink(missing_ok=True)
            raise
        except ValidationError as exc:
            if tmp_path.exists():
                tmp_path.unlink(missing_ok=True)
            raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(exc)) from exc
        except Exception as exc:
            if tmp_path.exists():
                tmp_path.unlink(missing_ok=True)
            raise HTTPException(
                status_code=status.HTTP_500_INTERNAL_SERVER_ERROR,
                detail=f"Failed to receive file: {exc}",
            ) from exc
        finally:
            await file.close()

        safe_output = output_file if (runtime.allow_output_file and output_file) else None

        record = runtime.job_queue.enqueue(
            filename=safe_name,
            file_type=file_type,
            file_size_bytes=total_bytes,
            file_path=tmp_path,
            printer_name=target.name,
            copies=copies,
            paper_size=paper_size.strip() or "A4",
            media_type=media_type.strip() if media_type and media_type.strip() else None,
            paper_source=paper_source.strip() if paper_source and paper_source.strip() else None,
            borderless=bool(borderless),
            margin_mm=margin_mm,
            render_dpi=render_dpi,
            orientation=orientation,
            page_range=page_range.strip() if page_range and page_range.strip() else None,
            color_mode=color_mode,
            quality=quality,
            scaling=scaling,
            duplex=duplex,
            pages_per_sheet=pages_per_sheet,
            device_name=device.device_name,
            total_pages=len(selected_pages),
            output_file=safe_output,
        )
        return record.to_response()

    @app.get("/api/jobs", response_model=JobsListResponse, tags=["Jobs"])
    async def list_jobs(_: PairedDevice = Depends(require_device)) -> JobsListResponse:
        jobs = runtime.job_queue.list_jobs()
        return JobsListResponse(active_count=runtime.job_queue.active_count, jobs=jobs)

    @app.get("/api/jobs/{job_id}", response_model=PrintJobResponse, tags=["Jobs"])
    async def get_job(job_id: str, _: PairedDevice = Depends(require_device)) -> PrintJobResponse:
        job = runtime.job_queue.get_job(job_id)
        if job is None:
            raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Job not found.")
        return job

    @app.delete("/api/jobs/{job_id}", response_model=CancelJobResponse, tags=["Jobs"])
    async def delete_job(job_id: str, _: PairedDevice = Depends(require_device)) -> CancelJobResponse:
        existing = runtime.job_queue.get_job(job_id)
        if existing is None:
            raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Job not found.")
        cancelled, new_status, msg = runtime.job_queue.cancel_job(job_id)
        return CancelJobResponse(id=job_id, cancelled=cancelled, status=new_status, message=msg)

    return app


class ServerController:
    """Starts/stops Uvicorn, discovery, and job queue cleanly from the tray GUI."""

    def __init__(self, runtime: ReceiverRuntime) -> None:
        self.runtime = runtime
        self.app = create_app(runtime)
        self._server: Optional[uvicorn.Server] = None
        self._thread: Optional[threading.Thread] = None
        self._lock = threading.Lock()
        self._stop_requested = False
        self.last_error: Optional[str] = None

    @property
    def is_running(self) -> bool:
        return bool(self._thread and self._thread.is_alive())

    def start(self) -> bool:
        with self._lock:
            if self.is_running:
                return True
            self.last_error = None
            cfg = self.runtime.config_store.config
            uv_config = uvicorn.Config(
                app=self.app,
                host=cfg.host,
                port=cfg.port,
                log_level="warning",
                access_log=False,
                timeout_keep_alive=10,
                limit_concurrency=32,
                log_config=None,
            )
            self._server = uvicorn.Server(uv_config)
            self.runtime.started_at = time.time()
            self.runtime.job_queue.start()
            self.runtime.discovery.start()
            if cfg.enable_remote_tunnel:
                self.runtime.remote_tunnel.start()

            def _serve() -> None:
                for attempt in range(8):
                    if self._stop_requested:
                        break
                    try:
                        # Re-create server per retry in case previous attempt raised SystemExit(1) on port bind
                        if attempt > 0:
                            self._server = uvicorn.Server(uv_config)
                        self._server.run()
                        break
                    except BaseException as exc:
                        self.last_error = f"HTTP server bind/run error: {exc}"
                        logger.error("Server error (attempt %d/8): %s", attempt + 1, exc)
                        if self._stop_requested or attempt == 7:
                            break
                        time.sleep(1.0)
                self.runtime._emit_change()

            self._stop_requested = False
            self._thread = threading.Thread(target=_serve, name="smartprint-uvicorn", daemon=True)
            self._thread.start()
            self.runtime._emit_change()
            return True

    def stop(self) -> None:
        with self._lock:
            self._stop_requested = True
            self.runtime.remote_tunnel.stop()
            self.runtime.discovery.stop()
            if self._server is not None:
                self._server.should_exit = True
            if self._thread is not None:
                self._thread.join(timeout=3.0)
                self._thread = None
            self._server = None
            self.runtime.job_queue.stop()
            self.runtime._emit_change()

    def toggle(self) -> bool:
        if self.is_running:
            self.stop()
            return False
        self.start()
        return True
