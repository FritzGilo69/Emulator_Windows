[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [ValidateScript({ Test-Path -LiteralPath $_ -PathType Leaf })]
    [string]$Path
)

$ErrorActionPreference = 'Stop'
$scenario = Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json
if (-not $scenario.steps -or $scenario.steps.Count -lt 1) {
    throw 'Scenario JSON must contain a non-empty steps array.'
}
if ($scenario.steps.Count -gt 200) {
    throw 'A UI scenario cannot contain more than 200 steps.'
}

$allowedActions = @('waitfor', 'assertexists', 'assertenabled', 'asserttext', 'setvalue', 'click', 'screenshot')
$index = 0
foreach ($step in $scenario.steps) {
    $index++
    $action = ([string]$step.action).ToLowerInvariant()
    if ($action -notin $allowedActions) {
        throw "Step $index has unsupported action '$($step.action)'."
    }
    if ($action -ne 'screenshot' -and -not ($step.automationId -or $step.name)) {
        throw "Step $index ($action) must specify automationId or name."
    }
    if ($step.timeoutMs -and ([int]$step.timeoutMs -lt 1 -or [int]$step.timeoutMs -gt 120000)) {
        throw "Step $index timeoutMs must be between 1 and 120000."
    }
    if ($action -eq 'setvalue' -and $null -eq $step.value) {
        throw "Step $index (setValue) must specify value."
    }
    if ($action -eq 'asserttext' -and -not ($step.contains -or $step.equals)) {
        throw "Step $index (assertText) must specify contains or equals."
    }
}
$scenario
