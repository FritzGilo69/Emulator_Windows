[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$BaselinePath,
    [Parameter(Mandatory = $true)][string]$CurrentPath,
    [string]$OutputDirectory = (Join-Path (Get-Location) 'artifacts\visual-regression'),
    [ValidateRange(0,255)][int]$PixelThreshold = 20,
    [ValidateRange(0,100)][double]$MaxChangedPixelPercent = 1,
    [string[]]$IgnoreRegion = @(),
    [string]$BaselineMetadataPath,
    [switch]$FailOnRegression
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.Runtime.InteropServices

function Convert-ToArgbBitmap([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw "Screenshot file does not exist: $Path"
    }
    $source = [System.Drawing.Image]::FromFile((Resolve-Path -LiteralPath $Path).Path)
    try {
        $bitmap = [System.Drawing.Bitmap]::new($source.Width, $source.Height, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
        $graphics = [System.Drawing.Graphics]::FromImage($bitmap)
        try { $graphics.DrawImage($source, 0, 0, $source.Width, $source.Height) }
        finally { $graphics.Dispose() }
        return $bitmap
    } finally { $source.Dispose() }
}

$baseline = $null
$current = $null
$diff = $null
$baselineData = $null
$currentData = $null
$diffData = $null
$baselineMetadata = $null
$baselineMetadataVerified = $false
if (-not $BaselineMetadataPath) {
    $candidateMetadataPath = [IO.Path]::ChangeExtension($BaselinePath, '.json')
    if (Test-Path -LiteralPath $candidateMetadataPath -PathType Leaf) {
        $BaselineMetadataPath = $candidateMetadataPath
    }
}
if ($BaselineMetadataPath) {
    if (-not (Test-Path -LiteralPath $BaselineMetadataPath -PathType Leaf)) {
        throw "Baseline metadata file does not exist: $BaselineMetadataPath"
    }
    $baselineMetadata = Get-Content -LiteralPath $BaselineMetadataPath -Raw | ConvertFrom-Json
    if ([int]$baselineMetadata.SchemaVersion -ne 1 -or
        [string]$baselineMetadata.BaselineName -ne [IO.Path]::GetFileNameWithoutExtension($BaselinePath) -or
        [string]$baselineMetadata.ImageFile -ne [IO.Path]::GetFileName($BaselinePath)) {
        throw "Baseline metadata does not describe the supplied PNG: $BaselineMetadataPath"
    }
    $actualHash = (Get-FileHash -LiteralPath $BaselinePath -Algorithm SHA256).Hash
    if ([string]$baselineMetadata.Sha256 -notmatch '^[A-Fa-f0-9]{64}
    if ($baseline.Width -ne $current.Width -or $baseline.Height -ne $current.Height) {
        throw "Screenshot dimensions differ: baseline $($baseline.Width)x$($baseline.Height), current $($current.Width)x$($current.Height)."
    }

    New-Item -ItemType Directory -Path $OutputDirectory -Force | Out-Null
    $diff = [System.Drawing.Bitmap]::new($baseline.Width, $baseline.Height, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
    $rect = [System.Drawing.Rectangle]::new(0, 0, $baseline.Width, $baseline.Height)
    $format = [System.Drawing.Imaging.PixelFormat]::Format32bppArgb
    $baselineData = $baseline.LockBits($rect, [System.Drawing.Imaging.ImageLockMode]::ReadOnly, $format)
    $currentData = $current.LockBits($rect, [System.Drawing.Imaging.ImageLockMode]::ReadOnly, $format)
    $diffData = $diff.LockBits($rect, [System.Drawing.Imaging.ImageLockMode]::WriteOnly, $format)

    $regions = @()
    foreach ($regionText in $IgnoreRegion) {
        $parts = $regionText -split ','
        if ($parts.Count -ne 4) { throw "Invalid ignore region '$regionText'. Expected x,y,width,height." }
        $values = @()
        foreach ($part in $parts) {
            $parsed = 0
            if (-not [int]::TryParse($part.Trim(), [ref]$parsed)) { throw "Invalid ignore region '$regionText'. Coordinates must be integers." }
            $values += $parsed
        }
        if ($values[0] -lt 0 -or $values[1] -lt 0 -or $values[2] -le 0 -or $values[3] -le 0 -or
            ($values[0] + $values[2]) -gt $baseline.Width -or ($values[1] + $values[3]) -gt $baseline.Height) {
            throw "Ignore region '$regionText' is outside the screenshot or has a non-positive size."
        }
        $regions += [pscustomobject]@{ X = $values[0]; Y = $values[1]; Width = $values[2]; Height = $values[3] }
    }

    $rowBytes = $baseline.Width * 4
    $baselineBytes = [byte[]]::new($rowBytes * $baseline.Height)
    $currentBytes = [byte[]]::new($rowBytes * $current.Height)
    $diffBytes = [byte[]]::new($rowBytes * $baseline.Height)
    for ($y = 0; $y -lt $baseline.Height; $y++) {
        [Runtime.InteropServices.Marshal]::Copy([IntPtr]::Add($baselineData.Scan0, $y * $baselineData.Stride), $baselineBytes, $y * $rowBytes, $rowBytes)
        [Runtime.InteropServices.Marshal]::Copy([IntPtr]::Add($currentData.Scan0, $y * $currentData.Stride), $currentBytes, $y * $rowBytes, $rowBytes)
    }

    $changed = 0
    $ignoredPixels = 0
    $total = $baseline.Width * $baseline.Height
    for ($pixel = 0; $pixel -lt $total; $pixel++) {
        $x = $pixel % $baseline.Width
        $y = [Math]::Floor($pixel / $baseline.Width)
        $offset = $pixel * 4
        $isIgnored = $false
        foreach ($region in $regions) {
            if ($x -ge $region.X -and $x -lt ($region.X + $region.Width) -and
                $y -ge $region.Y -and $y -lt ($region.Y + $region.Height)) { $isIgnored = $true; break }
        }
        if ($isIgnored) {
            $ignoredPixels++
            $diffBytes[$offset] = [byte]($currentBytes[$offset] / 3)
            $diffBytes[$offset + 1] = [byte]($currentBytes[$offset + 1] / 3)
            $diffBytes[$offset + 2] = [byte]($currentBytes[$offset + 2] / 3)
            $diffBytes[$offset + 3] = 255
            continue
        }
        $blueDelta = [Math]::Abs([int]$baselineBytes[$offset] - [int]$currentBytes[$offset])
        $greenDelta = [Math]::Abs([int]$baselineBytes[$offset + 1] - [int]$currentBytes[$offset + 1])
        $redDelta = [Math]::Abs([int]$baselineBytes[$offset + 2] - [int]$currentBytes[$offset + 2])
        if ([Math]::Max($redDelta, [Math]::Max($greenDelta, $blueDelta)) -gt $PixelThreshold) {
            $changed++
            $diffBytes[$offset] = 0
            $diffBytes[$offset + 1] = 0
            $diffBytes[$offset + 2] = 255
        } else {
            $diffBytes[$offset] = [byte]($currentBytes[$offset] / 3)
            $diffBytes[$offset + 1] = [byte]($currentBytes[$offset + 1] / 3)
            $diffBytes[$offset + 2] = [byte]($currentBytes[$offset + 2] / 3)
        }
        $diffBytes[$offset + 3] = 255
    }
    for ($y = 0; $y -lt $baseline.Height; $y++) {
        [Runtime.InteropServices.Marshal]::Copy($diffBytes, $y * $rowBytes, [IntPtr]::Add($diffData.Scan0, $y * $diffData.Stride), $rowBytes)
    }

    $baseline.UnlockBits($baselineData); $baselineData = $null
    $current.UnlockBits($currentData); $currentData = $null
    $diff.UnlockBits($diffData); $diffData = $null

    $comparedPixels = $total - $ignoredPixels
    $percent = if ($comparedPixels -gt 0) { [Math]::Round(($changed * 100.0) / $comparedPixels, 4) } else { 0 }
    $diffPath = Join-Path ([IO.Path]::GetFullPath($OutputDirectory)) 'visual-diff.png'
    $reportPath = Join-Path ([IO.Path]::GetFullPath($OutputDirectory)) 'visual-diff.json'
    $diff.Save($diffPath, [System.Drawing.Imaging.ImageFormat]::Png)
    $report = [ordered]@{
        Status = if ($percent -le $MaxChangedPixelPercent) { 'passed' } else { 'regression' }
        BaselinePath = [IO.Path]::GetFullPath($BaselinePath)
        CurrentPath = [IO.Path]::GetFullPath($CurrentPath)
        BaselineMetadataPath = if ($BaselineMetadataPath) { [IO.Path]::GetFullPath($BaselineMetadataPath) } else { $null }
        BaselineIntegrityVerified = $baselineMetadataVerified
        BaselineSha256 = if ($baselineMetadataVerified) { [string]$baselineMetadata.Sha256 } else { $null }
        BaselineAppVersion = if ($baselineMetadata) { [string]$baselineMetadata.AppVersion } else { $null }
        BaselineTheme = if ($baselineMetadata) { [string]$baselineMetadata.Theme } else { $null }
        BaselineDpi = if ($baselineMetadata) { [int]$baselineMetadata.Dpi } else { $null }
        Width = $baseline.Width
        Height = $baseline.Height
        TotalPixels = $total
        ComparedPixels = $comparedPixels
        IgnoredPixels = $ignoredPixels
        IgnoreRegions = @($regions)
        ChangedPixels = $changed
        ChangedPixelPercent = $percent
        PixelThreshold = $PixelThreshold
        MaxChangedPixelPercent = $MaxChangedPixelPercent
        DiffImagePath = $diffPath
        ComparedAtUtc = (Get-Date).ToUniversalTime().ToString('o')
    }
    $report | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $reportPath -Encoding UTF8
    [pscustomobject]$report
    if ($FailOnRegression -and $percent -gt $MaxChangedPixelPercent) { exit 2 }
} finally {
    if ($baselineData -and $baseline) { $baseline.UnlockBits($baselineData) }
    if ($currentData -and $current) { $current.UnlockBits($currentData) }
    if ($diffData -and $diff) { $diff.UnlockBits($diffData) }
    if ($baseline) { $baseline.Dispose() }
    if ($current) { $current.Dispose() }
    if ($diff) { $diff.Dispose() }
}
 -or
        -not [string]::Equals($actualHash, [string]$baselineMetadata.Sha256, [StringComparison]::OrdinalIgnoreCase)) {
        throw "Baseline SHA-256 integrity check failed: $BaselinePath"
    }
    $baselineMetadataVerified = $true
}
try {
    $baseline = Convert-ToArgbBitmap $BaselinePath
    $current = Convert-ToArgbBitmap $CurrentPath
    if ($baselineMetadata -and
        ([int]$baselineMetadata.Width -ne $baseline.Width -or [int]$baselineMetadata.Height -ne $baseline.Height)) {
        throw "Baseline metadata dimensions do not match the PNG: metadata $($baselineMetadata.Width)x$($baselineMetadata.Height), image $($baseline.Width)x$($baseline.Height)."
    }
    if ($baseline.Width -ne $current.Width -or $baseline.Height -ne $current.Height) {
        throw "Screenshot dimensions differ: baseline $($baseline.Width)x$($baseline.Height), current $($current.Width)x$($current.Height)."
    }

    New-Item -ItemType Directory -Path $OutputDirectory -Force | Out-Null
    $diff = [System.Drawing.Bitmap]::new($baseline.Width, $baseline.Height, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
    $rect = [System.Drawing.Rectangle]::new(0, 0, $baseline.Width, $baseline.Height)
    $format = [System.Drawing.Imaging.PixelFormat]::Format32bppArgb
    $baselineData = $baseline.LockBits($rect, [System.Drawing.Imaging.ImageLockMode]::ReadOnly, $format)
    $currentData = $current.LockBits($rect, [System.Drawing.Imaging.ImageLockMode]::ReadOnly, $format)
    $diffData = $diff.LockBits($rect, [System.Drawing.Imaging.ImageLockMode]::WriteOnly, $format)

    $regions = @()
    foreach ($regionText in $IgnoreRegion) {
        $parts = $regionText -split ','
        if ($parts.Count -ne 4) { throw "Invalid ignore region '$regionText'. Expected x,y,width,height." }
        $values = @()
        foreach ($part in $parts) {
            $parsed = 0
            if (-not [int]::TryParse($part.Trim(), [ref]$parsed)) { throw "Invalid ignore region '$regionText'. Coordinates must be integers." }
            $values += $parsed
        }
        if ($values[0] -lt 0 -or $values[1] -lt 0 -or $values[2] -le 0 -or $values[3] -le 0 -or
            ($values[0] + $values[2]) -gt $baseline.Width -or ($values[1] + $values[3]) -gt $baseline.Height) {
            throw "Ignore region '$regionText' is outside the screenshot or has a non-positive size."
        }
        $regions += [pscustomobject]@{ X = $values[0]; Y = $values[1]; Width = $values[2]; Height = $values[3] }
    }

    $rowBytes = $baseline.Width * 4
    $baselineBytes = [byte[]]::new($rowBytes * $baseline.Height)
    $currentBytes = [byte[]]::new($rowBytes * $current.Height)
    $diffBytes = [byte[]]::new($rowBytes * $baseline.Height)
    for ($y = 0; $y -lt $baseline.Height; $y++) {
        [Runtime.InteropServices.Marshal]::Copy([IntPtr]::Add($baselineData.Scan0, $y * $baselineData.Stride), $baselineBytes, $y * $rowBytes, $rowBytes)
        [Runtime.InteropServices.Marshal]::Copy([IntPtr]::Add($currentData.Scan0, $y * $currentData.Stride), $currentBytes, $y * $rowBytes, $rowBytes)
    }

    $changed = 0
    $ignoredPixels = 0
    $total = $baseline.Width * $baseline.Height
    for ($pixel = 0; $pixel -lt $total; $pixel++) {
        $x = $pixel % $baseline.Width
        $y = [Math]::Floor($pixel / $baseline.Width)
        $offset = $pixel * 4
        $isIgnored = $false
        foreach ($region in $regions) {
            if ($x -ge $region.X -and $x -lt ($region.X + $region.Width) -and
                $y -ge $region.Y -and $y -lt ($region.Y + $region.Height)) { $isIgnored = $true; break }
        }
        if ($isIgnored) {
            $ignoredPixels++
            $diffBytes[$offset] = [byte]($currentBytes[$offset] / 3)
            $diffBytes[$offset + 1] = [byte]($currentBytes[$offset + 1] / 3)
            $diffBytes[$offset + 2] = [byte]($currentBytes[$offset + 2] / 3)
            $diffBytes[$offset + 3] = 255
            continue
        }
        $blueDelta = [Math]::Abs([int]$baselineBytes[$offset] - [int]$currentBytes[$offset])
        $greenDelta = [Math]::Abs([int]$baselineBytes[$offset + 1] - [int]$currentBytes[$offset + 1])
        $redDelta = [Math]::Abs([int]$baselineBytes[$offset + 2] - [int]$currentBytes[$offset + 2])
        if ([Math]::Max($redDelta, [Math]::Max($greenDelta, $blueDelta)) -gt $PixelThreshold) {
            $changed++
            $diffBytes[$offset] = 0
            $diffBytes[$offset + 1] = 0
            $diffBytes[$offset + 2] = 255
        } else {
            $diffBytes[$offset] = [byte]($currentBytes[$offset] / 3)
            $diffBytes[$offset + 1] = [byte]($currentBytes[$offset + 1] / 3)
            $diffBytes[$offset + 2] = [byte]($currentBytes[$offset + 2] / 3)
        }
        $diffBytes[$offset + 3] = 255
    }
    for ($y = 0; $y -lt $baseline.Height; $y++) {
        [Runtime.InteropServices.Marshal]::Copy($diffBytes, $y * $rowBytes, [IntPtr]::Add($diffData.Scan0, $y * $diffData.Stride), $rowBytes)
    }

    $baseline.UnlockBits($baselineData); $baselineData = $null
    $current.UnlockBits($currentData); $currentData = $null
    $diff.UnlockBits($diffData); $diffData = $null

    $comparedPixels = $total - $ignoredPixels
    $percent = if ($comparedPixels -gt 0) { [Math]::Round(($changed * 100.0) / $comparedPixels, 4) } else { 0 }
    $diffPath = Join-Path ([IO.Path]::GetFullPath($OutputDirectory)) 'visual-diff.png'
    $reportPath = Join-Path ([IO.Path]::GetFullPath($OutputDirectory)) 'visual-diff.json'
    $diff.Save($diffPath, [System.Drawing.Imaging.ImageFormat]::Png)
    $report = [ordered]@{
        Status = if ($percent -le $MaxChangedPixelPercent) { 'passed' } else { 'regression' }
        BaselinePath = [IO.Path]::GetFullPath($BaselinePath)
        CurrentPath = [IO.Path]::GetFullPath($CurrentPath)
        Width = $baseline.Width
        Height = $baseline.Height
        TotalPixels = $total
        ComparedPixels = $comparedPixels
        IgnoredPixels = $ignoredPixels
        IgnoreRegions = @($regions)
        ChangedPixels = $changed
        ChangedPixelPercent = $percent
        PixelThreshold = $PixelThreshold
        MaxChangedPixelPercent = $MaxChangedPixelPercent
        DiffImagePath = $diffPath
        ComparedAtUtc = (Get-Date).ToUniversalTime().ToString('o')
    }
    $report | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $reportPath -Encoding UTF8
    [pscustomobject]$report
    if ($FailOnRegression -and $percent -gt $MaxChangedPixelPercent) { exit 2 }
} finally {
    if ($baselineData -and $baseline) { $baseline.UnlockBits($baselineData) }
    if ($currentData -and $current) { $current.UnlockBits($currentData) }
    if ($diffData -and $diff) { $diff.UnlockBits($diffData) }
    if ($baseline) { $baseline.Dispose() }
    if ($current) { $current.Dispose() }
    if ($diff) { $diff.Dispose() }
}
