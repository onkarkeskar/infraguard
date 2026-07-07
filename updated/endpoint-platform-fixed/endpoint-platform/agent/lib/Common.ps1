<#
.SYNOPSIS
    Common helper functions for the Endpoint Agent.
    Handles: configuration loading, logging, and the encrypted state store
    (where the per-device token and small bits of state are kept safely).

    Nothing in here talks to the network - that is ApiClient.ps1.
    Load this file first with dot-sourcing:  . .\lib\Common.ps1
#>

# ------------------------------------------------------------------
# Configuration
# ------------------------------------------------------------------

function Get-AgentConfig {
    <#
      Reads agent-config.json (next to the agent files) and returns it as an object.
      We resolve the path relative to the script root so it works no matter where
      the Scheduled Task is launched from.
    #>
    param(
        [string]$ConfigPath
    )

    if (-not $ConfigPath) {
        $ConfigPath = Join-Path $script:AgentRoot 'agent-config.json'
    }
    if (-not (Test-Path $ConfigPath)) {
        throw "Config file not found at: $ConfigPath"
    }

    $raw = Get-Content -Path $ConfigPath -Raw -Encoding UTF8
    return ($raw | ConvertFrom-Json)
}

# ------------------------------------------------------------------
# Logging
# ------------------------------------------------------------------

function Initialize-AgentLogging {
    <#
      Sets up a daily log file under <dataDir>\logs and trims old logs.
      Call once at the start of a run.
    #>
    param(
        [Parameter(Mandatory)] $Config
    )

    # Remember the data dir so other modules (e.g. Actions) can find it.
    $script:AgentDataDir = $Config.agent.dataDir

    $logDir = Join-Path $Config.agent.dataDir 'logs'
    if (-not (Test-Path $logDir)) {
        New-Item -ItemType Directory -Path $logDir -Force | Out-Null
    }
    # Per-run structured execution records live under logs\runs.
    $script:RunLogDir = Join-Path $logDir 'runs'
    if (-not (Test-Path $script:RunLogDir)) {
        New-Item -ItemType Directory -Path $script:RunLogDir -Force | Out-Null
    }

    $script:AgentLogFile = Join-Path $logDir ("agent-{0}.log" -f (Get-Date -Format 'yyyy-MM-dd'))

    # Trim plain logs and run records older than the retention window.
    $cutoff = (Get-Date).AddDays(-1 * [int]$Config.agent.logRetentionDays)
    Get-ChildItem -Path $logDir -Filter 'agent-*.log' -ErrorAction SilentlyContinue |
        Where-Object { $_.LastWriteTime -lt $cutoff } |
        Remove-Item -Force -ErrorAction SilentlyContinue
    Get-ChildItem -Path $script:RunLogDir -Filter 'run-*.json' -ErrorAction SilentlyContinue |
        Where-Object { $_.LastWriteTime -lt $cutoff } |
        Remove-Item -Force -ErrorAction SilentlyContinue
}

function Write-AgentLog {
    <#
      Writes a timestamped line to the log file and the console.
      Levels: INFO, WARN, ERROR.
    #>
    param(
        [Parameter(Mandatory)][string]$Message,
        [ValidateSet('INFO','WARN','ERROR')][string]$Level = 'INFO'
    )

    $line = "{0} [{1}] {2}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Level, $Message

    if ($script:AgentLogFile) {
        Add-Content -Path $script:AgentLogFile -Value $line -Encoding UTF8 -ErrorAction SilentlyContinue
    }

    switch ($Level) {
        'ERROR' { Write-Host $line -ForegroundColor Red }
        'WARN'  { Write-Host $line -ForegroundColor Yellow }
        default { Write-Host $line }
    }
}

# ------------------------------------------------------------------
# Encrypted state store (token + watermarks)
# ------------------------------------------------------------------
# We use Windows DPAPI with LocalMachine scope. This means the data can only
# be decrypted on THIS machine - safe to leave on disk. The agent runs as
# SYSTEM, which always has access to the machine key.

function Protect-Text {
    param([Parameter(Mandatory)][string]$Text)
    Add-Type -AssemblyName System.Security -ErrorAction SilentlyContinue
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($Text)
    $enc   = [System.Security.Cryptography.ProtectedData]::Protect(
                $bytes, $null,
                [System.Security.Cryptography.DataProtectionScope]::LocalMachine)
    return [Convert]::ToBase64String($enc)
}

function Unprotect-Text {
    param([Parameter(Mandatory)][string]$CipherBase64)
    Add-Type -AssemblyName System.Security -ErrorAction SilentlyContinue
    $enc   = [Convert]::FromBase64String($CipherBase64)
    $bytes = [System.Security.Cryptography.ProtectedData]::Unprotect(
                $enc, $null,
                [System.Security.Cryptography.DataProtectionScope]::LocalMachine)
    return [System.Text.Encoding]::UTF8.GetString($bytes)
}

function Get-StatePath {
    param([Parameter(Mandatory)] $Config)
    if (-not (Test-Path $Config.agent.dataDir)) {
        New-Item -ItemType Directory -Path $Config.agent.dataDir -Force | Out-Null
    }
    return (Join-Path $Config.agent.dataDir 'state.json')
}

function Get-AgentState {
    <#
      Returns the saved state object (device id, encrypted token, USB watermark).
      Returns a fresh empty state if none exists yet.
    #>
    param([Parameter(Mandatory)] $Config)

    $path = Get-StatePath -Config $Config
    if (Test-Path $path) {
        try {
            return (Get-Content $path -Raw -Encoding UTF8 | ConvertFrom-Json)
        } catch {
            Write-AgentLog "State file unreadable, starting fresh: $($_.Exception.Message)" 'WARN'
        }
    }
    return [PSCustomObject]@{
        deviceId            = $null
        tokenCipher         = $null
        lastUsbRecordId     = 0
        enrolledAtUtc       = $null
    }
}

function Save-AgentState {
    param(
        [Parameter(Mandatory)] $Config,
        [Parameter(Mandatory)] $State
    )
    $path = Get-StatePath -Config $Config
    $State | ConvertTo-Json -Depth 5 | Set-Content -Path $path -Encoding UTF8
}

function Get-DeviceToken {
    <# Decrypts and returns the stored device token, or $null. #>
    param([Parameter(Mandatory)] $State)
    if ($State.tokenCipher) {
        try { return (Unprotect-Text -CipherBase64 $State.tokenCipher) }
        catch { Write-AgentLog "Could not decrypt token: $($_.Exception.Message)" 'ERROR'; return $null }
    }
    return $null
}

# ------------------------------------------------------------------
# Misc helpers
# ------------------------------------------------------------------

function Get-UtcNowIso {
    return (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
}

function Invoke-Safely {
    <#
      Runs a collector script block and never throws. Times it, records the
      outcome (success/failure + error) into the run log, and on error logs and
      returns $null so one broken collector cannot abort the whole run.
    #>
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][scriptblock]$Action
    )
    $start  = Get-Date
    $status = 'success'
    $err    = $null
    $result = $null
    try {
        $result = & $Action
    } catch {
        $status = 'failed'
        $err    = $_.Exception.Message
        Write-AgentLog "Step '$Name' failed: $err" 'WARN'
    }
    Add-RunStep -Name $Name -Start $start -End (Get-Date) -Status $status -ErrorText $err
    return $result
}

# ------------------------------------------------------------------
# Execution run log (start/end/duration/success-failure/error details)
# ------------------------------------------------------------------

function Start-RunLog {
    <# Begins a run record. Call once at the very start of a run. #>
    $script:RunStart = Get-Date
    $script:RunSteps = New-Object System.Collections.ArrayList
    Write-AgentLog ("Run start time: {0}" -f $script:RunStart.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ'))
}

function Add-RunStep {
    <# Records one timed step. Used by Invoke-Safely and for actions. #>
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][datetime]$Start,
        [Parameter(Mandatory)][datetime]$End,
        [Parameter(Mandatory)][ValidateSet('success','failed','skipped')][string]$Status,
        [string]$ErrorText = $null
    )
    if (-not $script:RunSteps) { $script:RunSteps = New-Object System.Collections.ArrayList }
    $durationMs = [int]([math]::Round(($End - $Start).TotalMilliseconds))
    [void]$script:RunSteps.Add([PSCustomObject]@{
        name          = $Name
        start_time    = $Start.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
        end_time      = $End.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
        duration_ms   = $durationMs
        status        = $Status
        error_details = $ErrorText
    })
}

function Get-RunSummary {
    <#
      Returns a snapshot of the run so far (used to embed the collection-phase
      summary inside the outgoing report). Does not finalise the run.
    #>
    $steps = if ($script:RunSteps) { @($script:RunSteps) } else { @() }
    [PSCustomObject]@{
        start_time = $script:RunStart.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
        steps      = $steps
    }
}

function Complete-RunLog {
    <#
      Finalises the run: computes end time, duration and overall status, writes a
      structured run-<timestamp>.json record locally, logs a one-line summary,
      and returns the full summary object.
        overall status: 'success' if no step failed, otherwise 'partial'.
        (Fatal aborts are logged separately on their exit path.)
    #>
    $end      = Get-Date
    $steps    = if ($script:RunSteps) { @($script:RunSteps) } else { @() }
    $failed   = @($steps | Where-Object { $_.status -eq 'failed' })
    $overall  = if ($failed.Count -gt 0) { 'partial' } else { 'success' }
    $duration = [math]::Round(($end - $script:RunStart).TotalSeconds, 2)

    $summary = [PSCustomObject]@{
        start_time       = $script:RunStart.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
        end_time         = $end.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
        duration_seconds = $duration
        status           = $overall
        failed_steps     = @($failed | ForEach-Object { $_.name })
        steps            = $steps
    }

    if ($script:RunLogDir) {
        $file = Join-Path $script:RunLogDir ("run-{0}.json" -f $script:RunStart.ToString('yyyyMMdd-HHmmss'))
        try { $summary | ConvertTo-Json -Depth 8 | Set-Content -Path $file -Encoding UTF8 } catch { }
    }

    Write-AgentLog ("Run end time: {0} | Duration: {1}s | Status: {2}{3}" -f `
        $end.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ'), $duration, $overall,
        $(if ($failed.Count -gt 0) { " | Failed: " + ($failed.name -join ', ') } else { '' }))

    return $summary
}
