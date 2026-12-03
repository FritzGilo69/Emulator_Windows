[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$os = Get-CimInstance Win32_OperatingSystem
$cs = Get-CimInstance Win32_ComputerSystem
$cpu = Get-CimInstance Win32_Processor | Select-Object -First 1
$feature = Get-WindowsOptionalFeature -Online -FeatureName Containers-DisposableClientVM -ErrorAction SilentlyContinue
$edition = (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion').EditionID
$firmwareVirtualization = [bool]$cpu.VirtualizationFirmwareEnabled
$hypervisorRunning = [bool]$cs.HypervisorPresent

$editionSupported = $edition -match 'Professional|Enterprise|Education'
$sandboxEnabled = $feature -and $feature.State -eq 'Enabled'
$report = [pscustomobject]@{
    ComputerName = $env:COMPUTERNAME
    OS = $os.Caption
    Version = $os.Version
    BuildNumber = $os.BuildNumber
    Edition = $edition
    Architecture = $os.OSArchitecture
    FirmwareVirtualizationEnabled = $firmwareVirtualization
    HypervisorPresent = $hypervisorRunning
    WindowsSandboxFeatureState = if ($feature) { [string]$feature.State } else { 'Unavailable' }
    EditionSupported = $editionSupported
    SandboxReady = ($editionSupported -and $sandboxEnabled -and $firmwareVirtualization -and $hypervisorRunning)
    CheckedAtUtc = (Get-Date).ToUniversalTime().ToString('o')
}

$report
if (-not $editionSupported) {
    Write-Warning 'Windows Sandbox normally requires a supported Pro, Enterprise, or Education edition.'
}
if (-not $sandboxEnabled) {
    Write-Warning 'Windows Sandbox is not enabled. Enable the Windows Sandbox optional feature and reboot.'
}
if (-not $firmwareVirtualization) {
    Write-Warning 'Firmware virtualization is not enabled or is unavailable. Enable Intel VT-x / AMD-V in firmware.'
}
if (-not $hypervisorRunning) {
    Write-Warning 'The hypervisor is not currently detected. Check Windows hypervisor settings and hypervisorlaunchtype.'
}
