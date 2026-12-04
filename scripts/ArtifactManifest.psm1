function Get-ArtifactFileHash {
    param([Parameter(Mandatory = $true)][string]$Path)

    $stream = [System.IO.File]::OpenRead($Path)
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        return ([BitConverter]::ToString($sha.ComputeHash($stream))).Replace('-', '').ToLowerInvariant()
    } finally {
        $sha.Dispose()
        $stream.Dispose()
    }
}

function Test-ArtifactPathExcluded {
    param([Parameter(Mandatory = $true)]$Item)

    $name = [string]$Item.Name
    $lower = $name.ToLowerInvariant()
    if ($Item.PSIsContainer) {
        return $lower -in @(
            '.git', '.svn', '.hg', '.ssh', '.aws', '.azure', '.gnupg',
            '.kube', '.docker', '.npm', '.config', 'node_modules'
        )
    }

    if ($lower -in @(
        '.env', '.npmrc', '.pypirc', 'credentials', 'credentials.json',
        'secrets.json', 'token.json', 'id_rsa', 'id_dsa', 'id_ecdsa',
        'id_ed25519', 'known_hosts'
    )) { return $true }

    if ($lower -match '^\.env\.' -and $lower -ne '.env.example') { return $true }
    if ($lower -match '(secret|credential|token|api[_-]?key|service-account).*\.(json|ya?ml|toml|txt)
    param([Parameter(Mandatory = $true)][string]$Root)

    $rootItem = Get-Item -LiteralPath $Root -Force -ErrorAction Stop
    if (-not $rootItem.PSIsContainer) { throw "Artifact manifest root is not a directory: $Root" }
    if ($rootItem.Attributes -band [IO.FileAttributes]::ReparsePoint) {
        throw "Artifact manifest root cannot be a reparse point: $Root"
    }

    $rootPath = $rootItem.FullName.TrimEnd([IO.Path]::DirectorySeparatorChar, [IO.Path]::AltDirectorySeparatorChar)
    $separator = [IO.Path]::DirectorySeparatorChar
    $stack = New-Object 'System.Collections.Generic.Stack[string]'
    $stack.Push($rootPath)
    $files = New-Object 'System.Collections.Generic.List[object]'

    while ($stack.Count -gt 0) {
        $directory = $stack.Pop()
        foreach ($item in Get-ChildItem -LiteralPath $directory -Force -ErrorAction Stop) {
            if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) {
                throw "Reparse points are not allowed in staged application content: $($item.FullName)"
            }
            if (Test-ArtifactPathExcluded -Item $item) { continue }
            $fullPath = [IO.Path]::GetFullPath($item.FullName)
            if (-not $fullPath.StartsWith($rootPath + $separator, [StringComparison]::OrdinalIgnoreCase)) {
                throw "Application file escaped its staging root: $fullPath"
            }
            if ($item.PSIsContainer) {
                $stack.Push($fullPath)
                continue
            }
            $relativePath = $fullPath.Substring($rootPath.Length + 1).Replace('\', '/')
            $files.Add([pscustomobject]@{
                Path = $relativePath
                Length = [long]$item.Length
                Sha256 = Get-ArtifactFileHash -Path $fullPath
            })
        }
    }

    if ($files.Count -eq 0) { throw "No application files were staged under: $rootPath" }
    $orderedFiles = @($files | Sort-Object -Property Path)
    return [pscustomobject]@{
        SchemaVersion = 1
        FileCount = $orderedFiles.Count
        TotalBytes = [long](($orderedFiles | Measure-Object -Property Length -Sum).Sum)
        Files = $orderedFiles
    }
}

function Test-ArtifactManifest {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Root,
        [Parameter(Mandatory = $true)]$Manifest
    )

    if ([int]$Manifest.SchemaVersion -ne 1) { throw "Unsupported artifact manifest schema: $($Manifest.SchemaVersion)" }
    if (-not $Manifest.Files -or @($Manifest.Files).Count -lt 1) { throw 'Artifact manifest must contain at least one file.' }
    if ([int]$Manifest.FileCount -ne @($Manifest.Files).Count) { throw 'Artifact manifest file count does not match its entries.' }

    $seen = @{}
    foreach ($entry in @($Manifest.Files)) {
        $relative = [string]$entry.Path
        if (-not $relative -or $relative.StartsWith('/') -or $relative.Contains('\') -or
            $relative -match '(^|/)\.\.?(/|$)' -or $relative -match '^[A-Za-z]:' -or
            $relative.Contains(':') -or $relative -match '[*?"<>|]') {
            throw "Unsafe relative path in artifact manifest: $relative"
        }
        if ($seen.ContainsKey($relative)) { throw "Duplicate path in artifact manifest: $relative" }
        $seen[$relative] = $true
        if ([long]$entry.Length -lt 0 -or [string]$entry.Sha256 -notmatch '^[a-fA-F0-9]{64}$') {
            throw "Invalid size or SHA-256 value for artifact: $relative"
        }
    }

    $actual = New-ArtifactManifest -Root $Root
    if ($actual.FileCount -ne $Manifest.FileCount) {
        throw "Artifact manifest file count mismatch: expected $($Manifest.FileCount), found $($actual.FileCount)."
    }
    if ([long]$actual.TotalBytes -ne [long]$Manifest.TotalBytes) {
        throw "Artifact manifest total size mismatch: expected $($Manifest.TotalBytes), found $($actual.TotalBytes)."
    }

    $actualByPath = @{}
    foreach ($entry in @($actual.Files)) { $actualByPath[[string]$entry.Path] = $entry }
    foreach ($expected in @($Manifest.Files)) {
        $found = $actualByPath[[string]$expected.Path]
        if (-not $found) { throw "Staged application file is missing: $($expected.Path)" }
        if ([long]$found.Length -ne [long]$expected.Length) {
            throw "Staged application file size mismatch: $($expected.Path)"
        }
        if (-not [string]::Equals([string]$found.Sha256, [string]$expected.Sha256, [StringComparison]::OrdinalIgnoreCase)) {
            throw "Staged application file SHA-256 mismatch: $($expected.Path)"
        }
    }
    return $true
}

Export-ModuleMember -Function New-ArtifactManifest, Test-ArtifactManifest) { return $true }
    if ([IO.Path]::GetExtension($lower) -in @('.pem', '.key', '.pfx', '.p12', '.kdbx', '.jks', '.keystore')) { return $true }
    return $false
}

function New-ArtifactManifest {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$Root)

    $rootItem = Get-Item -LiteralPath $Root -Force -ErrorAction Stop
    if (-not $rootItem.PSIsContainer) { throw "Artifact manifest root is not a directory: $Root" }
    if ($rootItem.Attributes -band [IO.FileAttributes]::ReparsePoint) {
        throw "Artifact manifest root cannot be a reparse point: $Root"
    }

    $rootPath = $rootItem.FullName.TrimEnd([IO.Path]::DirectorySeparatorChar, [IO.Path]::AltDirectorySeparatorChar)
    $separator = [IO.Path]::DirectorySeparatorChar
    $stack = New-Object 'System.Collections.Generic.Stack[string]'
    $stack.Push($rootPath)
    $files = New-Object 'System.Collections.Generic.List[object]'

    while ($stack.Count -gt 0) {
        $directory = $stack.Pop()
        foreach ($item in Get-ChildItem -LiteralPath $directory -Force -ErrorAction Stop) {
            if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) {
                throw "Reparse points are not allowed in staged application content: $($item.FullName)"
            }
            $fullPath = [IO.Path]::GetFullPath($item.FullName)
            if (-not $fullPath.StartsWith($rootPath + $separator, [StringComparison]::OrdinalIgnoreCase)) {
                throw "Application file escaped its staging root: $fullPath"
            }
            if ($item.PSIsContainer) {
                $stack.Push($fullPath)
                continue
            }
            $relativePath = $fullPath.Substring($rootPath.Length + 1).Replace('\', '/')
            $files.Add([pscustomobject]@{
                Path = $relativePath
                Length = [long]$item.Length
                Sha256 = Get-ArtifactFileHash -Path $fullPath
            })
        }
    }

    if ($files.Count -eq 0) { throw "No application files were staged under: $rootPath" }
    $orderedFiles = @($files | Sort-Object -Property Path)
    return [pscustomobject]@{
        SchemaVersion = 1
        FileCount = $orderedFiles.Count
        TotalBytes = [long](($orderedFiles | Measure-Object -Property Length -Sum).Sum)
        Files = $orderedFiles
    }
}

function Test-ArtifactManifest {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Root,
        [Parameter(Mandatory = $true)]$Manifest
    )

    if ([int]$Manifest.SchemaVersion -ne 1) { throw "Unsupported artifact manifest schema: $($Manifest.SchemaVersion)" }
    if (-not $Manifest.Files -or @($Manifest.Files).Count -lt 1) { throw 'Artifact manifest must contain at least one file.' }
    if ([int]$Manifest.FileCount -ne @($Manifest.Files).Count) { throw 'Artifact manifest file count does not match its entries.' }

    $seen = @{}
    foreach ($entry in @($Manifest.Files)) {
        $relative = [string]$entry.Path
        if (-not $relative -or $relative.StartsWith('/') -or $relative.Contains('\') -or
            $relative -match '(^|/)\.\.?(/|$)' -or $relative -match '^[A-Za-z]:' -or
            $relative.Contains(':') -or $relative -match '[*?"<>|]') {
            throw "Unsafe relative path in artifact manifest: $relative"
        }
        if ($seen.ContainsKey($relative)) { throw "Duplicate path in artifact manifest: $relative" }
        $seen[$relative] = $true
        if ([long]$entry.Length -lt 0 -or [string]$entry.Sha256 -notmatch '^[a-fA-F0-9]{64}$') {
            throw "Invalid size or SHA-256 value for artifact: $relative"
        }
    }

    $actual = New-ArtifactManifest -Root $Root
    if ($actual.FileCount -ne $Manifest.FileCount) {
        throw "Artifact manifest file count mismatch: expected $($Manifest.FileCount), found $($actual.FileCount)."
    }
    if ([long]$actual.TotalBytes -ne [long]$Manifest.TotalBytes) {
        throw "Artifact manifest total size mismatch: expected $($Manifest.TotalBytes), found $($actual.TotalBytes)."
    }

    $actualByPath = @{}
    foreach ($entry in @($actual.Files)) { $actualByPath[[string]$entry.Path] = $entry }
    foreach ($expected in @($Manifest.Files)) {
        $found = $actualByPath[[string]$expected.Path]
        if (-not $found) { throw "Staged application file is missing: $($expected.Path)" }
        if ([long]$found.Length -ne [long]$expected.Length) {
            throw "Staged application file size mismatch: $($expected.Path)"
        }
        if (-not [string]::Equals([string]$found.Sha256, [string]$expected.Sha256, [StringComparison]::OrdinalIgnoreCase)) {
            throw "Staged application file SHA-256 mismatch: $($expected.Path)"
        }
    }
    return $true
}

Export-ModuleMember -Function New-ArtifactManifest, Test-ArtifactManifest) { return $true }
    if ([IO.Path]::GetExtension($lower) -in @('.pem', '.key', '.pfx', '.p12', '.kdbx', '.jks', '.keystore')) { return $true }
    return $false
}

function New-ArtifactManifest {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$Root)

    $rootItem = Get-Item -LiteralPath $Root -Force -ErrorAction Stop
    if (-not $rootItem.PSIsContainer) { throw "Artifact manifest root is not a directory: $Root" }
    if ($rootItem.Attributes -band [IO.FileAttributes]::ReparsePoint) {
        throw "Artifact manifest root cannot be a reparse point: $Root"
    }

    $rootPath = $rootItem.FullName.TrimEnd([IO.Path]::DirectorySeparatorChar, [IO.Path]::AltDirectorySeparatorChar)
    $separator = [IO.Path]::DirectorySeparatorChar
    $stack = New-Object 'System.Collections.Generic.Stack[string]'
    $stack.Push($rootPath)
    $files = New-Object 'System.Collections.Generic.List[object]'

    while ($stack.Count -gt 0) {
        $directory = $stack.Pop()
        foreach ($item in Get-ChildItem -LiteralPath $directory -Force -ErrorAction Stop) {
            if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) {
                throw "Reparse points are not allowed in staged application content: $($item.FullName)"
            }
            if (Test-ArtifactPathExcluded -Item $item) { continue }
            $fullPath = [IO.Path]::GetFullPath($item.FullName)
            if (-not $fullPath.StartsWith($rootPath + $separator, [StringComparison]::OrdinalIgnoreCase)) {
                throw "Application file escaped its staging root: $fullPath"
            }
            if ($item.PSIsContainer) {
                $stack.Push($fullPath)
                continue
            }
            $relativePath = $fullPath.Substring($rootPath.Length + 1).Replace('\', '/')
            $files.Add([pscustomobject]@{
                Path = $relativePath
                Length = [long]$item.Length
                Sha256 = Get-ArtifactFileHash -Path $fullPath
            })
        }
    }

    if ($files.Count -eq 0) { throw "No application files were staged under: $rootPath" }
    $orderedFiles = @($files | Sort-Object -Property Path)
    return [pscustomobject]@{
        SchemaVersion = 1
        FileCount = $orderedFiles.Count
        TotalBytes = [long](($orderedFiles | Measure-Object -Property Length -Sum).Sum)
        Files = $orderedFiles
    }
}

function Test-ArtifactManifest {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Root,
        [Parameter(Mandatory = $true)]$Manifest
    )

    if ([int]$Manifest.SchemaVersion -ne 1) { throw "Unsupported artifact manifest schema: $($Manifest.SchemaVersion)" }
    if (-not $Manifest.Files -or @($Manifest.Files).Count -lt 1) { throw 'Artifact manifest must contain at least one file.' }
    if ([int]$Manifest.FileCount -ne @($Manifest.Files).Count) { throw 'Artifact manifest file count does not match its entries.' }

    $seen = @{}
    foreach ($entry in @($Manifest.Files)) {
        $relative = [string]$entry.Path
        if (-not $relative -or $relative.StartsWith('/') -or $relative.Contains('\') -or
            $relative -match '(^|/)\.\.?(/|$)' -or $relative -match '^[A-Za-z]:' -or
            $relative.Contains(':') -or $relative -match '[*?"<>|]') {
            throw "Unsafe relative path in artifact manifest: $relative"
        }
        if ($seen.ContainsKey($relative)) { throw "Duplicate path in artifact manifest: $relative" }
        $seen[$relative] = $true
        if ([long]$entry.Length -lt 0 -or [string]$entry.Sha256 -notmatch '^[a-fA-F0-9]{64}$') {
            throw "Invalid size or SHA-256 value for artifact: $relative"
        }
    }

    $actual = New-ArtifactManifest -Root $Root
    if ($actual.FileCount -ne $Manifest.FileCount) {
        throw "Artifact manifest file count mismatch: expected $($Manifest.FileCount), found $($actual.FileCount)."
    }
    if ([long]$actual.TotalBytes -ne [long]$Manifest.TotalBytes) {
        throw "Artifact manifest total size mismatch: expected $($Manifest.TotalBytes), found $($actual.TotalBytes)."
    }

    $actualByPath = @{}
    foreach ($entry in @($actual.Files)) { $actualByPath[[string]$entry.Path] = $entry }
    foreach ($expected in @($Manifest.Files)) {
        $found = $actualByPath[[string]$expected.Path]
        if (-not $found) { throw "Staged application file is missing: $($expected.Path)" }
        if ([long]$found.Length -ne [long]$expected.Length) {
            throw "Staged application file size mismatch: $($expected.Path)"
        }
        if (-not [string]::Equals([string]$found.Sha256, [string]$expected.Sha256, [StringComparison]::OrdinalIgnoreCase)) {
            throw "Staged application file SHA-256 mismatch: $($expected.Path)"
        }
    }
    return $true
}

Export-ModuleMember -Function New-ArtifactManifest, Test-ArtifactManifest) { return $true }
    if ([IO.Path]::GetExtension($lower) -in @('.pem', '.key', '.pfx', '.p12', '.kdbx', '.jks', '.keystore')) { return $true }
    return $false
}

function New-ArtifactManifest {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$Root)

    $rootItem = Get-Item -LiteralPath $Root -Force -ErrorAction Stop
    if (-not $rootItem.PSIsContainer) { throw "Artifact manifest root is not a directory: $Root" }
    if ($rootItem.Attributes -band [IO.FileAttributes]::ReparsePoint) {
        throw "Artifact manifest root cannot be a reparse point: $Root"
    }

    $rootPath = $rootItem.FullName.TrimEnd([IO.Path]::DirectorySeparatorChar, [IO.Path]::AltDirectorySeparatorChar)
    $separator = [IO.Path]::DirectorySeparatorChar
    $stack = New-Object 'System.Collections.Generic.Stack[string]'
    $stack.Push($rootPath)
    $files = New-Object 'System.Collections.Generic.List[object]'

    while ($stack.Count -gt 0) {
        $directory = $stack.Pop()
        foreach ($item in Get-ChildItem -LiteralPath $directory -Force -ErrorAction Stop) {
            if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) {
                throw "Reparse points are not allowed in staged application content: $($item.FullName)"
            }
            $fullPath = [IO.Path]::GetFullPath($item.FullName)
            if (-not $fullPath.StartsWith($rootPath + $separator, [StringComparison]::OrdinalIgnoreCase)) {
                throw "Application file escaped its staging root: $fullPath"
            }
            if ($item.PSIsContainer) {
                $stack.Push($fullPath)
                continue
            }
            $relativePath = $fullPath.Substring($rootPath.Length + 1).Replace('\', '/')
            $files.Add([pscustomobject]@{
                Path = $relativePath
                Length = [long]$item.Length
                Sha256 = Get-ArtifactFileHash -Path $fullPath
            })
        }
    }

    if ($files.Count -eq 0) { throw "No application files were staged under: $rootPath" }
    $orderedFiles = @($files | Sort-Object -Property Path)
    return [pscustomobject]@{
        SchemaVersion = 1
        FileCount = $orderedFiles.Count
        TotalBytes = [long](($orderedFiles | Measure-Object -Property Length -Sum).Sum)
        Files = $orderedFiles
    }
}

function Test-ArtifactManifest {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Root,
        [Parameter(Mandatory = $true)]$Manifest
    )

    if ([int]$Manifest.SchemaVersion -ne 1) { throw "Unsupported artifact manifest schema: $($Manifest.SchemaVersion)" }
    if (-not $Manifest.Files -or @($Manifest.Files).Count -lt 1) { throw 'Artifact manifest must contain at least one file.' }
    if ([int]$Manifest.FileCount -ne @($Manifest.Files).Count) { throw 'Artifact manifest file count does not match its entries.' }

    $seen = @{}
    foreach ($entry in @($Manifest.Files)) {
        $relative = [string]$entry.Path
        if (-not $relative -or $relative.StartsWith('/') -or $relative.Contains('\') -or
            $relative -match '(^|/)\.\.?(/|$)' -or $relative -match '^[A-Za-z]:' -or
            $relative.Contains(':') -or $relative -match '[*?"<>|]') {
            throw "Unsafe relative path in artifact manifest: $relative"
        }
        if ($seen.ContainsKey($relative)) { throw "Duplicate path in artifact manifest: $relative" }
        $seen[$relative] = $true
        if ([long]$entry.Length -lt 0 -or [string]$entry.Sha256 -notmatch '^[a-fA-F0-9]{64}$') {
            throw "Invalid size or SHA-256 value for artifact: $relative"
        }
    }

    $actual = New-ArtifactManifest -Root $Root
    if ($actual.FileCount -ne $Manifest.FileCount) {
        throw "Artifact manifest file count mismatch: expected $($Manifest.FileCount), found $($actual.FileCount)."
    }
    if ([long]$actual.TotalBytes -ne [long]$Manifest.TotalBytes) {
        throw "Artifact manifest total size mismatch: expected $($Manifest.TotalBytes), found $($actual.TotalBytes)."
    }

    $actualByPath = @{}
    foreach ($entry in @($actual.Files)) { $actualByPath[[string]$entry.Path] = $entry }
    foreach ($expected in @($Manifest.Files)) {
        $found = $actualByPath[[string]$expected.Path]
        if (-not $found) { throw "Staged application file is missing: $($expected.Path)" }
        if ([long]$found.Length -ne [long]$expected.Length) {
            throw "Staged application file size mismatch: $($expected.Path)"
        }
        if (-not [string]::Equals([string]$found.Sha256, [string]$expected.Sha256, [StringComparison]::OrdinalIgnoreCase)) {
            throw "Staged application file SHA-256 mismatch: $($expected.Path)"
        }
    }
    return $true
}

Export-ModuleMember -Function New-ArtifactManifest, Test-ArtifactManifest