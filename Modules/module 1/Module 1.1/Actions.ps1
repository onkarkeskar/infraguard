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
function Backup-CurrentDriver {
    <#
      Exports the currently installed driver package (named by its oem*.inf) to a
      rollback folder so the install can be undone later. Best-effort: if no
      current inf is supplied or export fails, we report rollback_ready = false.
      Returns: @{ ready = <bool>; path = <folder or $null>; note = <text> }
    #>
    param([string]$CurrentInf)

    $baseDir = if ($script:AgentDataDir) { $script:AgentDataDir } else { Join-Path $env:ProgramData 'EndpointAgent' }
    if (-not $CurrentInf) {
        return @{ ready = $false; path = $null; note = 'No current INF provided; rollback point not captured.' }
    }

    $stamp     = Get-Date -Format 'yyyyMMdd-HHmmss'
    $backupDir = Join-Path (Join-Path $baseDir 'driver-backups') $stamp
    New-Item -ItemType Directory -Path $backupDir -Force | Out-Null

    try {
        $out  = & pnputil.exe /export-driver $CurrentInf $backupDir 2>&1
        $exit = $LASTEXITCODE
        if ($exit -eq 0 -and (Get-ChildItem -Path $backupDir -Filter '*.inf' -ErrorAction SilentlyContinue)) {
            Write-AgentLog "Backed up current driver ($CurrentInf) to $backupDir."
            return @{ ready = $true; path = $backupDir; note = 'Rollback point captured.' }
        }
        return @{ ready = $false; path = $null; note = "export-driver exit $exit; rollback not captured." }
    } catch {
        return @{ ready = $false; path = $null; note = "Backup failed: $($_.Exception.Message)" }
    }
}

function Install-DriverUpdate {
    <#
      Installs an APPROVED driver package. Workflow stages handled here:
        Install -> Success/Failed -> Rollback Ready
      Before installing, the current driver is backed up so the change can be
      undone. We deliberately do NOT pull arbitrary drivers from the internet -
      only an approved, named package supplied by the server.

      Parameters:
        infPath / package - path to the NEW driver .inf to install (required)
        currentInf        - oem*.inf of the driver to back up first (optional but
                            recommended; enables rollback_ready = true)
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

    # Stage: capture a rollback point first.
    $backup = Backup-CurrentDriver -CurrentInf $Parameters.currentInf

    try {
        $output = & pnputil.exe /add-driver $inf /install 2>&1
        $exit   = $LASTEXITCODE
        $text   = ($output | Out-String).Trim()

        if ($exit -eq 0) {
            Write-AgentLog "Driver installed from $inf. Rollback ready: $($backup.ready)."
            return New-ActionResult -Status 'success' -Message 'Driver installed.' -Data @{
                workflow_state = 'success'
                rollback_ready = $backup.ready
                rollback_ref   = $backup.path
                rollback_note  = $backup.note
                pnputil        = $text
            }
        } else {
            return New-ActionResult -Status 'failed' -Message "pnputil exit code $exit." -Data @{
                workflow_state = 'failed'
                rollback_ready = $backup.ready
                rollback_ref   = $backup.path
                pnputil        = $text
            }
        }
    } catch {
        return New-ActionResult -Status 'failed' -Message "Driver install error: $($_.Exception.Message)" -Data @{
            workflow_state = 'failed'
            rollback_ready = $backup.ready
            rollback_ref   = $backup.path
        }
    }
}

function Restore-DriverFromBackup {
    <#
      Rolls a driver back by re-installing a package previously exported by
      Backup-CurrentDriver. Runs only on an approved 'driver_rollback' command.
      Parameters:
        rollbackPath - folder containing the exported .inf (from rollback_ref)
    #>
    param($Parameters)

    $path = $Parameters.rollbackPath
    if (-not $path -or -not (Test-Path $path)) {
        return New-ActionResult -Status 'failed' -Message "Rollback path not found: $path"
    }
    $inf = Get-ChildItem -Path $path -Filter '*.inf' -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $inf) {
        return New-ActionResult -Status 'failed' -Message "No .inf found in rollback folder: $path"
    }

    try {
        $output = & pnputil.exe /add-driver $inf.FullName /install 2>&1
        $exit   = $LASTEXITCODE
        $text   = ($output | Out-String).Trim()
        if ($exit -eq 0) {
            Write-AgentLog "Driver rolled back from $($inf.FullName)."
            return New-ActionResult -Status 'success' -Message 'Driver rolled back.' -Data @{ workflow_state = 'rolled_back'; pnputil = $text }
        }
        return New-ActionResult -Status 'failed' -Message "Rollback pnputil exit $exit." -Data @{ pnputil = $text }
    } catch {
        return New-ActionResult -Status 'failed' -Message "Rollback error: $($_.Exception.Message)"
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
        'driver_rollback'     { return (Restore-DriverFromBackup -Parameters $Command.parameters) }
        default {
            return New-ActionResult -Status 'skipped' -Message "Unknown command type: $($Command.type)"
        }
    }
}
