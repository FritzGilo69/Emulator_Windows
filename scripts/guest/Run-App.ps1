[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$ConfigPath
)

$ErrorActionPreference = 'Stop'
$outputDir = 'C:\EmulatorOutput'
$logPath = Join-Path $outputDir 'guest-transcript.txt'
$resultPath = Join-Path $outputDir 'result.json'
$statusPath = Join-Path $outputDir 'session-status.json'
$screenshotDir = Join-Path $outputDir 'screenshots'
$exitCode = 1
$status = 'failed'
$processId = $null
$trackedProcessIds = @()
$launchProcessExitedAtUtc = $null
$shutdownAction = 'not-requested'
$windowActivation = $null
$started = Get-Date
$config = $null
$scenarioResult = $null
$script:captureDiagnostics = @()
$appManifestVerified = $false
$appManifest = $null


function Write-SessionHeartbeat([string]$Phase, [int[]]$ActiveIds = @()) {
    try {
        $heartbeat = [ordered]@{
            SessionId = if ($config) { $config.SessionId } else { $null }
            AppFileName = if ($config) { $config.AppFileName } else { $null }
            Status = 'running'
            Phase = $Phase
            UpdatedAtUtc = (Get-Date).ToUniversalTime().ToString('o')
            ElapsedSeconds = [Math]::Max(0, [int]((Get-Date) - $started).TotalSeconds)
            ActiveProcessIds = @($ActiveIds)
        }
        $temporaryPath = $statusPath + '.tmp'
        $heartbeat | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $temporaryPath -Encoding UTF8
        Move-Item -LiteralPath $temporaryPath -Destination $statusPath -Force
    } catch {
        Write-Warning "Could not publish session heartbeat: $($_.Exception.Message)"
    }
}

function Add-CaptureDiagnostic([string]$Kind, [string]$Name, [string]$Status, [string]$Message, [int]$WorkerExitCode = -1, [string]$Path = $null) {
    $script:captureDiagnostics += [pscustomobject]@{
        Kind = $Kind
        Name = $Name
        Status = $Status
        Message = $Message
        WorkerExitCode = if ($WorkerExitCode -ge 0) { $WorkerExitCode } else { $null }
        Path = $Path
        RecordedAtUtc = (Get-Date).ToUniversalTime().ToString('o')
    }
}

function Invoke-IsolatedDesktopCapture([string]$Kind, [string]$Name, [datetime]$CaptureDeadline) {
    $workerResultPath = Join-Path $outputDir ("capture-" + $Kind + "-" + $Name + ".json")
    $workerConfigPath = Join-Path $outputDir ("capture-" + $Kind + "-" + $Name + "-config.json")
    $workerScriptPath = Join-Path $PSScriptRoot 'Invoke-DesktopCaptureWorker.ps1'
    $config = [ordered]@{
        Kind = $Kind
        Name = $Name
        OutputDirectory = $outputDir
        ScreenshotDirectory = $screenshotDir
        ResultPath = $workerResultPath
    }
    $config | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $workerConfigPath -Encoding UTF8
    $powershellPath = Join-Path $PSHOME 'powershell.exe'
    $workerArguments = '-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "' +
        $workerScriptPath + '" -ConfigPath "' + $workerConfigPath + '"'
    $worker = $null
    try {
        $worker = Start-Process -FilePath $powershellPath -ArgumentList $workerArguments -WindowStyle Hidden -PassThru
        while (-not $worker.HasExited) {
            if ((Get-Date) -ge $CaptureDeadline) {
                if ($worker.HasExited) { break }
                try {
                    $worker.Kill()
                    $null = $worker.WaitForExit(2000)
                } catch {
                    Write-Warning "Could not stop timed-out desktop capture worker ($Kind): $($_.Exception.Message)"
                }
                $message = if ($worker.HasExited) {
                    'Capture worker exceeded its deadline and was terminated.'
                } else {
                    'Capture worker exceeded its deadline; termination was requested but it remains active.'
                }
                Add-CaptureDiagnostic -Kind $Kind -Name $Name -Status 'timeout' -Message $message
                Write-Warning "Desktop capture worker ($Kind) timed out. $message"
                return $null
            }
            $null = $worker.WaitForExit(100)
        }
        if ($worker.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $workerResultPath -PathType Leaf)) {
            $message = "Capture worker failed with exit code $($worker.ExitCode), or did not write a result file."
            if (Test-Path -LiteralPath $workerResultPath -PathType Leaf) {
                try {
                    $failedResult = Get-Content -LiteralPath $workerResultPath -Raw | ConvertFrom-Json
                    if ($failedResult.Error) { $message = [string]$failedResult.Error }
                } catch {}
            }
            Add-CaptureDiagnostic -Kind $Kind -Name $Name -Status 'failed' -Message $message -WorkerExitCode $worker.ExitCode
            Write-Warning "Desktop capture worker ($Kind) failed: $message"
            return $null
        }
        $captureResult = Get-Content -LiteralPath $workerResultPath -Raw | ConvertFrom-Json
        if ($captureResult.Status -ne 'completed' -or -not $captureResult.Path -or
            -not (Test-Path -LiteralPath ([string]$captureResult.Path) -PathType Leaf)) {
            $message = if ($captureResult.Error) { [string]$captureResult.Error } else { 'Worker did not produce a valid capture artifact.' }
            Add-CaptureDiagnostic -Kind $Kind -Name $Name -Status 'failed' -Message $message -WorkerExitCode $worker.ExitCode
            Write-Warning "Desktop capture worker ($Kind) failed: $message"
            return $null
        }
        Add-CaptureDiagnostic -Kind $Kind -Name $Name -Status 'completed' -Message 'Capture artifact created.' -WorkerExitCode $worker.ExitCode -Path ([string]$captureResult.Path)
        return [string]$captureResult.Path
    } catch {
        $message = $_.Exception.Message
        if ($worker -and -not $worker.HasExited) {
            try { $worker.Kill(); $null = $worker.WaitForExit(2000) } catch {}
        }
        Add-CaptureDiagnostic -Kind $Kind -Name $Name -Status 'failed' -Message $message
        Write-Warning "Desktop capture ($Kind) failed: $message"
        return $null
    }
}

function Save-UiAutomationSnapshot([string]$Name) {
    $deadline = if ($script:sessionDeadline -and (Get-Date) -lt $script:sessionDeadline) {
        $script:sessionDeadline
    } else {
        (Get-Date).AddSeconds(5)
    }
    return Invoke-IsolatedDesktopCapture -Kind 'snapshot' -Name $Name -CaptureDeadline $deadline
}

function Save-DesktopScreenshot([string]$Name) {
    $deadline = if ($script:sessionDeadline -and (Get-Date) -lt $script:sessionDeadline) {
        $script:sessionDeadline
    } else {
        (Get-Date).AddSeconds(5)
    }
    return Invoke-IsolatedDesktopCapture -Kind 'screenshot' -Name $Name -CaptureDeadline $deadline
}

# A PID alone is not a stable process identity: Windows can reuse it after exit.
# Keep the CIM creation timestamp beside every tracked PID and revalidate before
# waiting for or terminating a process.
$script:trackedProcessStartTicks = @{}
$script:untrackableRootProcessIds = @{}

function Get-CimProcessStartTicks($Item) {
    if (-not $Item.CreationDate) { return $null }
    try {
        if ($Item.CreationDate -is [datetime]) {
            return $Item.CreationDate.ToUniversalTime().Ticks
        }
        return [System.Management.ManagementDateTimeConverter]::ToDateTime(
            [string]$Item.CreationDate
        ).ToUniversalTime().Ticks
    } catch {
        return $null
    }
}

function Get-ProcessTreeIds([int[]]$RootIds, [int[]]$KnownIds) {
    $ids = @($KnownIds | Select-Object -Unique)
    try {
        $all = @(Get-CimInstance -ClassName Win32_Process -ErrorAction Stop)
        $byId = @{}
        foreach ($item in $all) {
            $candidate = [int]$item.ProcessId
            $byId[$candidate] = $item
        }

        # Discard stale identities before discovering descendants. Never adopt a
        # process that merely happens to have reused a previously tracked PID.
        foreach ($id in @($ids)) {
            $current = $byId[[int]$id]
            $currentTicks = if ($current) { Get-CimProcessStartTicks $current } else { $null }
            $knownTicks = $script:trackedProcessStartTicks[[int]$id]
            if ($null -eq $currentTicks -or
                ($null -ne $knownTicks -and $currentTicks -ne $knownTicks)) {
                $ids = @($ids | Where-Object { [int]$_ -ne [int]$id })
                $script:trackedProcessStartTicks.Remove([int]$id)
            } elseif ($null -eq $knownTicks) {
                $script:trackedProcessStartTicks[[int]$id] = $currentTicks
            }
        }

        # Register roots only when they are still the process originally launched.
        foreach ($rootId in $RootIds) {
            # A root is eligible only if it survived the initial inventory pass.
            # Once absent/stale, never re-adopt the same numeric PID later.
            if ([int]$rootId -notin $ids -or $script:untrackableRootProcessIds.ContainsKey([int]$rootId)) { continue }
            $root = $byId[[int]$rootId]
            if (-not $root) { continue }
            $ticks = Get-CimProcessStartTicks $root
            if ($null -eq $ticks) { continue }
            if ($script:trackedProcessStartTicks.ContainsKey([int]$rootId) -and
                $script:trackedProcessStartTicks[[int]$rootId] -ne $ticks) {
                $ids = @($ids | Where-Object { [int]$_ -ne [int]$rootId })
                $script:trackedProcessStartTicks.Remove([int]$rootId)
                continue
            }
            $script:trackedProcessStartTicks[[int]$rootId] = $ticks
        }

        $changed = $true
        while ($changed) {
            $changed = $false
            foreach ($item in $all) {
                $candidate = [int]$item.ProcessId
                $parentId = [int]$item.ParentProcessId
                if ($candidate -in $ids -or $parentId -notin $ids) { continue }
                $childTicks = Get-CimProcessStartTicks $item
                $parentTicks = $script:trackedProcessStartTicks[$parentId]
                # A child cannot predate its current parent. This rejects the
                # common stale-parent-PID reuse case.
                if ($null -eq $childTicks -or $null -eq $parentTicks -or $childTicks -lt $parentTicks) {
                    continue
                }
                $script:trackedProcessStartTicks[$candidate] = $childTicks
                $ids += $candidate
                $changed = $true
            }
        }
    } catch {
        # If the first identity snapshot fails, fail closed for roots that have
        # not yet been fingerprinted; a later PID reuse must not be adopted.
        foreach ($rootId in $RootIds) {
            if (-not $script:trackedProcessStartTicks.ContainsKey([int]$rootId)) {
                $script:untrackableRootProcessIds[[int]$rootId] = $true
            }
        }
        Write-Warning "Could not refresh child-process inventory: $($_.Exception.Message)"
    }
    return @($ids | Select-Object -Unique)
}

function Get-ActiveTrackedProcessIds([int[]]$Ids) {
    $active = @()
    foreach ($id in $Ids) {
        try {
            $process = Get-CimInstance -ClassName Win32_Process -Filter "ProcessId = $([int]$id)" -ErrorAction Stop
            $ticks = if ($process) { Get-CimProcessStartTicks $process } else { $null }
            $knownTicks = $script:trackedProcessStartTicks[[int]$id]
            if ($process -and $null -ne $ticks -and $null -ne $knownTicks -and $ticks -eq $knownTicks) {
                $active += [int]$id
            } else {
                $script:trackedProcessStartTicks.Remove([int]$id)
            }
        } catch {
            $script:trackedProcessStartTicks.Remove([int]$id)
        }
    }
    return $active
}

function Request-TrackedProcessShutdown([int[]]$Ids) {
    foreach ($id in @($Ids | Select-Object -Unique)) {
        try {
            $current = Get-CimInstance -ClassName Win32_Process -Filter "ProcessId = $([int]$id)" -ErrorAction Stop
            $currentTicks = if ($current) { Get-CimProcessStartTicks $current } else { $null }
            $knownTicks = $script:trackedProcessStartTicks[[int]$id]
            if (-not $current -or $null -eq $currentTicks -or $null -eq $knownTicks -or $currentTicks -ne $knownTicks) {
                Write-Verbose "Skipping graceful close for PID ${id}: process identity changed or process exited."
                continue
            }
            $trackedProcess = Get-Process -Id $id -ErrorAction Stop
            if (-not $trackedProcess.HasExited -and $trackedProcess.MainWindowHandle -ne 0) {
                $null = $trackedProcess.CloseMainWindow()
            }
        } catch {
            Write-Verbose "Could not request graceful close for process ${id}: $($_.Exception.Message)"
        }
    }
}

function Set-TrackedApplicationWindowForeground([int[]]$Ids, [int]$TimeoutSeconds = 12) {
    if (-not ('EmulatorWindowsForeground' -as [type])) {
        Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class EmulatorWindowsForeground {
    [DllImport("user32.dll")] public static extern bool ShowWindowAsync(IntPtr hWnd, int nCmdShow);
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
}
'@ -ErrorAction Stop
    }

    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    do {
        $currentIds = @(Get-ProcessTreeIds -RootIds @($processId) -KnownIds $script:trackedProcessIds)
        foreach ($id in @($currentIds | Select-Object -Unique)) {
            try {
                $candidate = Get-Process -Id ([int]$id) -ErrorAction Stop
                $handle = $candidate.MainWindowHandle
                if ($handle -eq [IntPtr]::Zero) { continue }
                [void][EmulatorWindowsForeground]::ShowWindowAsync($handle, 9)
                $activationRequested = [EmulatorWindowsForeground]::SetForegroundWindow($handle)
                Start-Sleep -Milliseconds 150
                $isForeground = ([EmulatorWindowsForeground]::GetForegroundWindow() -eq $handle)
                return [pscustomobject]@{
                    Found = $true
                    ProcessId = [int]$id
                    WindowTitle = [string]$candidate.MainWindowTitle
                    WindowHandle = $handle.ToInt64()
                    Foreground = [bool]$isForeground
                    ActivationRequested = [bool]$activationRequested
                }
            } catch {
                Write-Verbose ("Could not activate application window for PID " + $id + ": " + $_.Exception.Message)
            }
        }
        if ((Get-Date) -ge $deadline) { break }
        Start-Sleep -Milliseconds 250
    } while ((Get-Date) -lt $deadline)

    return [pscustomobject]@{
        Found = $false
        ProcessId = $null
        WindowTitle = $null
        WindowHandle = 0
        Foreground = $false
        ActivationRequested = $false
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
        try {
            $current = Get-CimInstance -ClassName Win32_Process -Filter "ProcessId = $($entry.Id)" -ErrorAction Stop
            $currentTicks = if ($current) { Get-CimProcessStartTicks $current } else { $null }
            $knownTicks = $script:trackedProcessStartTicks[[int]$entry.Id]
            if ($current -and $null -ne $currentTicks -and $null -ne $knownTicks -and $currentTicks -eq $knownTicks) {
                Stop-Process -Id $entry.Id -Force -ErrorAction SilentlyContinue
            } else {
                Write-Verbose "Skipping PID $($entry.Id): process identity changed or process exited."
            }
        } catch {
            Write-Verbose "Skipping PID $($entry.Id): identity could not be verified."
        }
    }
}

try {
    New-Item -ItemType Directory -Force -Path $screenshotDir | Out-Null
    Start-Transcript -LiteralPath $logPath -Force | Out-Null
    $config = Get-Content -LiteralPath $ConfigPath -Raw | ConvertFrom-Json
    if ([int]$config.TimeoutSeconds -lt 1) { throw 'TimeoutSeconds must be at least 1.' }
    # One wall-clock budget covers staging, launch, UI automation, and app monitoring.
    $sessionDeadline = (Get-Date).AddSeconds([int]$config.TimeoutSeconds)
    $script:sessionDeadline = $sessionDeadline
    $inputRoot = Split-Path -Parent $ConfigPath
    Import-Module (Join-Path $inputRoot 'ArtifactManifest.psm1') -Force
    $manifestPath = Join-Path $inputRoot ([string]$config.AppManifestFileName)
    if (-not (Test-Path -LiteralPath $manifestPath -PathType Leaf)) {
        throw "Application integrity manifest is missing: $manifestPath"
    }
    $appManifest = Get-Content -LiteralPath $manifestPath -Raw | ConvertFrom-Json
    $sourceAppDir = Join-Path $inputRoot 'app'
    $null = Test-ArtifactManifest -Root $sourceAppDir -Manifest $appManifest
    $sourcePath = Join-Path $inputRoot ([string]$config.AppRelativePath)
    if (-not (Test-Path -LiteralPath $sourcePath -PathType Leaf)) {
        throw "Input application not found: $sourcePath"
    }

    $guestAppDir = Join-Path (Join-Path $env:TEMP 'EmulatorWindows') ([string]$config.SessionId)
    if (Test-Path -LiteralPath $guestAppDir) {
        Remove-Item -LiteralPath $guestAppDir -Recurse -Force
    }
    New-Item -ItemType Directory -Force -Path $guestAppDir | Out-Null
    foreach ($entry in @($appManifest.Files)) {
        $relativePath = ([string]$entry.Path).Replace('/', [IO.Path]::DirectorySeparatorChar)
        $sourceFile = Join-Path $sourceAppDir $relativePath
        $destinationFile = Join-Path $guestAppDir $relativePath
        $destinationParent = Split-Path -Parent $destinationFile
        New-Item -ItemType Directory -Force -Path $destinationParent | Out-Null
        Copy-Item -LiteralPath $sourceFile -Destination $destinationFile -Force
    }
    $null = Test-ArtifactManifest -Root $guestAppDir -Manifest $appManifest
    $appManifestVerified = $true
    $guestAppPath = Join-Path $guestAppDir ([string]$config.AppFileName)

    if ([bool]$config.Install) {
        $argumentLine = '/i "' + $guestAppPath + '"'
        $process = Start-Process -FilePath 'msiexec.exe' -ArgumentList $argumentLine -WorkingDirectory $guestAppDir -PassThru
    } else {
        $process = Start-Process -FilePath $guestAppPath -ArgumentList ([string]$config.Arguments) -WorkingDirectory $guestAppDir -PassThru
    }
    $processId = $process.Id
    $trackedProcessIds = @([int]$process.Id)
    # Capture the original root identity immediately, before any startup delay
    # can allow a short-lived process to exit and Windows to reuse its PID.
    $trackedProcessIds = Get-ProcessTreeIds -RootIds @([int]$process.Id) -KnownIds $trackedProcessIds
    $startupRemaining = ($sessionDeadline - (Get-Date)).TotalSeconds
    if ($startupRemaining -gt 0) { Start-Sleep -Milliseconds ([int][Math]::Min(3000, $startupRemaining * 1000)) }
    $trackedProcessIds = Get-ProcessTreeIds -RootIds @([int]$process.Id) -KnownIds $trackedProcessIds
    $windowActivation = Set-TrackedApplicationWindowForeground -Ids $trackedProcessIds -TimeoutSeconds 12
    if ($windowActivation.Found) {
        Write-Host ("Application window found: '{0}' (PID {1}); foreground={2}." -f $windowActivation.WindowTitle, $windowActivation.ProcessId, $windowActivation.Foreground)
    } else {
        Write-Warning 'The launched process has not exposed a visible top-level window yet. The session will continue so delayed UI startup can still be observed.'
    }
    $launchScreenshot = Save-DesktopScreenshot '01-after-launch'
    $launchUiSnapshot = Save-UiAutomationSnapshot 'ui-01-after-launch'

    if ($config.ScenarioFileName) {
        # Run UI Automation in a separate PowerShell process. UIA provider calls
        # can block synchronously; the parent can terminate this worker at the
        # session deadline even when a provider call never returns.
        $scenarioPath = Join-Path $inputRoot ([string]$config.ScenarioFileName)
        $scenarioResultPath = Join-Path $outputDir 'ui-scenario-results.json'
        $workerConfigPath = Join-Path $outputDir 'ui-scenario-worker-config.json'
        [ordered]@{
            ScenarioPath = $scenarioPath
            ResultPath = $scenarioResultPath
            ScreenshotDirectory = $screenshotDir
            DeadlineUtc = $sessionDeadline.ToUniversalTime().ToString('o')
        } | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $workerConfigPath -Encoding UTF8

        $workerScriptPath = Join-Path $PSScriptRoot 'Invoke-UiScenarioWorker.ps1'
        $powershellPath = Join-Path $PSHOME 'powershell.exe'
        $workerArguments = '-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "' +
            $workerScriptPath + '" -ConfigPath "' + $workerConfigPath + '"'
        $worker = Start-Process -FilePath $powershellPath -ArgumentList $workerArguments -WindowStyle Hidden -PassThru
        $workerTimedOut = $false
        $lastHeartbeatElapsed = -1
        while (-not $worker.HasExited) {
            $elapsedNow = [int]((Get-Date) - $started).TotalSeconds
            if ($elapsedNow -ne $lastHeartbeatElapsed) {
                Write-SessionHeartbeat -Phase 'ui-automation' -ActiveIds $trackedProcessIds
                $lastHeartbeatElapsed = $elapsedNow
            }
            if ((Get-Date) -ge $sessionDeadline) {
                if ($worker.HasExited) { break }
                $workerTimedOut = $true
                try {
                    $worker.Kill()
                    $null = $worker.WaitForExit(3000)
                } catch {
                    if ($worker.HasExited) { $workerTimedOut = $false }
                    else { Write-Warning "Could not stop timed-out UI scenario worker: $($_.Exception.Message)" }
                }
                break
            }
            $null = $worker.WaitForExit(100)
        }

        if ($workerTimedOut) {
            $scenarioResult = [pscustomobject]@{
                Status = 'timeout'
                Total = 0
                Passed = 0
                Failed = 1
                Steps = @([pscustomobject]@{
                    Step = 0; Action = 'worker'; Target = $null; AutomationId = $null
                    Status = 'failed'; DurationMs = 0
                    Error = 'Session deadline expired; the isolated UI Automation worker was terminated.'
                })
            }
        } elseif (Test-Path -LiteralPath $scenarioResultPath -PathType Leaf) {
            $scenarioResult = Get-Content -LiteralPath $scenarioResultPath -Raw | ConvertFrom-Json
        } else {
            $scenarioResult = [pscustomobject]@{
                Status = 'failed'; Total = 0; Passed = 0; Failed = 1
                Steps = @([pscustomobject]@{
                    Step = 0; Action = 'worker'; Target = $null; AutomationId = $null
                    Status = 'failed'; DurationMs = 0
                    Error = "UI scenario worker exited with code $($worker.ExitCode) without writing a result."
                })
            }
        }
        $scenarioResult | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $scenarioResultPath -Encoding UTF8
        if ($scenarioResult.Status -eq 'timeout') {
            $status = 'timeout'
            $exitCode = 124
        } elseif ($scenarioResult.Status -ne 'passed') {
            $status = 'ui-test-failed'
            $exitCode = 2
        }
    }

    Write-SessionHeartbeat -Phase 'monitoring' -ActiveIds $trackedProcessIds
    $deadline = $sessionDeadline
    $gracefulShutdown = [bool]($scenarioResult -and $scenarioResult.Status -eq 'passed')
    if ($gracefulShutdown) {
        $trackedProcessIds = Get-ProcessTreeIds -RootIds @([int]$process.Id) -KnownIds $trackedProcessIds
        Request-TrackedProcessShutdown -Ids $trackedProcessIds
        $shutdownAction = 'graceful-close-requested'
        $deadline = (Get-Date).AddSeconds(5)
    }
    if ($scenarioResult -and $scenarioResult.Status -ne 'passed') {
        if ($scenarioResult.Status -eq 'timeout') {
            Write-Warning 'Session deadline expired during UI automation; stopping the tracked application process tree.'
            $shutdownAction = 'forced-timeout-cleanup'
            Stop-TrackedProcessTree -Ids $trackedProcessIds
            $status = 'timeout'
            $exitCode = 124
        } else {
            Write-Warning 'UI scenario failed; the tracked application process tree will be stopped.'
            $shutdownAction = 'forced-ui-failure-cleanup'
            Stop-TrackedProcessTree -Ids $trackedProcessIds
        }
    } else {
        do {
            $trackedProcessIds = Get-ProcessTreeIds -RootIds @([int]$process.Id) -KnownIds $trackedProcessIds
            $activeIds = @(Get-ActiveTrackedProcessIds -Ids $trackedProcessIds)
            Write-SessionHeartbeat -Phase 'monitoring' -ActiveIds $activeIds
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
    if ($scenarioResult -and $scenarioResult.Status -eq 'failed') { $status = 'ui-test-failed'; $exitCode = 2 }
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
        AppManifestVerified = [bool]$appManifestVerified
        AppManifestFileCount = if ($appManifest) { [int]$appManifest.FileCount } else { 0 }
        AppManifestTotalBytes = if ($appManifest) { [long]$appManifest.TotalBytes } else { 0 }
        NetworkingEnabled = if ($config) { [bool]$config.NetworkingEnabled } else { $false }
        UiScenarioStatus = if ($scenarioResult) { $scenarioResult.Status } else { 'not-run' }
        UiScenarioPassed = if ($scenarioResult) { $scenarioResult.Passed } else { 0 }
        UiScenarioFailed = if ($scenarioResult) { $scenarioResult.Failed } else { 0 }
        Status = $status
        ExitCode = $exitCode
        ProcessId = $processId
        AppWindowFound = if ($windowActivation) { [bool]$windowActivation.Found } else { $false }
        AppWindowProcessId = if ($windowActivation) { $windowActivation.ProcessId } else { $null }
        AppWindowTitle = if ($windowActivation) { $windowActivation.WindowTitle } else { $null }
        AppWindowHandle = if ($windowActivation) { $windowActivation.WindowHandle } else { 0 }
        AppWindowForeground = if ($windowActivation) { [bool]$windowActivation.Foreground } else { $false }
        AppWindowActivationRequested = if ($windowActivation) { [bool]$windowActivation.ActivationRequested } else { $false }
        TrackedProcessIds = @($trackedProcessIds)
        TrackedProcessIdentities = @($script:trackedProcessStartTicks.GetEnumerator() | ForEach-Object { [pscustomobject]@{ ProcessId = [int]$_.Key; StartTimeUtcTicks = [long]$_.Value } })
        LaunchProcessExitedAtUtc = $launchProcessExitedAtUtc
        ShutdownAction = $shutdownAction
        StartedAtUtc = $started.ToUniversalTime().ToString('o')
        FinishedAtUtc = (Get-Date).ToUniversalTime().ToString('o')
        GuestComputerName = $env:COMPUTERNAME
        Screenshots = @($launchScreenshot, $finalScreenshot) | Where-Object { $_ }
        UiAutomationSnapshots = @($launchUiSnapshot, $finalUiSnapshot) | Where-Object { $_ }
        CaptureDiagnostics = @($script:captureDiagnostics)
        ApplicationEventCount = @($crashEvents).Count
    }
    $result | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $resultPath -Encoding UTF8
    try { Remove-Item -LiteralPath $statusPath -Force -ErrorAction SilentlyContinue } catch {}
    try { Stop-Transcript | Out-Null } catch {}
    Write-Host "Session result saved to $resultPath"
}
exit $exitCode
