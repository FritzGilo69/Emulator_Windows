[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [ValidateScript({ Test-Path -LiteralPath $_ -PathType Leaf })]
    [string]$Path
)

$ErrorActionPreference = 'Stop'
$scenario = Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json
if ($null -eq $scenario.steps -or $scenario.steps -isnot [System.Array] -or $scenario.steps.Count -lt 1) {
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
    if ($action -eq 'screenshot' -and $step.name -and [string]$step.name -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]{0,79}    if ($null -ne $step.timeoutMs) {
        $parsedTimeout = 0
        if (-not [int]::TryParse([string]$step.timeoutMs, [ref]$parsedTimeout) -or $parsedTimeout -lt 1 -or $parsedTimeout -gt 120000) {
            throw "Step $index timeoutMs must be an integer between 1 and 120000."
        }
    }
    if ($step.controlType -and [string]$step.controlType -notmatch '^ControlType\.[A-Za-z][A-Za-z0-9]*$') {
        throw "Step $index controlType must use a UI Automation programmatic name such as ControlType.Button."
    }
    if ($null -ne $step.processId) {
        $parsedProcessId = 0
        if (-not [int]::TryParse([string]$step.processId, [ref]$parsedProcessId) -or $parsedProcessId -lt 1) {
            throw "Step $index processId must be a positive integer."
        }
    }
    if ($action -eq 'setvalue' -and $null -eq $step.value) {
        throw "Step $index (setValue) must specify value."
    }
    if ($action -eq 'asserttext' -and -not (($null -ne $step.PSObject.Properties['contains'] -and [string]$step.contains -ne '') -or ($null -ne $step.PSObject.Properties['equals'] -and [string]$step.equals -ne ''))) {
        throw "Step $index (assertText) must specify contains or equals."
    }
}
$scenario
) {
        throw "Step $index screenshot name must be a safe filename stem (1-80 letters, numbers, dots, underscores, or hyphens)."
    }
    if ($null -ne $step.timeoutMs) {
        $parsedTimeout = 0
        if (-not [int]::TryParse([string]$step.timeoutMs, [ref]$parsedTimeout) -or $parsedTimeout -lt 1 -or $parsedTimeout -gt 120000) {
            throw "Step $index timeoutMs must be an integer between 1 and 120000."
        }
    }
    if ($step.controlType -and [string]$step.controlType -notmatch '^ControlType\.[A-Za-z][A-Za-z0-9]*$') {
        throw "Step $index controlType must use a UI Automation programmatic name such as ControlType.Button."
    }
    if ($null -ne $step.processId) {
        $parsedProcessId = 0
        if (-not [int]::TryParse([string]$step.processId, [ref]$parsedProcessId) -or $parsedProcessId -lt 1) {
            throw "Step $index processId must be a positive integer."
        }
    }
    if ($action -eq 'setvalue' -and $null -eq $step.value) {
        throw "Step $index (setValue) must specify value."
    }
    if ($action -eq 'asserttext' -and -not (($null -ne $step.PSObject.Properties['contains'] -and [string]$step.contains -ne '') -or ($null -ne $step.PSObject.Properties['equals'] -and [string]$step.equals -ne ''))) {
        throw "Step $index (assertText) must specify contains or equals."
    }
}
$scenario
