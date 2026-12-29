# Copyright (c) 2026 DescartC
<#
.SYNOPSIS
    Updates the verifier endpoint for the installed DePinGuard Agent on Windows.

.DESCRIPTION
    Normalizes the provided IP:PORT or URL into a `/heartbeat` endpoint, updates
    `heartbeat_endpoint` in `C:\ProgramData\DePinGuard\config.toml`, and restarts
    the `DePinGuardAgent` Scheduled Task so the change takes effect immediately.

.PARAMETER Endpoint
    Verifier IP/host with port or full URL (e.g., `192.168.1.50:8085` or
    `https://verifier.example.com/heartbeat`).

.EXAMPLE
    .\set-endpoint.ps1 192.168.1.90:8085
#>
param(
    [Parameter(Mandatory = $true, Position = 0)]
    [string]$Endpoint
)

$ErrorActionPreference = "Stop"

# Ensure the script is executed with Administrator privileges.
$isAdmin = ([Security.Principal.WindowsPrincipal] [Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
    [Security.Principal.WindowsBuiltInRole]::Administrator
)
if (-not $isAdmin) {
    Write-Host "[ERROR] Please run PowerShell as Administrator." -ForegroundColor Red
    exit 1
}

$InstallDir = "C:\ProgramData\DePinGuard"
$ConfigFile = Join-Path $InstallDir "config.toml"
$TaskName = "DePinGuardAgent"

# Abort if the agent has not been installed and configured yet.
if (-not (Test-Path $ConfigFile)) {
    Write-Host "[ERROR] Config file not found: $ConfigFile" -ForegroundColor Red
    Write-Host "Run deploy\install-windows.ps1 first."
    exit 1
}

# Normalize raw IP:PORT or URL input into a valid `/heartbeat` endpoint URL.
$val = $Endpoint.Trim()
if (-not ($val.StartsWith("http://") -or $val.StartsWith("https://"))) {
    $val = "http://$val"
}
$val = $val.TrimEnd("/")
if (-not $val.EndsWith("/heartbeat")) {
    $val = "$val/heartbeat"
}

# Replace the existing `heartbeat_endpoint` line or append it if missing.
$content = Get-Content -Path $ConfigFile -Raw
if ($content -match '(?m)^heartbeat_endpoint\s*=.*$') {
    $content = $content -replace '(?m)^heartbeat_endpoint\s*=.*$', "heartbeat_endpoint = `"$val`""
} else {
    $content = $content.TrimEnd() + "`r`nheartbeat_endpoint = `"$val`"`r`n"
}

Set-Content -Path $ConfigFile -Value $content -Encoding UTF8

# Restart the Scheduled Task so the agent reloads the updated configuration.
if (Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue) {
    Stop-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue | Out-Null
    Start-Sleep -Seconds 1
    Start-ScheduledTask -TaskName $TaskName
    Write-Host "Updated endpoint -> $val" -ForegroundColor Green
    Write-Host "Restarted Scheduled Task '$TaskName' successfully." -ForegroundColor Green
} else {
    Write-Host "Updated endpoint -> $val" -ForegroundColor Green
    Write-Host "[WARN] Scheduled Task '$TaskName' not found. Run install-windows.ps1 to register it." -ForegroundColor Yellow
}