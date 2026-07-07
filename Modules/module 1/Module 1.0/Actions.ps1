<#
.SYNOPSIS
    Action handlers. These are the ONLY functions in the agent that change the
    machine. They run exclusively in response to a command that the server has
    already approved (the approval happens in the dashboard, server-side).

    The orchestrator checks each command's type against the config whitelist
    before any of these are called. Each returns a result object that is sent
    back to the server.

    Depends on Common.ps1 being dot-sourced first.
#>

function New-ActionResult {
    param(
        [Parameter(Mandatory)][ValidateSet('success','failed','skipped')][string]$Status,
        [string]$Message = '',
        $Data = $null
    )
    [PSCustomObject]@{
        status      = $Status
        message     = $Message
        data        = $Data
        executed_at = Get-UtcNowIso
    }
}

# ------------------------------------------------------------------
# Temp file cleanup
# ------------------------------------------------------------------
function Invoke-TempCleanup {
    <#
      Clears the current user temp, the Windows temp folder, and the recycle bin.
      Reports how much space was reclaimed. Safe: only deletes inside temp paths.
    #>
    param($Parameters)

    $targets = @(
        @{ name = 'user_temp';    path = $env:TEMP },
        @{ name = 'windows_temp'; path = (Join-Path $env:WINDIR 'Temp') }
    )

    $totalFreedMb = 0
    $filesDeleted = 0
    $details = @()

    foreach ($t in $targets) {
        if (-not (Test-Path $t.path)) { continue }
        $before = (Get-ChildItem -Path $t.path -Recurse -Force -ErrorAction SilentlyContinue |
                   Measure-Object -Property Length -Sum).Sum

        $items = Get-ChildItem -Path $t.path -Recurse -Force -ErrorAction SilentlyContinue
        foreach ($i in $items) {
            try {
                Remove-Item -Path $i.FullName -Recurse -Force -ErrorAction Stop
                $filesDeleted++
            } catch {
                # Locked/in-use files are expected; skip quietly.
            }
        }

        $after  = (Get-ChildItem -Path $t.path -Recurse -Force -ErrorAction SilentlyContinue |
                   Measure-Object -Property Length -Sum).Sum
        $freedMb = [math]::Round((([double]$before) - ([double]$after)) / 1MB, 2)
        $totalFreedMb += $freedMb
        $details += @{ task = $t.name; freed_mb = $freedMb }
    }

    # Recycle bin (all drives).
    try {
        Clear-RecycleBin -Force -ErrorAction Stop
        $details += @{ task = 'recycle_bin'; freed_mb = $null }
    } catch {
        $details += @{ task = 'recycle_bin'; freed_mb = $null; note = 'already empty or unavailable' }
    }

    Write-AgentLog "Temp cleanup reclaimed ~$totalFreedMb MB across $filesDeleted file(s)."

    return New-ActionResult -Status 'success' `
        -Message "Reclaimed ~$totalFreedMb MB" `
        -Data @{ space_reclaimed_mb = $totalFreedMb; files_deleted = $filesDeleted; targets = $details }
}

# ------------------------------------------------------------------
# USB storage enable / disable (policy controlled from dashboard)
# ------------------------------------------------------------------
function Set-UsbStorageState {
    <#
      Enables or disables USB MASS STORAGE only (flash drives, external disks)
      by setting the USBSTOR service Start value:
        3 = enabled (manual/normal)
        4 = disabled
      Keyboards, mice, and other USB device classes are NOT affected.
      Requires administrative/SYSTEM rights.
    #>
    param(
        [Parameter(Mandatory)][ValidateSet('enable','disable')][string]$Mode
    )

    $regPath = 'HKLM:\SYSTEM\CurrentControlSet\Services\USBSTOR'
    if (-not (Test-Path $regPath)) {
        return New-ActionResult -Status 'failed' -Message 'USBSTOR service key not found.'
    }

    $value = if ($Mode -eq 'disable') { 4 } else { 3 }
    try {
        Set-ItemProperty -Path $regPath -Name 'Start' -Value $value -Type DWord -ErrorAction Stop
        $stateText = if ($Mode -eq 'disable') { 'disabled' } else { 'enabled' }
        Write-AgentLog "USB mass storage $stateText (USBSTOR Start=$value)."
        return New-ActionResult -Status 'success' -Message "USB mass storage $stateText." `
            -Data @{ usbstor_start = $value }
    } catch {
        return New-ActionResult -Status 'failed' -Message "Could not change USBSTOR state: $($_.Exception.Message)"
    }
}

# ------------------------------------------------------------------
# Driver install (only after dashboard approval)
# ------------------------------------------------------------------
function Install-DriverUpdate {
    <#
      Installs a driver package the server has approved. Parameters expected:
        infPath  - local path to a .inf the server placed/staged on the machine, OR
        package  - a UNC/share path to an .inf the agent can reach.
      Uses pnputil to add and install the driver. We deliberately do NOT pull
      arbitrary drivers from the internet - only an approved, named package.
    #>
    param($Parameters)

    $inf = $Parameters.infPath
    if (-not $inf) { $inf = $Parameters.package }
    if (-not $inf) {
        return New-ActionResult -Status 'failed' -Message 'No infPath/package supplied in command parameters.'
    }
    if (-not (Test-Path $inf)) {
        return New-ActionResult -Status 'failed' -Message "Driver INF not found at: $inf"
    }

    try {
        $output = & pnputil.exe /add-driver $inf /install 2>&1
        $exit   = $LASTEXITCODE
        $text   = ($output | Out-String).Trim()

        if ($exit -eq 0) {
            Write-AgentLog "Driver installed from $inf."
            return New-ActionResult -Status 'success' -Message 'Driver installed.' -Data @{ pnputil = $text }
        } else {
            return New-ActionResult -Status 'failed' -Message "pnputil exit code $exit." -Data @{ pnputil = $text }
        }
    } catch {
        return New-ActionResult -Status 'failed' -Message "Driver install error: $($_.Exception.Message)"
    }
}

# ------------------------------------------------------------------
# Dispatcher: maps a command type to its handler
# ------------------------------------------------------------------
function Invoke-AgentCommand {
    <#
      Runs a single approved command. The caller has already confirmed the
      command type is in the allowed whitelist.
    #>
    param(
        [Parameter(Mandatory)] $Command   # { id, type, parameters }
    )

    switch ($Command.type) {
        'temp_cleanup'        { return (Invoke-TempCleanup -Parameters $Command.parameters) }
        'usb_storage_disable' { return (Set-UsbStorageState -Mode 'disable') }
        'usb_storage_enable'  { return (Set-UsbStorageState -Mode 'enable') }
        'driver_install'      { return (Install-DriverUpdate -Parameters $Command.parameters) }
        default {
            return New-ActionResult -Status 'skipped' -Message "Unknown command type: $($Command.type)"
        }
    }
}
