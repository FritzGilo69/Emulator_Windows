$ErrorActionPreference = 'Stop'
$modulePath = Join-Path $PSScriptRoot '..\scripts\ArtifactManifest.psm1'
Import-Module $modulePath -Force

function Assert-Throws {
    param([scriptblock]$Action, [string]$ExpectedText)
    try {
        & $Action
        throw "Expected an exception containing '$ExpectedText'."
    } catch {
        if ($_.Exception.Message -notlike "*$ExpectedText*") { throw }
    }
}

$root = Join-Path ([IO.Path]::GetTempPath()) ('emulator-windows-manifest-' + [guid]::NewGuid().ToString('N'))
$appRoot = Join-Path $root 'app'
$nested = Join-Path $appRoot 'resources'
New-Item -ItemType Directory -Path $nested -Force | Out-Null
$exe = Join-Path $appRoot 'Sample.exe'
$dll = Join-Path $nested 'runtime.dll'
[IO.File]::WriteAllBytes($exe, [byte[]](0, 1, 2, 3, 255))
[IO.File]::WriteAllText($dll, 'runtime dependency')
$gitDirectory = Join-Path $appRoot '.git'
$sshDirectory = Join-Path $appRoot '.ssh'
New-Item -ItemType Directory -Path $gitDirectory -Force | Out-Null
New-Item -ItemType Directory -Path $sshDirectory -Force | Out-Null
[IO.File]::WriteAllText((Join-Path $appRoot '.env'), 'API_KEY=must-not-be-staged')
[IO.File]::WriteAllText((Join-Path $appRoot '.git\config'), 'credential.helper=store')
[IO.File]::WriteAllText((Join-Path $appRoot '.ssh\id_ed25519'), 'private-key')
[IO.File]::WriteAllText((Join-Path $appRoot 'api-token.json'), '{"token":"must-not-be-staged"}')
[IO.File]::WriteAllText((Join-Path $appRoot 'private.pem'), 'private-key-material')

try {
    $manifest = New-ArtifactManifest -Root $appRoot
    if ($manifest.SchemaVersion -ne 1 -or $manifest.FileCount -ne 2) {
        throw 'Manifest schema or file count is incorrect.'
    }
    if (@($manifest.Files | Where-Object Path -eq 'resources/runtime.dll').Count -ne 1) {
        throw 'Nested dependency was not included in the manifest.'
    }
    foreach ($excludedPath in @('.env', '.git/config', '.ssh/id_ed25519', 'api-token.json', 'private.pem')) {
        if (@($manifest.Files | Where-Object Path -eq $excludedPath).Count -ne 0) {
            throw "Sensitive source file was included in the emulator manifest: $excludedPath"
        }
    }
    if (-not (Test-ArtifactManifest -Root $appRoot -Manifest $manifest)) {
        throw 'A matching application manifest did not validate.'
    }

    [IO.File]::WriteAllText($dll, 'RUNTIME DEPENDENCY')
    Assert-Throws -ExpectedText 'SHA-256 mismatch' -Action {
        Test-ArtifactManifest -Root $appRoot -Manifest $manifest | Out-Null
    }
    [IO.File]::WriteAllText($dll, 'runtime dependency')

    Remove-Item -LiteralPath $exe -Force
    Assert-Throws -ExpectedText 'file count mismatch' -Action {
        Test-ArtifactManifest -Root $appRoot -Manifest $manifest | Out-Null
    }
    [IO.File]::WriteAllBytes($exe, [byte[]](0, 1, 2, 3, 255))

    $extra = Join-Path $appRoot 'unexpected.txt'
    [IO.File]::WriteAllText($extra, 'not in manifest')
    Assert-Throws -ExpectedText 'file count mismatch' -Action {
        Test-ArtifactManifest -Root $appRoot -Manifest $manifest | Out-Null
    }
    Remove-Item -LiteralPath $extra -Force

    $unsafe = $manifest | ConvertTo-Json -Depth 6 | ConvertFrom-Json
    $unsafe.Files[0].Path = '../outside.exe'
    Assert-Throws -ExpectedText 'Unsafe relative path' -Action {
        Test-ArtifactManifest -Root $appRoot -Manifest $unsafe | Out-Null
    }

    $badHash = $manifest | ConvertTo-Json -Depth 6 | ConvertFrom-Json
    $badHash.Files[0].Sha256 = 'not-a-hash'
    Assert-Throws -ExpectedText 'Invalid size or SHA-256' -Action {
        Test-ArtifactManifest -Root $appRoot -Manifest $badHash | Out-Null
    }

    $launcherPath = Join-Path $PSScriptRoot '..\scripts\Start-WindowsApp.ps1'
    $guestPath = Join-Path $PSScriptRoot '..\scripts\guest\Run-App.ps1'
    $launcher = Get-Content -LiteralPath $launcherPath -Raw
    $guest = Get-Content -LiteralPath $guestPath -Raw
    if ($launcher.Contains('Get-ChildItem -LiteralPath (Split-Path -Parent $source) -Force')) {
        throw 'Host launcher must not copy the entire sibling directory without the filtered manifest.'
    }
    foreach ($required in @(
        'Import-Module (Join-Path $PSScriptRoot ''ArtifactManifest.psm1'') -Force',
        "app-manifest.json",
        'Test-ArtifactManifest -Root $appInputDir',
        'foreach ($entry in @($sourceManifest.Files))',
        'Copy-Item -LiteralPath $sourceFile -Destination $destinationFile -Force'
    )) {
        if (-not $launcher.Contains($required)) { throw "Host launcher does not enforce staging integrity: $required" }
    }
    foreach ($required in @(
        'Import-Module (Join-Path $inputRoot ''ArtifactManifest.psm1'') -Force',
        'Test-ArtifactManifest -Root $sourceAppDir',
        'Test-ArtifactManifest -Root $guestAppDir',
        'AppManifestVerified'
    )) {
        if (-not $guest.Contains($required)) { throw "Guest runner does not enforce staging integrity: $required" }
    }

    Write-Host 'Application staging manifest checks passed.'
} finally {
    Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
}