# Builds the SmartPrint Android APK (requires Flutter SDK + Android SDK installed).

$ErrorActionPreference = "Stop"
$Root = Split-Path -Parent $PSScriptRoot
Push-Location $Root

try {
    if (-not (Get-Command flutter -ErrorAction SilentlyContinue)) {
        throw "Flutter SDK not found in PATH. Install Flutter first (https://docs.flutter.dev/get-started/install/windows) or run the GitHub Actions workflow .github/workflows/build_mobile.yml."
    }

    flutter pub get
    flutter analyze
    flutter test
    flutter build apk --release

    Write-Host "APK built at: $Root\build\app\outputs\flutter-apk\app-release.apk" -ForegroundColor Green
} finally {
    Pop-Location
}
