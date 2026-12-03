[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$os = Get-CimInstance Win32_OperatingSystem
$cs = Get-CimInstance Win32_ComputerSystem
$feature = Get-WindowsOptionalFeature -Online -FeatureName Containers-DisposableClientVM -ErrorAction SilentlyContinue
$edition = (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion').EditionID
$virtualization = [bool]$cs.HypervisorPresent

$editionSupported = $edition -match 'Professional|Enterprise|Education|Server'
$sandboxEnabled = $feature -and $feature.State -eq 'Enabled'
$report = [pscustomobject]@{
    ComputerName = $env:COMPUTERNAME
    OS = $os.Caption
    Version = $os.Version
    BuildNumber = $os.BuildNumber
    Edition = $edition
    Architecture = $os.OSArchitecture
    HypervisorPresent = $virtualization
    WindowsSandboxFeatureState = if ($feature) { [string]$feature.State } else { 'Unavailable' }
    EditionSupported = $editionSupported
    SandboxReady = ($editionSupported -and $sandboxEnabled -and $virtualization)
    CheckedAtUtc = (Get-Date).ToUniversalTime().ToString('o')
}

$report | Format-List
if (-not $editionSupported) {
    Write-Warning 'This Windows edition may not support Windows Sandbox. Use a supported Windows edition or add a VM backend.'
}
if (-not $sandboxEnabled) {
    Write-Warning 'Windows Sandbox is not enabled. Enable the Windows Sandbox optional feature and reboot.'
}
if (-not $virtualization) {
    Write-Warning 'A hypervisor is not detected. Check firmware virtualization and Windows hypervisor features.'
}
if (-not $report.SandboxReady) { exit 2 }
