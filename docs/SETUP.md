# SmartPrint Setup & Deployment Guide

## 1. Windows 10 Laptop + HP LaserJet M1005 Setup

1. Connect the **HP LaserJet M1005** via USB and verify it appears under *Windows Settings → Devices → Printers & scanners* as **Ready**.
2. Install the official HP LaserJet M1005 Full Feature / Plug-and-Play GDI driver if Windows hasn't already.
3. Run the Firewall helper once (in **Administrator PowerShell**) so mobile devices can reach ports **TCP 8765** and **UDP 8766**:
   ```powershell
   cd windows_receiver\scripts
   .\setup_firewall.ps1
   ```
4. Launch the standalone receiver:
   - Double-click `windows_receiver\dist\SmartPrintReceiver\SmartPrintReceiver.exe`
   - *Or run from source:*
     ```powershell
     cd windows_receiver
     pip install -r requirements.txt
     python run_receiver.py
     ```
5. The receiver auto-detects and prioritizes **HP LaserJet M1005** whenever it is installed. Note the **Local IP:Port** and 6-digit **Pairing PIN** shown in the compact status window (closing hides it to the system tray).

---

## 2. Routerless Network Modes (No Internet Required)

### Option A: Windows 10 Mobile Hotspot *(Recommended)*
1. On the laptop, open **Settings → Network & Internet → Mobile hotspot** and toggle **ON**.
2. Connect your Android or iPhone to the laptop's hotspot Wi-Fi.
3. In SmartPrint Mobile → **Connect**, tap **Auto-Discover** — or enter `192.168.137.1:8765` and the 6-digit **Pairing PIN**.

### Option B: Android USB Tethering
1. Connect your Android phone to the Windows 10 laptop with a USB cable.
2. Enable **USB tethering** in Android Settings.
3. Check the IP shown in SmartPrint Windows Receiver (click to copy) or tap **Auto-Discover** in SmartPrint Mobile.

### Option C: Local Wi-Fi / LAN
- Connect both laptop and phone to the same Wi-Fi network (ensure router AP/Client isolation is disabled).
- Auto-discovery works via UDP broadcast (`8766`) and mDNS (`_smartprint._tcp.local.`).

---

## 3. Remote Internet Printing (Different Networks: 4G/5G / Office Wi-Fi)

The Windows Receiver supports all 3 remote modes out of the box without modifying source code:

1. **Tailscale *(Recommended — free, encrypted, zero config)*:** Install Tailscale on Windows 10 + phone using the same account. `SmartPrintReceiver.exe` **auto-detects** the Tailscale `100.x.y.z` IP immediately and switches the Remote badge green. Select `tailscale` in the QR dropdown to scan/pair from any network.
2. **Cloudflare Tunnel (`cloudflared`):** Install `cloudflared` on Windows, then click **Tunnel** inside the SmartPrint Receiver window. It launches an encrypted `https://*.trycloudflare.com` tunnel automatically (or set `cloudflare_tunnel_token` in `config.json` for a permanent named tunnel).
3. **Custom Remote URL:** Click **Set URL** inside the Windows window to paste any permanent HTTPS tunnel/Tailscale Funnel/ngrok/reverse proxy URL.

*Hybrid routing:* Keep both the local URL (`smartprint.local:8765` / LAN IP) and the remote URL saved on mobile — local is used first (offline, fastest), and remote takes over automatically when away from home.

---

## 4. Building the Windows Receiver Executable

```powershell
cd windows_receiver\scripts
.\build_exe.ps1
```
Output: `windows_receiver\dist\SmartPrintReceiver\SmartPrintReceiver.exe`  
*(Pass `-OneFile` if you prefer a single-file binary; `--onedir` is default because it starts much faster without temp archive extraction.)*

---

## 4. Building SmartPrint Mobile (Android APK & iOS)

### Android APK (Local)
1. Install [Flutter SDK](https://docs.flutter.dev/get-started/install/windows) and Android SDK / Command-line Tools.
2. Run:
   ```powershell
   cd smartprint_mobile\scripts
   .\build_android_apk.ps1
   ```
3. Output APK: `smartprint_mobile\build\app\outputs\flutter-apk\app-release.apk`.

### Android APK & Unsigned iOS Build (GitHub Actions — Zero Local SDK Needed)
- Push this repo to GitHub and trigger `.github/workflows/build_mobile.yml` under **Actions**.
- Download the ready-to-install `smartprint-android-apk` and `smartprint-ios-runner` artifacts directly.

### iOS Project (Signing & Archive on macOS)
1. Copy `smartprint_mobile/` to a Mac with Xcode & Flutter installed.
2. Run:
   ```bash
   cd smartprint_mobile
   bash scripts/build_ios.sh
   ```
3. Open `ios/Runner.xcworkspace` in Xcode → **Signing & Capabilities** → select your Apple Developer Team → run on iPhone or Archive.
4. `Info.plist` already includes `NSLocalNetworkUsageDescription`, `NSBonjourServices` (`_smartprint._tcp`), `NSAllowsLocalNetworking`, Camera, Photo Library, and PDF/Image Document Types.
