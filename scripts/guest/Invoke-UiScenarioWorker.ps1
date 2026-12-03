[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$ConfigPath
)

$ErrorActionPreference = 'Stop'
$config = Get-Content -LiteralPath $ConfigPath -Raw | ConvertFrom-Json
$resultPath = [string]$config.ResultPath
try {
    . (Join-Path $PSScriptRoot 'Invoke-UiScenario.ps1')
    $screenshotDirectory = [string]$config.ScreenshotDirectory
    function Save-WorkerScreenshot([string]$Name) {
        $bitmap = $null
        $graphics = $null
        try {
            Add-Type -AssemblyName System.Windows.Forms
            Add-Type -AssemblyName System.Drawing
            $bounds = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
            $bitmap = New-Object System.Drawing.Bitmap($bounds.Width, $bounds.Height)
            $graphics = [System.Drawing.Graphics]::FromImage($bitmap)
            $graphics.CopyFromScreen($bounds.Location, [System.Drawing.Point]::Empty, $bounds.Size)
            $file = Join-Path $screenshotDirectory ($Name + '.png')
            $bitmap.Save($file, [System.Drawing.Imaging.ImageFormat]::Png)
            return $file
        } finally {
            if ($graphics) { $graphics.Dispose() }
            if ($bitmap) { $bitmap.Dispose() }
        }
    }

    $deadline = [datetime]::Parse(
        [string]$config.DeadlineUtc,
        [Globalization.CultureInfo]::InvariantCulture,
        [Globalization.DateTimeStyles]::RoundtripKind
    ).ToLocalTime()
    $result = Invoke-UiScenario -ScenarioPath ([string]$config.ScenarioPath) -Deadline $deadline -ScreenshotAction {
        param($name)
        Save-WorkerScreenshot $name
    }
    $result | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $resultPath -Encoding UTF8
    if ($result.Status -eq 'timeout') { exit 124 }
    if ($result.Status -ne 'passed') { exit 2 }
    exit 0
} catch {
    [pscustomobject]@{
        Status = 'failed'
        Total = 0
        Passed = 0
        Failed = 1
        Steps = @([pscustomobject]@{
            Step = 0
            Action = 'worker'
            Target = $null
            AutomationId = $null
            Status = 'failed'
            DurationMs = 0
            Error = $_.Exception.Message
        })
    } | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $resultPath -Encoding UTF8
    exit 2
}
