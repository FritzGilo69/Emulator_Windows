[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [ValidateScript({ Test-Path -LiteralPath $_ })]
    [string]$Path,

    [ValidateSet('Debug', 'Release')]
    [string]$Configuration = 'Release'
)

$ErrorActionPreference = 'Stop'
$source = (Resolve-Path -LiteralPath $Path).Path
if (Test-Path -LiteralPath $source -PathType Container) {
    $solution = Get-ChildItem -LiteralPath $source -Filter *.slnx -File | Select-Object -First 1
    if (-not $solution) { $solution = Get-ChildItem -LiteralPath $source -Filter *.sln -File | Select-Object -First 1 }
    $project = Get-ChildItem -LiteralPath $source -File | Where-Object { $_.Extension -in '.csproj', '.vbproj', '.fsproj', '.vcxproj' } | Select-Object -First 1
    $package = Join-Path $source 'package.json'
    if ($solution) { $source = $solution.FullName }
    elseif ($project) { $source = $project.FullName }
    elseif (Test-Path -LiteralPath $package -PathType Leaf) { $source = $package }
    else { throw "No .sln, .csproj, or package.json found in '$source'." }
}

$extension = [IO.Path]::GetExtension($source).ToLowerInvariant()
$projectRoot = Split-Path -Parent $source
$artifactRoot = Join-Path (Split-Path -Parent $PSScriptRoot) 'artifacts\builds'
New-Item -ItemType Directory -Force -Path $artifactRoot | Out-Null
$buildId = '{0}-{1}' -f (Get-Date -Format 'yyyyMMdd-HHmmss'), ([guid]::NewGuid().ToString('N').Substring(0,8))
$buildDir = Join-Path $artifactRoot $buildId
New-Item -ItemType Directory -Force -Path $buildDir | Out-Null
$logPath = Join-Path $buildDir 'build.log'
$resultPath = Join-Path $buildDir 'build-result.json'
$started = Get-Date
$exitCode = 1
$kind = $null
$commandOutput = @()

Push-Location $projectRoot
try {
    function Get-MSBuildExecutable {
        $command = Get-Command msbuild.exe -ErrorAction SilentlyContinue
        if ($command) { return $command.Source }
        $vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
        if (Test-Path -LiteralPath $vswhere) {
            $found = & $vswhere -latest -products '*' -requires Microsoft.Component.MSBuild -find 'MSBuild\**\Bin\MSBuild.exe' | Select-Object -First 1
            if ($found -and (Test-Path -LiteralPath $found)) { return $found }
        }
        throw 'MSBuild was not found. Install Visual Studio Build Tools with the MSBuild workload.'
    }

    switch ($extension) {
        { $_ -in '.sln', '.slnx' } {
            $hasCppProject = Select-String -LiteralPath $source -Pattern '\.vcxproj' -Quiet
            if ($hasCppProject) {
                $kind = 'msbuild'
                $msbuild = Get-MSBuildExecutable
                $commandOutput = @(& $msbuild $source /restore /m "/p:Configuration=$Configuration" 2>&1)
            } else {
                $kind = 'dotnet'
                if (-not (Get-Command dotnet -ErrorAction SilentlyContinue)) { throw '.NET SDK was not found. Install the .NET SDK and retry.' }
                $commandOutput = @(& dotnet build $source --configuration $Configuration 2>&1)
            }
            $exitCode = $LASTEXITCODE
            break
        }
        { $_ -in '.csproj', '.vbproj', '.fsproj' } {
            $kind = 'dotnet'
            if (-not (Get-Command dotnet -ErrorAction SilentlyContinue)) { throw '.NET SDK was not found. Install the .NET SDK and retry.' }
            $commandOutput = @(& dotnet build $source --configuration $Configuration 2>&1)
            $exitCode = $LASTEXITCODE
            break
        }
        '.vcxproj' {
            $kind = 'msbuild'
            $msbuild = Get-MSBuildExecutable
            $commandOutput = @(& $msbuild $source /restore /m "/p:Configuration=$Configuration" 2>&1)
            $exitCode = $LASTEXITCODE
            break
        }
        '.json' {
            if ([IO.Path]::GetFileName($source) -ne 'package.json') { throw 'Only package.json is supported for Node projects.' }
            $kind = 'node'
            if (-not (Get-Command npm -ErrorAction SilentlyContinue)) { throw 'npm was not found. Install Node.js and retry.' }
            $manifest = Get-Content -LiteralPath $source -Raw | ConvertFrom-Json
            if (-not $manifest.scripts.build) { throw "package.json in '$projectRoot' does not define scripts.build." }
            $lockPath = Join-Path $projectRoot 'package-lock.json'
            if (Test-Path -LiteralPath $lockPath) {
                $commandOutput += @(& npm ci 2>&1)
                if ($LASTEXITCODE -ne 0) { $exitCode = $LASTEXITCODE; break }
            } else {
                $commandOutput += @(& npm install 2>&1)
                if ($LASTEXITCODE -ne 0) { $exitCode = $LASTEXITCODE; break }
            }
            $commandOutput += @(& npm run build 2>&1)
            $exitCode = $LASTEXITCODE
            break
        }
        default { throw "Unsupported project file '$source'. Supported inputs: .sln, .slnx, .csproj, .vbproj, .fsproj, .vcxproj, package.json, or a project folder." }
    }
} catch {
    $commandOutput += $_.Exception.Message
    $exitCode = 1
} finally {
    Pop-Location
}

$commandOutput | Out-String | Set-Content -LiteralPath $logPath -Encoding UTF8
$result = [ordered]@{
    BuildId = $buildId
    Project = $source
    ProjectType = $kind
    Configuration = $Configuration
    Status = if ($exitCode -eq 0) { 'succeeded' } else { 'failed' }
    ExitCode = $exitCode
    StartedAtUtc = $started.ToUniversalTime().ToString('o')
    FinishedAtUtc = (Get-Date).ToUniversalTime().ToString('o')
    LogFile = $logPath
}
$result | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $resultPath -Encoding UTF8
Write-Host "Build $($result.Status). Evidence: $buildDir"
if ($exitCode -ne 0) { exit $exitCode }
