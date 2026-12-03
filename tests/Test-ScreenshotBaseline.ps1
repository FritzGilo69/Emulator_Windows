$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing
$root = Join-Path $env:TEMP ('emulator-baseline-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $root -Force | Out-Null
$source = Join-Path $root 'source.png'
$invalid = Join-Path $root 'invalid.png'
$baselineDir = Join-Path $root 'baselines'
try {
    $bitmap = [System.Drawing.Bitmap]::new(24, 12)
    try {
        $graphics = [System.Drawing.Graphics]::FromImage($bitmap)
        try { $graphics.Clear([System.Drawing.Color]::CornflowerBlue) } finally { $graphics.Dispose() }
        $bitmap.Save($source, [System.Drawing.Imaging.ImageFormat]::Png)
    } finally { $bitmap.Dispose() }
    Set-Content -LiteralPath $invalid -Value 'not a PNG image'

    $save = Join-Path $PSScriptRoot '..\scripts\Save-ScreenshotBaseline.ps1'
    $result = & $save -SourcePath $source -BaselineName 'login-window' -AppVersion '2.4.1' -Theme 'dark' -Dpi 144 -Description 'Stable login screen' -BaselineDirectory $baselineDir
    if ($result.Width -ne 24 -or $result.Height -ne 12 -or -not (Test-Path -LiteralPath $result.ImagePath)) {
        throw 'Baseline image was not saved with its dimensions.'
    }
    $metadata = Get-Content -LiteralPath $result.MetadataPath -Raw | ConvertFrom-Json
    $actualHash = (Get-FileHash -LiteralPath $result.ImagePath -Algorithm SHA256).Hash
    if ($metadata.Sha256 -ne $actualHash -or $metadata.AppVersion -ne '2.4.1' -or $metadata.Theme -ne 'dark' -or $metadata.Dpi -ne 144) {
        throw 'Baseline metadata or SHA-256 integrity value is incorrect.'
    }

    $duplicateRejected = $false
    try { $null = & $save -SourcePath $source -BaselineName 'login-window' -BaselineDirectory $baselineDir } catch { $duplicateRejected = $true }
    if (-not $duplicateRejected) { throw 'Existing baselines must not be overwritten without explicit approval.' }

    $overwrite = & $save -SourcePath $source -BaselineName 'login-window' -AppVersion '2.4.2' -Theme 'light' -BaselineDirectory $baselineDir -Overwrite
    $updated = Get-Content -LiteralPath $overwrite.MetadataPath -Raw | ConvertFrom-Json
    if ($updated.AppVersion -ne '2.4.2' -or $updated.Theme -ne 'light') { throw 'Explicit baseline update did not replace metadata.' }

    $invalidImageRejected = $false
    try { $null = & $save -SourcePath $invalid -BaselineName 'bad-image' -BaselineDirectory $baselineDir } catch { $invalidImageRejected = $true }
    if (-not $invalidImageRejected) { throw 'Invalid image data must be rejected.' }

    $invalidNameRejected = $false
    try { $null = & $save -SourcePath $source -BaselineName '../escape' -BaselineDirectory $baselineDir } catch { $invalidNameRejected = $true }
    if (-not $invalidNameRejected) { throw 'Path traversal in baseline names must be rejected.' }

    Write-Host 'Screenshot baseline management tests passed.'
} finally {
    Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
}
