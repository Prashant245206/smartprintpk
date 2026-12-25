# Completely stops and uninstalls smartprintpk from this Windows laptop.
$ErrorActionPreference = "SilentlyContinue"

Write-Host "Stopping smartprintpk..." -ForegroundColor Cyan
Stop-Process -Name "smartprintpk" -Force
Start-Sleep -Milliseconds 500

# Remove auto-start entries
Remove-ItemProperty -Path "HKCU:\Software\Microsoft\Windows\CurrentVersion\Run" -Name "smartprintpk"
schtasks /Delete /TN "smartprintpk_AutoStart" /F | Out-Null

# Remove shortcuts
Remove-Item "$HOME\Desktop\smartprintpk.lnk" -Force
Remove-Item "$env:APPDATA\Microsoft\Windows\Start Menu\Programs\smartprintpk.lnk" -Force

# Remove installed executable & local app data
Remove-Item "$env:LOCALAPPDATA\Programs\smartprintpk" -Recurse -Force
Remove-Item "$env:LOCALAPPDATA\smartprintpk" -Recurse -Force

Write-Host "smartprintpk stopped and completely uninstalled." -ForegroundColor Green
