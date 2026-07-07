<#
.SYNOPSIS
    Offline queue for the Endpoint Agent.

    When the server is unreachable, outgoing data (a telemetry report or a USB
    event batch) is written to <dataDir>\queue as a small JSON file instead of
    being lost. At the start of every run the agent flushes the queue oldest-first;
    once the server answers, the cache empties on its own.

    The queue is capped by age and item count so it can never grow without bound.

    Depends on Common.ps1 and ApiClient.ps1 being dot-sourced first.
#>

function Get-QueueDir {
    param([Parameter(Mandatory)] $Config)
    $dir = Join-Path $Config.agent.dataDir 'queue'
    if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    return $dir
}

function Push-ToQueue {
    <#
      Caches one payload for later delivery.
        Type = 'report' or 'usb'
        Body = the exact object that would have been POSTed
    #>
    param(
        [Parameter(Mandatory)] $Config,
        [Parameter(Mandatory)][ValidateSet('report','usb')][string]$Type,
        [Parameter(Mandatory)] $Body
    )
    if (-not $Config.offlineQueue.enabled) { return }

    $dir  = Get-QueueDir -Config $Config
    $name = "{0}-{1}.json" -f (Get-Date -Format 'yyyyMMddHHmmssfff'), ([guid]::NewGuid().ToString('N').Substring(0,6))
    $item = [PSCustomObject]@{
        type      = $Type
        body      = $Body
        queued_at = Get-UtcNowIso
    }
    try {
        $item | ConvertTo-Json -Depth 12 | Set-Content -Path (Join-Path $dir $name) -Encoding UTF8
        Write-AgentLog "Server unavailable - cached '$Type' to offline queue ($name)." 'WARN'
    } catch {
        Write-AgentLog "Failed to write to offline queue: $($_.Exception.Message)" 'ERROR'
    }

    Limit-Queue -Config $Config
}

function Limit-Queue {
    <# Enforces maxAgeDays and maxItems by dropping the oldest items. #>
    param([Parameter(Mandatory)] $Config)
    $dir = Get-QueueDir -Config $Config

    # Age cap.
    $cutoff = (Get-Date).AddDays(-1 * [int]$Config.offlineQueue.maxAgeDays)
    Get-ChildItem -Path $dir -Filter '*.json' -ErrorAction SilentlyContinue |
        Where-Object { $_.LastWriteTime -lt $cutoff } |
        ForEach-Object { Remove-Item $_.FullName -Force -ErrorAction SilentlyContinue }

    # Count cap (remove oldest beyond the limit).
    $files = @(Get-ChildItem -Path $dir -Filter '*.json' -ErrorAction SilentlyContinue | Sort-Object Name)
    $max   = [int]$Config.offlineQueue.maxItems
    if ($files.Count -gt $max) {
        $files | Select-Object -First ($files.Count - $max) |
            ForEach-Object { Remove-Item $_.FullName -Force -ErrorAction SilentlyContinue }
    }
}

function Invoke-QueueFlush {
    <#
      Tries to deliver everything in the queue, oldest first. Stops at the first
      failure (server still down) and leaves the rest for next time.
      Returns the number of items successfully delivered.
    #>
    param(
        [Parameter(Mandatory)] $Config,
        [Parameter(Mandatory)] $State,
        [Parameter(Mandatory)][string]$Token
    )
    if (-not $Config.offlineQueue.enabled) { return 0 }

    Limit-Queue -Config $Config
    $dir   = Get-QueueDir -Config $Config
    $files = @(Get-ChildItem -Path $dir -Filter '*.json' -ErrorAction SilentlyContinue | Sort-Object Name)
    if ($files.Count -eq 0) { return 0 }

    Write-AgentLog "Flushing $($files.Count) cached item(s) from the offline queue..."
    $sent = 0

    foreach ($f in $files) {
        try {
            $item = Get-Content $f.FullName -Raw -Encoding UTF8 | ConvertFrom-Json
        } catch {
            Write-AgentLog "Dropping unreadable queue file $($f.Name)." 'WARN'
            Remove-Item $f.FullName -Force -ErrorAction SilentlyContinue
            continue
        }

        $template = if ($item.type -eq 'usb') { $Config.server.usbEventsPath } else { $Config.server.reportPath }
        $url = Resolve-Url -Config $Config -Template $template -Tokens @{ deviceId = $State.deviceId }

        try {
            Invoke-AgentRequest -Config $Config -Method POST -Url $url -Token $Token -Body $item.body | Out-Null
            Remove-Item $f.FullName -Force -ErrorAction SilentlyContinue
            $sent++
        } catch {
            Write-AgentLog "Server still unavailable while flushing queue; will retry next run. ($($_.Exception.Message))" 'WARN'
            break
        }
    }

    if ($sent -gt 0) { Write-AgentLog "Delivered $sent cached item(s) from the offline queue." }
    return $sent
}
