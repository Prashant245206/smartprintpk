# smartprintpk Local & Remote REST API Reference (API v2.0)

Base URL (local/hotspot): `http://<laptop-ip>:8765` or `http://smartprintpk.local:8765`  
Base URL (different internet): Tailscale (`http://100.x.y.z:8765`), Cloudflare Tunnel (`https://...`), or custom HTTPS URL  
Discovery Port: `UDP 8766` (`SMARTPRINT_DISCOVER_V1`) + mDNS `_smartprint._tcp.local.`  
Web PWA UI: `GET /` (installable via `GET /manifest.json` + `GET /icon.svg`, supports `?pin=<PIN>[&remote=<url>]` auto-pair)  
Interactive OpenAPI docs: `http://<laptop-ip>:8765/docs` *(with `HTTPBearer` Authorize button)*

## Authentication

All protected endpoints require a paired device token in either header:
- `Authorization: Bearer <token>`
- `X-SmartPrint-Token: <token>`

Tokens are issued by `POST /api/pair` and stored **SHA-256 hashed** on Windows inside `%LOCALAPPDATA%\SmartPrintReceiver\config.json`.

---

## Endpoints

### `GET /api/ping` *(Public)*
Ultra-lightweight `200 OK` (`text/plain`: `"ok"`) health probe for instant mobile hybrid LAN-vs-Remote failover checks.

### `GET /api/status` *(Public)*
Returns lightweight receiver status plus all available connection routes (never leaks PIN or device tokens).

**Response `200 OK`:**
```json
{
  "server_id": "a1b2c3d4e5f60718",
  "server_name": "SmartPrint (LAPTOP-NAME)",
  "version": "1.0.0",
  "api_version": "1.1",
  "online": true,
  "printer_connected": true,
  "selected_printer": "HP LaserJet M1005",
  "pairing_required": true,
  "paired_device_count": 1,
  "active_job_count": 0,
  "uptime_seconds": 42.3,
  "local_ips": ["192.168.137.1"],
  "mdns_host": "smartprint.local",
  "tailscale_ip": "100.64.0.12",
  "remote_url": "https://example.trycloudflare.com",
  "remote_active": true,
  "tunnel_mode": "cloudflared_quick",
  "port": 8765,
  "discovery_port": 8766,
  "accepts_formats": ["pdf", "jpg", "jpeg", "png"]
}
```

### `GET /api/connect-info` *(Auth Required)*
Returns all current LAN, mDNS, Tailscale, and remote HTTPS URLs so the mobile app always refreshes its fallback routes automatically when switching networks.

### QR Code Auto-Pair Format *(Displayed Locally on Windows GUI)*
```text
http(s)://<selected-host>/?pin=<6-digit-pin>[&remote=<url-encoded-remote-url>]
```
- Scanning with any iPhone or Android camera opens the built-in PWA web UI, pairs automatically, and strips `?pin=` from the browser URL bar.
- The Flutter mobile app can parse the same URL to save both the local and remote addresses in one scan.

---

### `POST /api/pair` *(Public, Rate-Limited)*
Exchanges the 6-digit Pairing PIN shown in the Windows tray app for a persistent Bearer token. Rate-limited to 5 failed attempts per 60 seconds (120s lockout per IP).

**Request Body:**
```json
{
  "pin": "482913",
  "device_name": "Pixel 8",
  "platform": "android"
}
```

**Response `200 OK`:**
```json
{
  "device_id": "9f8e7d6c5b4a3210",
  "token": "<256-bit-random-url-safe-token>",
  "server_id": "a1b2c3d4e5f60718",
  "server_name": "SmartPrint (LAPTOP-NAME)",
  "selected_printer": "HP LaserJet M1005"
}
```

**Errors:** `403 Forbidden` (wrong PIN), `429 Too Many Requests` (rate-limited).

---

### `GET /api/printers` *(Auth Required)*
Enumerates all local/connected Windows printers along with real driver capabilities queried from `win32print.DeviceCapabilities`. The mobile app uses this to expose **only settings supported by the actual printer and driver**.

**Response `200 OK`:**
```json
{
  "selected_printer": "HP LaserJet M1005",
  "printers": [
    {
      "name": "HP LaserJet M1005",
      "driver_name": "HP LaserJet M1005",
      "port_name": "USB001",
      "is_default": true,
      "is_preferred_m1005": true,
      "is_connected": true,
      "status_code": 0,
      "status_text": "Ready",
      "capabilities": {
        "paper_sizes": [
          { "name": "A4", "id": 9, "width_mm": 210.0, "height_mm": 297.0 },
          { "name": "A5", "id": 11, "width_mm": 148.0, "height_mm": 210.0 },
          { "name": "Letter", "id": 1, "width_mm": 215.9, "height_mm": 279.4 }
        ],
        "orientations": ["portrait", "landscape"],
        "max_copies": 99,
        "supports_duplex": false,
        "duplex_modes": ["none"],
        "supports_color": false,
        "color_modes": ["monochrome"],
        "resolutions_dpi": [600],
        "quality_modes": ["draft", "normal", "high"],
        "supports_pages_per_sheet": [1, 2, 4],
        "scaling_modes": ["fit", "fill", "actual"],
        "driver_notes": "HP LaserJet M1005 is monochrome single-sided (GDI host-based driver)."
      }
    }
  ]
}
```

---

### `POST /api/printers/select` *(Auth Required)*
Selects the active Windows printer persisted in `config.json`.

**Request Body:** `{ "printer_name": "HP LaserJet M1005" }`

---

### `POST /api/print` *(Auth Required, Multipart Form-Data)*
Streams a print-ready `PDF`, `JPG/JPEG`, or `PNG` file (max 50 MB), validates magic bytes and integrity, enqueues asynchronously, and immediately returns **`202 Accepted`** with a `job_id`.

| Form Field | Type | Default | Description |
| --- | --- | --- | --- |
| `file` | file | *(required)* | Print-ready PDF, JPG, JPEG, or PNG |
| `printer_name` | string | selected printer | Target Windows printer |
| `copies` | int | `1` | 1–99 copies |
| `paper_size` | string | `A4` | `A4`, `A5`, `Letter`, `Legal`, photo sizes, etc. |
| `media_type` | string | driver default | e.g. `Plain Paper`, `Glossy Paper`, `Photographic`, `Heavy 90-120g` |
| `paper_source` | string | auto | e.g. `Auto Select`, `Rear Feed`, `Multipurpose tray`, `Tray 1` |
| `borderless` | bool | `false` | Draws edge-to-edge across physical paper dimensions |
| `margin_mm` | float | `0.0` | Optional extra margin in millimeters (`0–25`) |
| `render_dpi` | int | auto | Optional explicit override (`72–600`) |
| `orientation` | string | `portrait` | `portrait` \| `landscape` |
| `page_range` | string | all pages | e.g. `1-3,5` |
| `color_mode` | string | `monochrome` | `monochrome` \| `color` |
| `quality` | string | `normal` | `draft` (150 DPI) \| `normal` (200 DPI) \| `high` (300 DPI) \| `photo` (up to 600 DPI) |
| `scaling` | string | `fit` | `fit` \| `fill` \| `actual` |
| `duplex` | string | `none` | `none` \| `long_edge` \| `short_edge` |
| `pages_per_sheet` | int | `1` | `1` \| `2` \| `4` (N-up tiling) |

### `GET /api/printers/{printer_name}/capabilities` *(Auth Required)*
Returns real driver capabilities (`paper_sizes`, `media_types`, `paper_sources`, `resolutions_dpi`, `quality_modes`, `supports_color`, `supports_duplex`, `supports_borderless`, `max_copies`) for a single printer.

---

### `GET /api/jobs` *(Auth Required)*
Returns the bounded in-memory queue (up to 100 recent jobs, newest first) and `active_count`.

### `GET /api/jobs/{id}` *(Auth Required)*
Returns detailed lifecycle tracking for a single job, explicitly distinguishing:
- `upload_completed` (`true` once upload finished & passed validation)
- `accepted_by_windows` (`true` once queued on Windows)
- `submitted_to_spooler` (`true` once GDI `StartDoc`/`EndDoc` completed)
- `physical_completion_verified` (`false` for USB GDI printers where Windows cannot verify physical paper exit; `verification_level` reports `spooler_accepted`, `spooler_cleared`, or `driver_completed`)

### `DELETE /api/jobs/{id}` *(Auth Required)*
Cancels a queued job immediately (and deletes its temp file), or cancels an active Windows Print Spooler job via `win32print.SetJob(..., JOB_CONTROL_CANCEL)`.

---

### `GET /api/devices` & `DELETE /api/devices/{device_id}` *(Auth Required)*
Lists or revokes paired mobile devices.

---

## UDP Auto-Discovery Protocol

Send raw UDP packet `SMARTPRINT_DISCOVER_V1` to `255.255.255.255:8766` (or subnet broadcast / `192.168.137.1:8766`). The receiver replies directly with JSON:
```json
{
  "type": "SMARTPRINT_OFFER_V1",
  "version": "1.0.0",
  "server_id": "a1b2c3d4e5f60718",
  "server_name": "SmartPrint (LAPTOP-NAME)",
  "port": 8765,
  "local_ips": ["192.168.137.1"],
  "selected_printer": "HP LaserJet M1005",
  "printer_connected": true,
  "pairing_required": true
}
```
