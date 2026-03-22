[CmdletBinding()]
param(
    [string]$ConfigPath = ".\bms.config.json",
    [switch]$ListRegions,
    [switch]$RunOnce
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

function Resolve-AbsolutePath {
    param([Parameter(Mandatory = $true)][string]$Path)

    if ([System.IO.Path]::IsPathRooted($Path)) {
        return $Path
    }

    return [System.IO.Path]::GetFullPath((Join-Path -Path (Get-Location) -ChildPath $Path))
}

function Write-Log {
    param(
        [Parameter(Mandatory = $true)][string]$Message,
        [string]$LogPath
    )

    $timestamped = "[{0}] {1}" -f (Get-Date -Format "yyyy-MM-dd HH:mm:ss"), $Message
    Write-Host $timestamped

    if ($LogPath) {
        Add-Content -Path $LogPath -Value $timestamped
    }
}

function Load-JsonFile {
    param([Parameter(Mandatory = $true)][string]$Path)

    if (-not (Test-Path -LiteralPath $Path)) {
        throw "Config file not found: $Path"
    }

    return Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json
}

function Ensure-Directory {
    param([Parameter(Mandatory = $true)][string]$FilePath)

    $directory = Split-Path -Path $FilePath -Parent
    if ($directory -and -not (Test-Path -LiteralPath $directory)) {
        [void](New-Item -ItemType Directory -Path $directory -Force)
    }
}

function Normalize-Text {
    param([AllowNull()][string]$Value)

    if ([string]::IsNullOrWhiteSpace($Value)) {
        return ""
    }

    return (($Value.ToLowerInvariant() -replace "[^a-z0-9]+", " ").Trim())
}

function Get-RegionList {
    $uri = "https://in.bookmyshow.com/api/explore/de/regions"
    $headers = @{
        "Accept" = "application/json"
        "User-Agent" = "Mozilla/5.0"
    }

    return Invoke-RestMethod -Method Get -Uri $uri -Headers $headers -TimeoutSec 30
}

function Get-JsonFromUrl {
    param([Parameter(Mandatory = $true)][string]$Url)

    $responseText = & curl.exe --silent --show-error --fail --location --max-time 15 $Url
    if ([string]::IsNullOrWhiteSpace($responseText)) {
        throw "Empty JSON response from: $Url"
    }

    return $responseText | ConvertFrom-Json
}

function Get-ShowData {
    param([Parameter(Mandatory = $true)][pscustomobject]$Config)

    $baseUri = "https://in.bookmyshow.com/pwa/api/de/showtimes/byevent"
    $uri = "{0}?regionCode={1}&subCode=&eventCode={2}&dateCode={3}" -f `
        $baseUri, `
        [System.Uri]::EscapeDataString([string]$Config.regionCode), `
        [System.Uri]::EscapeDataString([string]$Config.eventCode), `
        [System.Uri]::EscapeDataString([string]$Config.dateCode)

    return Get-JsonFromUrl -Url $uri
}

function Get-PageContent {
    param([Parameter(Mandatory = $true)][string]$Url)

    $responseText = & curl.exe `
        --silent `
        --show-error `
        --fail `
        --location `
        --max-time 30 `
        --header "accept: text/html,application/xhtml+xml,application/xml;q=0.9,image/avif,image/webp,*/*;q=0.8" `
        --header "accept-language: en-IN,en;q=0.9" `
        --header "user-agent: Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/134.0.0.0 Safari/537.36" `
        $Url

    if ([string]::IsNullOrWhiteSpace($responseText)) {
        throw "Empty page response from BookMyShow."
    }

    return [string]$responseText
}

function Invoke-DevToolsPut {
    param([Parameter(Mandatory = $true)][string]$Url)

    $responseText = & curl.exe --silent --show-error --fail --location --request PUT --max-time 15 $Url
    if ([string]::IsNullOrWhiteSpace($responseText)) {
        throw "Empty devtools response from: $Url"
    }

    return $responseText | ConvertFrom-Json
}

function Get-EdgePath {
    $candidates = @(
        "C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe",
        "C:\Program Files\Microsoft\Edge\Application\msedge.exe"
    )

    foreach ($candidate in $candidates) {
        if (Test-Path -LiteralPath $candidate) {
            return $candidate
        }
    }

    throw "Microsoft Edge not found."
}

function Get-DebugPort {
    param([Parameter(Mandatory = $true)][pscustomobject]$Config)

    if ($null -ne $Config.PSObject.Properties["debugPort"] -and [int]$Config.debugPort -gt 0) {
        return [int]$Config.debugPort
    }

    return 9222
}

function Get-EdgeProfileDir {
    param([Parameter(Mandatory = $true)][pscustomobject]$Config)

    if ($null -ne $Config.PSObject.Properties["edgeProfileDir"] -and -not [string]::IsNullOrWhiteSpace([string]$Config.edgeProfileDir)) {
        return Resolve-AbsolutePath ([string]$Config.edgeProfileDir)
    }

    return Resolve-AbsolutePath ".\.edge-bms-profile"
}

function Ensure-EdgeDebugSession {
    param([Parameter(Mandatory = $true)][pscustomobject]$Config)

    $port = Get-DebugPort -Config $Config

    try {
        $null = Get-JsonFromUrl -Url ("http://127.0.0.1:{0}/json/version" -f $port)
        return
    } catch {
    }

    $edgePath = Get-EdgePath
    $profileDir = Get-EdgeProfileDir -Config $Config
    Ensure-Directory -FilePath (Join-Path $profileDir "placeholder.txt")

    Start-Process -FilePath $edgePath -ArgumentList @(
        "--remote-debugging-port=$port",
        "--user-data-dir=$profileDir",
        "--no-first-run",
        "--new-window",
        "about:blank"
    ) | Out-Null

    for ($i = 0; $i -lt 20; $i++) {
        Start-Sleep -Milliseconds 500
        try {
            $null = Get-JsonFromUrl -Url ("http://127.0.0.1:{0}/json/version" -f $port)
            return
        } catch {
        }
    }

    throw "Edge devtools endpoint did not start."
}

function Get-DevToolsTargets {
    param([Parameter(Mandatory = $true)][pscustomobject]$Config)

    $port = Get-DebugPort -Config $Config
    return @(Get-JsonFromUrl -Url ("http://127.0.0.1:{0}/json/list" -f $port))
}

function Open-BookingTab {
    param([Parameter(Mandatory = $true)][pscustomobject]$Config)

    $port = Get-DebugPort -Config $Config
    $encodedUrl = [System.Uri]::EscapeUriString([string]$Config.bookingPageUrl)
    return Invoke-DevToolsPut -Url ("http://127.0.0.1:{0}/json/new?{1}" -f $port, $encodedUrl)
}

function Get-BookingTarget {
    param([Parameter(Mandatory = $true)][pscustomobject]$Config)

    $targets = Get-DevToolsTargets -Config $Config
    $pageUrl = [string]$Config.bookingPageUrl

    foreach ($target in $targets) {
        if ($target.type -eq "page" -and [string]$target.url -eq $pageUrl) {
            return $target
        }
    }

    return Open-BookingTab -Config $Config
}

function Invoke-DevToolsEvaluate {
    param(
        [Parameter(Mandatory = $true)][string]$WebSocketUrl,
        [Parameter(Mandatory = $true)][string]$Expression
    )

    $ws = [System.Net.WebSockets.ClientWebSocket]::new()
    $cts = [System.Threading.CancellationTokenSource]::new()
    [void]$ws.ConnectAsync([Uri]$WebSocketUrl, $cts.Token).GetAwaiter().GetResult()

    try {
        $payload = @{
            id     = 1
            method = "Runtime.evaluate"
            params = @{
                expression    = $Expression
                returnByValue = $true
            }
        }

        $json = $payload | ConvertTo-Json -Depth 6
        $bytes = [System.Text.Encoding]::UTF8.GetBytes($json)
        $segment = [ArraySegment[byte]]::new($bytes)
        [void]$ws.SendAsync($segment, [System.Net.WebSockets.WebSocketMessageType]::Text, $true, $cts.Token).GetAwaiter().GetResult()

        $buffer = New-Object byte[] 65536
        while ($true) {
            $builder = New-Object System.Text.StringBuilder
            while ($true) {
                $recv = $ws.ReceiveAsync([ArraySegment[byte]]::new($buffer), $cts.Token).GetAwaiter().GetResult()
                if ($recv.Count -gt 0) {
                    [void]$builder.Append([System.Text.Encoding]::UTF8.GetString($buffer, 0, $recv.Count))
                }
                if ($recv.EndOfMessage) {
                    break
                }
            }

            $text = $builder.ToString()
            if ([string]::IsNullOrWhiteSpace($text)) {
                continue
            }

            $message = $text | ConvertFrom-Json
            if ($null -ne $message.id -and [int]$message.id -eq 1) {
                if ($null -ne $message.PSObject.Properties["error"] -and $null -ne $message.error) {
                    throw ("CDP evaluate failed: {0}" -f ($message.error | ConvertTo-Json -Compress))
                }

                if ($null -ne $message.PSObject.Properties["result"] -and
                    $null -ne $message.result.PSObject.Properties["result"] -and
                    $null -ne $message.result.result.PSObject.Properties["value"]) {
                    return [string]$message.result.result.value
                }

                return ""
            }
        }
    } finally {
        $ws.Dispose()
    }
}

function Get-RenderedBookingPageText {
    param([Parameter(Mandatory = $true)][pscustomobject]$Config)

    Ensure-EdgeDebugSession -Config $Config
    $target = Get-BookingTarget -Config $Config

    Start-Sleep -Seconds 3

    $expression = "(document.body ? document.body.innerText : document.documentElement.innerText) || ''"
    return Invoke-DevToolsEvaluate -WebSocketUrl ([string]$target.webSocketDebuggerUrl) -Expression $expression
}

function Get-VenuesFromResponse {
    param([Parameter(Mandatory = $true)]$Response)

    $showDetails = @($Response.BookMyShow.ShowDetails)
    $venues = @()

    foreach ($detail in $showDetails) {
        if ($null -ne $detail.Venues) {
            $venues += @($detail.Venues)
        }
    }

    return $venues
}

function Match-Venues {
    param(
        [Parameter(Mandatory = $true)][array]$Venues,
        [Parameter(Mandatory = $true)][pscustomobject]$Config
    )

    $venueCode = ""
    if ($null -ne $Config.PSObject.Properties["venueCode"]) {
        $venueCode = [string]$Config.venueCode
    }

    $venuePattern = ""
    if ($null -ne $Config.PSObject.Properties["venuePattern"]) {
        $venuePattern = Normalize-Text ([string]$Config.venuePattern)
    }

    if ([string]::IsNullOrWhiteSpace($venueCode) -and [string]::IsNullOrWhiteSpace($venuePattern)) {
        throw "Set either venueCode or venuePattern in the config."
    }

    $matches = foreach ($venue in $Venues) {
        $name = [string]$venue.VenueName
        $code = [string]$venue.VenueCode
        $nameMatches = $true
        $codeMatches = $true

        if (-not [string]::IsNullOrWhiteSpace($venuePattern)) {
            $nameMatches = (Normalize-Text $name).Contains($venuePattern)
        }

        if (-not [string]::IsNullOrWhiteSpace($venueCode)) {
            $codeMatches = $code -eq $venueCode
        }

        if ($nameMatches -and $codeMatches) {
            [pscustomobject]@{
                VenueName = $name
                VenueCode = $code
                RawVenue  = $venue
            }
        }
    }

    return @($matches)
}

function Get-StateFilePath {
    param([Parameter(Mandatory = $true)][pscustomobject]$Config)

    if ($null -ne $Config.PSObject.Properties["stateFile"]) {
        return Resolve-AbsolutePath ([string]$Config.stateFile)
    }

    return Resolve-AbsolutePath ".\.state\bms-state.json"
}

function Load-State {
    param([Parameter(Mandatory = $true)][string]$Path)

    if (-not (Test-Path -LiteralPath $Path)) {
        return [pscustomobject]@{}
    }

    return Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json
}

function Save-State {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][pscustomobject]$State
    )

    Ensure-Directory -FilePath $Path
    $State | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $Path
}

function Get-AlertKey {
    param(
        [Parameter(Mandatory = $true)][pscustomobject]$Config,
        [Parameter(Mandatory = $true)][array]$Matches
    )

    $joinedVenues = ($Matches | Sort-Object VenueCode, VenueName | ForEach-Object {
        "{0}:{1}" -f $_.VenueCode, $_.VenueName
    }) -join "|"

    return "{0}|{1}|{2}|{3}" -f $Config.eventCode, $Config.dateCode, $Config.regionCode, $joinedVenues
}

function Send-WindowsNotification {
    param(
        [Parameter(Mandatory = $true)][string]$Title,
        [Parameter(Mandatory = $true)][string]$Message
    )

    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing

    $notifyIcon = New-Object System.Windows.Forms.NotifyIcon
    $notifyIcon.Icon = [System.Drawing.SystemIcons]::Information
    $notifyIcon.BalloonTipTitle = $Title
    $notifyIcon.BalloonTipText = $Message
    $notifyIcon.Visible = $true
    $notifyIcon.ShowBalloonTip(10000)
    Start-Sleep -Seconds 10
    $notifyIcon.Dispose()
}

function Send-NtfyNotification {
    param(
        [Parameter(Mandatory = $true)][pscustomobject]$Config,
        [Parameter(Mandatory = $true)][string]$Title,
        [Parameter(Mandatory = $true)][string]$Message,
        [string]$LogPath
    )

    if ($null -eq $Config.PSObject.Properties["ntfy"]) {
        return
    }

    $ntfy = $Config.ntfy
    if ($null -eq $ntfy.PSObject.Properties["enabled"] -or -not [bool]$ntfy.enabled) {
        return
    }

    if ($null -eq $ntfy.PSObject.Properties["topic"] -or [string]::IsNullOrWhiteSpace([string]$ntfy.topic)) {
        Write-Log -Message "ntfy enabled but topic is missing." -LogPath $LogPath
        return
    }

    $server = "https://ntfy.sh"
    if ($null -ne $ntfy.PSObject.Properties["server"] -and -not [string]::IsNullOrWhiteSpace([string]$ntfy.server)) {
        $server = ([string]$ntfy.server).TrimEnd("/")
    }

    $topic = [System.Uri]::EscapeDataString([string]$ntfy.topic)
    $uri = "{0}/{1}" -f $server, $topic

    $arguments = @(
        "--silent",
        "--show-error",
        "--fail",
        "--location",
        "--max-time", "20",
        "--request", "POST",
        "--header", ("Title: {0}" -f $Title),
        "--header", "Priority: high",
        "--header", "Tags: tickets,movie",
        "--data-raw", $Message,
        $uri
    )

    if ($null -ne $ntfy.PSObject.Properties["token"] -and -not [string]::IsNullOrWhiteSpace([string]$ntfy.token)) {
        $arguments = @(
            "--silent",
            "--show-error",
            "--fail",
            "--location",
            "--max-time", "20",
            "--request", "POST",
            "--header", ("Title: {0}" -f $Title),
            "--header", "Priority: high",
            "--header", "Tags: tickets,movie",
            "--header", ("Authorization: Bearer {0}" -f [string]$ntfy.token),
            "--data-raw", $Message,
            $uri
        )
    }

    try {
        & curl.exe @arguments | Out-Null
        if ($LASTEXITCODE -ne 0) {
            throw "curl exit code $LASTEXITCODE"
        }
        Write-Log -Message "Phone notification sent via ntfy." -LogPath $LogPath
    } catch {
        Write-Log -Message "ntfy notification failed: $($_.Exception.Message)" -LogPath $LogPath
    }
}

function Send-WebhookNotification {
    param(
        [Parameter(Mandatory = $true)][pscustomobject]$Config,
        [Parameter(Mandatory = $true)][string]$Title,
        [Parameter(Mandatory = $true)][string]$Message,
        [string]$LogPath
    )

    if ($null -eq $Config.PSObject.Properties["webhook"]) {
        return
    }

    $webhook = $Config.webhook
    if ($null -eq $webhook.PSObject.Properties["enabled"] -or -not [bool]$webhook.enabled) {
        return
    }

    if ($null -eq $webhook.PSObject.Properties["url"] -or [string]::IsNullOrWhiteSpace([string]$webhook.url)) {
        Write-Log -Message "webhook enabled but url is missing." -LogPath $LogPath
        return
    }

    $payload = @{
        title   = $Title
        message = $Message
        movie   = [string]$Config.movieLabel
        date    = [string]$Config.dateCode
        venue   = [string]$Config.venuePattern
        url     = [string]$Config.bookingPageUrl
    } | ConvertTo-Json -Compress

    $arguments = @(
        "--silent",
        "--show-error",
        "--fail",
        "--location",
        "--max-time", "20",
        "--request", "POST",
        "--header", "Content-Type: application/json",
        "--data-raw", $payload,
        [string]$webhook.url
    )

    try {
        & curl.exe @arguments | Out-Null
        if ($LASTEXITCODE -ne 0) {
            throw "curl exit code $LASTEXITCODE"
        }
        Write-Log -Message "Phone notification sent via webhook." -LogPath $LogPath
    } catch {
        Write-Log -Message "Webhook notification failed: $($_.Exception.Message)" -LogPath $LogPath
    }
}

function Send-Notification {
    param(
        [Parameter(Mandatory = $true)][pscustomobject]$Config,
        [Parameter(Mandatory = $true)][string]$Message,
        [string]$LogPath
    )

    $title = "BookMyShow booking open"

    Write-Log -Message $Message -LogPath $LogPath

    try {
        [console]::Beep(1200, 700)
        Start-Sleep -Milliseconds 150
        [console]::Beep(1400, 700)
    } catch {
        Write-Log -Message "Beep failed: $($_.Exception.Message)" -LogPath $LogPath
    }

    try {
        Send-WindowsNotification -Title $title -Message $Message
    } catch {
        Write-Log -Message "Desktop notification failed: $($_.Exception.Message)" -LogPath $LogPath
    }

    Send-NtfyNotification -Config $Config -Title $title -Message $Message -LogPath $LogPath
    Send-WebhookNotification -Config $Config -Title $title -Message $Message -LogPath $LogPath

    if ($null -ne $Config.PSObject.Properties["bookingPageUrl"] -and -not [string]::IsNullOrWhiteSpace([string]$Config.bookingPageUrl)) {
        if ($null -ne $Config.PSObject.Properties["openBookingPageOnMatch"] -and [bool]$Config.openBookingPageOnMatch) {
            try {
                Start-Process ([string]$Config.bookingPageUrl)
            } catch {
                Write-Log -Message "Open booking page failed: $($_.Exception.Message)" -LogPath $LogPath
            }
        }
    }
}

function Validate-Config {
    param([Parameter(Mandatory = $true)][pscustomobject]$Config)

    $watchMode = "browser"
    if ($null -ne $Config.PSObject.Properties["watchMode"] -and -not [string]::IsNullOrWhiteSpace([string]$Config.watchMode)) {
        $watchMode = [string]$Config.watchMode
    }

    if ($watchMode -eq "api") {
        foreach ($required in @("eventCode", "regionCode", "dateCode")) {
            if ($null -eq $Config.PSObject.Properties[$required] -or [string]::IsNullOrWhiteSpace([string]$Config.$required)) {
                throw "Missing required config value: $required"
            }
        }

        if ([string]$Config.dateCode -notmatch "^\d{8}$") {
            throw "dateCode must be in YYYYMMDD format."
        }
    } elseif ($watchMode -eq "page" -or $watchMode -eq "browser") {
        if ($null -eq $Config.PSObject.Properties["bookingPageUrl"] -or [string]::IsNullOrWhiteSpace([string]$Config.bookingPageUrl)) {
            throw "Missing required config value: bookingPageUrl"
        }

        if ($null -eq $Config.PSObject.Properties["venuePattern"] -or [string]::IsNullOrWhiteSpace([string]$Config.venuePattern)) {
            throw "Missing required config value: venuePattern"
        }
    } else {
        throw "watchMode must be one of 'browser', 'page', or 'api'."
    }

    if ($null -eq $Config.PSObject.Properties["pollIntervalSeconds"] -or [int]$Config.pollIntervalSeconds -lt 5) {
        throw "pollIntervalSeconds must be at least 5."
    }
}

if ($ListRegions) {
    $regions = Get-RegionList
    $regions | ConvertTo-Json -Depth 8
    exit 0
}

$configPathAbsolute = Resolve-AbsolutePath $ConfigPath
$config = Load-JsonFile -Path $configPathAbsolute
Validate-Config -Config $config

$watchMode = "browser"
if ($null -ne $config.PSObject.Properties["watchMode"] -and -not [string]::IsNullOrWhiteSpace([string]$config.watchMode)) {
    $watchMode = [string]$config.watchMode
}

$logPath = $null
if ($null -ne $config.PSObject.Properties["logFile"] -and -not [string]::IsNullOrWhiteSpace([string]$config.logFile)) {
    $logPath = Resolve-AbsolutePath ([string]$config.logFile)
    Ensure-Directory -FilePath $logPath
}

$statePath = Get-StateFilePath -Config $config
$stopAfterFirstAlert = $true
if ($null -ne $config.PSObject.Properties["stopAfterFirstAlert"]) {
    $stopAfterFirstAlert = [bool]$config.stopAfterFirstAlert
}

$repeatAlertsForSameMatch = $false
if ($null -ne $config.PSObject.Properties["repeatAlertsForSameMatch"]) {
    $repeatAlertsForSameMatch = [bool]$config.repeatAlertsForSameMatch
}

$movieLabel = [string]$config.eventCode
if ($null -ne $config.PSObject.Properties["movieLabel"] -and -not [string]::IsNullOrWhiteSpace([string]$config.movieLabel)) {
    $movieLabel = [string]$config.movieLabel
}

if ($watchMode -eq "api") {
    Write-Log -Message ("Watching event {0} in region {1} for date {2} using api mode" -f $movieLabel, $config.regionCode, $config.dateCode) -LogPath $logPath
} elseif ($watchMode -eq "browser") {
    Write-Log -Message ("Watching booking page for {0} using browser mode" -f $movieLabel) -LogPath $logPath
} else {
    Write-Log -Message ("Watching booking page for {0} using page mode" -f $movieLabel) -LogPath $logPath
}

while ($true) {
    $state = Load-State -Path $statePath

    try {
        $matches = @()

        if ($watchMode -eq "api") {
            $response = Get-ShowData -Config $config
            $venues = Get-VenuesFromResponse -Response $response
            $matches = Match-Venues -Venues $venues -Config $config
        } elseif ($watchMode -eq "browser") {
            $pageContent = Get-RenderedBookingPageText -Config $config
            $normalizedPage = Normalize-Text $pageContent
            $needle = Normalize-Text ([string]$config.venuePattern)

            if ($normalizedPage.Contains($needle)) {
                $matches = @(
                    [pscustomobject]@{
                        VenueName = [string]$config.venuePattern
                        VenueCode = ""
                        RawVenue  = $null
                    }
                )
            } elseif ($normalizedPage.Contains("request unsuccessful") -or $normalizedPage.Contains("access denied") -or $normalizedPage.Contains("forbidden")) {
                throw "BookMyShow is showing a browser-side block page. Open the Edge window and clear the challenge there."
            }
        } else {
            $pageContent = Get-PageContent -Url ([string]$config.bookingPageUrl)
            $normalizedPage = Normalize-Text $pageContent
            $needle = Normalize-Text ([string]$config.venuePattern)

            if (-not [string]::IsNullOrWhiteSpace($needle) -and $normalizedPage.Contains($needle)) {
                $matches = @(
                    [pscustomobject]@{
                        VenueName = [string]$config.venuePattern
                        VenueCode = ""
                        RawVenue  = $null
                    }
                )
            }
        }

        if ($matches.Count -gt 0) {
            $alertKey = Get-AlertKey -Config $config -Matches $matches
            $previousKey = ""
            if ($null -ne $state.PSObject.Properties["lastAlertKey"]) {
                $previousKey = [string]$state.lastAlertKey
            }

            if ($repeatAlertsForSameMatch -or $alertKey -ne $previousKey) {
                $venueList = ($matches | ForEach-Object { $_.VenueName }) -join ", "
                $message = "{0} opened on BookMyShow for {1} at {2}." -f $movieLabel, $config.dateCode, $venueList
                Send-Notification -Config $config -Message $message -LogPath $logPath

                $newState = [pscustomobject]@{
                    lastAlertKey = $alertKey
                    lastAlertAt  = (Get-Date).ToString("o")
                    lastMatches   = $matches
                }
                Save-State -Path $statePath -State $newState

                if ($stopAfterFirstAlert) {
                    break
                }
            } else {
                Write-Log -Message ("Match still present. Alert already sent for: {0}" -f (($matches | ForEach-Object { $_.VenueName }) -join ", ")) -LogPath $logPath
            }
        } else {
            Write-Log -Message "No matching venue yet." -LogPath $logPath
        }
    } catch {
        Write-Log -Message ("Check failed: {0}" -f $_.Exception.Message) -LogPath $logPath
    }

    if ($RunOnce) {
        break
    }

    Start-Sleep -Seconds ([int]$config.pollIntervalSeconds)
}
