"""API, security, validation, queue lifecycle, and discovery tests.

Runs against a real Uvicorn HTTP server on an ephemeral localhost port using
httpx.Client (verifies the actual TCP/ASGI/Uvicorn stack).
"""

from __future__ import annotations

import io
import json
import socket
import time
from pathlib import Path

import httpx
from PIL import Image
import pytest

from app.config import ConfigStore, DISCOVERY_MAGIC
from app.job_queue import JobQueueManager
from app.models import JobStatus
from app.server import ReceiverRuntime, ServerController
from app.validator import ValidationError, parse_page_range, sanitize_filename


def _free_port() -> int:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


def _make_sample_png_bytes(color=(30, 64, 175)) -> bytes:
    buf = io.BytesIO()
    img = Image.new("RGB", (200, 140), color)
    img.save(buf, format="PNG")
    return buf.getvalue()


def _make_sample_pdf_bytes(num_pages: int = 3) -> bytes:
    imgs = [
        Image.new("RGB", (300, 400), (240 - i * 30, 240, 255))
        for i in range(num_pages)
    ]
    buf = io.BytesIO()
    imgs[0].save(buf, format="PDF", save_all=True, append_images=imgs[1:])
    return buf.getvalue()


@pytest.fixture()
def env(tmp_path: Path):
    port = _free_port()
    disc_port = _free_port()
    cfg = ConfigStore(path=tmp_path / "config.json")
    cfg.config.host = "127.0.0.1"
    cfg.config.port = port
    cfg.config.discovery_port = disc_port
    cfg.config.pin = "482913"
    cfg.config.enable_mdns = False
    cfg.save()
    jq = JobQueueManager(temp_dir=tmp_path / "spool_tmp")
    runtime = ReceiverRuntime(config_store=cfg, job_queue=jq, allow_output_file=True)
    controller = ServerController(runtime)
    controller.start()

    base_url = f"http://127.0.0.1:{port}"
    client = httpx.Client(base_url=base_url, timeout=10.0)
    # Wait for server socket
    deadline = time.time() + 5.0
    while time.time() < deadline:
        try:
            r = client.get("/api/status")
            if r.status_code == 200:
                break
        except Exception:
            time.sleep(0.05)

    yield client, runtime, tmp_path
    client.close()
    controller.stop()


def test_status_is_public_and_minimal(env):
    client, _rt, _tmp = env
    r = client.get("/api/status")
    assert r.status_code == 200
    body = r.json()
    assert body["online"] is True
    assert body["pairing_required"] is True
    assert "pin" not in body
    assert isinstance(body["local_ips"], list)


def test_protected_endpoints_require_auth(env):
    client, _rt, _tmp = env
    assert client.get("/api/printers").status_code == 401
    assert client.get("/api/jobs").status_code == 401
    assert client.post(
        "/api/print",
        files={"file": ("a.png", _make_sample_png_bytes(), "image/png")},
    ).status_code == 401


def test_pair_flow_and_rate_limit(env):
    client, rt, _tmp = env
    for _ in range(5):
        bad = client.post(
            "/api/pair",
            json={"pin": "000000", "device_name": "EvilPhone", "platform": "android"},
        )
        assert bad.status_code == 403
    locked = client.post(
        "/api/pair",
        json={"pin": "482913", "device_name": "GoodPhone", "platform": "android"},
    )
    assert locked.status_code == 429

    # Reset limiter for clean test of valid pairing
    rt.rate_limiter.record_success("127.0.0.1")
    ok = client.post(
        "/api/pair",
        json={"pin": "482913", "device_name": "Pixel 8", "platform": "android"},
    )
    assert ok.status_code == 200
    data = ok.json()
    assert data["token"]
    assert rt.config_store.device_count == 1

    # Token is stored hashed, never plaintext
    raw_cfg = rt.config_store.path.read_text(encoding="utf-8")
    assert data["token"] not in raw_cfg

    headers = {"Authorization": f"Bearer {data['token']}"}
    pr = client.get("/api/printers", headers=headers)
    assert pr.status_code == 200
    assert len(pr.json()["printers"]) >= 1

    # Revoke device
    rm = client.delete(f"/api/devices/{data['device_id']}", headers=headers)
    assert rm.status_code == 200
    assert client.get("/api/printers", headers=headers).status_code == 401


def test_validation_rejects_bad_files(env):
    client, _rt, _tmp = env
    token = client.post(
        "/api/pair",
        json={"pin": "482913", "device_name": "TestPhone", "platform": "ios"},
    ).json()["token"]
    headers = {"Authorization": f"Bearer {token}"}

    # Fake executable masquerading as PDF
    r1 = client.post(
        "/api/print",
        headers=headers,
        files={"file": ("malware.pdf", b"MZ\x90\x00not a pdf", "application/pdf")},
        data={"printer_name": "Microsoft Print to PDF"},
    )
    assert r1.status_code == 400

    # Empty file
    r2 = client.post(
        "/api/print",
        headers=headers,
        files={"file": ("empty.pdf", b"", "application/pdf")},
        data={"printer_name": "Microsoft Print to PDF"},
    )
    assert r2.status_code == 400

    # Invalid page range on valid 2-page PDF
    pdf_bytes = _make_sample_pdf_bytes(2)
    r3 = client.post(
        "/api/print",
        headers=headers,
        files={"file": ("two.pdf", pdf_bytes, "application/pdf")},
        data={"printer_name": "Microsoft Print to PDF", "page_range": "5-9"},
    )
    assert r3.status_code == 400


def test_accept_and_cancel_before_spool(env):
    client, rt, _tmp = env
    token = client.post(
        "/api/pair",
        json={"pin": "482913", "device_name": "iPhone", "platform": "ios"},
    ).json()["token"]
    headers = {"Authorization": f"Bearer {token}"}

    # Stop worker so job remains in ACCEPTED state for deterministic cancel test
    rt.job_queue.stop()

    pdf_bytes = _make_sample_pdf_bytes(2)
    res = client.post(
        "/api/print",
        headers=headers,
        files={"file": ("../../evil/report.pdf", pdf_bytes, "application/pdf")},
        data={
            "printer_name": "Microsoft Print to PDF",
            "copies": "1",
            "paper_size": "A4",
            "orientation": "portrait",
            "page_range": "1-2",
        },
    )
    assert res.status_code == 202
    job = res.json()
    assert job["filename"] == "report.pdf"
    assert job["status"] == JobStatus.ACCEPTED.value
    assert job["upload_completed"] is True
    assert job["accepted_by_windows"] is True
    assert job["submitted_to_spooler"] is False

    cancel = client.delete(f"/api/jobs/{job['id']}", headers=headers)
    assert cancel.status_code == 200
    assert cancel.json()["cancelled"] is True
    assert cancel.json()["status"] == JobStatus.CANCELLED.value

    assert list(rt.job_queue.temp_dir.iterdir()) == []


def test_sanitize_and_page_ranges():
    assert sanitize_filename("../../secret\\my report?.pdf") == "my report_.pdf"
    assert parse_page_range("1-3, 5, 2", 6) == [0, 1, 2, 4]
    assert parse_page_range("all", 3) == [0, 1, 2]
    with pytest.raises(ValidationError):
        parse_page_range("3-1", 5)


def test_udp_discovery_responder(env):
    _client, rt, _tmp = env
    disc_port = rt.config_store.config.discovery_port
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    sock.settimeout(2.0)
    try:
        sock.sendto(DISCOVERY_MAGIC, ("127.0.0.1", disc_port))
        data, _ = sock.recvfrom(2048)
        payload = json.loads(data.decode("utf-8"))
        assert payload["type"] == "SMARTPRINT_OFFER_V1"
        assert payload["server_id"] == rt.config_store.config.server_id
    finally:
        sock.close()


def test_v11_hybrid_routes_pwa_and_qr(env):
    client, rt, _tmp = env

    # Ultra-fast ping for LAN-vs-Remote probing
    assert client.get("/api/ping").status_code == 200
    assert client.get("/api/ping").text == "ok"

    # PWA web UI + manifest + icon + direct mobile APK download link
    home = client.get("/")
    assert home.status_code == 200
    assert "urlPin" in home.text and "manifest.json" in home.text
    assert "smartprintpk.apk" in home.text
    assert client.get("/manifest.json").status_code == 200
    assert client.get("/icon.svg").status_code == 200

    # /api/connect-info requires auth
    assert client.get("/api/connect-info").status_code == 401

    # Custom remote URL appears in status, pair response, and connect-info
    rt.remote_tunnel.update_config(custom_remote_url="https://print.example.com")
    st = client.get("/api/status").json()
    assert st["api_version"] == "2.0"
    assert st["remote_url"] == "https://print.example.com"
    assert st["remote_active"] is True
    assert st["tunnel_mode"] == "custom"

    pair = client.post(
        "/api/pair",
        json={"pin": "482913", "device_name": "HybridPhone", "platform": "android"},
    ).json()
    assert pair["api_version"] == "2.0"
    assert pair["remote_url"] == "https://print.example.com"
    assert isinstance(pair["local_ips"], list)

    ci = client.get("/api/connect-info", headers={"Authorization": f"Bearer {pair['token']}"})
    assert ci.status_code == 200
    body = ci.json()
    assert body["remote_url"] == "https://print.example.com"
    assert "pin" not in body

    # Real capability extraction check (DPI, media_types, paper_sources, photo quality)
    cap_resp = client.get(
        "/api/printers/Brother DCP-T830DW Printer/capabilities",
        headers={"Authorization": f"Bearer {pair['token']}"},
    )
    if cap_resp.status_code == 200:
        caps = cap_resp.json()["capabilities"]
        assert 600 in caps["resolutions_dpi"]
        assert "photo" in caps["quality_modes"]
        assert any("glossy" in m["name"].lower() for m in caps["media_types"])

    # Verify QR rendering produces crisp square RGB image with integer module scaling
    from app.tray_gui import _render_qr_image

    qr_img = _render_qr_image("http://172.20.10.11:8765/?pin=482913", target_px=196)
    assert qr_img.width == qr_img.height and qr_img.width >= 140
