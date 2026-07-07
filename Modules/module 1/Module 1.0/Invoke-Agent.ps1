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
. (Join-Path $script:AgentRoot 'collectors\Collectors.ps1')
. (Join-Path $script:AgentRoot 'actions\Actions.ps1')

try {
    $config = Get-AgentConfig -ConfigPath $ConfigPath
} catch {
    Write-Host "FATAL: $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}

Initialize-AgentLogging -Config $config
Write-AgentLog "===== Agent run started (v$($config.agent.version)) ====="

Initialize-Transport -Config $config
$state = Get-AgentState -Config $config

# --- Step 1: asset inventory (always needed) ---------------------------------
$asset = Invoke-Safely -Name 'asset' -Action { Get-AssetInventory }
if (-not $asset) {
    Write-AgentLog "Could not read asset inventory; aborting run." 'ERROR'
    exit 1
}

# --- Step 2: enroll if necessary ---------------------------------------------
if (-not $state.deviceId -or -not $state.tokenCipher) {
    try {
        $state = Register-Device -Config $config -State $state -AssetInfo $asset
    } catch {
        Write-AgentLog "Enrollment failed: $($_.Exception.Message)" 'ERROR'
        exit 1
    }
}

$token = Get-DeviceToken -State $state
if (-not $token) {
    Write-AgentLog "No usable device token after enrollment; aborting." 'ERROR'
    exit 1
}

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
    usb_snapshot  = if ($c.usb)         { Invoke-Safely 'usbSnapshot' { Get-UsbSnapshot } } else { $null }
}

try {
    Send-Report -Config $config -State $state -Token $token -Payload $payload
} catch {
    Write-AgentLog "Sending report failed: $($_.Exception.Message)" 'ERROR'
}

# --- Step 4: USB events (delta) ----------------------------------------------
if ($c.usb) {
    $usb = Invoke-Safely 'usbEvents' { Get-UsbEvents -LastRecordId ([int]$state.lastUsbRecordId) }
    if ($usb -and $usb.events.Count -gt 0) {
        try {
            Send-UsbEvents -Config $config -State $state -Token $token -Events $usb.events
            $state.lastUsbRecordId = $usb.lastRecordId
            Save-AgentState -Config $config -State $state
        } catch {
            Write-AgentLog "Sending USB events failed: $($_.Exception.Message)" 'ERROR'
        }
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
                $result = Invoke-AgentCommand -Command $cmd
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
exit 0
