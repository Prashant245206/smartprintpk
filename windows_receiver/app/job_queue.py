"""Bounded in-memory print job queue with automatic temp-file cleanup."""

from __future__ import annotations

import logging
import queue
import threading
import time
import uuid
from collections import OrderedDict
from dataclasses import dataclass, field
from pathlib import Path
from typing import Callable, List, Optional

from .config import MAX_QUEUE_HISTORY, TEMP_FILE_MAX_AGE_SECONDS, get_temp_dir
from .models import JobStatus, PrintJobResponse, VerificationLevel
from .printer_service import cancel_spooler_job, find_spooler_job, print_document_gdi

logger = logging.getLogger("smartprint.queue")

_ACTIVE_STATES = {
    JobStatus.UPLOADED,
    JobStatus.ACCEPTED,
    JobStatus.SPOOLING,
    JobStatus.SUBMITTED_TO_SPOOLER,
    JobStatus.PRINTING,
}


@dataclass
class PrintJobRecord:
    id: str
    filename: str
    file_type: str
    file_size_bytes: int
    file_path: Path
    printer_name: str
    copies: int
    paper_size: str
    orientation: str
    page_range: Optional[str]
    color_mode: str
    quality: str
    scaling: str
    duplex: str
    pages_per_sheet: int
    device_name: str
    total_pages: Optional[int]
    media_type: Optional[str] = None
    paper_source: Optional[str] = None
    borderless: bool = False
    margin_mm: float = 0.0
    render_dpi: Optional[int] = None
    output_file: Optional[str] = None
    status: JobStatus = JobStatus.ACCEPTED
    upload_completed: bool = True
    accepted_by_windows: bool = True
    submitted_to_spooler: bool = False
    physical_completion_verified: bool = False
    verification_level: VerificationLevel = VerificationLevel.NONE
    spooler_job_id: Optional[int] = None
    pages_sent: int = 0
    error_message: Optional[str] = None
    status_message: str = "Job accepted by Windows receiver queue."
    cancel_requested: bool = False
    created_at: float = field(default_factory=time.time)
    updated_at: float = field(default_factory=time.time)
    completed_at: Optional[float] = None
    spool_submitted_at: Optional[float] = None

    @property
    def document_tag(self) -> str:
        return f"smartprintpk:{self.id}"

    def to_response(self) -> PrintJobResponse:
        return PrintJobResponse(
            id=self.id,
            filename=self.filename,
            file_type=self.file_type,
            file_size_bytes=self.file_size_bytes,
            printer_name=self.printer_name,
            copies=self.copies,
            paper_size=self.paper_size,
            media_type=self.media_type,
            paper_source=self.paper_source,
            borderless=self.borderless,
            margin_mm=self.margin_mm,
            render_dpi=self.render_dpi,
            orientation=self.orientation,
            page_range=self.page_range,
            color_mode=self.color_mode,
            quality=self.quality,
            scaling=self.scaling,
            duplex=self.duplex,
            pages_per_sheet=self.pages_per_sheet,
            status=self.status,
            upload_completed=self.upload_completed,
            accepted_by_windows=self.accepted_by_windows,
            submitted_to_spooler=self.submitted_to_spooler,
            physical_completion_verified=self.physical_completion_verified,
            verification_level=self.verification_level,
            spooler_job_id=self.spooler_job_id,
            total_pages=self.total_pages,
            pages_sent=self.pages_sent,
            error_message=self.error_message,
            status_message=self.status_message,
            device_name=self.device_name,
            created_at=self.created_at,
            updated_at=self.updated_at,
            completed_at=self.completed_at,
        )


def _safe_unlink(path: Path) -> None:
    try:
        if path and path.exists():
            path.unlink()
    except OSError as exc:
        logger.debug("Temp cleanup skipped for %s: %s", path, exc)


class JobQueueManager:
    """In-memory print queue with dedicated worker and spooler monitor."""

    def __init__(
        self,
        temp_dir: Optional[Path] = None,
        on_change: Optional[Callable[[], None]] = None,
        max_history: int = MAX_QUEUE_HISTORY,
    ) -> None:
        self.temp_dir = temp_dir or get_temp_dir()
        self.temp_dir.mkdir(parents=True, exist_ok=True)
        self._on_change = on_change
        self._max_history = max_history
        self._lock = threading.RLock()
        self._jobs: "OrderedDict[str, PrintJobRecord]" = OrderedDict()
        self._work_queue: "queue.Queue[Optional[str]]" = queue.Queue()
        self._stop_event = threading.Event()
        self._worker_thread: Optional[threading.Thread] = None
        self._monitor_thread: Optional[threading.Thread] = None
        self.cleanup_stale_temp_files(max_age_seconds=0)

    def start(self) -> None:
        if self._worker_thread and self._worker_thread.is_alive():
            return
        self._stop_event.clear()
        self._worker_thread = threading.Thread(
            target=self._worker_loop, name="smartprint-job-worker", daemon=True
        )
        self._monitor_thread = threading.Thread(
            target=self._monitor_loop, name="smartprint-spool-monitor", daemon=True
        )
        self._worker_thread.start()
        self._monitor_thread.start()

    def stop(self) -> None:
        self._stop_event.set()
        self._work_queue.put(None)
        if self._worker_thread:
            self._worker_thread.join(timeout=2.0)
            self._worker_thread = None
        if self._monitor_thread:
            self._monitor_thread.join(timeout=1.5)
            self._monitor_thread = None

    def cleanup_stale_temp_files(self, max_age_seconds: int = TEMP_FILE_MAX_AGE_SECONDS) -> int:
        removed = 0
        now = time.time()
        try:
            for item in self.temp_dir.iterdir():
                if not item.is_file():
                    continue
                if max_age_seconds <= 0 or (now - item.stat().st_mtime) > max_age_seconds:
                    _safe_unlink(item)
                    removed += 1
        except OSError:
            pass
        return removed

    def enqueue(
        self,
        *,
        filename: str,
        file_type: str,
        file_size_bytes: int,
        file_path: Path,
        printer_name: str,
        copies: int,
        paper_size: str,
        orientation: str,
        page_range: Optional[str],
        color_mode: str,
        quality: str,
        scaling: str,
        duplex: str,
        pages_per_sheet: int,
        device_name: str,
        total_pages: Optional[int],
        media_type: Optional[str] = None,
        paper_source: Optional[str] = None,
        borderless: bool = False,
        margin_mm: float = 0.0,
        render_dpi: Optional[int] = None,
        output_file: Optional[str] = None,
    ) -> PrintJobRecord:
        job_id = uuid.uuid4().hex[:12]
        record = PrintJobRecord(
            id=job_id,
            filename=filename,
            file_type=file_type,
            file_size_bytes=file_size_bytes,
            file_path=file_path,
            printer_name=printer_name,
            copies=copies,
            paper_size=paper_size,
            media_type=media_type,
            paper_source=paper_source,
            borderless=borderless,
            margin_mm=margin_mm,
            render_dpi=render_dpi,
            orientation=orientation,
            page_range=page_range,
            color_mode=color_mode,
            quality=quality,
            scaling=scaling,
            duplex=duplex,
            pages_per_sheet=pages_per_sheet,
            device_name=device_name,
            total_pages=total_pages,
            output_file=output_file,
        )
        with self._lock:
            self._jobs[job_id] = record
            self._trim_history_unlocked()
        self._work_queue.put(job_id)
        self._notify()
        return record

    def _trim_history_unlocked(self) -> None:
        while len(self._jobs) > self._max_history:
            oldest_key = None
            for k, v in self._jobs.items():
                if v.status not in _ACTIVE_STATES:
                    oldest_key = k
                    break
            if oldest_key is None:
                break
            del self._jobs[oldest_key]

    def get_job(self, job_id: str) -> Optional[PrintJobResponse]:
        with self._lock:
            rec = self._jobs.get(job_id)
            return rec.to_response() if rec else None

    def list_jobs(self) -> List[PrintJobResponse]:
        with self._lock:
            return [rec.to_response() for rec in reversed(self._jobs.values())]

    @property
    def active_count(self) -> int:
        with self._lock:
            return sum(1 for r in self._jobs.values() if r.status in _ACTIVE_STATES)

    def current_status_summary(self) -> str:
        with self._lock:
            active = [r for r in self._jobs.values() if r.status in _ACTIVE_STATES]
            if active:
                cur = active[-1]
                return f"{cur.status.value.replace('_', ' ').title()}: {cur.filename}"
            if self._jobs:
                last = next(reversed(self._jobs.values()))
                return f"Last: {last.status.value.replace('_', ' ').title()} ({last.filename})"
            return "Idle — Ready for print jobs"

    def cancel_job(self, job_id: str) -> tuple[bool, JobStatus, str]:
        with self._lock:
            rec = self._jobs.get(job_id)
            if rec is None:
                return False, JobStatus.FAILED, "Job not found."
            if rec.status in (JobStatus.COMPLETED, JobStatus.CANCELLED, JobStatus.FAILED):
                return False, rec.status, f"Job already {rec.status.value}."

            rec.cancel_requested = True
            if rec.status in (JobStatus.UPLOADED, JobStatus.ACCEPTED):
                rec.status = JobStatus.CANCELLED
                rec.status_message = "Cancelled before spooling."
                rec.completed_at = time.time()
                rec.updated_at = rec.completed_at
                _safe_unlink(rec.file_path)
                self._notify()
                return True, JobStatus.CANCELLED, "Job cancelled."

            spooler_id = rec.spooler_job_id
            printer_name = rec.printer_name
            doc_tag = rec.document_tag

        if spooler_id is None:
            sp = find_spooler_job(printer_name, doc_tag)
            if sp:
                spooler_id = int(sp.get("JobId", 0)) or None

        cancelled_spooler = False
        if spooler_id is not None:
            cancelled_spooler = cancel_spooler_job(printer_name, spooler_id)

        with self._lock:
            rec = self._jobs.get(job_id)
            if rec:
                if cancelled_spooler or rec.status == JobStatus.SPOOLING:
                    rec.status = JobStatus.CANCELLED
                    rec.status_message = "Cancelled in Windows Print Spooler." if cancelled_spooler else "Cancellation requested."
                    rec.completed_at = time.time()
                    rec.updated_at = rec.completed_at
                    self._notify()
                    return True, rec.status, rec.status_message
                return False, rec.status, "Job already handed off to printer driver and could not be recalled."
        return False, JobStatus.FAILED, "Job not found."

    def _worker_loop(self) -> None:
        while not self._stop_event.is_set():
            try:
                job_id = self._work_queue.get(timeout=0.5)
            except queue.Empty:
                continue
            if job_id is None:
                break

            with self._lock:
                rec = self._jobs.get(job_id)
                if rec is None or rec.cancel_requested or rec.status == JobStatus.CANCELLED:
                    if rec:
                        _safe_unlink(rec.file_path)
                    continue
                rec.status = JobStatus.SPOOLING
                rec.status_message = "Rendering pages and submitting to Windows Print Spooler."
                rec.updated_at = time.time()
            self._notify()

            try:
                def _is_cancelled(jid: str = job_id) -> bool:
                    with self._lock:
                        r = self._jobs.get(jid)
                        return bool(r and r.cancel_requested)

                def _on_progress(sent: int, _total: int, jid: str = job_id) -> None:
                    with self._lock:
                        r = self._jobs.get(jid)
                        if r:
                            r.pages_sent = sent
                            r.updated_at = time.time()

                total_sel, pages_sent, spool_id, actual_dpi = print_document_gdi(
                    file_path=rec.file_path,
                    file_type=rec.file_type,
                    printer_name=rec.printer_name,
                    document_tag=rec.document_tag,
                    copies=rec.copies,
                    paper_size=rec.paper_size,
                    media_type=rec.media_type,
                    paper_source=rec.paper_source,
                    borderless=rec.borderless,
                    margin_mm=rec.margin_mm,
                    explicit_dpi=rec.render_dpi,
                    orientation=rec.orientation,
                    page_range=rec.page_range,
                    color_mode=rec.color_mode,
                    quality=rec.quality,
                    scaling=rec.scaling,
                    duplex=rec.duplex,
                    pages_per_sheet=rec.pages_per_sheet,
                    output_file=rec.output_file,
                    cancel_check=_is_cancelled,
                    on_progress=_on_progress,
                )

                with self._lock:
                    rec = self._jobs.get(job_id)
                    if rec:
                        now = time.time()
                        rec.total_pages = total_sel
                        rec.pages_sent = pages_sent
                        rec.spooler_job_id = spool_id
                        rec.render_dpi = actual_dpi
                        rec.submitted_to_spooler = True
                        rec.spool_submitted_at = now
                        rec.updated_at = now
                        if rec.output_file:
                            rec.status = JobStatus.COMPLETED
                            rec.verification_level = VerificationLevel.DRIVER_COMPLETED
                            rec.physical_completion_verified = True
                            rec.status_message = "Output file written by Windows Print Spooler."
                            rec.completed_at = now
                        else:
                            rec.status = JobStatus.SUBMITTED_TO_SPOOLER
                            rec.verification_level = VerificationLevel.SPOOLER_ACCEPTED
                            rec.status_message = (
                                "Submitted to Windows Print Spooler. Waiting for spooler clearance."
                            )
                logger.info("Job %s submitted to spooler (%s, %d pages)", job_id, rec.printer_name, pages_sent)
            except InterruptedError:
                with self._lock:
                    rec = self._jobs.get(job_id)
                    if rec:
                        rec.status = JobStatus.CANCELLED
                        rec.status_message = "Job cancelled during rendering."
                        rec.completed_at = time.time()
                        rec.updated_at = rec.completed_at
            except Exception as exc:
                logger.exception("Job %s failed: %s", job_id, exc)
                with self._lock:
                    rec = self._jobs.get(job_id)
                    if rec:
                        rec.status = JobStatus.FAILED
                        rec.error_message = str(exc)
                        rec.status_message = f"Printing failed: {exc}"
                        rec.completed_at = time.time()
                        rec.updated_at = rec.completed_at
            finally:
                with self._lock:
                    rec = self._jobs.get(job_id)
                    if rec:
                        _safe_unlink(rec.file_path)
                self._notify()

    def _monitor_loop(self) -> None:
        last_sweep = time.monotonic()
        while not self._stop_event.is_set():
            self._stop_event.wait(1.5)
            if self._stop_event.is_set():
                break

            now_mono = time.monotonic()
            if now_mono - last_sweep > 300.0:
                last_sweep = now_mono
                self.cleanup_stale_temp_files()

            with self._lock:
                to_check = [
                    (r.id, r.printer_name, r.document_tag, r.spool_submitted_at or r.updated_at)
                    for r in self._jobs.values()
                    if r.status in (JobStatus.SUBMITTED_TO_SPOOLER, JobStatus.PRINTING)
                ]

            changed = False
            for jid, pname, tag, submitted_at in to_check:
                sp = find_spooler_job(pname, tag)
                with self._lock:
                    rec = self._jobs.get(jid)
                    if rec is None or rec.status not in (JobStatus.SUBMITTED_TO_SPOOLER, JobStatus.PRINTING):
                        continue
                    now = time.time()
                    if sp is not None:
                        rec.spooler_job_id = int(sp.get("JobId", 0)) or rec.spooler_job_id
                        if rec.status != JobStatus.PRINTING:
                            rec.status = JobStatus.PRINTING
                            rec.status_message = "Active in Windows Print Spooler."
                            rec.updated_at = now
                            changed = True
                    else:
                        # Give spooler at least 2s grace to register before marking cleared
                        if now - submitted_at >= 2.0:
                            rec.status = JobStatus.COMPLETED
                            rec.verification_level = VerificationLevel.SPOOLER_CLEARED
                            rec.physical_completion_verified = False
                            rec.status_message = (
                                "Cleared from Windows Print Spooler (physical paper exit cannot be verified on USB GDI printers)."
                            )
                            rec.completed_at = now
                            rec.updated_at = now
                            changed = True
            if changed:
                self._notify()

    def _notify(self) -> None:
        if self._on_change:
            try:
                self._on_change()
            except Exception:
                pass
