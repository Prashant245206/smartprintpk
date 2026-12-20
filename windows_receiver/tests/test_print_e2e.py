"""End-to-end silent printing test through the real Windows Print Spooler.

Uses a live Uvicorn server + 'Microsoft Print to PDF' with output_file so
printing is genuinely executed by win32print/win32ui + Windows Print Spooler
without consuming paper.
"""

from __future__ import annotations

import socket
import time
from pathlib import Path

import httpx
from PIL import Image, ImageDraw
import pypdfium2 as pdfium

from app.config import ConfigStore
from app.job_queue import JobQueueManager
from app.models import JobStatus
from app.server import ReceiverRuntime, ServerController


def _free_port() -> int:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


def _build_test_pdf(path: Path) -> None:
    pages = []
    for i in range(1, 4):
        img = Image.new("RGB", (600, 840), (255, 255, 255))
        draw = ImageDraw.Draw(img)
        draw.rectangle([30, 30, 570, 810], outline=(0, 0, 0), width=4)
        draw.rectangle([60, 100, 540, 220], fill=(30 + i * 40, 64, 175))
        draw.text((80, 145), f"SMARTPRINT E2E TEST - PAGE {i}", fill=(255, 255, 255))
        draw.text((80, 280), "HP LaserJet M1005 GDI Pipeline Verification", fill=(15, 23, 42))
        pages.append(img)
    pages[0].save(str(path), format="PDF", save_all=True, append_images=pages[1:])


def test_real_windows_spooler_pdf_and_nup(tmp_path: Path):
    src_pdf = tmp_path / "input_3page.pdf"
    out_single = tmp_path / "spooled_single.pdf"
    out_nup = tmp_path / "spooled_2up.pdf"
    _build_test_pdf(src_pdf)

    port = _free_port()
    disc_port = _free_port()
    cfg = ConfigStore(path=tmp_path / "config.json")
    cfg.config.host = "127.0.0.1"
    cfg.config.port = port
    cfg.config.discovery_port = disc_port
    cfg.config.pin = "135790"
    cfg.config.enable_mdns = False
    cfg.save()
    jq = JobQueueManager(temp_dir=tmp_path / "spool_tmp")
    rt = ReceiverRuntime(config_store=cfg, job_queue=jq, allow_output_file=True)
    controller = ServerController(rt)
    controller.start()
    client = httpx.Client(base_url=f"http://127.0.0.1:{port}", timeout=15.0)

    try:
        deadline = time.time() + 5.0
        while time.time() < deadline:
            try:
                if client.get("/api/status").status_code == 200:
                    break
            except Exception:
                time.sleep(0.05)

        token = client.post(
            "/api/pair",
            json={"pin": "135790", "device_name": "E2E", "platform": "android"},
        ).json()["token"]
        headers = {"Authorization": f"Bearer {token}"}

        # 1) Page-range 1-2 A4 monochrome print
        t0 = time.perf_counter()
        res = client.post(
            "/api/print",
            headers=headers,
            files={"file": ("input_3page.pdf", src_pdf.read_bytes(), "application/pdf")},
            data={
                "printer_name": "Microsoft Print to PDF",
                "copies": "1",
                "paper_size": "A4",
                "orientation": "portrait",
                "page_range": "1-2",
                "color_mode": "monochrome",
                "quality": "normal",
                "scaling": "fit",
                "pages_per_sheet": "1",
                "output_file": str(out_single),
            },
        )
        assert res.status_code == 202, res.text
        job_id = res.json()["id"]
        submit_ms = (time.perf_counter() - t0) * 1000

        deadline = time.time() + 30
        job = None
        while time.time() < deadline:
            job = client.get(f"/api/jobs/{job_id}", headers=headers).json()
            if job["status"] in (JobStatus.COMPLETED.value, JobStatus.FAILED.value):
                break
            time.sleep(0.25)

        assert job is not None
        assert job["status"] == JobStatus.COMPLETED.value, f"Job failed: {job}"
        assert job["submitted_to_spooler"] is True
        assert out_single.exists() and out_single.stat().st_size > 1000

        doc1 = pdfium.PdfDocument(str(out_single))
        try:
            assert len(doc1) == 2
        finally:
            doc1.close()

        # 2) 2-up landscape print of all 3 pages -> 2 output sheets
        res2 = client.post(
            "/api/print",
            headers=headers,
            files={"file": ("input_3page.pdf", src_pdf.read_bytes(), "application/pdf")},
            data={
                "printer_name": "Microsoft Print to PDF",
                "copies": "1",
                "paper_size": "A4",
                "orientation": "landscape",
                "color_mode": "monochrome",
                "quality": "draft",
                "scaling": "fit",
                "pages_per_sheet": "2",
                "output_file": str(out_nup),
            },
        )
        assert res2.status_code == 202, res2.text
        job_id2 = res2.json()["id"]

        deadline = time.time() + 30
        job2 = None
        while time.time() < deadline:
            job2 = client.get(f"/api/jobs/{job_id2}", headers=headers).json()
            if job2["status"] in (JobStatus.COMPLETED.value, JobStatus.FAILED.value):
                break
            time.sleep(0.25)

        assert job2 is not None
        assert job2["status"] == JobStatus.COMPLETED.value, f"Job2 failed: {job2}"
        assert out_nup.exists() and out_nup.stat().st_size > 1000

        doc2 = pdfium.PdfDocument(str(out_nup))
        try:
            assert len(doc2) == 2
        finally:
            doc2.close()

        # 3) High-quality color photo (600 DPI, borderless) test
        photo_path = tmp_path / "sample_photo.png"
        out_photo = tmp_path / "spooled_photo.pdf"
        photo = Image.new("RGB", (1200, 800), (20, 120, 220))
        d = ImageDraw.Draw(photo)
        d.ellipse([300, 150, 900, 650], fill=(250, 200, 40), outline=(255, 255, 255), width=12)
        photo.save(str(photo_path), format="PNG")

        res3 = client.post(
            "/api/print",
            headers=headers,
            files={"file": ("sample_photo.png", photo_path.read_bytes(), "image/png")},
            data={
                "printer_name": "Microsoft Print to PDF",
                "copies": "1",
                "paper_size": "A4",
                "orientation": "landscape",
                "color_mode": "color",
                "quality": "photo",
                "borderless": "true",
                "media_type": "Glossy Paper",
                "output_file": str(out_photo),
            },
        )
        assert res3.status_code == 202, res3.text
        job_id3 = res3.json()["id"]

        deadline = time.time() + 30
        job3 = None
        while time.time() < deadline:
            job3 = client.get(f"/api/jobs/{job_id3}", headers=headers).json()
            if job3["status"] in (JobStatus.COMPLETED.value, JobStatus.FAILED.value):
                break
            time.sleep(0.25)

        assert job3 is not None
        assert job3["status"] == JobStatus.COMPLETED.value, f"Job3 failed: {job3}"
        assert job3["render_dpi"] == 600
        assert out_photo.exists() and out_photo.stat().st_size > 1000

        # Verify temp directory cleaned automatically
        assert list(jq.temp_dir.iterdir()) == []
        print(
            f"E2E OK | submit_latency_ms={submit_ms:.1f} | "
            f"single_bytes={out_single.stat().st_size} | nup_bytes={out_nup.stat().st_size} | "
            f"photo_dpi={job3['render_dpi']} | photo_bytes={out_photo.stat().st_size}"
        )
    finally:
        client.close()
        controller.stop()
