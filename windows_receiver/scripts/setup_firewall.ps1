# Adds minimal Windows Firewall rules on Private/LAN profiles for SmartPrint Receiver.
# Run in an elevated (Administrator) PowerShell window.

param(
    [int]$HttpPort = 8765,
    [int]$DiscoveryPort = 8766
)

$ErrorActionPreference = "Stop"

Write-Host "Configuring Windows Firewall rules for SmartPrint Receiver..." -ForegroundColor Cyan

# Remove existing rules if present
Get-NetFirewallRule -DisplayName "SmartPrint Receiver (TCP $HttpPort)" -ErrorAction SilentlyContinue | Remove-NetFirewallRule
Get-NetFirewallRule -DisplayName "SmartPrint Discovery (UDP $DiscoveryPort)" -ErrorAction SilentlyContinue | Remove-NetFirewallRule

New-NetFirewallRule `
    -DisplayName "SmartPrint Receiver (TCP $HttpPort)" `
    -Direction Inbound `
    -Action Allow `
    -Protocol TCP `
    -LocalPort $HttpPort `
    -Profile Private,Domain,Public `
    -Description "Allows SmartPrint Mobile devices on local Wi-Fi/Hotspot to submit print jobs." | Out-Null

New-NetFirewallRule `
    -DisplayName "SmartPrint Discovery (UDP $DiscoveryPort)" `
    -Direction Inbound `
    -Action Allow `
    -Protocol UDP `
    -LocalPort $DiscoveryPort `
    -Profile Private,Domain,Public `
    -Description "Allows SmartPrint Mobile auto-discovery on local Wi-Fi/Hotspot." | Out-Null

Write-Host "Firewall rules added for TCP $HttpPort and UDP $DiscoveryPort (Private/Domain/Public)." -ForegroundColor Green
Write-Host "Note: If using Windows 10 Mobile Hotspot, ensure the hotspot profile is allowed." -ForegroundColor Yellow
