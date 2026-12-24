# Builds smartprintpk Windows Print Server executable with custom icon.
# --onefile (default) creates a single portable dist\smartprintpk.exe with no _internal folder.

param(
    [switch]$OneDir
)

$ErrorActionPreference = "Stop"
$Root = Split-Path -Parent $PSScriptRoot
Push-Location $Root

try {
    $Mode = if ($OneDir) { "--onedir" } else { "--onefile" }
    $IconPath = Join-Path $Root "assets\smartprintpk.ico"
    $AssetsDir = Join-Path $Root "assets"

    Write-Host "Building smartprintpk ($Mode)..." -ForegroundColor Cyan

    $ArgsList = @(
        "--noconfirm",
        "--clean",
        $Mode,
        "--windowed",
        "--noupx",
        "--name", "smartprintpk",
        "--icon", $IconPath,
        "--add-data", "$AssetsDir;assets",
        "--hidden-import", "uvicorn.logging",
        "--hidden-import", "uvicorn.loops.auto",
        "--hidden-import", "uvicorn.protocols.http.h11_impl",
        "--hidden-import", "uvicorn.lifespan.on",
        "--hidden-import", "pystray._win32",
        "--hidden-import", "qrcode",
        "--hidden-import", "PIL.ImageTk",
        "--hidden-import", "zeroconf._utils.ipaddress",
        "--hidden-import", "zeroconf._handlers.answers",
        "--hidden-import", "win32print",
        "--hidden-import", "win32ui",
        "--hidden-import", "win32gui",
        "--hidden-import", "win32con",
        "--collect-binaries", "pypdfium2",
        "--collect-data", "pypdfium2",
        "--exclude-module", "matplotlib",
        "--exclude-module", "numpy",
        "--exclude-module", "pandas",
        "--exclude-module", "scipy",
        "--exclude-module", "cv2",
        "--exclude-module", "PySide6",
        "--exclude-module", "shiboken6",
        "--exclude-module", "IPython",
        "--exclude-module", "jupyter",
        "--exclude-module", "tkinter.test",
        "--exclude-module", "pytest",
        "run_receiver.py"
    )

    pyinstaller @ArgsList

    if ($LASTEXITCODE -ne 0) {
        throw "PyInstaller failed with exit code $LASTEXITCODE"
    }

    if ($OneDir) {
        Write-Host "Built: $Root\dist\smartprintpk\smartprintpk.exe" -ForegroundColor Green
    } else {
        Write-Host "Built: $Root\dist\smartprintpk.exe" -ForegroundColor Green
    }
} finally {
    Pop-Location
}
