[CmdletBinding()]
param(
    [string]$ConfigPath = ".\bms.config.json"
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()

function Resolve-AbsolutePath {
    param([Parameter(Mandatory = $true)][string]$Path)

    if ([System.IO.Path]::IsPathRooted($Path)) {
        return $Path
    }

    return [System.IO.Path]::GetFullPath((Join-Path -Path (Get-Location) -ChildPath $Path))
}

function Load-Config {
    param([Parameter(Mandatory = $true)][string]$Path)

    if (-not (Test-Path -LiteralPath $Path)) {
        throw "Config file not found: $Path"
    }

    return Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json
}

function Save-Config {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][hashtable]$Config
    )

    $directory = Split-Path -Path $Path -Parent
    if ($directory -and -not (Test-Path -LiteralPath $directory)) {
        [void](New-Item -ItemType Directory -Path $directory -Force)
    }

    ($Config | ConvertTo-Json -Depth 8) | Set-Content -LiteralPath $Path
}

function Get-LogFilePath {
    param([Parameter(Mandatory = $true)]$Config)

    if ($null -ne $Config.PSObject.Properties["logFile"] -and -not [string]::IsNullOrWhiteSpace([string]$Config.logFile)) {
        return Resolve-AbsolutePath ([string]$Config.logFile)
    }

    return Resolve-AbsolutePath ".\logs\bms.log"
}

function Get-EventCodeFromUrl {
    param([Parameter(Mandatory = $true)][string]$Url)

    $match = [regex]::Match($Url, "/(ET\d+)(?:/|$)")
    if (-not $match.Success) {
        throw "Could not find event code in the link."
    }

    return $match.Groups[1].Value
}

function Build-BookingUrl {
    param(
        [Parameter(Mandatory = $true)][string]$Url,
        [Parameter(Mandatory = $true)][string]$DateCode
    )

    $trimmed = $Url.TrimEnd("/")
    if ($trimmed -match "/\d{8}$") {
        $replacement = "/" + $DateCode
        return ($trimmed -replace "/\d{8}$", $replacement)
    }

    return ($trimmed + "/" + $DateCode)
}

function Get-MovieLabelFromUrl {
    param([Parameter(Mandatory = $true)][string]$Url)

    $match = [regex]::Match($Url, "/movies/[^/]+/([^/]+)/buytickets/")
    if (-not $match.Success) {
        return "BookMyShow movie"
    }

    $slug = $match.Groups[1].Value -replace "-", " "
    $textInfo = (Get-Culture).TextInfo
    return $textInfo.ToTitleCase($slug.ToLowerInvariant())
}

$script:ConfigPathAbsolute = Resolve-AbsolutePath $ConfigPath
$script:WatcherScriptPath = Resolve-AbsolutePath ".\watch-bookmyshow.ps1"
$script:ConfigObject = Load-Config -Path $script:ConfigPathAbsolute
$script:LogFilePath = Get-LogFilePath -Config $script:ConfigObject
$script:WatcherProcess = $null
$script:LastLogHash = ""

if (-not (Test-Path -LiteralPath $script:WatcherScriptPath)) {
    throw "Watcher script not found: $script:WatcherScriptPath"
}

$form = New-Object System.Windows.Forms.Form
$form.Text = "BookMyShow Watcher"
$form.StartPosition = "CenterScreen"
$form.Size = New-Object System.Drawing.Size(860, 700)
$form.MinimumSize = New-Object System.Drawing.Size(860, 700)

$statusLabel = New-Object System.Windows.Forms.Label
$statusLabel.Left = 16
$statusLabel.Top = 16
$statusLabel.Width = 800
$statusLabel.Height = 24
$statusLabel.Text = "Status: idle"
[void]$form.Controls.Add($statusLabel)

$linkLabel = New-Object System.Windows.Forms.Label
$linkLabel.Left = 16
$linkLabel.Top = 52
$linkLabel.Width = 120
$linkLabel.Height = 24
$linkLabel.Text = "Booking Link"
[void]$form.Controls.Add($linkLabel)

$linkTextBox = New-Object System.Windows.Forms.TextBox
$linkTextBox.Left = 140
$linkTextBox.Top = 48
$linkTextBox.Width = 686
$linkTextBox.Text = [string]$script:ConfigObject.bookingPageUrl
[void]$form.Controls.Add($linkTextBox)

$keywordLabel = New-Object System.Windows.Forms.Label
$keywordLabel.Left = 16
$keywordLabel.Top = 88
$keywordLabel.Width = 120
$keywordLabel.Height = 24
$keywordLabel.Text = "Keyword"
[void]$form.Controls.Add($keywordLabel)

$keywordTextBox = New-Object System.Windows.Forms.TextBox
$keywordTextBox.Left = 140
$keywordTextBox.Top = 84
$keywordTextBox.Width = 260
$keywordTextBox.Text = [string]$script:ConfigObject.venuePattern
[void]$form.Controls.Add($keywordTextBox)

$dateLabel = New-Object System.Windows.Forms.Label
$dateLabel.Left = 420
$dateLabel.Top = 88
$dateLabel.Width = 80
$dateLabel.Height = 24
$dateLabel.Text = "Date"
[void]$form.Controls.Add($dateLabel)

$dateTextBox = New-Object System.Windows.Forms.TextBox
$dateTextBox.Left = 504
$dateTextBox.Top = 84
$dateTextBox.Width = 120
$dateTextBox.Text = [string]$script:ConfigObject.dateCode
[void]$form.Controls.Add($dateTextBox)

$pollLabel = New-Object System.Windows.Forms.Label
$pollLabel.Left = 644
$pollLabel.Top = 88
$pollLabel.Width = 80
$pollLabel.Height = 24
$pollLabel.Text = "Poll Sec"
[void]$form.Controls.Add($pollLabel)

$pollTextBox = New-Object System.Windows.Forms.TextBox
$pollTextBox.Left = 726
$pollTextBox.Top = 84
$pollTextBox.Width = 100
$pollTextBox.Text = [string]$script:ConfigObject.pollIntervalSeconds
[void]$form.Controls.Add($pollTextBox)

$outputBox = New-Object System.Windows.Forms.TextBox
$outputBox.Left = 16
$outputBox.Top = 128
$outputBox.Width = 810
$outputBox.Height = 480
$outputBox.Multiline = $true
$outputBox.ScrollBars = "Vertical"
$outputBox.ReadOnly = $true
$outputBox.WordWrap = $false
$outputBox.Font = New-Object System.Drawing.Font("Consolas", 9)
[void]$form.Controls.Add($outputBox)

$startButton = New-Object System.Windows.Forms.Button
$startButton.Left = 16
$startButton.Top = 620
$startButton.Width = 120
$startButton.Height = 32
$startButton.Text = "Start Looking"
[void]$form.Controls.Add($startButton)

$stopButton = New-Object System.Windows.Forms.Button
$stopButton.Left = 150
$stopButton.Top = 620
$stopButton.Width = 120
$stopButton.Height = 32
$stopButton.Text = "Stop Looking"
[void]$form.Controls.Add($stopButton)

$clearButton = New-Object System.Windows.Forms.Button
$clearButton.Left = 284
$clearButton.Top = 620
$clearButton.Width = 100
$clearButton.Height = 32
$clearButton.Text = "Clear Output"
[void]$form.Controls.Add($clearButton)

$saveButton = New-Object System.Windows.Forms.Button
$saveButton.Left = 398
$saveButton.Top = 620
$saveButton.Width = 100
$saveButton.Height = 32
$saveButton.Text = "Save Input"
[void]$form.Controls.Add($saveButton)

function Append-Output {
    param([Parameter(Mandatory = $true)][string]$Text)

    if ($outputBox.TextLength -gt 0) {
        [void]$outputBox.AppendText([Environment]::NewLine)
    }

    [void]$outputBox.AppendText($Text)
    $outputBox.SelectionStart = $outputBox.TextLength
    $outputBox.ScrollToCaret()
}

function Refresh-LogView {
    if (-not (Test-Path -LiteralPath $script:LogFilePath)) {
        return
    }

    $lines = @(Get-Content -LiteralPath $script:LogFilePath -Tail 60 -ErrorAction SilentlyContinue)
    $joined = $lines -join [Environment]::NewLine

    if ($joined -ne $script:LastLogHash) {
        $script:LastLogHash = $joined
        $outputBox.Lines = $lines
        $outputBox.SelectionStart = $outputBox.TextLength
        $outputBox.ScrollToCaret()
    }
}

function Get-UpdatedConfig {
    $link = $linkTextBox.Text.Trim()
    $keyword = $keywordTextBox.Text.Trim()
    $dateCode = $dateTextBox.Text.Trim()

    if ([string]::IsNullOrWhiteSpace($link)) {
        throw "Booking link is required."
    }

    if ([string]::IsNullOrWhiteSpace($keyword)) {
        throw "Keyword is required."
    }

    if ($dateCode -notmatch "^\d{8}$") {
        throw "Date must be in YYYYMMDD format."
    }

    $pollInterval = 60
    if (-not [int]::TryParse($pollTextBox.Text.Trim(), [ref]$pollInterval) -or $pollInterval -lt 5) {
        throw "Poll seconds must be a number >= 5."
    }

    $eventCode = Get-EventCodeFromUrl -Url $link
    $bookingUrl = Build-BookingUrl -Url $link -DateCode $dateCode
    $movieLabel = Get-MovieLabelFromUrl -Url $bookingUrl

    return @{
        watchMode                = "browser"
        movieLabel               = $movieLabel
        eventCode                = $eventCode
        regionCode               = [string]$script:ConfigObject.regionCode
        dateCode                 = $dateCode
        venuePattern             = $keyword
        venueCode                = [string]$script:ConfigObject.venueCode
        pollIntervalSeconds      = $pollInterval
        bookingPageUrl           = $bookingUrl
        openBookingPageOnMatch   = [bool]$script:ConfigObject.openBookingPageOnMatch
        stopAfterFirstAlert      = [bool]$script:ConfigObject.stopAfterFirstAlert
        repeatAlertsForSameMatch = [bool]$script:ConfigObject.repeatAlertsForSameMatch
        ntfy                     = @{
            enabled = [bool]$script:ConfigObject.ntfy.enabled
            server  = [string]$script:ConfigObject.ntfy.server
            topic   = [string]$script:ConfigObject.ntfy.topic
            token   = [string]$script:ConfigObject.ntfy.token
        }
        webhook                  = @{
            enabled = [bool]$script:ConfigObject.webhook.enabled
            url     = [string]$script:ConfigObject.webhook.url
        }
        stateFile                = [string]$script:ConfigObject.stateFile
        logFile                  = [string]$script:ConfigObject.logFile
    }
}

function Save-CurrentInput {
    $updatedConfig = Get-UpdatedConfig
    Save-Config -Path $script:ConfigPathAbsolute -Config $updatedConfig
    $script:ConfigObject = Load-Config -Path $script:ConfigPathAbsolute
    $script:LogFilePath = Get-LogFilePath -Config $script:ConfigObject
    $statusLabel.Text = "Status: input saved"
    Append-Output ("Saved config for " + [string]$script:ConfigObject.bookingPageUrl)
}

function Start-Watcher {
    if ($null -ne $script:WatcherProcess -and -not $script:WatcherProcess.HasExited) {
        $statusLabel.Text = "Status: already running"
        return
    }

    Save-CurrentInput

    $process = Start-Process -FilePath "powershell.exe" -ArgumentList @(
        "-WindowStyle", "Hidden",
        "-ExecutionPolicy", "Bypass",
        "-File", $script:WatcherScriptPath,
        "-ConfigPath", $script:ConfigPathAbsolute
    ) -WorkingDirectory (Split-Path -Path $script:WatcherScriptPath -Parent) -PassThru

    $script:WatcherProcess = $process
    $statusLabel.Text = "Status: running"
    Append-Output ("Started watcher. PID=" + $process.Id)
}

function Stop-Watcher {
    if ($null -ne $script:WatcherProcess -and -not $script:WatcherProcess.HasExited) {
        Stop-Process -Id $script:WatcherProcess.Id -Force
        $script:WatcherProcess = $null
        $statusLabel.Text = "Status: stopped"
        Append-Output "Watcher stopped."
        return
    }

    $statusLabel.Text = "Status: not running"
}

$startButton.Add_Click({
    try {
        Start-Watcher
    } catch {
        [System.Windows.Forms.MessageBox]::Show($_.Exception.Message, "Start failed")
    }
})

$stopButton.Add_Click({
    try {
        Stop-Watcher
    } catch {
        [System.Windows.Forms.MessageBox]::Show($_.Exception.Message, "Stop failed")
    }
})

$saveButton.Add_Click({
    try {
        Save-CurrentInput
    } catch {
        [System.Windows.Forms.MessageBox]::Show($_.Exception.Message, "Save failed")
    }
})

$clearButton.Add_Click({
    $outputBox.Clear()
    $script:LastLogHash = ""
})

$timer = New-Object System.Windows.Forms.Timer
$timer.Interval = 1500
$timer.Add_Tick({
    Refresh-LogView

    if ($null -ne $script:WatcherProcess) {
        if ($script:WatcherProcess.HasExited) {
            $statusLabel.Text = "Status: watcher exited"
            $script:WatcherProcess = $null
        } else {
            $statusLabel.Text = "Status: running"
        }
    }
})
$timer.Start()

$form.Add_Shown({
    $statusLabel.Text = "Status: ready"
})

$form.Add_FormClosing({
    $timer.Stop()
    try {
        Stop-Watcher
    } catch {
    }
})

[System.Windows.Forms.Application]::Run($form)
