function Test-ScenarioTextMatches {
    param(
        [AllowNull()][string]$Actual,
        [Parameter(Mandatory = $true)]$Step
    )

    if ($null -eq $Actual) { $Actual = '' }
    $hasContains = $Step.PSObject.Properties['contains'] -and $null -ne $Step.contains
    $hasEquals = $Step.PSObject.Properties['equals'] -and $null -ne $Step.equals
    if ($hasContains -and $Actual.IndexOf([string]$Step.contains, [StringComparison]::OrdinalIgnoreCase) -lt 0) {
        return $false
    }
    if ($hasEquals -and -not [string]::Equals($Actual, [string]$Step.equals, [StringComparison]::OrdinalIgnoreCase)) {
        return $false
    }
    return $true
}

function Wait-ScenarioTextMatch {
    param(
        [Parameter(Mandatory = $true)][scriptblock]$GetActual,
        [Parameter(Mandatory = $true)]$Step,
        [Parameter(Mandatory = $true)][datetime]$Deadline,
        [ValidateRange(1, 1000)][int]$PollIntervalMs = 100
    )

    do {
        $actual = & $GetActual
        if (Test-ScenarioTextMatches -Actual ([string]$actual) -Step $Step) {
            return [pscustomobject]@{ Matched = $true; Actual = [string]$actual }
        }
        if ((Get-Date) -ge $Deadline) { break }
        Start-Sleep -Milliseconds $PollIntervalMs
    } while ((Get-Date) -lt $Deadline)

    return [pscustomobject]@{ Matched = $false; Actual = [string]$actual }
}

function Get-ScenarioElement {
    param([Parameter(Mandatory = $true)]$Step)

    $root = [System.Windows.Automation.AutomationElement]::RootElement
    $elements = $root.FindAll(
        [System.Windows.Automation.TreeScope]::Descendants,
        [System.Windows.Automation.Condition]::TrueCondition
    )
    for ($index = 0; $index -lt $elements.Count; $index++) {
        $element = $elements.Item($index)
        try {
            $current = $element.Current
            if ($Step.automationId -and $current.AutomationId -ne [string]$Step.automationId) { continue }
            if ($Step.name -and $current.Name -ne [string]$Step.name) { continue }
            if ($Step.controlType -and $current.ControlType.ProgrammaticName -ne [string]$Step.controlType) { continue }
            if ($Step.processId -and $current.ProcessId -ne [int]$Step.processId) { continue }
            return $element
        } catch {
            continue
        }
    }
    return $null
}

function Invoke-UiScenario {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$ScenarioPath,
        [scriptblock]$ScreenshotAction,
        [datetime]$Deadline = [datetime]::MaxValue
    )

    Add-Type -AssemblyName UIAutomationClient
    Add-Type -AssemblyName UIAutomationTypes
    $scenario = Get-Content -LiteralPath $ScenarioPath -Raw | ConvertFrom-Json
    if (-not $scenario.steps -or $scenario.steps.Count -eq 0) {
        throw 'UI scenario must contain a non-empty steps array.'
    }

    $results = [System.Collections.Generic.List[object]]::new()
    $stepNumber = 0
    foreach ($step in $scenario.steps) {
        $stepNumber++
        $action = ([string]$step.action).ToLowerInvariant()
        $timeoutMs = if ($step.timeoutMs) { [Math]::Min([int]$step.timeoutMs, 120000) } else { 10000 }
        $startedAt = Get-Date
        $target = $null
        $targetName = $null
        $errorMessage = $null
        try {
            if ((Get-Date) -ge $Deadline) { throw [System.TimeoutException]::new('Session deadline expired before this UI step.') }
            if ($action -eq 'screenshot') {
                if (-not $ScreenshotAction) { throw 'Screenshot action is unavailable in this session.' }
                $shotName = if ($step.name) { [string]$step.name } else { 'scenario-{0:D2}' -f $stepNumber }
                $shotPath = & $ScreenshotAction $shotName
                if (-not $shotPath -or -not (Test-Path -LiteralPath ([string]$shotPath) -PathType Leaf)) {
                    throw 'Screenshot capture did not produce an output file.'
                }
            } else {
                $stepDeadline = (Get-Date).AddMilliseconds($timeoutMs)
                $deadline = if ($Deadline -lt $stepDeadline) { $Deadline } else { $stepDeadline }
                do {
                    $target = Get-ScenarioElement -Step $step
                    if ($target) { break }
                    if ($action -notin @('waitfor', 'assertexists', 'asserttext', 'assertenabled', 'click', 'setvalue')) {
                        throw "Unsupported UI action '$action'."
                    }
                    Start-Sleep -Milliseconds 200
                } while ((Get-Date) -lt $deadline)

                if (-not $target) {
                    if ((Get-Date) -ge $Deadline) { throw [System.TimeoutException]::new('Session deadline expired while waiting for a UI target.') }
                    throw "Target not found before timeout. Match by automationId, name, controlType, and/or processId."
                }

                try { $targetName = [string]$target.Current.Name } catch { $targetName = [string]$step.name }

                switch ($action) {
                    'waitfor' { }
                    'assertexists' { }
                    'assertenabled' {
                        if (-not $target.Current.IsEnabled) { throw 'Expected target to be enabled.' }
                    }
                    'asserttext' {
                        $textMatch = Wait-ScenarioTextMatch -Step $step -Deadline $deadline -GetActual {
                            $currentTarget = Get-ScenarioElement -Step $step
                            if (-not $currentTarget) { return '' }
                            $currentText = [string]$currentTarget.Current.Name
                            $valuePattern = $null
                            if ($currentTarget.TryGetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern, [ref]$valuePattern)) {
                                $valueText = [string]$valuePattern.Current.Value
                                if (-not [string]::IsNullOrEmpty($valueText)) { $currentText = $valueText }
                            }
                            $currentText
                        }
                        if (-not $textMatch.Matched) {
                            if ($step.PSObject.Properties['contains'] -and $null -ne $step.contains) {
                                throw "Expected text containing '$($step.contains)' before timeout but found '$($textMatch.Actual)'."
                            }
                            throw "Expected exact text '$($step.equals)' before timeout but found '$($textMatch.Actual)'."
                        }
                    }
                    'setvalue' {
                        $pattern = $null
                        if (-not $target.TryGetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern, [ref]$pattern)) {
                            throw 'Target does not expose the UI Automation ValuePattern.'
                        }
                        if ($pattern.Current.IsReadOnly) { throw 'Target value is read-only.' }
                        $pattern.SetValue([string]$step.value)
                    }
                    'click' {
                        $pattern = $null
                        if ($target.TryGetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern, [ref]$pattern)) {
                            $pattern.Invoke()
                        } elseif ($target.TryGetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern, [ref]$pattern)) {
                            $pattern.Select()
                        } elseif ($target.TryGetCurrentPattern([System.Windows.Automation.TogglePattern]::Pattern, [ref]$pattern)) {
                            $pattern.Toggle()
                        } else {
                            throw 'Target exposes no Invoke, SelectionItem, or Toggle pattern; coordinate-based clicking is intentionally not guessed.'
                        }
                    }
                    default { throw "Unsupported UI action '$action'." }
                }
            }
            if ((Get-Date) -gt $Deadline) { throw [System.TimeoutException]::new('Session deadline expired while executing this UI step.') }
            $results.Add([pscustomobject]@{
                Step = $stepNumber
                Action = $action
                Target = $targetName
                AutomationId = if ($step.automationId) { [string]$step.automationId } else { $null }
                Status = 'passed'
                DurationMs = [int]((Get-Date) - $startedAt).TotalMilliseconds
                Error = $null
            })
        } catch {
            $errorMessage = $_.Exception.Message
            $results.Add([pscustomobject]@{
                Step = $stepNumber
                Action = $action
                Target = $targetName
                AutomationId = if ($step.automationId) { [string]$step.automationId } else { $null }
                Status = 'failed'
                DurationMs = [int]((Get-Date) - $startedAt).TotalMilliseconds
                Error = $errorMessage
            })
            break
        }
    }

    $timedOut = (Get-Date) -ge $Deadline -or @($results | Where-Object { $_.Error -like 'Session deadline expired*' }).Count -gt 0
    $failed = @($results | Where-Object Status -eq 'failed').Count -gt 0
    [pscustomobject]@{
        Status = if ($timedOut) { 'timeout' } elseif ($failed) { 'failed' } else { 'passed' }
        Total = $results.Count
        Passed = @($results | Where-Object Status -eq 'passed').Count
        Failed = @($results | Where-Object Status -eq 'failed').Count
        Steps = @($results)
    }
}
