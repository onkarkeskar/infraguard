<#
.SYNOPSIS
    Network layer for the Endpoint Agent. The ONLY file that talks to the server.

    Responsibilities:
      - Force TLS 1.2+ for all calls.
      - Enroll the device once and store the returned token (encrypted).
      - Send the telemetry report and USB events.
      - Poll for server-approved commands and post back their results.

    Security notes:
      - Every call (except enroll) carries the device token in the Authorization header.
      - Commands are only ever READ from the authenticated server. The agent never
        opens a listening port and never accepts instructions from anywhere else.

    Depends on Common.ps1 being dot-sourced first.
#>

function Initialize-Transport {
    <# Make sure we negotiate modern TLS. Older Windows defaults to TLS 1.0. #>
    param([Parameter(Mandatory)] $Config)

    try {
        [System.Net.ServicePointManager]::SecurityProtocol =
            [System.Net.SecurityProtocolType]::Tls12 -bor [System.Net.SecurityProtocolType]::Tls13
    } catch {
        # Tls13 enum may not exist on older builds; fall back to Tls12 only.
        [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.SecurityProtocolType]::Tls12
    }

    # Lab escape hatch only. In production validateServerCertificate stays true.
    if (-not $Config.server.validateServerCertificate) {
        Write-AgentLog "Server certificate validation is DISABLED (lab mode)." 'WARN'
        [System.Net.ServicePointManager]::ServerCertificateValidationCallback = { $true }
    }
}

function Resolve-Url {
    <# Builds a full URL from the base + a template path, filling placeholders. #>
    param(
        [Parameter(Mandatory)] $Config,
        [Parameter(Mandatory)][string]$Template,
        [hashtable]$Tokens = @{}
    )
    $path = $Template
    foreach ($k in $Tokens.Keys) {
        $path = $path.Replace("{$k}", [string]$Tokens[$k])
    }
    return ($Config.server.baseUrl.TrimEnd('/') + $path)
}

function Invoke-AgentRequest {
    <#
      Wrapper around Invoke-RestMethod with retry/backoff and consistent error
      handling. Returns the parsed response object, or throws after final retry.
    #>
    param(
        [Parameter(Mandatory)] $Config,
        [Parameter(Mandatory)][ValidateSet('GET','POST')][string]$Method,
        [Parameter(Mandatory)][string]$Url,
        [string]$Token,
        $Body
    )

    $headers = @{ 'Accept' = 'application/json' }
    if ($Token) { $headers['Authorization'] = "Bearer $Token" }

    $params = @{
        Method      = $Method
        Uri         = $Url
        Headers     = $headers
        TimeoutSec  = [int]$Config.server.timeoutSeconds
        ErrorAction = 'Stop'
    }
    if ($null -ne $Body) {
        $params['Body']        = ($Body | ConvertTo-Json -Depth 10)
        $params['ContentType'] = 'application/json'
    }

    $maxRetries = [int]$Config.server.maxRetries
    $delay      = [int]$Config.server.retryDelaySeconds

    for ($attempt = 1; $attempt -le $maxRetries; $attempt++) {
        try {
            return Invoke-RestMethod @params
        } catch {
            $msg = $_.Exception.Message
            if ($attempt -ge $maxRetries) {
                throw "Request to $Url failed after $maxRetries attempts: $msg"
            }
            Write-AgentLog "Request to $Url failed (attempt $attempt/$maxRetries): $msg. Retrying in ${delay}s." 'WARN'
            Start-Sleep -Seconds $delay
        }
    }
}

function Register-Device {
    <#
      First-run enrollment. Sends basic inventory, receives a device id + token,
      and saves them (token encrypted) to the state file.
      Returns the updated state.
    #>
    param(
        [Parameter(Mandatory)] $Config,
        [Parameter(Mandatory)] $State,
        [Parameter(Mandatory)] $AssetInfo
    )

    $url = Resolve-Url -Config $Config -Template $Config.server.enrollPath
    Write-AgentLog "Enrolling device with server at $url ..."

    $body = @{
        hostname       = $AssetInfo.hostname
        os_name        = $AssetInfo.os_name
        os_build       = $AssetInfo.os_build
        os_version     = $AssetInfo.os_version
        domain         = $AssetInfo.domain
        ip_address     = $AssetInfo.ip_address
        mac_address    = $AssetInfo.mac_address
        logged_in_user = $AssetInfo.logged_in_user
        agent_version  = $Config.agent.version
    }

    $resp = Invoke-AgentRequest -Config $Config -Method POST -Url $url -Body $body

    if (-not $resp.device_id -or -not $resp.device_token) {
        throw "Enrollment response missing device_id or device_token."
    }

    $State.deviceId      = $resp.device_id
    $State.tokenCipher   = Protect-Text -Text ([string]$resp.device_token)
    $State.enrolledAtUtc = Get-UtcNowIso
    Save-AgentState -Config $Config -State $State

    Write-AgentLog "Enrolled successfully as device_id=$($resp.device_id)."
    return $State
}

function Send-Report {
    <# Posts the combined telemetry snapshot. #>
    param(
        [Parameter(Mandatory)] $Config,
        [Parameter(Mandatory)] $State,
        [Parameter(Mandatory)][string]$Token,
        [Parameter(Mandatory)] $Payload
    )
    $url = Resolve-Url -Config $Config -Template $Config.server.reportPath -Tokens @{ deviceId = $State.deviceId }
    
    $json = $Payload | ConvertTo-Json -Depth 10
     Write-Host $json
    
    Invoke-AgentRequest -Config $Config -Method POST -Url $url -Token $Token -Body $Payload | Out-Null
    Write-AgentLog "Telemetry report delivered."
}

function Send-UsbEvents {
    <# Posts new USB connect/disconnect events (may be an empty list). #>
    param(
        [Parameter(Mandatory)] $Config,
        [Parameter(Mandatory)] $State,
        [Parameter(Mandatory)][string]$Token,
        [Parameter(Mandatory)] $Events
    )
    if (-not $Events -or $Events.Count -eq 0) { return }
    $url = Resolve-Url -Config $Config -Template $Config.server.usbEventsPath -Tokens @{ deviceId = $State.deviceId }
    Invoke-AgentRequest -Config $Config -Method POST -Url $url -Token $Token -Body @{ events = $Events } | Out-Null
    Write-AgentLog "Sent $($Events.Count) USB event(s)."
}

function Get-PendingCommands {
    <#
      Asks the server for approved, not-yet-run commands for this device.
      Returns an array (possibly empty). Each item: { id, type, parameters }.
    #>
    param(
        [Parameter(Mandatory)] $Config,
        [Parameter(Mandatory)] $State,
        [Parameter(Mandatory)][string]$Token
    )
    $url  = Resolve-Url -Config $Config -Template $Config.server.commandsPath -Tokens @{ deviceId = $State.deviceId }
    $resp = Invoke-AgentRequest -Config $Config -Method GET -Url $url -Token $Token
    if ($resp.commands) { return @($resp.commands) }
    return @()
}

function Send-CommandResult {
    <#
      Reports the outcome of an executed command back to the server's /ack
      endpoint. The command id travels in the body (the server identifies the
      device from the token), matching the Module 2 AckRequest contract.
    #>
    param(
        [Parameter(Mandatory)] $Config,
        [Parameter(Mandatory)] $State,
        [Parameter(Mandatory)][string]$Token,
        [Parameter(Mandatory)] $CommandId,
        [Parameter(Mandatory)] $Result
    )
    $url  = Resolve-Url -Config $Config -Template $Config.server.commandResultPath
    $body = @{
        command_id  = $CommandId
        status      = $Result.status
        message     = $Result.message
        data        = $Result.data
        executed_at = $Result.executed_at
    }
    Invoke-AgentRequest -Config $Config -Method POST -Url $url -Token $Token -Body $body | Out-Null
}
