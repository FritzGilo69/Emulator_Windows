[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$ConfigPath
)

$ErrorActionPreference = 'Stop'
$outputDir = 'C:\EmulatorOutput'
$logPath = Join-Path $outputDir 'guest-transcript.txt'
$resultPath = Join-Path $outputDir 'result.json'
$screenshotDir = Join-Path $outputDir 'screenshots'
$exitCode = 1
$status = 'failed'
$processId = $null
$started = Get-Date
$config = $null

function Save-DesktopScreenshot([string]$Name) {
    try {
        Add-Type -AssemblyName System.Windows.Forms
        Add-Type -AssemblyName System.Drawing
        $bounds = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
        $bitmap = New-Object System.Drawing.Bitmap($bounds.Width, $bounds.Height)
        $graphics = [System.Drawing.Graphics]::FromImage($bitmap)
        $graphics.CopyFromScreen($bounds.Location, [System.Drawing.Point]::Empty, $bounds.Size)
        $file = Join-Path $screenshotDir ($Name + '.png')
        $bitmap.Save($file, [System.Drawing.Imaging.ImageFormat]::Png)
        $graphics.Dispose()
        $bitmap.Dispose()
        return $file
    } catch {
        Write-Warning "Screenshot capture failed: $($_.Exception.Message)"
        return $null
    }
}

try {
    New-Item -ItemType Directory -Force -Path $screenshotDir | Out-Null
    Start-Transcript -LiteralPath $logPath -Force | Out-Null
    $config = Get-Content -LiteralPath $ConfigPath -Raw | ConvertFrom-Json
    $sourcePath = Join-Path (Split-Path -Parent $ConfigPath) ([string]$config.AppFileName)
    if (-not (Test-Path -LiteralPath $sourcePath -PathType Leaf)) {
        throw "Input application not found: $sourcePath"
    }

    $guestAppDir = Join-Path $env:TEMP ("EmulatorWindows\" + [string]$config.SessionId)
    New-Item -ItemType Directory -Force -Path $guestAppDir | Out-Null
    $guestAppPath = Join-Path $guestAppDir ([string]$config.AppFileName)
    Copy-Item -LiteralPath $sourcePath -Destination $guestAppPath -Force

    if ([bool]$config.Install) {
        $argumentLine = '/i "' + $guestAppPath + '"'
        $process = Start-Process -FilePath 'msiexec.exe' -ArgumentList $argumentLine -PassThru
    } else {
        $process = Start-Process -FilePath $guestAppPath -ArgumentList ([string]$config.Arguments) -PassThru
    }
    $processId = $process.Id
    Start-Sleep -Seconds 3
    $launchScreenshot = Save-DesktopScreenshot '01-after-launch'

    $timeoutMs = [int]$config.TimeoutSeconds * 1000
    if (-not $process.WaitForExit($timeoutMs)) {
        $status = 'timeout'
        Stop-Process -Id $process.Id -Force -ErrorAction SilentlyContinue
        $exitCode = 124
        Write-Warning "Application exceeded timeout of $($config.TimeoutSeconds) seconds."
    } else {
        $exitCode = $process.ExitCode
        $status = if ($exitCode -eq 0) { 'completed' } else { 'nonzero-exit' }
    }
} catch {
    Write-Error $_
    $status = 'error'
    $exitCode = 1
} finally {
    $finalScreenshot = Save-DesktopScreenshot '02-final'
    $crashEvents = @()
    try {
        $crashEvents = @(Get-WinEvent -FilterHashtable @{
            LogName = 'Application'
            Id = @(1000, 1001)
            StartTime = $started
        } -ErrorAction SilentlyContinue | Select-Object -First 25 TimeCreated, Id, ProviderName, LevelDisplayName, Message)
        $crashEvents | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath (Join-Path $outputDir 'application-events.json') -Encoding UTF8
    } catch {
        Write-Warning "Could not collect application events: $($_.Exception.Message)"
    }
    $result = [ordered]@{
        SessionId = if ($config) { $config.SessionId } else { $null }
        AppFileName = if ($config) { $config.AppFileName } else { $null }
        Install = if ($config) { [bool]$config.Install } else { $false }
        Status = $status
        ExitCode = $exitCode
        ProcessId = $processId
        StartedAtUtc = $started.ToUniversalTime().ToString('o')
        FinishedAtUtc = (Get-Date).ToUniversalTime().ToString('o')
        GuestComputerName = $env:COMPUTERNAME
        Screenshots = @($launchScreenshot, $finalScreenshot) | Where-Object { $_ }
        ApplicationEventCount = @($crashEvents).Count
    }
    $result | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $resultPath -Encoding UTF8
    try { Stop-Transcript | Out-Null } catch {}
    Write-Host "Session result saved to $resultPath"
}
exit $exitCode
