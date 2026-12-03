$ErrorActionPreference = 'Stop'
$runnerPath = Join-Path $PSScriptRoot '..\scripts\guest\Run-App.ps1'
$workerPath = Join-Path $PSScriptRoot '..\scripts\guest\Invoke-UiScenarioWorker.ps1'
$scenarioPath = Join-Path $PSScriptRoot '..\scripts\guest\Invoke-UiScenario.ps1'
$captureWorkerPath = Join-Path $PSScriptRoot '..\scripts\guest\Invoke-DesktopCaptureWorker.ps1'
$launcherPath = Join-Path $PSScriptRoot '..\scripts\Start-WindowsApp.ps1'

foreach ($path in @($runnerPath, $workerPath, $scenarioPath, $captureWorkerPath, $launcherPath)) {
    $tokens = $null
    $errors = $null
    [System.Management.Automation.Language.Parser]::ParseFile($path, [ref]$tokens, [ref]$errors) | Out-Null
    if ($errors.Count -gt 0) { throw "PowerShell syntax errors in $path" }
}

$runner = Get-Content -LiteralPath $runnerPath -Raw
$worker = Get-Content -LiteralPath $workerPath -Raw
$scenario = Get-Content -LiteralPath $scenarioPath -Raw
$captureWorker = Get-Content -LiteralPath $captureWorkerPath -Raw
$launcher = Get-Content -LiteralPath $launcherPath -Raw

$runnerRequirements = @(
    'Invoke-UiScenarioWorker.ps1',
    'Start-Process -FilePath $powershellPath',
    '$worker.WaitForExit(100)',
    '$worker.Kill()',
    'Session deadline expired; the isolated UI Automation worker was terminated.'
)
foreach ($required in $runnerRequirements) {
    if (-not $runner.Contains($required)) { throw "Guest runner is missing hard-timeout behavior: $required" }
}

$workerRequirements = @(
    'Invoke-UiScenario -ScenarioPath',
    '-Deadline $deadline',
    'Set-Content -LiteralPath $resultPath',
    'DeadlineUtc'
)
foreach ($required in $workerRequirements) {
    if (-not $worker.Contains($required)) { throw "UI scenario worker is missing required behavior: $required" }
}

if (-not $scenario.Contains('[datetime]$Deadline = [datetime]::MaxValue')) {
    throw 'UI scenario function must accept a deadline while retaining backward compatibility.'
}
Write-Host 'UI scenario worker isolation checks passed.'


$captureRequirements = @(
    'Invoke-DesktopCaptureWorker.ps1',
    'Start-Process -FilePath $powershellPath',
    '$worker.Kill()',
    'Desktop capture worker',
    'Add-CaptureDiagnostic',
    "-Status 'timeout'",
    'CaptureDiagnostics = @($script:captureDiagnostics)',
    "-Kind 'snapshot'",
    "-Kind 'screenshot'"
)
foreach ($required in $captureRequirements) {
    if (-not $runner.Contains($required)) { throw "Guest runner is missing isolated capture behavior: $required" }
}
if (-not $captureWorker.Contains('AutomationElement]::RootElement') -or
    -not $captureWorker.Contains('CopyFromScreen') -or
    -not $captureWorker.Contains('Status = ''completed''')) {
    throw 'Desktop capture worker must implement bounded UI snapshots and screenshots with structured results.'
}
Write-Host 'Isolated desktop capture checks passed.'

foreach ($dependency in @('Invoke-UiScenarioWorker.ps1', 'Invoke-DesktopCaptureWorker.ps1')) {
    if (-not $launcher.Contains($dependency)) {
        throw "Host launcher does not stage required guest dependency: $dependency"
    }
}
Write-Host 'Guest worker packaging checks passed.'
