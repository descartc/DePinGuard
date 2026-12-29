# Copyright (c) 2026 DescartC
<#
.SYNOPSIS
    Installs and registers the DePinGuard Agent as a background Windows Scheduled Task.

.DESCRIPTION
    Copies (or builds if missing) `depinguard-agent.exe` into `C:\ProgramData\DePinGuard`,
    creates or updates `config.toml` with the target verifier endpoint, installs the
    `set-endpoint.ps1` helper script, and configures a persistent Scheduled Task running
    under the `SYSTEM` account at startup.

.PARAMETER Endpoint
    Optional verifier IP/host or full URL (e.g., `192.168.1.50:8085` or
    `https://verifier.example.com/heartbeat`). If omitted, the script prompts interactively.
#>
param(
    [string]$Endpoint = ""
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
$TaskName = "DePinGuardAgent"
$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$ProjectRoot = Split-Path -Parent $ScriptDir
$BinSrc = Join-Path $ProjectRoot "target\release\depinguard-agent.exe"
$BinDst = Join-Path $InstallDir "depinguard-agent.exe"
$ConfigFile = Join-Path $InstallDir "config.toml"
$HelperSrc = Join-Path $ScriptDir "set-endpoint.ps1"
$HelperDst = Join-Path $InstallDir "set-endpoint.ps1"

# Normalizes a raw IP:PORT or URL input into a valid `/heartbeat` endpoint URL.
function Normalize-Endpoint {
    param([string]$InputVal)
    $val = $InputVal.Trim()
    if ([string]::IsNullOrWhiteSpace($val)) {
        return "http://127.0.0.1:8085/heartbeat"
    }
    if (-not ($val.StartsWith("http://") -or $val.StartsWith("https://"))) {
        $val = "http://$val"
    }
    $val = $val.TrimEnd("/")
    if (-not $val.EndsWith("/heartbeat")) {
        $val = "$val/heartbeat"
    }
    return $val
}

# 1. Read the verifier endpoint from the parameter or prompt the user interactively.
$EndpointInput = $Endpoint
if ([string]::IsNullOrWhiteSpace($EndpointInput)) {
    $prompt = Read-Host "Verifier IP/URL [http://127.0.0.1:8085/heartbeat]"
    $EndpointInput = $prompt
}
$FinalEndpoint = Normalize-Endpoint -InputVal $EndpointInput

# 2. Verify the release binary exists, or build it from source with Cargo if available.
Write-Host "[1/4] Preparing binary..." -ForegroundColor Cyan
if (-not (Test-Path $BinSrc)) {
    if (Get-Command cargo -ErrorAction SilentlyContinue) {
        Write-Host "Release binary not found. Building depinguard-agent..." -ForegroundColor Yellow
        Push-Location $ProjectRoot
        try {
            cargo build --release -p depinguard-agent
            if ($LASTEXITCODE -ne 0) {
                throw "cargo build failed."
            }
        } finally {
            Pop-Location
        }
    } else {
        Write-Host "[ERROR] Neither $BinSrc nor cargo was found." -ForegroundColor Red
        exit 1
    }
}

# 3. Install binaries, helper scripts, and configuration under C:\ProgramData\DePinGuard.
Write-Host "[2/4] Installing to $InstallDir..." -ForegroundColor Cyan
New-Item -ItemType Directory -Force -Path $InstallDir | Out-Null

# Stop any running instance first so the executable file is not locked during replacement.
if (Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue) {
    Stop-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue | Out-Null
    Start-Sleep -Seconds 1
}

Copy-Item -Path $BinSrc -Destination $BinDst -Force

if (Test-Path $HelperSrc) {
    Copy-Item -Path $HelperSrc -Destination $HelperDst -Force
}

if (-not (Test-Path $ConfigFile)) {
    $defaultConfig = @"
node_id = "depin-node-01"
interval_secs = 30
cpu_alert_threshold = 90.0
ram_alert_threshold = 90.0
webhook_url = ""
heartbeat_endpoint = "$FinalEndpoint"
watch_processes = []
watch_docker_containers = []
"@
    Set-Content -Path $ConfigFile -Value $defaultConfig -Encoding UTF8
    Write-Host "Created $ConfigFile with endpoint: $FinalEndpoint"
} else {
    if (-not [string]::IsNullOrWhiteSpace($EndpointInput)) {
        $content = Get-Content -Path $ConfigFile -Raw
        if ($content -match '(?m)^heartbeat_endpoint\s*=.*$') {
            $content = $content -replace '(?m)^heartbeat_endpoint\s*=.*$', "heartbeat_endpoint = `"$FinalEndpoint`""
        } else {
            $content = $content.TrimEnd() + "`r`nheartbeat_endpoint = `"$FinalEndpoint`"`r`n"
        }
        Set-Content -Path $ConfigFile -Value $content -Encoding UTF8
        Write-Host "Updated heartbeat_endpoint in $ConfigFile -> $FinalEndpoint"
    } else {
        Write-Host "Existing $ConfigFile preserved."
    }
}

# 4. Register the Scheduled Task to run automatically at boot with unlimited runtime and retries.
Write-Host "[3/4] Registering Scheduled Task '$TaskName'..." -ForegroundColor Cyan
$action = New-ScheduledTaskAction -Execute $BinDst -WorkingDirectory $InstallDir
$trigger = New-ScheduledTaskTrigger -AtStartup
$principal = New-ScheduledTaskPrincipal -UserId "SYSTEM" -LogonType ServiceAccount -RunLevel Highest
$settings = New-ScheduledTaskSettingsSet `
    -AllowStartIfOnBatteries `
    -DontStopIfGoingOnBatteries `
    -StartWhenAvailable `
    -RestartCount 999 `
    -RestartInterval (New-TimeSpan -Minutes 1) `
    -ExecutionTimeLimit ([TimeSpan]::Zero)

Register-ScheduledTask `
    -TaskName $TaskName `
    -Action $action `
    -Trigger $trigger `
    -Principal $principal `
    -Settings $settings `
    -Force | Out-Null

# 5. Start the Scheduled Task immediately.
Write-Host "[4/4] Starting $TaskName..." -ForegroundColor Cyan
Start-ScheduledTask -TaskName $TaskName

Write-Host ""
Write-Host "DePinGuard Agent installed and running in background!" -ForegroundColor Green
Write-Host "  Config    : $ConfigFile"
Write-Host "  Endpoint  : $FinalEndpoint"
Write-Host "  Change IP : `"$HelperDst`" -Endpoint <IP:PORT>"
Write-Host "  Status    : Get-ScheduledTask -TaskName $TaskName"
Write-Host "  Stop      : Stop-ScheduledTask -TaskName $TaskName"