<#
.SYNOPSIS
    Endpoint Agent - main entry point. The Scheduled Task runs this file.

.DESCRIPTION
    One run does the following:
      1. Load config + state, set up logging and TLS.
      2. Collect asset inventory (needed for both enrollment and reporting).
      3. Enroll with the server if this machine has no token yet.
      4. Collect all enabled telemetry, build one payload, and send it.
      5. Collect and send any new USB events (delta since last run).
      6. Poll the server for approved commands and execute the whitelisted ones,
         reporting each result back.

    Designed to be safe to run every 15 minutes. Every collector is wrapped so a
    single failure is logged and skipped, never fatal.

.NOTES
    Run as SYSTEM (or an admin) so it can read all status APIs and execute actions.
#>

[CmdletBinding()]
param(
    [string]$ConfigPath
)

# Resolve our own folder so dot-sourcing and config paths work from any caller.
$script:AgentRoot = Split-Path -Parent $MyInvocation.MyCommand.Path

# Load the building blocks.
. (Join-Path $script:AgentRoot 'lib\Common.ps1')
. (Join-Path $script:AgentRoot 'lib\ApiClient.ps1')
. (Join-Path $script:AgentRoot 'lib\OfflineQueue.ps1')
. (Join-Path $script:AgentRoot 'collectors\Collectors.ps1')
. (Join-Path $script:AgentRoot 'actions\Actions.ps1')

try {
    $config = Get-AgentConfig -ConfigPath $ConfigPath
} catch {
    Write-Host "FATAL: $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}

Initialize-AgentLogging -Config $config
Start-RunLog
Write-AgentLog "===== Agent run started (v$($config.agent.version)) ====="

Initialize-Transport -Config $config
$state = Get-AgentState -Config $config

# --- Step 1: asset inventory (always needed) ---------------------------------
$asset = Invoke-Safely -Name 'asset' -Action { Get-AssetInventory }
if (-not $asset) {
    Write-AgentLog "Could not read asset inventory; aborting run." 'ERROR'
    Complete-RunLog | Out-Null
    exit 1
}

# --- Step 2: enroll if necessary ---------------------------------------------
if (-not $state.deviceId -or -not $state.tokenCipher) {
    try {
        $state = Register-Device -Config $config -State $state -AssetInfo $asset
    } catch {
        Write-AgentLog "Enrollment failed: $($_.Exception.Message)" 'ERROR'
        Complete-RunLog | Out-Null
        exit 1
    }
}

$token = Get-DeviceToken -State $state
if (-not $token) {
    Write-AgentLog "No usable device token after enrollment; aborting." 'ERROR'
    Complete-RunLog | Out-Null
    exit 1
}

# --- Step 2b: flush any reports cached while the server was offline -----------
Invoke-Safely -Name 'queueFlush' -Action {
    Invoke-QueueFlush -Config $config -State $state -Token $token
} | Out-Null

# --- Step 3: collect telemetry -----------------------------------------------
$c = $config.collection
$payload = [PSCustomObject]@{
    reported_at   = Get-UtcNowIso
    agent_version = $config.agent.version
    asset         = $asset
    health        = if ($c.health)      { Invoke-Safely 'health'      { Get-HealthMetrics } } else { $null }
    disks         = if ($c.disks)       { Invoke-Safely 'disks'       { Get-DiskInfo } } else { $null }
    event_errors  = if ($c.eventErrors) { Invoke-Safely 'eventErrors' { Get-EventErrors -LookbackHours $c.eventErrorLookbackHours -MaxItems $c.eventErrorMaxItems } } else { $null }
    connectivity  = if ($c.connectivity){ Invoke-Safely 'connectivity'{ Get-Connectivity -InternetHost $config.connectivity.internetPingHost -DnsTestName $config.connectivity.dnsTestName -TimeoutMs $config.connectivity.pingTimeoutMs } } else { $null }
    security      = if ($c.security)    { Invoke-Safely 'security'    { Get-SecurityStatus } } else { $null }
    updates       = if ($c.updates)     { Invoke-Safely 'updates'     { Get-UpdateStatus } } else { $null }
    drivers       = if ($c.drivers)     { Invoke-Safely 'drivers'     { Get-DriverInventory } } else { $null }
    driver_updates = if ($c.driverUpdateCheck) { Invoke-Safely 'driverUpdateCheck' { Get-DriverUpdateCheck } } else { $null }
    usb_snapshot  = if ($c.usb)         { Invoke-Safely 'usbSnapshot' { Get-UsbSnapshot } } else { $null }
}

# Attach the collection-phase execution summary (timings/status) to the report.
$payload | Add-Member -NotePropertyName execution -NotePropertyValue (Get-RunSummary)

# Send the report; if the server is unreachable, cache it for automatic retry.
try {
    Send-Report -Config $config -State $state -Token $token -Payload $payload
} catch {
    Write-AgentLog "Sending report failed: $($_.Exception.Message)" 'ERROR'
    Push-ToQueue -Config $config -Type 'report' -Body $payload
}

# --- Step 4: USB events (delta) ----------------------------------------------
if ($c.usb) {
    $usb = Invoke-Safely 'usbEvents' { Get-UsbEvents -LastRecordId ([int]$state.lastUsbRecordId) }
    if ($usb -and $usb.events.Count -gt 0) {
        try {
            Send-UsbEvents -Config $config -State $state -Token $token -Events $usb.events
        } catch {
            # Cache for later; the events are captured so we still advance the watermark.
            Write-AgentLog "Sending USB events failed: $($_.Exception.Message)" 'ERROR'
            Push-ToQueue -Config $config -Type 'usb' -Body @{ events = $usb.events }
        }
        # Advance the watermark whether sent or queued, so we never re-read them.
        $state.lastUsbRecordId = $usb.lastRecordId
        Save-AgentState -Config $config -State $state
    }
}

# --- Step 5: pull and run approved commands ----------------------------------
if ($config.commands.enabled) {
    try {
        $commands = Get-PendingCommands -Config $config -State $state -Token $token
        foreach ($cmd in $commands) {

            # Defense in depth: only run command types we explicitly allow.
            if ($config.commands.allowed -notcontains $cmd.type) {
                Write-AgentLog "Refusing command '$($cmd.type)' (id=$($cmd.id)) - not in allowed whitelist." 'WARN'
                $result = New-ActionResult -Status 'skipped' -Message 'Command type not allowed by agent policy.'
            } else {
                Write-AgentLog "Executing approved command '$($cmd.type)' (id=$($cmd.id))."
                $cmdStart = Get-Date
                $result   = Invoke-AgentCommand -Command $cmd
                $cmdStatus = if ($result.status -in @('success','failed','skipped')) { $result.status } else { 'success' }
                Add-RunStep -Name "command:$($cmd.type)" -Start $cmdStart -End (Get-Date) `
                            -Status $cmdStatus -ErrorText $(if ($cmdStatus -eq 'failed') { $result.message } else { $null })
            }

            try {
                Send-CommandResult -Config $config -State $state -Token $token -CommandId $cmd.id -Result $result
            } catch {
                Write-AgentLog "Reporting result for command $($cmd.id) failed: $($_.Exception.Message)" 'WARN'
            }
        }
    } catch {
        Write-AgentLog "Command polling failed: $($_.Exception.Message)" 'WARN'
    }
}

Write-AgentLog "===== Agent run finished ====="
Complete-RunLog | Out-Null
exit 0
