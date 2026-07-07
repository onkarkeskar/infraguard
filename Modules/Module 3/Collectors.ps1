<#
.SYNOPSIS
    Read-only collectors. Each function gathers one category of data and returns
    a plain object. None of them change the machine - they only read.

    Every function is intended to be called inside Invoke-Safely so a failure in
    one collector (e.g. a counter not present on a given build) is logged and
    skipped rather than aborting the run.

    Depends on Common.ps1 being dot-sourced first.
#>

# ------------------------------------------------------------------
# Asset inventory: hostname, user, IP, OS  (also used for enrollment)
# ------------------------------------------------------------------
function Get-AssetInventory {
    $os  = Get-CimInstance Win32_OperatingSystem
    $cs  = Get-CimInstance Win32_ComputerSystem

    # Primary IPv4 = the address on the interface that owns the default route.
    $ip = $null
    try {
        $ip = (Get-NetIPConfiguration |
               Where-Object { $_.IPv4DefaultGateway -and $_.NetAdapter.Status -eq 'Up' } |
               Select-Object -First 1 -ExpandProperty IPv4Address).IPAddress
    } catch { }
    if (-not $ip) {
        $ip = (Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue |
               Where-Object { $_.IPAddress -notlike '169.*' -and $_.IPAddress -ne '127.0.0.1' } |
               Select-Object -First 1 -ExpandProperty IPAddress)
    }

    # Logged-in user. Win32_ComputerSystem.UserName is the interactive user, if any.
    $user = $cs.UserName
    if (-not $user) {
        $user = (Get-CimInstance Win32_ComputerSystem).UserName
    }

    # MAC address of the adapter that owns the default route (matches $ip).
    $mac = $null
    try {
        $gwCfg = Get-NetIPConfiguration |
                 Where-Object { $_.IPv4DefaultGateway -and $_.NetAdapter.Status -eq 'Up' } |
                 Select-Object -First 1
        if ($gwCfg -and $gwCfg.NetAdapter) { $mac = $gwCfg.NetAdapter.MacAddress }
    } catch { }
    if (-not $mac) {
        try {
            $mac = (Get-NetAdapter -Physical -ErrorAction SilentlyContinue |
                    Where-Object { $_.Status -eq 'Up' } |
                    Select-Object -First 1 -ExpandProperty MacAddress)
        } catch { }
    }

    [PSCustomObject]@{
        hostname       = $env:COMPUTERNAME
        logged_in_user = $user
        ip_address     = $ip
        mac_address    = $mac
        os_name        = $os.Caption
        os_build       = $os.BuildNumber
        os_version     = $os.Version
        domain         = $cs.Domain
        manufacturer   = $cs.Manufacturer
        model          = $cs.Model
    }
}

# ------------------------------------------------------------------
# Health: CPU %, RAM %, uptime
# ------------------------------------------------------------------
function Get-HealthMetrics {
    $os = Get-CimInstance Win32_OperatingSystem

    # CPU: average load across all logical processors at this moment.
    $cpu = (Get-CimInstance Win32_Processor |
            Measure-Object -Property LoadPercentage -Average).Average

    $totalKb = [double]$os.TotalVisibleMemorySize
    $freeKb  = [double]$os.FreePhysicalMemory
    $usedKb  = $totalKb - $freeKb
    $ramPct  = if ($totalKb -gt 0) { [math]::Round(($usedKb / $totalKb) * 100, 1) } else { 0 }

    $uptime  = (Get-Date) - $os.LastBootUpTime

    [PSCustomObject]@{
        recorded_at    = Get-UtcNowIso
        cpu_percent    = [math]::Round([double]$cpu, 1)
        ram_percent    = $ramPct
        ram_total_gb   = [math]::Round($totalKb / 1MB, 2)   # KB -> GB
        ram_used_gb    = [math]::Round($usedKb  / 1MB, 2)
        uptime_seconds = [int]$uptime.TotalSeconds
    }
}

# ------------------------------------------------------------------
# Disks: usage per drive + SMART health
# ------------------------------------------------------------------
function Get-DiskInfo {
    $results = @()

    # Usage per fixed logical drive (DriveType 3 = local disk).
    $logical = Get-CimInstance Win32_LogicalDisk -Filter "DriveType=3"

    # SMART/predictive health per physical disk (best-effort; not all controllers report).
    $health = @{}
    try {
        foreach ($pd in (Get-PhysicalDisk -ErrorAction Stop)) {
            $health[$pd.DeviceId] = $pd.HealthStatus   # Healthy / Warning / Unhealthy
        }
    } catch { }

    foreach ($d in $logical) {
        $total = [double]$d.Size
        $free  = [double]$d.FreeSpace
        $usedPct = if ($total -gt 0) { [math]::Round((($total - $free) / $total) * 100, 1) } else { 0 }

        $results += [PSCustomObject]@{
            recorded_at  = Get-UtcNowIso
            drive_letter = $d.DeviceID
            total_gb     = [math]::Round($total / 1GB, 2)
            free_gb      = [math]::Round($free  / 1GB, 2)
            used_percent = $usedPct
            smart_status = if ($health.Count -gt 0) { ($health.Values | Select-Object -First 1) } else { 'Unknown' }
        }
    }
    return $results
}

# ------------------------------------------------------------------
# Event Viewer: recent Critical/Error entries from System & Application
# ------------------------------------------------------------------
function Get-EventErrors {
    param(
        [int]$LookbackHours = 24,
        [int]$MaxItems = 25
    )
    $since = (Get-Date).AddHours(-1 * $LookbackHours)
    $items = @()

    foreach ($log in @('System','Application')) {
        try {
            # Level 1 = Critical, 2 = Error
            $events = Get-WinEvent -FilterHashtable @{
                            LogName   = $log
                            Level     = 1,2
                            StartTime = $since
                        } -MaxEvents $MaxItems -ErrorAction SilentlyContinue
            foreach ($e in $events) {
                $items += [PSCustomObject]@{
                    log         = $log
                    level       = if ($e.Level -eq 1) { 'Critical' } else { 'Error' }
                    event_id    = $e.Id
                    provider    = $e.ProviderName
                    time_created = $e.TimeCreated.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                    message     = ($e.Message -replace '\s+', ' ').Trim()
                }
            }
        } catch { }
    }

    # Newest first, capped.
    return ($items | Sort-Object time_created -Descending | Select-Object -First $MaxItems)
}

# ------------------------------------------------------------------
# Connectivity: gateway, DNS resolution, internet reachability
# ------------------------------------------------------------------
function Get-Connectivity {
    param(
        [string]$InternetHost = '1.1.1.1',
        [string]$DnsTestName  = 'www.microsoft.com',
        [int]$TimeoutMs = 2000
    )

    # Default gateway address.
    $gateway = $null
    try {
        $gateway = (Get-NetIPConfiguration |
                    Where-Object { $_.IPv4DefaultGateway } |
                    Select-Object -First 1 -ExpandProperty IPv4DefaultGateway).NextHop
    } catch { }

    $gatewayOk = $false
    if ($gateway) {
        $gatewayOk = Test-Connection -ComputerName $gateway -Count 1 -Quiet -ErrorAction SilentlyContinue
    }

    # DNS resolution.
    $dnsOk = $false
    try {
        $null = Resolve-DnsName -Name $DnsTestName -ErrorAction Stop
        $dnsOk = $true
    } catch { }

    # Internet reachability (ICMP to a public IP).
    $internetOk = Test-Connection -ComputerName $InternetHost -Count 1 -Quiet -ErrorAction SilentlyContinue

    [PSCustomObject]@{
        recorded_at  = Get-UtcNowIso
        gateway      = $gateway
        gateway_ok   = [bool]$gatewayOk
        dns_ok       = [bool]$dnsOk
        internet_ok  = [bool]$internetOk
    }
}

# ------------------------------------------------------------------
# Security: Windows Defender status + malware detection
# ------------------------------------------------------------------
function Get-SecurityStatus {
    $result = [PSCustomObject]@{
        recorded_at            = Get-UtcNowIso
        defender_enabled       = $null
        realtime_protection    = $null
        av_product             = 'Windows Defender'
        definitions_up_to_date = $null
        last_scan_time         = $null
        last_scan_result       = $null
        threats_found          = 0
    }

    try {
        $mp = Get-MpComputerStatus -ErrorAction Stop
        $result.defender_enabled       = [bool]$mp.AntivirusEnabled
        $result.realtime_protection    = [bool]$mp.RealTimeProtectionEnabled
        # "Up to date" if signatures are less than 3 days old.
        $result.definitions_up_to_date = ($mp.AntivirusSignatureAge -lt 3)
        if ($mp.QuickScanEndTime) {
            $result.last_scan_time = $mp.QuickScanEndTime.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
        }
    } catch {
        Write-AgentLog "Defender status unavailable (a third-party AV may be active): $($_.Exception.Message)" 'WARN'
    }

    # Active (unremediated) threats.
    try {
        $threats = @(Get-MpThreatDetection -ErrorAction SilentlyContinue)
        $result.threats_found    = $threats.Count
        $result.last_scan_result = if ($threats.Count -gt 0) { 'threats_found' } else { 'clean' }
    } catch {
        $result.last_scan_result = 'unknown'
    }

    return $result
}

# ------------------------------------------------------------------
# Windows Update: pending + recent failed + compliance flag
# ------------------------------------------------------------------
function Get-UpdateStatus {
    $pending = 0
    $failed  = 0
    $lastCheck = $null

    try {
        $session  = New-Object -ComObject Microsoft.Update.Session
        $searcher = $session.CreateUpdateSearcher()

        # Pending = not installed, not hidden.
        $search   = $searcher.Search("IsInstalled=0 and IsHidden=0")
        $pending  = $search.Updates.Count

        # Recent failures from update history (ResultCode 4 = Failed).
        $count = [math]::Min($searcher.GetTotalHistoryCount(), 50)
        if ($count -gt 0) {
            $history = $searcher.QueryHistory(0, $count)
            $failed  = @($history | Where-Object { $_.ResultCode -eq 4 }).Count
            $lastCheck = ($history | Select-Object -First 1).Date
        }
    } catch {
        Write-AgentLog "Windows Update query failed: $($_.Exception.Message)" 'WARN'
    }

    $compliance = if ($pending -eq 0 -and $failed -eq 0) { 'compliant' } else { 'non_compliant' }

    [PSCustomObject]@{
        recorded_at       = Get-UtcNowIso
        pending_count     = [int]$pending
        failed_count      = [int]$failed
        last_check_time   = if ($lastCheck) { ([datetime]$lastCheck).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ') } else { $null }
        compliance_status = $compliance
    }
}

# ------------------------------------------------------------------
# Driver inventory (read-only list; installs are an approved action)
# ------------------------------------------------------------------
function Get-DriverInventory {
    $drivers = Get-CimInstance Win32_PnPSignedDriver -ErrorAction SilentlyContinue |
        Where-Object { $_.DeviceName } |
        Select-Object -First 200 |
        ForEach-Object {
            [PSCustomObject]@{
                device_name     = $_.DeviceName
                device_class    = $_.DeviceClass
                provider        = $_.DriverProviderName
                driver_version  = $_.DriverVersion
                driver_date     = if ($_.DriverDate) { ([datetime]$_.DriverDate).ToString('yyyy-MM-dd') } else { $null }
                inf_name        = $_.InfName
            }
        }
    return @($drivers)
}

# ------------------------------------------------------------------
# Driver update CHECK (read-only). First stage of the driver workflow:
#   Check -> (dashboard) Pending Approval -> Install -> Success/Failed -> Rollback Ready
# This function ONLY lists driver updates that Windows reports as available.
# It NEVER installs anything - install happens only via an approved command.
# ------------------------------------------------------------------
function Get-DriverUpdateCheck {
    $updates = @()
    try {
        $session  = New-Object -ComObject Microsoft.Update.Session
        $searcher = $session.CreateUpdateSearcher()
        # Available driver-type updates only.
        $res = $searcher.Search("IsInstalled=0 and Type='Driver'")
        foreach ($u in $res.Updates) {
            $verDate = $null
            try { if ($u.DriverVerDate) { $verDate = ([datetime]$u.DriverVerDate).ToString('yyyy-MM-dd') } } catch { }
            $updates += [PSCustomObject]@{
                title               = $u.Title
                driver_class        = $(try { $u.DriverClass } catch { $null })
                driver_manufacturer = $(try { $u.DriverManufacturer } catch { $null })
                driver_model        = $(try { $u.DriverModel } catch { $null })
                driver_ver_date     = $verDate
                update_id           = $(try { $u.Identity.UpdateID } catch { $null })
                # Lifecycle marker the dashboard advances on approval/install.
                workflow_state      = 'check'
                requires_approval   = $true
            }
        }
    } catch {
        Write-AgentLog "Driver update check failed: $($_.Exception.Message)" 'WARN'
    }
    return @($updates)
}

# ------------------------------------------------------------------
# USB tracking: currently-connected USB storage + recent connect/disconnect
# ------------------------------------------------------------------
function ConvertFrom-UsbInstanceId {
    <#
      Pulls Vendor ID (VID), Product ID (PID) and Serial Number out of a Windows
      device instance id. Handles both forms, best-effort:
        USB\VID_0781&PID_5567\4C530001120607118200
        USBSTOR\Disk&Ven_SanDisk&Prod_Ultra&Rev_1.00\4C53...&0
    #>
    param([string]$InstanceId)

    $vid = $null; $productId = $null; $serial = $null; $ven = $null; $prod = $null

    if ($InstanceId -match 'VID_([0-9A-Fa-f]{4})') { $vid = $matches[1].ToUpper() }
    if ($InstanceId -match 'PID_([0-9A-Fa-f]{4})') { $productId = $matches[1].ToUpper() }
    if ($InstanceId -match 'Ven_([^&\\]+)')        { $ven  = $matches[1] }
    if ($InstanceId -match 'Prod_([^&\\]+)')       { $prod = $matches[1] }

    # Serial = last path segment, with the trailing PnP instance suffix removed.
    $last = ($InstanceId -split '\\')[-1]
    if ($last) { $serial = ($last -replace '&\d+$', '') }

    [PSCustomObject]@{
        vendor_id     = $vid
        product_id    = $productId
        serial_number = $serial
        vendor_name   = $ven
        product_name  = $prod
    }
}

function Get-UsbSnapshot {
    <#
      Returns currently-attached USB storage devices with VID, PID, serial and
      manufacturer where available. Serial/VID/PID are best-effort: some low-cost
      drives report blank or duplicate values.
    #>
    $devices = @()
    try {
        $pnp = Get-PnpDevice -PresentOnly -ErrorAction SilentlyContinue |
               Where-Object { $_.InstanceId -like 'USBSTOR\*' -or ($_.Class -eq 'USB' -and $_.InstanceId -like 'USB\*') }

        foreach ($d in $pnp) {
            $ids = ConvertFrom-UsbInstanceId -InstanceId $d.InstanceId

            # Manufacturer, if Windows exposes it for this device.
            $mfr = $ids.vendor_name
            try {
                $p = Get-PnpDeviceProperty -InstanceId $d.InstanceId -KeyName 'DEVPKEY_Device_Manufacturer' -ErrorAction Stop
                if ($p.Data) { $mfr = $p.Data }
            } catch { }

            $devices += [PSCustomObject]@{
                usb_device_name = $d.FriendlyName
                manufacturer    = $mfr
                vendor_id       = $ids.vendor_id
                product_id      = $ids.product_id
                serial_number   = $ids.serial_number
                instance_id     = $d.InstanceId
                status          = $d.Status
            }
        }
    } catch { }
    return @($devices)
}

function Get-UsbEvents {
    <#
      Reads new USB connect/disconnect events from the DriverFrameworks-UserMode
      operational log (2003 = device arrival, 2102 = device removal).

      That log is OFF by default; Register-AgentTask.ps1 enables it. If it is not
      enabled, this returns an empty list and we still report the live snapshot.

      $LastRecordId is a watermark so we never resend events we already sent.
      Returns: @{ events = <array>; lastRecordId = <int> }
    #>
    param([int]$LastRecordId = 0)

    $logName = 'Microsoft-Windows-DriverFrameworks-UserMode/Operational'
    $events  = @()
    $maxId   = $LastRecordId
    $user    = (Get-CimInstance Win32_ComputerSystem).UserName

    try {
        $raw = Get-WinEvent -FilterHashtable @{ LogName = $logName; Id = 2003,2102 } `
                            -MaxEvents 200 -ErrorAction Stop |
               Where-Object { $_.RecordId -gt $LastRecordId } |
               Sort-Object RecordId

        foreach ($e in $raw) {
            if ($e.RecordId -gt $maxId) { $maxId = $e.RecordId }
            $isConnect = ($e.Id -eq 2003)
            # Event payload layout varies; pull device name + instance id defensively.
            $devName  = $null
            $instance = $null
            try {
                foreach ($prop in $e.Properties) {
                    $val = [string]$prop.Value
                    if ($val -match 'USB(STOR)?\\') { $instance = $val }
                    elseif (-not $devName -and $val) { $devName = $val }
                }
            } catch { }

            $ids = if ($instance) { ConvertFrom-UsbInstanceId -InstanceId $instance } else { $null }

            $events += [PSCustomObject]@{
                record_id           = $e.RecordId
                usb_device_name     = $devName
                vendor_id           = if ($ids) { $ids.vendor_id } else { $null }
                product_id          = if ($ids) { $ids.product_id } else { $null }
                serial_number       = if ($ids) { $ids.serial_number } else { $null }
                instance_id         = $instance
                connected_time      = if ($isConnect) { $e.TimeCreated.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ') } else { $null }
                disconnected_time   = if (-not $isConnect) { $e.TimeCreated.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ') } else { $null }
                logged_in_user      = $user
            }
        }
    } catch {
        Write-AgentLog "USB event log not available (enable it in Register-AgentTask.ps1). Reporting live snapshot only." 'INFO'
    }

    return [PSCustomObject]@{ events = @($events); lastRecordId = $maxId }
}
