$ErrorActionPreference = 'Stop'
$runnerPath = Join-Path $PSScriptRoot '..\scripts\guest\Run-App.ps1'
$workerPath = Join-Path $PSScriptRoot '..\scripts\guest\Invoke-UiScenarioWorker.ps1'
$scenarioPath = Join-Path $PSScriptRoot '..\scripts\guest\Invoke-UiScenario.ps1'

foreach ($path in @($runnerPath, $workerPath, $scenarioPath)) {
    $tokens = $null
    $errors = $null
    [System.Management.Automation.Language.Parser]::ParseFile($path, [ref]$tokens, [ref]$errors) | Out-Null
    if ($errors.Count -gt 0) { throw "PowerShell syntax errors in $path" }
}

$runner = Get-Content -LiteralPath $runnerPath -Raw
$worker = Get-Content -LiteralPath $workerPath -Raw
$scenario = Get-Content -LiteralPath $scenarioPath -Raw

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
