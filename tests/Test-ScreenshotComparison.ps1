$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing
$root = Join-Path $env:TEMP ('emulator-visual-diff-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $root -Force | Out-Null
$baseline = Join-Path $root 'baseline.png'
$identical = Join-Path $root 'identical.png'
$changed = Join-Path $root 'changed.png'
$wrongSize = Join-Path $root 'wrong-size.png'
try {
    $baseBitmap = [System.Drawing.Bitmap]::new(16, 16)
    $sameBitmap = [System.Drawing.Bitmap]::new(16, 16)
    $changedBitmap = [System.Drawing.Bitmap]::new(16, 16)
    $smallBitmap = [System.Drawing.Bitmap]::new(8, 8)
    try {
        foreach ($bitmap in @($baseBitmap, $sameBitmap, $changedBitmap, $smallBitmap)) {
            $graphics = [System.Drawing.Graphics]::FromImage($bitmap)
            try { $graphics.Clear([System.Drawing.Color]::White) } finally { $graphics.Dispose() }
        }
        $changedBitmap.SetPixel(4, 7, [System.Drawing.Color]::Black)
        $changedBitmap.SetPixel(14, 14, [System.Drawing.Color]::Black)
        $baseBitmap.Save($baseline, [System.Drawing.Imaging.ImageFormat]::Png)
        $sameBitmap.Save($identical, [System.Drawing.Imaging.ImageFormat]::Png)
        $changedBitmap.Save($changed, [System.Drawing.Imaging.ImageFormat]::Png)
        $smallBitmap.Save($wrongSize, [System.Drawing.Imaging.ImageFormat]::Png)
    } finally {
        $baseBitmap.Dispose(); $sameBitmap.Dispose(); $changedBitmap.Dispose(); $smallBitmap.Dispose()
    }

    $sameOutput = & (Join-Path $PSScriptRoot '..\scripts\Compare-Screenshots.ps1') -BaselinePath $baseline -CurrentPath $identical -OutputDirectory (Join-Path $root 'same')
    if ($sameOutput.Status -ne 'passed' -or $sameOutput.ChangedPixels -ne 0) {
        throw 'Identical screenshots must pass with zero changed pixels.'
    }
    if (-not (Test-Path -LiteralPath $sameOutput.DiffImagePath -PathType Leaf)) {
        throw 'Visual diff image was not generated for identical screenshots.'
    }

    $changedOutput = & (Join-Path $PSScriptRoot '..\scripts\Compare-Screenshots.ps1') -BaselinePath $baseline -CurrentPath $changed -OutputDirectory (Join-Path $root 'changed-report') -MaxChangedPixelPercent 0.1
    if ($changedOutput.Status -ne 'regression' -or $changedOutput.ChangedPixels -ne 2) {
        throw "Two changed pixels should be reported as a regression; got $($changedOutput | ConvertTo-Json -Compress)."
    }
    $report = Get-Content -LiteralPath (Join-Path $root 'changed-report\visual-diff.json') -Raw | ConvertFrom-Json
    if ($report.ChangedPixels -ne 2 -or $report.Status -ne 'regression') {
        throw 'Structured visual regression report is incomplete.'
    }

    $maskedOutput = & (Join-Path $PSScriptRoot '..\scripts\Compare-Screenshots.ps1') -BaselinePath $baseline -CurrentPath $changed -OutputDirectory (Join-Path $root 'masked-report') -MaxChangedPixelPercent 0.1 -IgnoreRegion '3,6,3,3'
    if ($maskedOutput.Status -ne 'regression' -or $maskedOutput.ChangedPixels -ne 1 -or $maskedOutput.IgnoredPixels -ne 9) {
        throw 'Ignore regions must exclude only their covered pixels while retaining unrelated visual changes.'
    }

    $invalidRegionRejected = $false
    try {
        $null = & (Join-Path $PSScriptRoot '..\scripts\Compare-Screenshots.ps1') -BaselinePath $baseline -CurrentPath $changed -OutputDirectory (Join-Path $root 'invalid-region') -IgnoreRegion '15,15,4,4'
    } catch { $invalidRegionRejected = $true }
    if (-not $invalidRegionRejected) { throw 'Ignore regions outside the image must be rejected.' }

    $sizeRejected = $false
    try {
        $null = & (Join-Path $PSScriptRoot '..\scripts\Compare-Screenshots.ps1') -BaselinePath $baseline -CurrentPath $wrongSize -OutputDirectory (Join-Path $root 'wrong-size')
    } catch { $sizeRejected = $true }
    if (-not $sizeRejected) { throw 'Different screenshot dimensions must be rejected.' }
    $managedDirectory = Join-Path $root 'managed-baselines'
    $managed = & (Join-Path $PSScriptRoot '..\\scripts\\Save-ScreenshotBaseline.ps1') -SourcePath $baseline -BaselineName 'managed' -AppVersion '3.1.0' -Theme 'dark' -Dpi 144 -BaselineDirectory $managedDirectory
    $managedComparison = & (Join-Path $PSScriptRoot '..\\scripts\\Compare-Screenshots.ps1') -BaselinePath $managed.ImagePath -CurrentPath $identical -OutputDirectory (Join-Path $root 'managed-report')
    if (-not $managedComparison.BaselineIntegrityVerified -or $managedComparison.BaselineAppVersion -ne '3.1.0' -or $managedComparison.BaselineTheme -ne 'dark') {
        throw 'Managed baseline comparison must verify and report its sidecar metadata.'
    }

    Copy-Item -LiteralPath $changed -Destination $managed.ImagePath -Force
    $tamperRejected = $false
    try {
        $null = & (Join-Path $PSScriptRoot '..\\scripts\\Compare-Screenshots.ps1') -BaselinePath $managed.ImagePath -CurrentPath $identical -OutputDirectory (Join-Path $root 'tampered-report')
    } catch { $tamperRejected = $true }
    if (-not $tamperRejected) { throw 'Modified managed baseline images must fail their SHA-256 integrity check.' }

    Write-Host 'Screenshot visual regression fixture tests passed.'
} finally {
    Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
}
