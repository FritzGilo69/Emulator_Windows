[CmdletBinding()]
param(
    [ValidateRange(60, 1800)][int]$TimeoutSeconds = 240,
    [string]$Configuration = 'Release',
    [switch]$ValidateOnly
)

$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path -Parent $PSScriptRoot
$dotnet = Get-Command dotnet -ErrorAction SilentlyContinue
if (-not $dotnet) { throw '.NET SDK is required to build the self-contained WinForms integration fixture.' }

$fixtureRoot = Join-Path $repoRoot 'artifacts\sandbox-integration-fixture'
$projectPath = Join-Path $fixtureRoot 'SandboxIntegrationFixture.csproj'
$sourcePath = Join-Path $fixtureRoot 'Program.cs'
$scenarioPath = Join-Path $fixtureRoot 'scenario.json'
$publishPath = Join-Path $fixtureRoot 'publish'
New-Item -ItemType Directory -Path $fixtureRoot -Force | Out-Null

$project = @'
<Project Sdk="Microsoft.NET.Sdk">
  <PropertyGroup>
    <OutputType>WinExe</OutputType>
    <TargetFramework>net8.0-windows</TargetFramework>
    <UseWindowsForms>true</UseWindowsForms>
    <EnableWindowsTargeting>true</EnableWindowsTargeting>
    <ImplicitUsings>enable</ImplicitUsings>
    <Nullable>enable</Nullable>
  </PropertyGroup>
</Project>
'@
$source = @'
using System;
using System.Drawing;
using System.Windows.Forms;

ApplicationConfiguration.Initialize();
var form = new Form
{
    Name = "MainWindow",
    Text = "Emulator Windows Sandbox Integration Fixture",
    StartPosition = FormStartPosition.CenterScreen,
    ClientSize = new Size(520, 190)
};
var searchBox = new TextBox
{
    Name = "SearchBox",
    Location = new Point(20, 20),
    Size = new Size(300, 28),
    Text = ""
};
var searchButton = new Button
{
    Name = "SearchButton",
    Text = "Run test",
    Location = new Point(335, 18),
    Size = new Size(140, 32)
};
var statusLabel = new Label
{
    Name = "StatusLabel",
    Text = "Ready",
    AutoSize = true,
    Location = new Point(20, 75)
};
searchButton.Click += (_, _) =>
{
    statusLabel.Text = "Complete: " + searchBox.Text;
};
form.Controls.Add(searchBox);
form.Controls.Add(searchButton);
form.Controls.Add(statusLabel);
Application.Run(form);
'@
$scenario = [ordered]@{
    steps = @(
        [ordered]@{ action = 'waitFor'; automationId = 'MainWindow'; controlType = 'ControlType.Window'; timeoutMs = 30000 },
        [ordered]@{ action = 'setValue'; automationId = 'SearchBox'; value = 'sandbox integration passed'; timeoutMs = 15000 },
        [ordered]@{ action = 'click'; automationId = 'SearchButton'; timeoutMs = 15000 },
        [ordered]@{ action = 'assertText'; automationId = 'StatusLabel'; contains = 'Complete: sandbox integration passed'; timeoutMs = 15000 },
        [ordered]@{ action = 'screenshot'; name = 'integration-complete' }
    )
}
$project | Set-Content -LiteralPath $projectPath -Encoding UTF8
$source | Set-Content -LiteralPath $sourcePath -Encoding UTF8
$scenario | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $scenarioPath -Encoding UTF8

$validatedScenario = & (Join-Path $PSScriptRoot 'Test-UiScenario.ps1') -Path $scenarioPath
if (@($validatedScenario.steps).Count -ne 5) {
    throw 'Generated integration scenario must contain exactly five UI Automation steps.'
}

Write-Host 'Publishing self-contained Windows GUI fixture...' -ForegroundColor Cyan
& $dotnet.Source publish $projectPath --configuration $Configuration --runtime win-x64 --self-contained true --output $publishPath | Out-Host
if ($LASTEXITCODE -ne 0) { throw "Fixture publish failed with exit code $LASTEXITCODE." }
$exePath = Join-Path $publishPath 'SandboxIntegrationFixture.exe'
if (-not (Test-Path -LiteralPath $exePath -PathType Leaf)) { throw "Published fixture executable was not found: $exePath" }

if ($ValidateOnly) {
    [pscustomobject]@{
        Status = 'validated'
        ScenarioPath = $scenarioPath
        ScenarioStepCount = @($validatedScenario.steps).Count
        FixtureExecutable = $exePath
        FixtureSizeBytes = (Get-Item -LiteralPath $exePath).Length
        SandboxExecuted = $false
    }
    return
}

$hostReport = & (Join-Path $PSScriptRoot 'Test-Host.ps1')
if (-not $hostReport.SandboxReady) {
    throw 'Sandbox integration test requires a supported Windows host with Windows Sandbox enabled and virtualization active.'
}

$sessionRoot = Join-Path $repoRoot 'artifacts\sessions'
New-Item -ItemType Directory -Path $sessionRoot -Force | Out-Null
$existingSessions = @{}
foreach ($folder in Get-ChildItem -LiteralPath $sessionRoot -Directory -ErrorAction SilentlyContinue) {
    $existingSessions[$folder.FullName] = $true
}

Write-Host 'Launching the fixture in the visible Windows Sandbox guest...' -ForegroundColor Cyan
& (Join-Path $PSScriptRoot 'Start-WindowsApp.ps1') -Path $exePath -IncludeSiblingFiles -ScenarioPath $scenarioPath -TimeoutSeconds $TimeoutSeconds -WaitForResult
$newSessions = @(Get-ChildItem -LiteralPath $sessionRoot -Directory | Where-Object { -not $existingSessions.ContainsKey($_.FullName) } | Sort-Object LastWriteTimeUtc -Descending)
if ($newSessions.Count -lt 1) { throw 'The launcher did not create a new session folder.' }
$sessionOutput = Join-Path $newSessions[0].FullName 'output'
$resultPath = Join-Path $sessionOutput 'result.json'
if (-not (Test-Path -LiteralPath $resultPath -PathType Leaf)) {
    throw "Sandbox did not publish result.json. Inspect guest output: $sessionOutput"
}
$result = Get-Content -LiteralPath $resultPath -Raw | ConvertFrom-Json
if ($result.Status -ne 'completed' -or $result.ExitCode -ne 0) {
    throw "Sandbox fixture did not complete successfully (status=$($result.Status), exit=$($result.ExitCode))."
}
if (-not [bool]$result.AppManifestVerified -or [int]$result.AppManifestFileCount -lt 1 -or [long]$result.AppManifestTotalBytes -lt 1) {
    throw 'Guest did not verify the staged application manifest and copied payload.'
}
if (-not [bool]$result.AppWindowFound -or [long]$result.AppWindowHandle -eq 0) {
    throw "The EXE process did not expose a visible top-level application window in the Sandbox desktop (title='$($result.AppWindowTitle)', pid='$($result.AppWindowProcessId)')."
}
if ($result.AppWindowTitle -notlike '*Emulator Windows Sandbox Integration Fixture*') {
    throw "The visible Sandbox window title did not match the launched EXE: '$($result.AppWindowTitle)'."
}
if ($result.UiScenarioStatus -ne 'passed' -or [int]$result.UiScenarioFailed -ne 0 -or [int]$result.UiScenarioPassed -ne 5) {
    throw "UI Automation scenario did not pass all five expected steps (status=$($result.UiScenarioStatus), passed=$($result.UiScenarioPassed), failed=$($result.UiScenarioFailed))."
}

$scenarioResultsPath = Join-Path $sessionOutput 'ui-scenario-results.json'
if (-not (Test-Path -LiteralPath $scenarioResultsPath -PathType Leaf)) {
    throw "Guest did not publish detailed UI scenario evidence: $scenarioResultsPath"
}
$scenarioEvidence = Get-Content -LiteralPath $scenarioResultsPath -Raw | ConvertFrom-Json
$failedSteps = @($scenarioEvidence.Steps | Where-Object { $_.Status -ne 'passed' })
if ($scenarioEvidence.Status -ne 'passed' -or $scenarioEvidence.Total -ne 5 -or $failedSteps.Count -ne 0) {
    throw "Detailed UI scenario evidence is incomplete or contains failed steps: $scenarioResultsPath"
}

$screenshotDirectory = Join-Path $sessionOutput 'screenshots'
$expectedScreenshot = Join-Path $screenshotDirectory 'integration-complete.png'
if (-not (Test-Path -LiteralPath $expectedScreenshot -PathType Leaf)) {
    throw "The scenario's final screenshot is missing: $expectedScreenshot"
}
Add-Type -AssemblyName System.Drawing
$verificationImage = [System.Drawing.Image]::FromFile($expectedScreenshot)
try {
    if ($verificationImage.Width -lt 320 -or $verificationImage.Height -lt 200) {
        throw "Captured desktop screenshot has unexpected dimensions: $($verificationImage.Width)x$($verificationImage.Height)"
    }
    $screenshotWidth = $verificationImage.Width
    $screenshotHeight = $verificationImage.Height
} finally {
    $verificationImage.Dispose()
}
$screenshots = @(Get-ChildItem -LiteralPath $screenshotDirectory -Filter '*.png' -File -ErrorAction SilentlyContinue)
if ($screenshots.Count -lt 2) { throw 'Sandbox session did not produce both launch and scenario screenshots.' }
if (-not $result.Screenshots -or @($result.Screenshots).Count -lt 1) {
    throw 'Guest result JSON does not list its captured screenshots.'
}

[pscustomobject]@{
    Status = 'passed'
    SessionDirectory = $newSessions[0].FullName
    ResultPath = $resultPath
    ScenarioEvidencePath = $scenarioResultsPath
    AppManifestVerified = $result.AppManifestVerified
    AppManifestFileCount = $result.AppManifestFileCount
    AppManifestTotalBytes = $result.AppManifestTotalBytes
    AppWindowFound = $result.AppWindowFound
    AppWindowTitle = $result.AppWindowTitle
    AppWindowForeground = $result.AppWindowForeground
    UiScenarioStatus = $result.UiScenarioStatus
    UiScenarioPassed = $result.UiScenarioPassed
    UiScenarioFailed = $result.UiScenarioFailed
    ScreenshotCount = $screenshots.Count
    VerifiedScreenshot = $expectedScreenshot
    ScreenshotWidth = $screenshotWidth
    ScreenshotHeight = $screenshotHeight
    AppExecutable = $exePath
}
