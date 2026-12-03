[CmdletBinding()]
param([Parameter(Mandatory = $true)][string]$ConfigPath)

$ErrorActionPreference = 'Stop'
$config = Get-Content -LiteralPath $ConfigPath -Raw | ConvertFrom-Json
$resultPath = [string]$config.ResultPath
try {
    $kind = [string]$config.Kind
    $name = [string]$config.Name
    if ($kind -eq 'snapshot') {
        Add-Type -AssemblyName UIAutomationClient
        Add-Type -AssemblyName UIAutomationTypes
        $root = [System.Windows.Automation.AutomationElement]::RootElement
        $windows = $root.FindAll(
            [System.Windows.Automation.TreeScope]::Children,
            [System.Windows.Automation.Condition]::TrueCondition
        )
        $snapshot = @()
        foreach ($window in $windows) {
            try {
                $current = $window.Current
                $record = [ordered]@{
                    Name = $current.Name
                    ProcessId = $current.ProcessId
                    ControlType = $current.ControlType.ProgrammaticName
                    AutomationId = $current.AutomationId
                    ClassName = $current.ClassName
                    Children = @()
                }
                $controls = $window.FindAll(
                    [System.Windows.Automation.TreeScope]::Descendants,
                    [System.Windows.Automation.Condition]::TrueCondition
                )
                $limit = [Math]::Min($controls.Count, 500)
                for ($i = 0; $i -lt $limit; $i++) {
                    try {
                        $control = $controls.Item($i).Current
                        $rect = $control.BoundingRectangle
                        $record.Children += [pscustomobject]@{
                            Name = $control.Name
                            ProcessId = $control.ProcessId
                            ControlType = $control.ControlType.ProgrammaticName
                            AutomationId = $control.AutomationId
                            ClassName = $control.ClassName
                            IsEnabled = $control.IsEnabled
                            IsOffscreen = $control.IsOffscreen
                            Bounds = @{ X = $rect.X; Y = $rect.Y; Width = $rect.Width; Height = $rect.Height }
                        }
                    } catch {}
                }
                $snapshot += [pscustomobject]$record
            } catch {}
        }
        $path = Join-Path ([string]$config.OutputDirectory) ($name + '.json')
        $snapshot | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $path -Encoding UTF8
    } elseif ($kind -eq 'screenshot') {
        Add-Type -AssemblyName System.Windows.Forms
        Add-Type -AssemblyName System.Drawing
        $bounds = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
        $bitmap = $null
        $graphics = $null
        try {
            $bitmap = New-Object System.Drawing.Bitmap($bounds.Width, $bounds.Height)
            $graphics = [System.Drawing.Graphics]::FromImage($bitmap)
            $graphics.CopyFromScreen($bounds.Location, [System.Drawing.Point]::Empty, $bounds.Size)
            $path = Join-Path ([string]$config.ScreenshotDirectory) ($name + '.png')
            $bitmap.Save($path, [System.Drawing.Imaging.ImageFormat]::Png)
        } finally {
            if ($graphics) { $graphics.Dispose() }
            if ($bitmap) { $bitmap.Dispose() }
        }
    } else {
        throw "Unsupported desktop capture kind '$kind'."
    }
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw 'Capture artifact was not created.' }
    [pscustomobject]@{ Status = 'completed'; Kind = $kind; Path = $path } |
        ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $resultPath -Encoding UTF8
    exit 0
} catch {
    [pscustomobject]@{ Status = 'failed'; Kind = [string]$config.Kind; Path = $null; Error = $_.Exception.Message } |
        ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $resultPath -Encoding UTF8
    exit 2
}
