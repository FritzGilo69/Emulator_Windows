[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [ValidateScript({ Test-Path -LiteralPath $_ -PathType Leaf })]
    [string]$Path,

    [switch]$Install,

    [switch]$IncludeSiblingFiles,

    [switch]$EnableNetworking,

    [string]$ScenarioPath,

    [string]$Arguments = '',

    [ValidateRange(30, 7200)]
    [int]$TimeoutSeconds = 900
)

$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path -Parent $PSScriptRoot
$hostCheck = & (Join-Path $PSScriptRoot 'Test-Host.ps1')
if (-not $hostCheck.SandboxReady) {
    throw 'Windows Sandbox host prerequisites are not satisfied. See diagnostics above.'
}

$source = (Resolve-Path -LiteralPath $Path).Path
$extension = [IO.Path]::GetExtension($source).ToLowerInvariant()
if ($extension -notin @('.exe', '.msi')) {
    throw "Unsupported file type '$extension'. Only .exe and .msi are accepted."
}
if ($Install -and $extension -ne '.msi') {
    throw '-Install is valid only for .msi packages.'
}
if (-not $Install -and $extension -eq '.msi') {
    throw 'MSI files require -Install.'
}

$sessionId = '{0}-{1}' -f (Get-Date -Format 'yyyyMMdd-HHmmss'), ([guid]::NewGuid().ToString('N').Substring(0,8))
$sessionRoot = Join-Path $repoRoot "artifacts\sessions\$sessionId"
$inputDir = Join-Path $sessionRoot 'input'
$outputDir = Join-Path $sessionRoot 'output'
New-Item -ItemType Directory -Force -Path $inputDir, $outputDir | Out-Null

$appName = [IO.Path]::GetFileName($source)
$appRelativePath = $appName
if ($IncludeSiblingFiles) {
    $appInputDir = Join-Path $inputDir 'app'
    New-Item -ItemType Directory -Force -Path $appInputDir | Out-Null
    Get-ChildItem -LiteralPath (Split-Path -Parent $source) -Force |
        Copy-Item -Destination $appInputDir -Recurse -Force
    $appRelativePath = Join-Path 'app' $appName
} else {
    Copy-Item -LiteralPath $source -Destination (Join-Path $inputDir $appName)
}
Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'guest\Run-App.ps1') -Destination (Join-Path $inputDir 'Run-App.ps1')
Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'guest\Invoke-UiScenario.ps1') -Destination (Join-Path $inputDir 'Invoke-UiScenario.ps1')
$scenarioFileName = $null
if ($ScenarioPath) {
    $scenarioSource = (Resolve-Path -LiteralPath $ScenarioPath).Path
    $scenario = Get-Content -LiteralPath $scenarioSource -Raw | ConvertFrom-Json
    if (-not $scenario.steps -or $scenario.steps.Count -eq 0) { throw 'Scenario JSON must contain a non-empty steps array.' }
    $allowedActions = @('waitfor', 'assertexists', 'assertenabled', 'asserttext', 'setvalue', 'click', 'screenshot')
    foreach ($step in $scenario.steps) {
        if ([string]$step.action -notin $allowedActions) { throw "Unsupported scenario action '$($step.action)'." }
        if ($step.action -ne 'screenshot' -and -not ($step.automationId -or $step.name)) { throw "Scenario action '$($step.action)' must specify automationId or name." }
    }
    $scenarioFileName = 'scenario.json'
    Copy-Item -LiteralPath $scenarioSource -Destination (Join-Path $inputDir $scenarioFileName)
}

$config = [ordered]@{
    SessionId = $sessionId
    AppFileName = $appName
    AppRelativePath = $appRelativePath
    IncludeSiblingFiles = [bool]$IncludeSiblingFiles
    NetworkingEnabled = [bool]$EnableNetworking
    ScenarioFileName = $scenarioFileName
    Install = [bool]$Install
    Arguments = $Arguments
    TimeoutSeconds = $TimeoutSeconds
    StartedAtUtc = (Get-Date).ToUniversalTime().ToString('o')
}
$config | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath (Join-Path $inputDir 'session.json') -Encoding UTF8

function ConvertTo-XmlText([string]$Value) {
    return [System.Security.SecurityElement]::Escape($Value)
}
$inputXml = ConvertTo-XmlText $inputDir
$outputXml = ConvertTo-XmlText $outputDir
$networkSetting = if ($EnableNetworking) { 'Enable' } else { 'Disable' }
$wsb = @"
<Configuration>
  <Networking>$networkSetting</Networking>
  <ClipboardRedirection>Disable</ClipboardRedirection>
  <PrinterRedirection>Disable</PrinterRedirection>
  <MappedFolders>
    <MappedFolder>
      <HostFolder>$inputXml</HostFolder>
      <SandboxFolder>C:\EmulatorInput</SandboxFolder>
      <ReadOnly>true</ReadOnly>
    </MappedFolder>
    <MappedFolder>
      <HostFolder>$outputXml</HostFolder>
      <SandboxFolder>C:\EmulatorOutput</SandboxFolder>
      <ReadOnly>false</ReadOnly>
    </MappedFolder>
  </MappedFolders>
  <LogonCommand>
    <Command>powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File C:\EmulatorInput\Run-App.ps1 -ConfigPath C:\EmulatorInput\session.json</Command>
  </LogonCommand>
</Configuration>
"@
$wsbPath = Join-Path $sessionRoot 'session.wsb'
Set-Content -LiteralPath $wsbPath -Value $wsb -Encoding UTF8

if ($EnableNetworking) { Write-Warning 'Guest networking is enabled. Only use this for trusted apps and test endpoints.' }
Write-Host "Starting Windows Sandbox session: $sessionId" -ForegroundColor Cyan
Write-Host "Artifacts: $sessionRoot"
Start-Process -FilePath $wsbPath
Write-Host 'The guest desktop is now opening. The app runs inside the visible disposable Windows guest.'
Write-Host "When finished, inspect: $outputDir"
