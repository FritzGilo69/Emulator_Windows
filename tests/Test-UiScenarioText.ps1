$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '..\scripts\guest\Invoke-UiScenario.ps1')

$cases = @(
    @{ Actual = 'Ready [OK]'; Step = [pscustomobject]@{ contains = '[OK]' }; Expected = $true; Name = 'literal brackets' },
    @{ Actual = 'Build * complete'; Step = [pscustomobject]@{ contains = '*' }; Expected = $true; Name = 'literal asterisk' },
    @{ Actual = 'Question? answered'; Step = [pscustomobject]@{ contains = '?' }; Expected = $true; Name = 'literal question mark' },
    @{ Actual = 'Status READY'; Step = [pscustomobject]@{ contains = 'ready' }; Expected = $true; Name = 'case-insensitive contains' },
    @{ Actual = 'Ready'; Step = [pscustomobject]@{ equals = 'ready' }; Expected = $true; Name = 'case-insensitive exact match' },
    @{ Actual = 'Not ready'; Step = [pscustomobject]@{ equals = 'ready' }; Expected = $false; Name = 'exact mismatch' },
    @{ Actual = 'Ready'; Step = [pscustomobject]@{ contains = '[OK]' }; Expected = $false; Name = 'missing literal text' },
    @{ Actual = $null; Step = [pscustomobject]@{ contains = 'ready' }; Expected = $false; Name = 'null actual text' }
)
foreach ($case in $cases) {
    $actual = Test-ScenarioTextMatches -Actual $case.Actual -Step $case.Step
    if ($actual -ne $case.Expected) { throw "UI text assertion test failed: $($case.Name) (expected=$($case.Expected), actual=$actual)" }
}
Write-Host 'UI scenario literal text assertion tests passed.'
