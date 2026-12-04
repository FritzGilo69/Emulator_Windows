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
    [int]$TimeoutSeconds = 900,

    [switch]$WaitForResult,

    [ValidateRange(1, 30)]
    [int]$PollIntervalSeconds = 2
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
$appInputDir = Join-Path $inputDir 'app'
New-Item -ItemType Directory -Force -Path $appInputDir | Out-Null
$sourceItem = Get-Item -LiteralPath $source -Force
if ($sourceItem.Attributes -band [IO.FileAttributes]::ReparsePoint) {
    throw 'Application input cannot be a reparse point or symbolic link.'
}
Import-Module (Join-Path $PSScriptRoot 'ArtifactManifest.psm1') -Force
if ($IncludeSiblingFiles) {
    $sourceDirectory = (Split-Path -Parent $source)
    $sourceManifest = New-ArtifactManifest -Root $sourceDirectory
    foreach ($entry in @($sourceManifest.Files)) {
        $relativePath = ([string]$entry.Path).Replace('/', [IO.Path]::DirectorySeparatorChar)
        $sourceFile = Join-Path $sourceDirectory $relativePath
        $destinationFile = Join-Path $appInputDir $relativePath
        $destinationParent = Split-Path -Parent $destinationFile
        New-Item -ItemType Directory -Force -Path $destinationParent | Out-Null
        Copy-Item -LiteralPath $sourceFile -Destination $destinationFile -Force
    }
    $null = Test-ArtifactManifest -Root $appInputDir -Manifest $sourceManifest
    $appManifest = $sourceManifest
} else {
    Copy-Item -LiteralPath $source -Destination (Join-Path $appInputDir $appName)
    $appManifest = New-ArtifactManifest -Root $appInputDir
}
$appRelativePath = Join-Path 'app' $appName
$appManifest | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath (Join-Path $inputDir 'app-manifest.json') -Encoding UTF8
Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'ArtifactManifest.psm1') -Destination (Join-Path $inputDir 'ArtifactManifest.psm1')
Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'guest\Run-App.ps1') -Destination (Join-Path $inputDir 'Run-App.ps1')
Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'guest\Invoke-UiScenario.ps1') -Destination (Join-Path $inputDir 'Invoke-UiScenario.ps1')
Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'guest\Invoke-UiScenarioWorker.ps1') -Destination (Join-Path $inputDir 'Invoke-UiScenarioWorker.ps1')
Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'guest\Invoke-DesktopCaptureWorker.ps1') -Destination (Join-Path $inputDir 'Invoke-DesktopCaptureWorker.ps1')
$scenarioFileName = $null
if ($ScenarioPath) {
    $scenarioSource = (Resolve-Path -LiteralPath $ScenarioPath).Path
    $null = & (Join-Path $PSScriptRoot 'Test-UiScenario.ps1') -Path $scenarioSource
    $scenarioFileName = 'scenario.json'
    Copy-Item -LiteralPath $scenarioSource -Destination (Join-Path $inputDir $scenarioFileName)
}

$config = [ordered]@{
    SessionId = $sessionId
    AppFileName = $appName
    AppRelativePath = $appRelativePath
    AppManifestFileName = 'app-manifest.json'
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
$windowsSandboxPath = Join-Path $env:WINDIR 'System32\WindowsSandbox.exe'
if (-not (Test-Path -LiteralPath $windowsSandboxPath -PathType Leaf)) {
    throw "Windows Sandbox executable was not found: $windowsSandboxPath. Enable the Windows Sandbox feature and reboot."
}
# Invoke the Sandbox host explicitly instead of relying on the .wsb file association.
# This makes the native guest desktop launch deterministic on supported Windows hosts.
Write-Host "Starting Windows Sandbox session: $sessionId" -ForegroundColor Cyan
Write-Host "Artifacts: $sessionRoot"
Write-Host "Sandbox configuration: $wsbPath"
$sandboxProcess = Start-Process -FilePath $windowsSandboxPath -ArgumentList ('"{0}"' -f $wsbPath) -WorkingDirectory $repoRoot -PassThru -ErrorAction Stop
Write-Host ("Windows Sandbox desktop launch requested (host PID {0})." -f $sandboxProcess.Id) -ForegroundColor Green
Write-Host 'The native Windows Sandbox desktop should now be visible. The guest runner stages and launches the EXE inside that desktop.'
Write-Host "Session output: $outputDir"

if ($WaitForResult) {
    $resultPath = Join-Path $outputDir 'result.json'
    $waitDeadline = (Get-Date).AddSeconds($TimeoutSeconds + 300)
    Write-Host 'Waiting for the guest to finish and publish result.json...'
    $statusPath = Join-Path $outputDir 'session-status.json'
    $lastHeartbeatKey = $null
    while (-not (Test-Path -LiteralPath $resultPath -PathType Leaf) -and (Get-Date) -lt $waitDeadline) {
        if (Test-Path -LiteralPath $statusPath -PathType Leaf) {
            try {
                $heartbeat = Get-Content -LiteralPath $statusPath -Raw | ConvertFrom-Json
                $processCount = @($heartbeat.ActiveProcessIds).Count
                $heartbeatKey = '{0}|{1}|{2}' -f $heartbeat.Phase, $processCount, [Math]::Floor([double]$heartbeat.ElapsedSeconds / 15)
                if ($heartbeatKey -ne $lastHeartbeatKey) {
                    Write-Host ("Guest: {0} · phase {1} · {2} active process(es) · {3}s elapsed" -f $heartbeat.Status, $heartbeat.Phase, $processCount, $heartbeat.ElapsedSeconds) -ForegroundColor DarkCyan
                    $lastHeartbeatKey = $heartbeatKey
                }
            } catch {
                Write-Verbose "Session heartbeat is being updated: $($_.Exception.Message)"
            }
        }
        Start-Sleep -Seconds $PollIntervalSeconds
    }

    if (-not (Test-Path -LiteralPath $resultPath -PathType Leaf)) {
        Write-Warning "No guest result was received before the host wait limit. Check the visible Sandbox window and guest output folder: $outputDir"
        exit 124
    }

    $guestResult = $null
    $parseDeadline = (Get-Date).AddSeconds(10)
    while (-not $guestResult -and (Get-Date) -lt $parseDeadline) {
        try {
            $guestResult = Get-Content -LiteralPath $resultPath -Raw | ConvertFrom-Json
        } catch {
            Start-Sleep -Milliseconds 500
        }
    }
    if (-not $guestResult) {
        Write-Warning "The guest result file appeared but could not be parsed. Inspect: $resultPath"
        exit 1
    }

    Write-Host ("Guest result: {0} (exit code {1})" -f $guestResult.Status, $guestResult.ExitCode) -ForegroundColor Cyan
    Write-Host "Result: $resultPath"
    Write-Host "Transcript: $(Join-Path $outputDir 'guest-transcript.txt')"
    if ($guestResult.UiScenarioStatus -and $guestResult.UiScenarioStatus -ne 'not-run') {
        Write-Host ("UI scenario: {0} ({1} passed, {2} failed)" -f $guestResult.UiScenarioStatus, $guestResult.UiScenarioPassed, $guestResult.UiScenarioFailed)
    }
    if ($guestResult.Status -ne 'completed' -or [int]$guestResult.ExitCode -ne 0) {
        Write-Warning "Guest session finished with status '$($guestResult.Status)' and exit code $($guestResult.ExitCode). Review the session artifacts."
        $guestExitCode = [int]$guestResult.ExitCode
        if ($guestExitCode -eq 0) { $guestExitCode = 1 }
        exit $guestExitCode
    }
}
