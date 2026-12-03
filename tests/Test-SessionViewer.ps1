$ErrorActionPreference = 'Stop'
$root = Join-Path $env:TEMP ('emulator-session-viewer-' + [guid]::NewGuid().ToString('N'))
$session = Join-Path $root 'sample-session'
$output = Join-Path $session 'output'
New-Item -ItemType Directory -Force -Path $output | Out-Null
$index = Join-Path $root 'index.html'
try {
    @{
        SessionId = 'sample-session'
        AppFileName = 'FixtureApp.exe'
        Status = 'completed'
        ExitCode = 0
        StartedAtUtc = '2026-12-03T10:00:00Z'
        FinishedAtUtc = '2026-12-03T10:00:03Z'
        GuestComputerName = 'WIN-SANDBOX'
        UiScenarioStatus = 'passed'
        UiScenarioPassed = 3
        UiScenarioFailed = 0
        ApplicationEventCount = 0
    } | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $output 'result.json') -Encoding UTF8
    Set-Content -LiteralPath (Join-Path $output 'guest-transcript.txt') -Value 'fixture evidence' -Encoding UTF8
    @{
        Status = 'failed'
        Steps = @(
            @{ Step = 1; Action = 'waitfor'; Target = 'MainWindow'; Status = 'passed'; DurationMs = 120; Error = $null },
            @{ Step = 2; Action = 'asserttext'; Target = 'StatusLabel'; Status = 'failed'; DurationMs = 35; Error = 'Expected Ready but found Error' }
        )
    } | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath (Join-Path $output 'ui-scenario-results.json') -Encoding UTF8
    $null = & (Join-Path $PSScriptRoot '..\scripts\Open-SessionViewer.ps1') -ArtifactsPath $root
    if (-not (Test-Path -LiteralPath $index -PathType Leaf)) { throw 'Viewer index was not generated.' }
    $html = Get-Content -LiteralPath $index -Raw
    foreach ($expected in @('FixtureApp.exe', 'completed', 'guest-transcript.txt', 'sample-session', 'Session Viewer', 'UI scenario steps', 'Expected Ready but found Error', 'MainWindow')) {
        if ($html -notlike ('*' + $expected + '*')) { throw "Viewer is missing expected content: $expected" }
    }
    Write-Host 'Session viewer fixture test passed.'
}
finally {
    Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
}
