# SmartPrint — Lightweight Windows Print Server + Advanced Mobile Printing App

Wireless printing ecosystem engineered specifically for USB host-based printers like the **HP LaserJet M1005** on Windows 10 — zero cloud, zero router required, ultra-lightweight Windows receiver, and feature-rich Flutter mobile app for Android & iOS.

## Architecture

| Component | Location | Role |
| --- | --- | --- |
| **SmartPrint Windows Receiver** | `windows_receiver/` | Minimal tray + FastAPI server + `pywin32` GDI PDF/Image spooler engine + UDP/mDNS discovery |
| **SmartPrint Mobile** | `smartprint_mobile/` | Full cross-platform Flutter app (Android + iOS): document manager, on-device PDF & image tools, dynamic driver-aware print settings, print queue, auto-discovery & PIN pairing |
| **CI Build Pipeline** | `.github/workflows/build_mobile.yml` | Builds Android APK (`ubuntu-latest`) and unsigned iOS runner (`macos-latest`) |
| **Documentation** | `docs/` | [API.md](docs/API.md), [SETUP.md](docs/SETUP.md), [TEST_RESULTS.md](docs/TEST_RESULTS.md) |

## Why GDI Rasterization (`pypdfium2` + `win32ui`)?
The **HP LaserJet M1005** is a host-based GDI printer and does **not** natively parse raw PDF or PostScript bytes. Rendering pages directly onto the Windows Printer Device Context (`win32ui.CreateDC`) guarantees 100% silent printing with exact support for copies, paper sizes, orientation, monochrome/color, quality, scaling (`fit`/`fill`/`actual`), and N-up (`1`/`2`/`4` pages per sheet) — without Adobe Reader, Foxit, or SumatraPDF.

## Quick Start

1. Run `windows_receiver\scripts\setup_firewall.ps1` as Administrator (one-time).
2. Start `windows_receiver\dist\SmartPrintReceiver\SmartPrintReceiver.exe` (or `python windows_receiver\run_receiver.py`).
3. Turn on **Windows 10 Mobile Hotspot** (or connect phone & laptop to the same Wi-Fi / USB tether).
4. Open **SmartPrint Mobile** → **Connect** → tap **Auto-Discover**, enter the 6-digit PIN from the Windows tray, and print.
