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
$trackedProcessIds = @()
$launchProcessExitedAtUtc = $null
$shutdownAction = 'not-requested'
$started = Get-Date
$config = $null
$scenarioResult = $null

function Save-UiAutomationSnapshot([string]$Name) {
    try {
        Add-Type -AssemblyName UIAutomationClient
        Add-Type -AssemblyName UIAutomationTypes
        $root = [System.Windows.Automation.AutomationElement]::RootElement
        $windows = $root.FindAll(
            [System.Windows.Automation.TreeScope]::Children,
            [System.Windows.Automation.Condition]::TrueCondition
        )
        $snapshot = @()
        foreach ($window in $windows) {
            try {
                $current = $window.Current
                $windowRecord = [ordered]@{
                    Name = $current.Name
                    ProcessId = $current.ProcessId
                    ControlType = $current.ControlType.ProgrammaticName
                    AutomationId = $current.AutomationId
                    ClassName = $current.ClassName
                    Children = @()
                }
                $controls = $window.FindAll(
                    [System.Windows.Automation.TreeScope]::Descendants,
                    [System.Windows.Automation.Condition]::TrueCondition
                )
                $limit = [Math]::Min($controls.Count, 500)
                for ($i = 0; $i -lt $limit; $i++) {
                    try {
                        $control = $controls.Item($i).Current
                        $rect = $control.BoundingRectangle
                        $windowRecord.Children += [pscustomobject]@{
                            Name = $control.Name
                            ProcessId = $control.ProcessId
                            ControlType = $control.ControlType.ProgrammaticName
                            AutomationId = $control.AutomationId
                            ClassName = $control.ClassName
                            IsEnabled = $control.IsEnabled
                            IsOffscreen = $control.IsOffscreen
                            Bounds = @{ X = $rect.X; Y = $rect.Y; Width = $rect.Width; Height = $rect.Height }
                        }
                    } catch {}
                }
                $snapshot += [pscustomobject]$windowRecord
            } catch {}
        }
        $file = Join-Path $outputDir ($Name + '.json')
        $snapshot | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $file -Encoding UTF8
        return $file
    } catch {
        Write-Warning "UI Automation snapshot failed: $($_.Exception.Message)"
        return $null
    }
}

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

function Get-ProcessTreeIds([int[]]$RootIds, [int[]]$KnownIds) {
    $ids = @($KnownIds | Select-Object -Unique)
    try {
        $all = @(Get-CimInstance -ClassName Win32_Process -ErrorAction Stop)
        $changed = $true
        while ($changed) {
            $changed = $false
            foreach ($item in $all) {
                $candidate = [int]$item.ProcessId
                if ($candidate -notin $ids -and [int]$item.ParentProcessId -in $ids) {
                    $ids += $candidate
                    $changed = $true
                }
            }
        }
    } catch {
        Write-Warning "Could not refresh child-process inventory: $($_.Exception.Message)"
    }
    return @($ids | Select-Object -Unique)
}

function Get-ActiveTrackedProcessIds([int[]]$Ids) {
    $active = @()
    foreach ($id in $Ids) {
        if (Get-Process -Id $id -ErrorAction SilentlyContinue) { $active += [int]$id }
    }
    return $active
}

function Request-TrackedProcessShutdown([int[]]$Ids) {
    foreach ($id in @($Ids | Select-Object -Unique)) {
        try {
            $trackedProcess = Get-Process -Id $id -ErrorAction Stop
            if (-not $trackedProcess.HasExited -and $trackedProcess.MainWindowHandle -ne 0) {
                $null = $trackedProcess.CloseMainWindow()
            }
        } catch {
            Write-Verbose "Could not request graceful close for process ${id}: $($_.Exception.Message)"
        }
    }
}

function Stop-TrackedProcessTree([int[]]$Ids) {
    $uniqueIds = @($Ids | Select-Object -Unique)
    $parentById = @{}
    try {
        foreach ($item in @(Get-CimInstance -ClassName Win32_Process -ErrorAction Stop)) {
            $parentById[[int]$item.ProcessId] = [int]$item.ParentProcessId
        }
    } catch {
        Write-Warning "Could not inspect process ancestry before cleanup: $($_.Exception.Message)"
    }
    $ordered = foreach ($id in $uniqueIds) {
        $depth = 0
        $parent = $parentById[[int]$id]
        $seen = @([int]$id)
        while ($parent -and $parent -in $uniqueIds -and $parent -notin $seen) {
            $depth++
            $seen += [int]$parent
            $parent = $parentById[[int]$parent]
        }
        [pscustomobject]@{ Id = [int]$id; Depth = $depth }
    }
    foreach ($entry in @($ordered | Sort-Object -Property Depth -Descending)) {
        Stop-Process -Id $entry.Id -Force -ErrorAction SilentlyContinue
    }
}

try {
    New-Item -ItemType Directory -Force -Path $screenshotDir | Out-Null
    Start-Transcript -LiteralPath $logPath -Force | Out-Null
    $config = Get-Content -LiteralPath $ConfigPath -Raw | ConvertFrom-Json
    $inputRoot = Split-Path -Parent $ConfigPath
    $sourcePath = Join-Path $inputRoot ([string]$config.AppRelativePath)
    if (-not (Test-Path -LiteralPath $sourcePath -PathType Leaf)) {
        throw "Input application not found: $sourcePath"
    }

    $guestAppDir = Join-Path (Join-Path $env:TEMP 'EmulatorWindows') ([string]$config.SessionId)
    New-Item -ItemType Directory -Force -Path $guestAppDir | Out-Null
    if ([bool]$config.IncludeSiblingFiles) {
        $sourceAppDir = Join-Path $inputRoot 'app'
        Get-ChildItem -LiteralPath $sourceAppDir -Force |
            Copy-Item -Destination $guestAppDir -Recurse -Force
    } else {
        Copy-Item -LiteralPath $sourcePath -Destination (Join-Path $guestAppDir ([string]$config.AppFileName)) -Force
    }
    $guestAppPath = Join-Path $guestAppDir ([string]$config.AppFileName)

    if ([bool]$config.Install) {
        $argumentLine = '/i "' + $guestAppPath + '"'
        $process = Start-Process -FilePath 'msiexec.exe' -ArgumentList $argumentLine -WorkingDirectory $guestAppDir -PassThru
    } else {
        $process = Start-Process -FilePath $guestAppPath -ArgumentList ([string]$config.Arguments) -WorkingDirectory $guestAppDir -PassThru
    }
    $processId = $process.Id
    $trackedProcessIds = @([int]$process.Id)
    Start-Sleep -Seconds 3
    $trackedProcessIds = Get-ProcessTreeIds -RootIds @([int]$process.Id) -KnownIds $trackedProcessIds
    $launchScreenshot = Save-DesktopScreenshot '01-after-launch'
    $launchUiSnapshot = Save-UiAutomationSnapshot 'ui-01-after-launch'

    if ($config.ScenarioFileName) {
        . 'C:\EmulatorInput\Invoke-UiScenario.ps1'
        $scenarioResult = Invoke-UiScenario -ScenarioPath (Join-Path $inputRoot ([string]$config.ScenarioFileName)) -ScreenshotAction {
            param($name)
            Save-DesktopScreenshot $name
        }
        $scenarioResult | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath (Join-Path $outputDir 'ui-scenario-results.json') -Encoding UTF8
        if ($scenarioResult.Status -ne 'passed') {
            $status = 'ui-test-failed'
            $exitCode = 2
            Stop-Process -Id $process.Id -Force -ErrorAction SilentlyContinue
        }
    }

    $deadline = (Get-Date).AddSeconds([int]$config.TimeoutSeconds)
    $gracefulShutdown = [bool]($scenarioResult -and $scenarioResult.Status -eq 'passed')
    if ($gracefulShutdown) {
        $trackedProcessIds = Get-ProcessTreeIds -RootIds @([int]$process.Id) -KnownIds $trackedProcessIds
        Request-TrackedProcessShutdown -Ids $trackedProcessIds
        $shutdownAction = 'graceful-close-requested'
        $deadline = (Get-Date).AddSeconds(5)
    }
    if ($scenarioResult -and $scenarioResult.Status -ne 'passed') {
        Write-Warning 'UI scenario failed; the tracked application process tree will be stopped.'
        $shutdownAction = 'forced-ui-failure-cleanup'
        Stop-TrackedProcessTree -Ids $trackedProcessIds
    } else {
        do {
            $trackedProcessIds = Get-ProcessTreeIds -RootIds @([int]$process.Id) -KnownIds $trackedProcessIds
            $activeIds = @(Get-ActiveTrackedProcessIds -Ids $trackedProcessIds)
            if ($activeIds.Count -eq 0) { break }
            if ((Get-Date) -ge $deadline) { break }
            Start-Sleep -Seconds 1
        } while ($true)
        if ($activeIds.Count -gt 0 -and -not $gracefulShutdown) {
            $status = 'timeout'
            $shutdownAction = 'forced-timeout-cleanup'
            Stop-TrackedProcessTree -Ids $trackedProcessIds
            $exitCode = 124
            Write-Warning "Application process tree exceeded timeout of $($config.TimeoutSeconds) seconds."
        } elseif ($activeIds.Count -gt 0 -and $gracefulShutdown) {
            $shutdownAction = 'forced-post-test-cleanup'
            Stop-TrackedProcessTree -Ids $trackedProcessIds
            $status = 'completed'
            $exitCode = 0
            Write-Warning 'UI scenario passed; remaining application processes were closed after the graceful shutdown window.'
        } else {
            $status = 'completed'
            $exitCode = if ($process.HasExited) { $process.ExitCode } else { 0 }
        }
    }
    if ($process.HasExited) { $launchProcessExitedAtUtc = (Get-Date).ToUniversalTime().ToString('o') }
    if ($status -eq 'completed' -and $process.HasExited -and $process.ExitCode -ne 0) {
        $status = 'nonzero-exit'
        $exitCode = $process.ExitCode
    }
    if ($scenarioResult -and $scenarioResult.Status -ne 'passed') { $status = 'ui-test-failed'; $exitCode = 2 }
} catch {
    Write-Error $_
    $status = 'error'
    $exitCode = 1
} finally {
    $finalScreenshot = Save-DesktopScreenshot '02-final'
    $finalUiSnapshot = Save-UiAutomationSnapshot 'ui-02-final'
    $crashEvents = @()
    try {
        $crashEvents = @(Get-WinEvent -FilterHashtable @{
            LogName = 'Application'
            Id = @(1000, 1001, 1002)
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
        IncludeSiblingFiles = if ($config) { [bool]$config.IncludeSiblingFiles } else { $false }
        NetworkingEnabled = if ($config) { [bool]$config.NetworkingEnabled } else { $false }
        UiScenarioStatus = if ($scenarioResult) { $scenarioResult.Status } else { 'not-run' }
        UiScenarioPassed = if ($scenarioResult) { $scenarioResult.Passed } else { 0 }
        UiScenarioFailed = if ($scenarioResult) { $scenarioResult.Failed } else { 0 }
        Status = $status
        ExitCode = $exitCode
        ProcessId = $processId
        TrackedProcessIds = @($trackedProcessIds)
        LaunchProcessExitedAtUtc = $launchProcessExitedAtUtc
        ShutdownAction = $shutdownAction
        StartedAtUtc = $started.ToUniversalTime().ToString('o')
        FinishedAtUtc = (Get-Date).ToUniversalTime().ToString('o')
        GuestComputerName = $env:COMPUTERNAME
        Screenshots = @($launchScreenshot, $finalScreenshot) | Where-Object { $_ }
        UiAutomationSnapshots = @($launchUiSnapshot, $finalUiSnapshot) | Where-Object { $_ }
        ApplicationEventCount = @($crashEvents).Count
    }
    $result | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $resultPath -Encoding UTF8
    try { Stop-Transcript | Out-Null } catch {}
    Write-Host "Session result saved to $resultPath"
}
exit $exitCode
