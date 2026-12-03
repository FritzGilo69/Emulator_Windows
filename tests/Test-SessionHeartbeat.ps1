$ErrorActionPreference = 'Stop'
$runnerPath = Join-Path $PSScriptRoot '..\scripts\guest\Run-App.ps1'
$launcherPath = Join-Path $PSScriptRoot '..\scripts\Start-WindowsApp.ps1'
foreach ($path in @($runnerPath, $launcherPath)) {
    $tokens = $null
    $errors = $null
    [System.Management.Automation.Language.Parser]::ParseFile($path, [ref]$tokens, [ref]$errors) | Out-Null
    if ($errors.Count -gt 0) { throw "PowerShell syntax errors in $path" }
}
$runner = Get-Content -LiteralPath $runnerPath -Raw
$launcher = Get-Content -LiteralPath $launcherPath -Raw
foreach ($required in @(
    'function Write-SessionHeartbeat',
    "Status = 'running'",
    'UpdatedAtUtc',
    'ElapsedSeconds',
    "Write-SessionHeartbeat -Phase 'ui-automation'",
    'ActiveProcessIds',
    'Move-Item -LiteralPath $temporaryPath -Destination $statusPath -Force',
    "Write-SessionHeartbeat -Phase 'monitoring'",
    'Remove-Item -LiteralPath $statusPath'
)) {
    if (-not $runner.Contains($required)) { throw "Guest heartbeat implementation is missing: $required" }
}
foreach ($required in @(
    'session-status.json',
    '$heartbeat.ActiveProcessIds',
    'Guest: {0}',
    'PollIntervalSeconds',
    'exit 124',
    'exit $guestExitCode',
    'Guest session finished with status',
    'The guest result file appeared but could not be parsed'
)) {
    if (-not $launcher.Contains($required)) { throw "Host live status display is missing: $required" }
}
Write-Host 'Live session heartbeat checks passed.'
