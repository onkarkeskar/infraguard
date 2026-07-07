<#
.SYNOPSIS
    Installs the Endpoint Agent on this machine: enables the USB event log and
    registers a Scheduled Task that runs the agent as SYSTEM every 15 minutes.

    Run ONCE per machine from an elevated PowerShell prompt, or push via GPO /
    your deployment tool (that comes in the deployment module).

.EXAMPLE
    # From the agent folder, elevated:
    .\Register-AgentTask.ps1

.NOTES
    Requires administrator rights. Adjust $IntervalMinutes if desired.
#>

[CmdletBinding()]
param(
    [int]$IntervalMinutes = 15,
    [string]$TaskName = 'EndpointAgent'
)

$ErrorActionPreference = 'Stop'

# Must be elevated.
$isAdmin = ([Security.Principal.WindowsPrincipal] `
            [Security.Principal.WindowsIdentity]::GetCurrent()
           ).IsInRole([Security.Principal.WindowsBuiltinRole]::Administrator)
if (-not $isAdmin) {
    Write-Host "Please run this script from an ELEVATED PowerShell prompt (Run as administrator)." -ForegroundColor Red
    exit 1
}

$agentRoot  = Split-Path -Parent $MyInvocation.MyCommand.Path
$entryPoint = Join-Path $agentRoot 'Invoke-Agent.ps1'
if (-not (Test-Path $entryPoint)) {
    Write-Host "Cannot find Invoke-Agent.ps1 next to this script." -ForegroundColor Red
    exit 1
}

# 1) Enable the USB device tracking event log (off by default).
Write-Host "Enabling USB device event log..."
try {
    & wevtutil.exe sl "Microsoft-Windows-DriverFrameworks-UserMode/Operational" /e:true | Out-Null
    Write-Host "  USB event log enabled." -ForegroundColor Green
} catch {
    Write-Host "  Could not enable USB event log: $($_.Exception.Message)" -ForegroundColor Yellow
    Write-Host "  The agent will still report live USB snapshots." -ForegroundColor Yellow
}

# 2) Register the Scheduled Task to run the agent as SYSTEM.
Write-Host "Registering Scheduled Task '$TaskName'..."

$action = New-ScheduledTaskAction -Execute 'powershell.exe' `
    -Argument "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$entryPoint`""

# Repeat every N minutes, indefinitely, starting at the next minute.
$trigger = New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(1) `
    -RepetitionInterval (New-TimeSpan -Minutes $IntervalMinutes)

# Run as SYSTEM, highest privileges, whether or not a user is logged on.
$principal = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest

$settings = New-ScheduledTaskSettingsSet -StartWhenAvailable `
    -DontStopOnIdleEnd -ExecutionTimeLimit (New-TimeSpan -Minutes 10) `
    -MultipleInstances IgnoreNew

# Replace any existing task of the same name.
if (Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue) {
    Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false
}

Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger `
    -Principal $principal -Settings $settings `
    -Description "Internal Endpoint Health & USB Audit agent." | Out-Null

Write-Host "  Task registered to run every $IntervalMinutes minute(s) as SYSTEM." -ForegroundColor Green
Write-Host ""
Write-Host "Done. To run once now for testing:" -ForegroundColor Cyan
Write-Host "  Start-ScheduledTask -TaskName $TaskName" -ForegroundColor Cyan
Write-Host "Logs: <dataDir>\logs (see agent-config.json)." -ForegroundColor Cyan
