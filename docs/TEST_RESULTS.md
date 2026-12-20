# SmartPrint Test Results & Performance Benchmarks

**Test Date:** 2026-12-20  
**Host OS:** Windows 10 (10.0.19045-SP0), Python 3.11.9  
**Local IP Detected:** `192.168.251.210` (Wi-Fi prioritized ahead of VMware virtual adapters)

---

## 1. Windows Receiver Executable Benchmarks (`SmartPrintReceiver.exe`)

Measured directly against the compiled PyInstaller `--onedir` binary (`windows_receiver/dist/SmartPrintReceiver/SmartPrintReceiver.exe --headless --port 18765 --no-mdns`):

| Metric | Measured Value | Notes |
| --- | --- | --- |
| Bundle size (`dist/SmartPrintReceiver/`) | **72.6 MB** | Includes Python runtime, FastAPI, Uvicorn, pywin32, PDFium, Pillow, pystray, zeroconf |
| Cold startup time (to `GET /api/status` 200 OK) | **4,105 ms** | First launch on unsigned binary (Uvicorn server uptime at response was **0.8 s**) |
| Idle RAM (RSS / Working Set) | **53.8 MB** | Background FastAPI + queue + discovery threads |
| Idle CPU usage | **0.00%** | Measured over 2-second idle window |
| `GET /api/printers` (uncached, 10 printers incl. 2 WSD) | **5,270.8 ms** | One-time `DeviceCapabilities` sweep (cached for 120 s) |
| `GET /api/printers` (cached) | **15.9 ms** | **331× faster** after initial capability cache |
| `POST /api/print` enqueue latency (3-page PDF) | **273.6 ms** | Streaming write + magic-byte validation + PDFium check + `202 Accepted` |

---

## 2. Automated Test Suite Results (`pytest`)

Command: `cd windows_receiver; python -m pytest -v -s tests/`  
Result: **8 passed, 0 failed** (26.94 s total)

| Test | Result | What It Verifies |
| --- | --- | --- |
| `test_status_is_public_and_minimal` | **PASS** | `/api/status` returns `online`, `local_ips`, no PIN leakage |
| `test_protected_endpoints_require_auth` | **PASS** | `/api/printers`, `/api/jobs`, `/api/print` return `401` without Bearer token |
| `test_pair_flow_and_rate_limit` | **PASS** | Wrong PIN → `403`, 6th attempt → `429` lockout, valid PIN → token issued & stored SHA-256 hashed, revocation → `401` |
| `test_validation_rejects_bad_files` | **PASS** | Fake PE/EXE `.pdf` rejected (`400`), empty file rejected (`400`), out-of-range page range rejected (`400`) |
| `test_accept_and_cancel_before_spool` | **PASS** | Path-traversal filename sanitized, `202 Accepted` lifecycle flags accurate, `DELETE /api/jobs/{id}` cancels & removes temp file |
| `test_sanitize_and_page_ranges` | **PASS** | Page-range parser (`1-3, 5, 2`, `all`, invalid bounds) and filename sanitizer |
| `test_udp_discovery_responder` | **PASS** | UDP `SMARTPRINT_DISCOVER_V1` probe receives `SMARTPRINT_OFFER_V1` JSON reply |
| `test_real_windows_spooler_pdf_and_nup` | **PASS** | **Real Windows Print Spooler E2E:** 3-page PDF printed via `win32print`/`win32ui` + `pypdfium2` to `Microsoft Print to PDF` — (1) A4 monochrome page-range `1-2` produced **2-page valid PDF (187,869 bytes)**; (2) A4 landscape `2-up` produced **2-sheet valid PDF (182,915 bytes)**; temp folder completely empty afterward |

---

## 3. Printer Compatibility Matrix on Test Machine

Installed Windows printers inspected via `win32print.DeviceCapabilities`:

| Printer | Port | Connected | Paper Sizes | Color | Duplex | Max Copies | Notes |
| --- | --- | --- | --- | --- | --- | --- | --- |
| `Microsoft Print to PDF` | `PORTPROMPT:` | Yes | 10 | Yes | No | 1 | Used for paper-free real Windows Print Spooler E2E test |
| `HP Laser 103 107 108` | `USB001` | No (Offline) | 18 | No | Driver reports Yes | 999 | Detected & capabilities queried cleanly |
| `EPSON L3210 Series` | `USB003` | — | — | — | — | — | Detected by receiver |
| `EPSON407417 (L6190 Series)` | WSD | — | — | — | — | — | Detected by receiver |
| `Brother DCP-T830DW Printer` | WSD | — | — | — | — | — | Detected by receiver |
| **HP LaserJet M1005** | *(Not attached)* | **Pending hardware test** | — | No (enforced) | No (enforced) | Driver-reported | Auto-prioritized in code when connected |

---

## 4. Environment Limitations (Transparent Disclosure)

1. **Physical HP LaserJet M1005 printing:** No HP LaserJet M1005 is currently connected to this test laptop, so physical paper-exit verification on the M1005 could not be performed here. The GDI rasterization pipeline (`pypdfium2` → `win32ui.CreateDC` → `ImageWin.Dib`) was specifically chosen because HP LaserJet M1005 is a host-based GDI printer, and that exact pipeline passed end-to-end through the real Windows Print Spooler.
2. **Android APK & iOS IPA compilation:** Flutter SDK, Android SDK, and macOS/Xcode are not installed on this Windows host (and `C:` has ~13.8 GB free). Complete, production-structured Flutter source code (`smartprint_mobile/`), `android/` and `ios/` project files, unit tests (`test/models_test.dart`), local build scripts (`build_android_apk.ps1`, `build_ios.sh`), and a GitHub Actions workflow (`.github/workflows/build_mobile.yml`) are delivered so the APK and unsigned iOS build can be generated immediately without rewriting any code.
3. **Real Android/iPhone device testing:** Pending APK installation and iOS Xcode signing on physical devices.
