$ErrorActionPreference = 'Stop'
$guestScript = Join-Path $PSScriptRoot '..\scripts\guest\Run-App.ps1'
$tokens = $null
$parseErrors = $null
$ast = [System.Management.Automation.Language.Parser]::ParseFile($guestScript, [ref]$tokens, [ref]$parseErrors)
if ($parseErrors.Count -gt 0) { throw 'Guest runner has PowerShell parse errors.' }

$requiredFunctions = @(
    'Get-CimProcessStartTicks',
    'Get-ProcessTreeIds',
    'Get-ActiveTrackedProcessIds'
)
$functionAsts = $ast.FindAll({
    param($node)
    $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and
        $node.Name -in $requiredFunctions
}, $true)
$definitions = @($functionAsts | ForEach-Object { $_.Extent.Text })
if ($definitions.Count -ne $requiredFunctions.Count) {
    throw 'Could not extract all process lifecycle functions for isolated tests.'
}
$script:trackedProcessStartTicks = @{}
$script:untrackableRootProcessIds = @{}
$script:mockProcessInventory = @()
function Get-CimInstance {
    param([string]$ClassName, [string]$Filter, [string]$ErrorAction)
    if ($Filter) {
        $match = [regex]::Match($Filter, 'ProcessId\s*=\s*(\d+)')
        if ($match.Success) {
            return @($script:mockProcessInventory | Where-Object { [int]$_.ProcessId -eq [int]$match.Groups[1].Value }) | Select-Object -First 1
        }
    }
    return $script:mockProcessInventory
}
Invoke-Expression ($definitions -join [Environment]::NewLine)

$base = [datetime]'2026-12-03T10:00:00Z'
$script:mockProcessInventory = @(
    [pscustomobject]@{ ProcessId = 100; ParentProcessId = 4; CreationDate = $base },
    [pscustomobject]@{ ProcessId = 101; ParentProcessId = 100; CreationDate = $base.AddSeconds(1) },
    [pscustomobject]@{ ProcessId = 102; ParentProcessId = 101; CreationDate = $base.AddSeconds(2) }
)
$tracked = @(Get-ProcessTreeIds -RootIds @(100) -KnownIds @(100))
if (($tracked -join ',') -ne '100,101,102') {
    throw "Expected root and descendants 100,101,102; got $($tracked -join ',')."
}

# Simulate Windows reusing the root PID. Existing descendants may remain tracked,
# but the replacement process must never be adopted as the original root.
$script:mockProcessInventory = @(
    [pscustomobject]@{ ProcessId = 100; ParentProcessId = 4; CreationDate = $base.AddMinutes(5) },
    [pscustomobject]@{ ProcessId = 101; ParentProcessId = 100; CreationDate = $base.AddSeconds(1) },
    [pscustomobject]@{ ProcessId = 102; ParentProcessId = 101; CreationDate = $base.AddSeconds(2) }
)
$afterReuse = @(Get-ProcessTreeIds -RootIds @(100) -KnownIds $tracked)
if (100 -in $afterReuse) {
    throw 'A reused root PID was incorrectly retained or re-adopted.'
}
if (101 -notin $afterReuse -or 102 -notin $afterReuse) {
    throw 'Previously identified descendants were unexpectedly discarded.'
}
$active = @(Get-ActiveTrackedProcessIds -Ids $afterReuse)
if (100 -in $active -or 101 -notin $active -or 102 -notin $active) {
    throw "Active identity validation returned an unexpected set: $($active -join ',')."
}

Write-Host 'Guest process lifecycle identity tests passed.'
