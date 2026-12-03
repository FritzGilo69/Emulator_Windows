[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$SourcePath,
    [Parameter(Mandatory = $true)][ValidatePattern('^[A-Za-z0-9][A-Za-z0-9._-]{0,79}$')][string]$BaselineName,
    [string]$AppVersion = 'unspecified',
    [string]$Theme = 'unspecified',
    [ValidateRange(1,1000)][int]$Dpi = 96,
    [string]$Description = '',
    [string]$BaselineDirectory = (Join-Path (Get-Location) 'baselines'),
    [switch]$Overwrite
)

$ErrorActionPreference = 'Stop'
if (-not (Test-Path -LiteralPath $SourcePath -PathType Leaf)) {
    throw "Source screenshot does not exist: $SourcePath"
}
if ([IO.Path]::GetExtension($SourcePath) -ne '.png') {
    throw 'Screenshot baselines must be PNG files.'
}

Add-Type -AssemblyName System.Drawing
$image = [System.Drawing.Image]::FromFile((Resolve-Path -LiteralPath $SourcePath).Path)
try {
    if ($image.Width -le 0 -or $image.Height -le 0) { throw 'Screenshot has invalid dimensions.' }
    $width = $image.Width
    $height = $image.Height
    $actualDpiX = [Math]::Round([double]$image.HorizontalResolution, 2)
    $actualDpiY = [Math]::Round([double]$image.VerticalResolution, 2)
} finally {
    $image.Dispose()
}

$directory = [IO.Path]::GetFullPath($BaselineDirectory)
New-Item -ItemType Directory -Path $directory -Force | Out-Null
$pngPath = Join-Path $directory ($BaselineName + '.png')
$metadataPath = Join-Path $directory ($BaselineName + '.json')
if ((Test-Path -LiteralPath $pngPath) -and -not $Overwrite) {
    throw "Baseline '$BaselineName' already exists. Use -Overwrite to explicitly replace it."
}
if ((Test-Path -LiteralPath $metadataPath) -and -not $Overwrite) {
    throw "Baseline metadata '$BaselineName' already exists. Use -Overwrite to explicitly replace it."
}

$tempPng = Join-Path $directory ('.' + $BaselineName + '.' + [guid]::NewGuid().ToString('N') + '.tmp.png')
$tempJson = Join-Path $directory ('.' + $BaselineName + '.' + [guid]::NewGuid().ToString('N') + '.tmp.json')
try {
    Copy-Item -LiteralPath $SourcePath -Destination $tempPng
    $hash = (Get-FileHash -LiteralPath $tempPng -Algorithm SHA256).Hash
    $metadata = [ordered]@{
        SchemaVersion = 1
        BaselineName = $BaselineName
        ImageFile = ($BaselineName + '.png')
        Sha256 = $hash
        Width = $width
        Height = $height
        Dpi = $Dpi
        ImageDpiX = $actualDpiX
        ImageDpiY = $actualDpiY
        AppVersion = $AppVersion
        Theme = $Theme
        Description = $Description
        CreatedAtUtc = (Get-Date).ToUniversalTime().ToString('o')
    }
    $metadata | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $tempJson -Encoding UTF8
    Move-Item -LiteralPath $tempPng -Destination $pngPath -Force
    Move-Item -LiteralPath $tempJson -Destination $metadataPath -Force
    [pscustomobject]@{
        BaselineName = $BaselineName
        ImagePath = $pngPath
        MetadataPath = $metadataPath
        Sha256 = $hash
        Width = $width
        Height = $height
        Dpi = $Dpi
        AppVersion = $AppVersion
        Theme = $Theme
    }
} finally {
    Remove-Item -LiteralPath $tempPng, $tempJson -Force -ErrorAction SilentlyContinue
}
