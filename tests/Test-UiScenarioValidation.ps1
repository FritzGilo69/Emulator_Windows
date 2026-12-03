$ErrorActionPreference = 'Stop'
$validator = Join-Path $PSScriptRoot '..\scripts\Test-UiScenario.ps1'
$validPath = Join-Path $env:TEMP ('ui-scenario-valid-' + [guid]::NewGuid().ToString('N') + '.json')
$invalidPath = Join-Path $env:TEMP ('ui-scenario-invalid-' + [guid]::NewGuid().ToString('N') + '.json')

function Assert-ScenarioRejected {
    param([string]$Json, [string]$Case)
    Set-Content -LiteralPath $invalidPath -Value $Json -Encoding UTF8
    $rejected = $false
    try { $null = & $validator -Path $invalidPath } catch { $rejected = $true }
    if (-not $rejected) { throw "Invalid scenario was accepted: $Case" }
}

try {
    Set-Content -LiteralPath $validPath -Value '{"steps":[{"action":"assertText","automationId":"status","contains":"Ready","timeoutMs":5000,"controlType":"ControlType.Text","processId":1234}]}' -Encoding UTF8
    $null = & $validator -Path $validPath
    Set-Content -LiteralPath $validPath -Value '{"steps":[{"action":"assertText","name":"ReadyLabel","equals":"Ready"}]}' -Encoding UTF8
    $null = & $validator -Path $validPath
    Set-Content -LiteralPath $validPath -Value '{"steps":[{"action":"screenshot","name":"after-save_01"}]}' -Encoding UTF8
    $null = & $validator -Path $validPath
    Assert-ScenarioRejected '{"steps":[]}' 'empty steps'
    Assert-ScenarioRejected '{"steps":[{"action":"click"}]}' 'missing target'
    Assert-ScenarioRejected '{"steps":[{"action":"waitFor","name":"Ready","timeoutMs":"fast"}]}' 'non-numeric timeout'
    Assert-ScenarioRejected '{"steps":[{"action":"click","name":"Save","controlType":"Button"}]}' 'invalid control type'
    Assert-ScenarioRejected '{"steps":[{"action":"click","name":"Save","processId":0}]}' 'invalid process id'
    Assert-ScenarioRejected '{"steps":[{"action":"setValue","name":"Input"}]}' 'missing setValue value'
    Assert-ScenarioRejected '{"steps":[{"action":"assertText","name":"Label"}]}' 'missing assertion'
    Assert-ScenarioRejected '{"steps":[{"action":"screenshot","name":"../../outside"}]}' 'screenshot path traversal'
    Assert-ScenarioRejected '{"steps":[{"action":"screenshot","name":"bad name"}]}' 'screenshot filename whitespace'
    Write-Host 'UI scenario validator tests passed.'
}
finally {
    Remove-Item -LiteralPath $validPath, $invalidPath -Force -ErrorAction SilentlyContinue
}
