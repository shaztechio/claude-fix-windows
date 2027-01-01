# Copyright (c) 2026 Shazron Abdullah (shaztechio)
# SPDX-License-Identifier: MIT

<#
.SYNOPSIS
    Profile ZIP export and import operations for claude-fix-windows.
#>

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

foreach ($siblingModule in @('Config', 'ClaudeDiscovery', 'Profiles', 'Shims')) {
    if (-not (Get-Module -Name $siblingModule)) {
        Import-Module (Join-Path $PSScriptRoot ($siblingModule + '.psm1')) -Global
    }
}

$script:ArchiveFormatId = 'claude-fix-profile-archive'
$script:ArchiveSchemaVersion = 1
$script:ArchiveManifestName = 'claude-fix-export.json'
$script:MaxExplorerZipEntryLength = 240
$script:LongPathArchivePrefix = '_long-paths/'
$script:MaxArchiveManifestBytes = 10MB
$script:MaxArchiveIconBytes = 5MB
$script:MaxArchiveEntryCount = 50000
$script:MaxArchiveExtractedBytes = 8GB
$script:AlwaysSkipFileNames = @(
    'lockfile',
    'SingletonLock',
    'SingletonCookie',
    'SingletonSocket'
)
$script:DefaultExcludedCacheDirs = @(
    'Cache',
    'Cache_Data',
    'Code Cache',
    'GPUCache',
    'DawnCache',
    'DawnGraphiteCache',
    'DawnWebGPUCache',
    'GraphiteDawnCache',
    'GrShaderCache',
    'ShaderCache',
    'Crashpad',
    'CacheStorage',
    'ScriptCache',
    'blob_storage',
    'logs',
    'vm_bundles',
    'claude-code',
    'claude-code-vm'
)
$script:ProfileStateMarkers = @(
    'Local State',
    'Preferences',
    'config.json',
    'claude_desktop_config.json'
)

function Initialize-ZipCompressionAssembly {
    Add-Type -AssemblyName System.IO.Compression -ErrorAction Stop
    Add-Type -AssemblyName System.IO.Compression.FileSystem -ErrorAction Stop
}

function ConvertTo-ExtendedWindowsPath {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path
    )
    if ($Path.StartsWith('\\?\', [System.StringComparison]::Ordinal)) {
        return $Path
    }
    if ($Path.Length -lt 240) {
        return $Path
    }
    if ($Path.StartsWith('\\', [System.StringComparison]::Ordinal)) {
        return ('\\?\UNC\' + $Path.Substring(2))
    }
    return ('\\?\' + $Path)
}

function Get-ShortUtf8Hash {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Text
    )
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $bytes = $sha.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($Text))
        $sb = New-Object System.Text.StringBuilder
        for ($i = 0; $i -lt 4 -and $i -lt $bytes.Length; $i++) {
            $null = $sb.Append($bytes[$i].ToString('x2'))
        }
        return $sb.ToString()
    }
    finally {
        $sha.Dispose()
    }
}

function Remove-TempDirectoryTree {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [AllowNull()]
        [AllowEmptyString()]
        [string]$LiteralPath
    )
    if ([string]::IsNullOrWhiteSpace($LiteralPath)) {
        return
    }
    if (-not $PSCmdlet.ShouldProcess($LiteralPath, 'Remove temporary directory tree')) {
        return
    }
    try {
        $extPath = ConvertTo-ExtendedWindowsPath -Path $LiteralPath
        if ([System.IO.Directory]::Exists($extPath)) {
            [System.IO.Directory]::Delete($extPath, $true)
        }
    }
    catch {
        Remove-Item -LiteralPath $LiteralPath -Recurse -Force -ErrorAction SilentlyContinue
    }
}

function Copy-StreamBounded {
    param(
        [Parameter(Mandatory = $true)]
        [System.IO.Stream]$SourceStream,

        [Parameter(Mandatory = $true)]
        [System.IO.Stream]$DestinationStream,

        [Parameter(Mandatory = $true)]
        [int64]$MaxBytes,

        [int64]$AlreadyCopiedBytes = 0,

        [string]$ContextLabel = 'archive stream'
    )
    $buffer = New-Object byte[] 65536
    $copied = [int64]0
    while (($read = $SourceStream.Read($buffer, 0, $buffer.Length)) -gt 0) {
        $copied += $read
        if (($AlreadyCopiedBytes + $copied) -gt $MaxBytes) {
            throw ("{0} exceeds maximum allowed size ({1} bytes) (SEC-15)." -f $ContextLabel, $MaxBytes)
        }
        $DestinationStream.Write($buffer, 0, $read)
    }
    return $copied
}


function Test-ArchiveSafeEntryPath {
    param(
        [AllowNull()]
        [AllowEmptyString()]
        [string]$EntryFullName
    )
    if ([string]::IsNullOrWhiteSpace($EntryFullName)) {
        return $false
    }
    if ($EntryFullName.StartsWith('/') -or $EntryFullName.StartsWith('\')) {
        return $false
    }
    if ($EntryFullName -match '^[A-Za-z]:') {
        return $false
    }
    foreach ($ch in $EntryFullName.ToCharArray()) {
        $code = [int]$ch
        if ($code -le 0x1F -or $code -eq 0x7F) {
            return $false
        }
    }

    $normalized = $EntryFullName.Replace('\', '/')
    $trimmed = $normalized.TrimEnd('/')
    if ([string]::IsNullOrWhiteSpace($trimmed)) {
        return $false
    }

    $invalidSegmentChars = [char[]]@('<', '>', ':', '"', '|', '?', '*')
    $reservedDevicePattern = '^(?i)(CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])(\.|$)'
    $segments = @($trimmed -split '/')
    foreach ($seg in $segments) {
        if ([string]::IsNullOrWhiteSpace($seg)) {
            return $false
        }
        if ($seg -eq '.' -or $seg -eq '..') {
            return $false
        }
        if ($seg.IndexOfAny($invalidSegmentChars) -ge 0) {
            return $false
        }
        if ($seg.EndsWith(' ') -or $seg.EndsWith('.')) {
            return $false
        }
        $cleanSeg = $seg.TrimEnd('.', ' ')
        if ([string]::IsNullOrWhiteSpace($cleanSeg) -or $cleanSeg -eq '.' -or $cleanSeg -eq '..') {
            return $false
        }
        if ($seg -match $reservedDevicePattern) {
            return $false
        }
    }

    return $true
}

function Test-SafeDefaultTargetDir {
    param(
        [AllowNull()]
        [AllowEmptyString()]
        [string]$Path
    )
    if ([string]::IsNullOrWhiteSpace($Path)) {
        return $false
    }
    $trimmed = $Path.Trim()
    $isDriveRooted = ($trimmed -match '^[A-Za-z]:[\\/]')
    $isUncRooted = ($trimmed -match '^\\\\[^\\/]+[\\/][^\\/]+')
    if (-not $isDriveRooted -and -not $isUncRooted) {
        return $false
    }
    if ($trimmed -match '(^|[\\/])\.\.([\\/]|$)') {
        return $false
    }

    $full = $null
    $pathRoot = $null
    try {
        $full = [System.IO.Path]::GetFullPath($trimmed)
        $pathRoot = [System.IO.Path]::GetPathRoot($full)
    }
    catch {
        Write-Verbose ("Could not resolve default target path '{0}': {1}" -f $Path, $_.Exception.Message)
        return $false
    }
    if ([string]::IsNullOrWhiteSpace($full) -or [string]::IsNullOrWhiteSpace($pathRoot)) {
        return $false
    }

    $normFull = Format-NormalizedPath -Path $full
    $normRoot = Format-NormalizedPath -Path $pathRoot
    if ([string]::Equals($normFull, $normRoot, [System.StringComparison]::OrdinalIgnoreCase)) {
        return $false
    }

    $remainder = $normFull.Substring($normRoot.Length).Trim('\', '/')
    $segments = @($remainder -split '[\\/]' | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    if ($segments.Count -lt 2) {
        return $false
    }

    $protected = Get-ProtectedSystemDirectoryPath

    $normFullPrefix = $normFull + '\'
    foreach ($prot in $protected) {
        try {
            $normProt = Format-NormalizedPath -Path ([System.IO.Path]::GetFullPath($prot))
            if ([string]::Equals($normFull, $normProt, [System.StringComparison]::OrdinalIgnoreCase)) {
                return $false
            }
            if ($normProt.StartsWith($normFullPrefix, [System.StringComparison]::OrdinalIgnoreCase)) {
                return $false
            }
        }
        catch {
            Write-Verbose ("Skipping invalid protected path candidate '{0}': {1}" -f $prot, $_.Exception.Message)
        }
    }

    return $true
}

function Test-PathHasReparsePointAncestor {
    param(
        [Parameter(Mandatory = $true)]
        [string]$RootDir,

        [Parameter(Mandatory = $true)]
        [string]$TargetPath
    )
    $normRoot = Format-NormalizedPath -Path ([System.IO.Path]::GetFullPath($RootDir))
    $curr = Format-NormalizedPath -Path $TargetPath

    while ($true) {
        $extCurr = ConvertTo-ExtendedWindowsPath -Path $curr
        if ([System.IO.Directory]::Exists($extCurr) -or [System.IO.File]::Exists($extCurr)) {
            try {
                $attrs = [System.IO.File]::GetAttributes($extCurr)
                if (($attrs -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
                    return $true
                }
            }
            catch {
                Write-Verbose ("Could not read attributes for '{0}': {1}" -f $curr, $_.Exception.Message)
            }
        }
        if ([string]::Equals($curr, $normRoot, [System.StringComparison]::OrdinalIgnoreCase)) {
            break
        }
        $lastSlash = $curr.LastIndexOf('\')
        if ($lastSlash -le 2) {
            break
        }
        $parent = $curr.Substring(0, $lastSlash)
        if ([string]::IsNullOrWhiteSpace($parent) -or [string]::Equals($parent, $curr, [System.StringComparison]::OrdinalIgnoreCase)) {
            break
        }
        $curr = Format-NormalizedPath -Path $parent
    }

    return $false
}

function Clear-DirectoryContentsSafely {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)]
        [string]$LiteralPath
    )
    if (-not (Test-SafeDefaultTargetDir -Path $LiteralPath)) {
        throw ("Refusing to clear unsafe or protected directory: '{0}'" -f $LiteralPath)
    }

    $fullPath = Format-NormalizedPath -Path ([System.IO.Path]::GetFullPath($LiteralPath))
    if (-not (Test-Path -LiteralPath $fullPath -PathType Container)) {
        return $false
    }

    $rootItem = Get-Item -LiteralPath $fullPath -Force -ErrorAction Stop
    if (($rootItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
        throw ("Refusing to clear contents through a reparse point/junction: '{0}'" -f $fullPath)
    }

    if (-not $PSCmdlet.ShouldProcess($fullPath, 'Clear directory contents safely')) {
        return $false
    }

    # Detach nested directory junctions/reparse points first so Windows PowerShell 5.1 never traverses them.
    $stack = New-Object 'System.Collections.Generic.Stack[string]'
    $stack.Push($fullPath)
    while ($stack.Count -gt 0) {
        $curr = $stack.Pop()
        $currInfo = New-Object System.IO.DirectoryInfo((ConvertTo-ExtendedWindowsPath -Path $curr))
        $children = @($currInfo.GetDirectories())
        foreach ($child in $children) {
            $childPath = Join-Path $curr $child.Name
            if (($child.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
                [System.IO.Directory]::Delete((ConvertTo-ExtendedWindowsPath -Path $childPath), $false)
            }
            else {
                $stack.Push($childPath)
            }
        }
    }

    $rootDirInfo = New-Object System.IO.DirectoryInfo((ConvertTo-ExtendedWindowsPath -Path $fullPath))
    foreach ($entry in @($rootDirInfo.GetFileSystemInfos())) {
        $entryPath = Join-Path $fullPath $entry.Name
        $extEntryPath = ConvertTo-ExtendedWindowsPath -Path $entryPath
        if ($entry -is [System.IO.DirectoryInfo]) {
            [System.IO.Directory]::Delete($extEntryPath, $true)
        }
        else {
            [System.IO.File]::Delete($extEntryPath)
        }
    }
    return $true
}

function Add-DirectoryToZipArchive {
    param(
        [Parameter(Mandatory = $true)]
        [System.IO.Compression.ZipArchive]$ZipArchive,

        [Parameter(Mandatory = $true)]
        [string]$SourceDir,

        [Parameter(Mandatory = $true)]
        [string]$EntryPrefix,

        [switch]$IncludeCache,

        [string]$ExcludeSubPath = '',

        [AllowNull()]
        [System.Collections.Generic.List[object]]$LongPathMap = $null
    )
    $fullSrc = Format-NormalizedPath -Path ([System.IO.Path]::GetFullPath($SourceDir))
    if (-not (Test-Path -LiteralPath $fullSrc -PathType Container)) {
        throw ("Source directory does not exist: '{0}'" -f $fullSrc)
    }

    $normExcludeSub = ''
    if (-not [string]::IsNullOrWhiteSpace($ExcludeSubPath)) {
        $normExcludeSub = Format-NormalizedPath -Path ([System.IO.Path]::GetFullPath($ExcludeSubPath))
    }

    $cleanPrefix = $EntryPrefix.Replace('\', '/').Trim('/')
    $filesAdded = 0
    $skipped = New-Object 'System.Collections.Generic.List[string]'

    $dirQueue = New-Object 'System.Collections.Generic.Queue[string]'
    $dirQueue.Enqueue('')

    while ($dirQueue.Count -gt 0) {
        $relDir = $dirQueue.Dequeue()
        $currSrc = if ([string]::IsNullOrEmpty($relDir)) { $fullSrc } else { Join-Path $fullSrc $relDir }
        $entries = @()
        try {
            $dirInfo = New-Object System.IO.DirectoryInfo((ConvertTo-ExtendedWindowsPath -Path $currSrc))
            $entries = @($dirInfo.GetFileSystemInfos())
        }
        catch {
            Write-Warning ("Skipped unreadable directory '{0}': {1}" -f $relDir, $_.Exception.Message)
            continue
        }

        foreach ($entry in $entries) {
            $childRel = if ([string]::IsNullOrEmpty($relDir)) { $entry.Name } else { Join-Path $relDir $entry.Name }
            $childFull = Join-Path $currSrc $entry.Name

            if (($entry.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
                $skipped.Add($childRel) | Out-Null
                continue
            }

            if ($entry -is [System.IO.DirectoryInfo]) {
                $normChildFull = Format-NormalizedPath -Path $childFull
                if (-not [string]::IsNullOrEmpty($normExcludeSub) -and [string]::Equals($normChildFull, $normExcludeSub, [System.StringComparison]::OrdinalIgnoreCase)) {
                    continue
                }
                if (-not $IncludeCache -and ($script:DefaultExcludedCacheDirs -contains $entry.Name)) {
                    $skipped.Add($childRel + '/') | Out-Null
                    continue
                }
                $dirQueue.Enqueue($childRel)
            }
            else {
                if ($script:AlwaysSkipFileNames -contains $entry.Name) {
                    $skipped.Add($childRel) | Out-Null
                    continue
                }

                $entryRelSlash = $childRel.Replace('\', '/')
                $zipEntryName = if ([string]::IsNullOrEmpty($cleanPrefix)) { $entryRelSlash } else { $cleanPrefix + '/' + $entryRelSlash }
                $isLongPathMapped = $false
                $actualArchiveEntry = $zipEntryName

                if ($null -ne $LongPathMap -and $zipEntryName.Length -gt $script:MaxExplorerZipEntryLength) {
                    $hash8 = Get-ShortUtf8Hash -Text $zipEntryName
                    $idxText = ($LongPathMap.Count + 1).ToString('D4')
                    $actualArchiveEntry = '{0}{1}-{2}.dat' -f $script:LongPathArchivePrefix, $idxText, $hash8
                    $isLongPathMapped = $true
                }

                $srcStream = $null
                $dstStream = $null
                try {
                    $srcStream = [System.IO.File]::Open(
                        (ConvertTo-ExtendedWindowsPath -Path $childFull),
                        [System.IO.FileMode]::Open,
                        [System.IO.FileAccess]::Read,
                        [System.IO.FileShare]::ReadWrite
                    )
                    $zipEntry = $ZipArchive.CreateEntry($actualArchiveEntry, [System.IO.Compression.CompressionLevel]::Optimal)
                    $dstStream = $zipEntry.Open()
                    $srcStream.CopyTo($dstStream)
                    $filesAdded++

                    if ($isLongPathMapped) {
                        $LongPathMap.Add([ordered]@{
                            archiveEntry = $actualArchiveEntry
                            prefix       = $cleanPrefix
                            relativePath = $entryRelSlash
                        }) | Out-Null
                    }
                }
                catch {
                    Write-Warning ("Skipped locked or unreadable file '{0}': {1}" -f $childRel, $_.Exception.Message)
                    $skipped.Add($childRel) | Out-Null
                }
                finally {
                    if ($null -ne $dstStream) { $dstStream.Dispose() }
                    if ($null -ne $srcStream) { $srcStream.Dispose() }
                }
            }
        }
    }

    return [pscustomobject]@{
        FilesIncluded = $filesAdded
        Skipped       = @($skipped.ToArray())
    }
}

function Get-ClaudeFixArchiveInfo {
    param(
        [Parameter(Mandatory = $true)]
        [string]$ArchivePath
    )
    if ([string]::IsNullOrWhiteSpace($ArchivePath)) {
        throw 'Archive path cannot be empty.'
    }
    $fullArchive = Format-NormalizedPath -Path ([System.IO.Path]::GetFullPath($ArchivePath))
    if (-not (Test-Path -LiteralPath $fullArchive -PathType Leaf)) {
        throw ("Archive file does not exist: '{0}'" -f $fullArchive)
    }

    Initialize-ZipCompressionAssembly

    $zip = $null
    try {
        $zip = [System.IO.Compression.ZipFile]::OpenRead($fullArchive)

        $manifestEntry = $null
        $hasUserData = $false
        $hasLocalAppData = $false
        $hasIcon = $false
        $hasClaudeConfig = $false
        $fileEntryNames = New-Object 'System.Collections.Generic.List[string]'

        $entryCount = 0
        foreach ($entry in $zip.Entries) {
            $entryCount++
            if ($entryCount -gt $script:MaxArchiveEntryCount) {
                throw ("Archive exceeds maximum allowed entry count ({0}) (SEC-15)." -f $script:MaxArchiveEntryCount)
            }
            if (-not (Test-ArchiveSafeEntryPath -EntryFullName $entry.FullName)) {
                throw ("Archive contains an unsafe entry path: '{0}'" -f $entry.FullName)
            }
            $normName = $entry.FullName.Replace('\', '/')
            $isDirEntry = $normName.EndsWith('/') -and [string]::IsNullOrEmpty($entry.Name)
            if ($isDirEntry) {
                continue
            }

            $fileEntryNames.Add($normName) | Out-Null

            if ([string]::Equals($normName, $script:ArchiveManifestName, [System.StringComparison]::OrdinalIgnoreCase)) {
                $manifestEntry = $entry
            }
            elseif ($normName.StartsWith('user-data/', [System.StringComparison]::OrdinalIgnoreCase)) {
                $hasUserData = $true
            }
            elseif ($normName.StartsWith('local-appdata/', [System.StringComparison]::OrdinalIgnoreCase)) {
                $hasLocalAppData = $true
            }
            elseif ([string]::Equals($normName, 'icon.ico', [System.StringComparison]::OrdinalIgnoreCase)) {
                $hasIcon = $true
            }
            elseif ($normName.StartsWith('claude-config/', [System.StringComparison]::OrdinalIgnoreCase)) {
                $hasClaudeConfig = $true
            }
        }

        if ($null -ne $manifestEntry) {
            $manifestText = ''
            $manifestSrc = $manifestEntry.Open()
            $manifestMem = New-Object System.IO.MemoryStream
            try {
                $null = Copy-StreamBounded -SourceStream $manifestSrc -DestinationStream $manifestMem -MaxBytes $script:MaxArchiveManifestBytes -ContextLabel 'Archive manifest'
                $manifestText = [System.Text.Encoding]::UTF8.GetString($manifestMem.ToArray())
            }
            finally {
                $manifestMem.Dispose()
                $manifestSrc.Dispose()
            }
            $manifest = $manifestText | ConvertFrom-Json -ErrorAction Stop
            if ($null -eq $manifest -or -not $manifest.PSObject.Properties['format'] -or [string]$manifest.format -ne $script:ArchiveFormatId) {
                throw ("Unsupported archive manifest format in '{0}'." -f $fullArchive)
            }

            $manifestLongPaths = @()
            if ($manifest.PSObject.Properties['longPathEntries'] -and $null -ne $manifest.longPathEntries) {
                $manifestLongPaths = @($manifest.longPathEntries)
                foreach ($lp in $manifestLongPaths) {
                    if ($null -eq $lp) { continue }
                    $lpPrefix = if ($lp.PSObject.Properties['prefix']) { [string]$lp.prefix } else { '' }
                    if ([string]::Equals($lpPrefix, 'user-data', [System.StringComparison]::OrdinalIgnoreCase)) {
                        $hasUserData = $true
                    }
                    elseif ([string]::Equals($lpPrefix, 'local-appdata', [System.StringComparison]::OrdinalIgnoreCase)) {
                        $hasLocalAppData = $true
                    }
                    elseif ([string]::Equals($lpPrefix, 'claude-config', [System.StringComparison]::OrdinalIgnoreCase)) {
                        $hasClaudeConfig = $true
                    }
                }
            }

            return [pscustomobject]@{
                ArchivePath      = $fullArchive
                IsStructured     = $true
                Format           = 'claude-fix'
                Manifest         = $manifest
                HasUserData      = $hasUserData
                HasLocalAppData  = $hasLocalAppData
                HasIcon          = $hasIcon
                HasClaudeConfig  = $hasClaudeConfig
                LongPathEntries  = $manifestLongPaths
                RawStripPrefix   = ''
                HasProfileMarker = $hasUserData
                TotalFileEntries = $fileEntryNames.Count
            }
        }

        if ($fileEntryNames.Count -eq 0) {
            throw ("Archive '{0}' does not contain any files." -f $fullArchive)
        }

        # Detect whether a raw zip wraps all profile files in a single top-level directory.
        $hasRootMarker = $false
        $topFolders = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
        $allUnderFolder = $true

        foreach ($name in $fileEntryNames) {
            $slashIdx = $name.IndexOf('/')
            if ($slashIdx -lt 0) {
                $allUnderFolder = $false
                if ($script:ProfileStateMarkers -contains $name) {
                    $hasRootMarker = $true
                }
            }
            else {
                $null = $topFolders.Add($name.Substring(0, $slashIdx))
            }
        }

        $rawStripPrefix = ''
        $hasProfileMarker = $hasRootMarker
        if ($allUnderFolder -and $topFolders.Count -eq 1) {
            $singleTop = @($topFolders)[0]
            $prefix = $singleTop + '/'
            foreach ($name in $fileEntryNames) {
                $subName = $name.Substring($prefix.Length)
                if ($subName.IndexOf('/') -lt 0 -and ($script:ProfileStateMarkers -contains $subName)) {
                    $rawStripPrefix = $prefix
                    $hasProfileMarker = $true
                    break
                }
            }
        }

        return [pscustomobject]@{
            ArchivePath      = $fullArchive
            IsStructured     = $false
            Format           = 'raw-zip'
            Manifest         = $null
            HasUserData      = $true
            HasLocalAppData  = $false
            HasIcon          = $false
            HasClaudeConfig  = $false
            LongPathEntries  = @()
            RawStripPrefix   = $rawStripPrefix
            HasProfileMarker = $hasProfileMarker
            TotalFileEntries = $fileEntryNames.Count
        }
    }
    finally {
        if ($null -ne $zip) {
            $zip.Dispose()
        }
    }
}

function Expand-ZipPrefixToDirectory {
    param(
        [Parameter(Mandatory = $true)]
        [System.IO.Compression.ZipArchive]$ZipArchive,

        [AllowEmptyString()]
        [string]$EntryPrefix,

        [Parameter(Mandatory = $true)]
        [string]$DestinationDir,

        [AllowNull()]
        [object[]]$LongPathEntries = @(),

        [int64]$MaxTotalBytes = $script:MaxArchiveExtractedBytes,

        [int]$MaxEntries = $script:MaxArchiveEntryCount
    )
    $normDst = Format-NormalizedPath -Path ([System.IO.Path]::GetFullPath($DestinationDir))
    $null = [System.IO.Directory]::CreateDirectory((ConvertTo-ExtendedWindowsPath -Path $normDst))
    $normDstPrefix = $normDst + '\'

    $cleanPrefix = ''
    $prefixKey = ''
    if (-not [string]::IsNullOrEmpty($EntryPrefix)) {
        $prefixKey = $EntryPrefix.Replace('\', '/').Trim('/')
        $cleanPrefix = $prefixKey + '/'
    }

    $extracted = 0
    $totalExtractedBytes = [int64]0
    $skipped = New-Object 'System.Collections.Generic.List[string]'

    foreach ($entry in $ZipArchive.Entries) {
        if (-not (Test-ArchiveSafeEntryPath -EntryFullName $entry.FullName)) {
            throw ("Archive contains an unsafe entry path: '{0}'" -f $entry.FullName)
        }
        $normName = $entry.FullName.Replace('\', '/')
        $isDirEntry = $normName.EndsWith('/') -and [string]::IsNullOrEmpty($entry.Name)
        if ($isDirEntry) {
            continue
        }

        $relPath = $normName
        if (-not [string]::IsNullOrEmpty($cleanPrefix)) {
            if (-not $normName.StartsWith($cleanPrefix, [System.StringComparison]::OrdinalIgnoreCase)) {
                continue
            }
            $relPath = $normName.Substring($cleanPrefix.Length)
        }
        if ([string]::IsNullOrWhiteSpace($relPath)) {
            continue
        }

        $winRelPath = $relPath.Replace('/', '\')
        $leafIdx = $winRelPath.LastIndexOf('\')
        $leafName = if ($leafIdx -ge 0) { $winRelPath.Substring($leafIdx + 1) } else { $winRelPath }
        if ($script:AlwaysSkipFileNames -contains $leafName) {
            $skipped.Add($relPath) | Out-Null
            continue
        }

        if ($extracted -ge $MaxEntries) {
            throw ("Archive extraction exceeds maximum allowed file count ({0}) (SEC-15)." -f $MaxEntries)
        }

        # $relPath already passed Test-ArchiveSafeEntryPath (no '.', '..', ':', or leading slash)
        $destFile = $normDstPrefix + $winRelPath
        if (-not $destFile.StartsWith($normDstPrefix, [System.StringComparison]::OrdinalIgnoreCase)) {
            throw ("Archive entry escapes destination directory: '{0}'" -f $entry.FullName)
        }

        $parentIdx = $destFile.LastIndexOf('\')
        $parentDir = $destFile.Substring(0, $parentIdx)
        if (Test-PathHasReparsePointAncestor -RootDir $normDst -TargetPath $parentDir) {
            throw ("Refusing to extract through a reparse point under '{0}'." -f $parentDir)
        }
        $null = [System.IO.Directory]::CreateDirectory((ConvertTo-ExtendedWindowsPath -Path $parentDir))

        $srcStream = $null
        $dstStream = $null
        try {
            $srcStream = $entry.Open()
            $dstStream = [System.IO.File]::Open((ConvertTo-ExtendedWindowsPath -Path $destFile), [System.IO.FileMode]::Create, [System.IO.FileAccess]::Write, [System.IO.FileShare]::None)
            $totalExtractedBytes += Copy-StreamBounded -SourceStream $srcStream -DestinationStream $dstStream -MaxBytes $MaxTotalBytes -AlreadyCopiedBytes $totalExtractedBytes -ContextLabel 'Archive extraction'
            $extracted++
        }
        finally {
            if ($null -ne $dstStream) { $dstStream.Dispose() }
            if ($null -ne $srcStream) { $srcStream.Dispose() }
        }
    }

    # Restore any remapped >240-char long-path entries belonging to this prefix
    if ($null -ne $LongPathEntries -and -not [string]::IsNullOrEmpty($prefixKey)) {
        foreach ($lpItem in @($LongPathEntries)) {
            if ($null -eq $lpItem) { continue }
            $itemPrefix = if ($lpItem.PSObject.Properties['prefix']) { [string]$lpItem.prefix } else { '' }
            if (-not [string]::Equals($itemPrefix, $prefixKey, [System.StringComparison]::OrdinalIgnoreCase)) {
                continue
            }

            $archiveEntryName = if ($lpItem.PSObject.Properties['archiveEntry']) { ([string]$lpItem.archiveEntry).Replace('\', '/') } else { '' }
            $origRelPath = if ($lpItem.PSObject.Properties['relativePath']) { ([string]$lpItem.relativePath).Replace('\', '/') } else { '' }

            if (-not $archiveEntryName.StartsWith($script:LongPathArchivePrefix, [System.StringComparison]::OrdinalIgnoreCase) -or -not (Test-ArchiveSafeEntryPath -EntryFullName $archiveEntryName)) {
                throw ("Archive manifest contains an unsafe long-path archiveEntry: '{0}'" -f $archiveEntryName)
            }
            if (-not (Test-ArchiveSafeEntryPath -EntryFullName $origRelPath)) {
                throw ("Archive manifest contains an unsafe long-path relativePath: '{0}'" -f $origRelPath)
            }

            $winRelPath = $origRelPath.Replace('/', '\')
            $leafIdx = $winRelPath.LastIndexOf('\')
            $leafName = if ($leafIdx -ge 0) { $winRelPath.Substring($leafIdx + 1) } else { $winRelPath }
            if ($script:AlwaysSkipFileNames -contains $leafName) {
                $skipped.Add($origRelPath) | Out-Null
                continue
            }

            if ($extracted -ge $MaxEntries) {
                throw ("Archive extraction exceeds maximum allowed file count ({0}) (SEC-15)." -f $MaxEntries)
            }

            $mappedEntry = $ZipArchive.GetEntry($archiveEntryName)
            if ($null -eq $mappedEntry) {
                throw ("Archive is missing mapped long-path entry '{0}'." -f $archiveEntryName)
            }

            $destFile = $normDstPrefix + $winRelPath
            if (-not $destFile.StartsWith($normDstPrefix, [System.StringComparison]::OrdinalIgnoreCase)) {
                throw ("Mapped long-path entry escapes destination directory: '{0}'" -f $origRelPath)
            }

            $parentIdx = $destFile.LastIndexOf('\')
            $parentDir = $destFile.Substring(0, $parentIdx)
            if (Test-PathHasReparsePointAncestor -RootDir $normDst -TargetPath $parentDir) {
                throw ("Refusing to extract through a reparse point under '{0}'." -f $parentDir)
            }
            $null = [System.IO.Directory]::CreateDirectory((ConvertTo-ExtendedWindowsPath -Path $parentDir))

            $srcStream = $null
            $dstStream = $null
            try {
                $srcStream = $mappedEntry.Open()
                $dstStream = [System.IO.File]::Open((ConvertTo-ExtendedWindowsPath -Path $destFile), [System.IO.FileMode]::Create, [System.IO.FileAccess]::Write, [System.IO.FileShare]::None)
                $totalExtractedBytes += Copy-StreamBounded -SourceStream $srcStream -DestinationStream $dstStream -MaxBytes $MaxTotalBytes -AlreadyCopiedBytes $totalExtractedBytes -ContextLabel 'Archive extraction'
                $extracted++
            }
            finally {
                if ($null -ne $dstStream) { $dstStream.Dispose() }
                if ($null -ne $srcStream) { $srcStream.Dispose() }
            }
        }
    }

    return [pscustomobject]@{
        FilesExtracted = $extracted
        Skipped        = @($skipped.ToArray())
    }
}

function Copy-StagedDirectoryWithRollback {
    param(
        [Parameter(Mandatory = $true)]
        [string]$StagedDir,

        [Parameter(Mandatory = $true)]
        [string]$TargetDir,

        [switch]$ReplaceExisting
    )
    $normStaged = Format-NormalizedPath -Path ([System.IO.Path]::GetFullPath($StagedDir))
    $normTarget = Format-NormalizedPath -Path ([System.IO.Path]::GetFullPath($TargetDir))

    $hasExistingItems = (Test-Path -LiteralPath $normTarget -PathType Container) -and (@(Get-ChildItem -LiteralPath $normTarget -Force -ErrorAction SilentlyContinue).Count -gt 0)
    $rollbackDir = $null

    try {
        if ($ReplaceExisting -and $hasExistingItems) {
            $rollbackDir = Join-Path ([System.IO.Path]::GetTempPath()) ('claude-fix-rollback-' + [guid]::NewGuid().ToString('N'))
            $null = New-ProtectedDirectory -Path $rollbackDir
            $null = Copy-ProfileDataDirectory -SourceDir $normTarget -DestinationDir $rollbackDir
            $null = Clear-DirectoryContentsSafely -LiteralPath $normTarget
        }

        if (-not (Test-Path -LiteralPath $normTarget)) {
            New-Item -ItemType Directory -Path $normTarget -Force | Out-Null
        }

        $copyRes = Copy-ProfileDataDirectory -SourceDir $normStaged -DestinationDir $normTarget
        return $copyRes
    }
    catch {
        if ($null -ne $rollbackDir -and (Test-Path -LiteralPath $rollbackDir -PathType Container)) {
            try {
                $null = Clear-DirectoryContentsSafely -LiteralPath $normTarget
                $null = Copy-ProfileDataDirectory -SourceDir $rollbackDir -DestinationDir $normTarget
            }
            catch {
                Write-Warning ("Rollback restore encountered an error (backup preserved at '{0}'): {1}" -f $rollbackDir, $_.Exception.Message)
                $rollbackDir = $null
            }
        }
        throw
    }
    finally {
        if ($null -ne $rollbackDir) {
            Remove-TempDirectoryTree -LiteralPath $rollbackDir
        }
    }
}

function Export-ClaudeFixProfile {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [string]$NameOrSlug = '',

        [switch]$DefaultProfile,

        [string]$SourceDataDir = '',

        [string]$OutputPath = '',

        [switch]$IncludeCache,

        [switch]$IncludeClaudeConfig,

        [switch]$Force,

        [string]$InstallRoot = (Join-Path $env:USERPROFILE '.claude-fix'),

        [string]$ProfilesRoot = (Join-Path $env:APPDATA 'Claude-Profiles'),

        [string]$LocalAppData = $env:LOCALAPPDATA,

        [string]$AppData = $env:APPDATA
    )
    if ($DefaultProfile -and -not [string]::IsNullOrWhiteSpace($NameOrSlug)) {
        throw 'Cannot specify both --default and a profile name.'
    }
    if (-not $DefaultProfile -and [string]::IsNullOrWhiteSpace($NameOrSlug)) {
        throw 'Specify a profile name/slug or --default.'
    }
    if ($DefaultProfile -and $IncludeClaudeConfig) {
        throw 'Option --include-claude-config can only be used when exporting a managed profile.'
    }
    if (-not $DefaultProfile -and -not [string]::IsNullOrWhiteSpace($SourceDataDir)) {
        throw 'Option --source-dir can only be used with --default.'
    }

    $sourceType = 'managed'
    $sourceKind = 'ManagedProfile'
    $sourceUserDataDir = ''
    $sourceLocalAppDataDir = ''
    $sourceIconPath = ''
    $sourceClaudeConfigDir = ''
    $profileName = $null
    $profileSlug = 'default'
    $profileColor = $null
    $isolateLocalAppData = $false

    if ($DefaultProfile) {
        $sourceType = 'default'
        if (-not [string]::IsNullOrWhiteSpace($SourceDataDir)) {
            $sourceUserDataDir = Format-NormalizedPath -Path ([System.IO.Path]::GetFullPath($SourceDataDir))
            if (-not (Test-Path -LiteralPath $sourceUserDataDir -PathType Container)) {
                throw ("Specified default profile source directory does not exist: '{0}'" -f $sourceUserDataDir)
            }
            $sourceKind = 'Explicit'
        }
        else {
            $found = Find-DefaultClaudeDataDir -LocalAppData $LocalAppData -AppData $AppData
            if (-not $found.Found) {
                throw 'Could not locate an existing default Claude Desktop profile directory (checked %LOCALAPPDATA%\Claude-Data, MSIX LocalCache, and %APPDATA%\Claude).'
            }
            $sourceUserDataDir = $found.Path
            $sourceKind = $found.Kind
        }
    }
    else {
        $paths = Get-ClaudeFixPath -InstallRoot $InstallRoot -ProfilesRoot $ProfilesRoot
        $config = Get-ClaudeFixConfig -ConfigPath $paths.ConfigPath -ProfilesRoot $paths.ProfilesRoot
        $profileObj = Get-ClaudeFixProfile -Config $config -NameOrSlug $NameOrSlug
        if ($null -eq $profileObj) {
            throw ("Profile '{0}' not found." -f $NameOrSlug)
        }
        $sourceUserDataDir = Format-NormalizedPath -Path ([System.IO.Path]::GetFullPath([string]$profileObj.userDataDir))
        if (-not (Test-Path -LiteralPath $sourceUserDataDir -PathType Container)) {
            throw ("Profile '{0}' data directory does not exist: '{1}'" -f $profileObj.name, $sourceUserDataDir)
        }
        $profileName = [string]$profileObj.name
        $profileSlug = [string]$profileObj.slug
        $profileColor = [string]$profileObj.color
        $isolateLocalAppData = [bool]$profileObj.isolateLocalAppData
        if ($isolateLocalAppData -and -not [string]::IsNullOrWhiteSpace([string]$profileObj.localAppDataDir)) {
            $candLocal = Format-NormalizedPath -Path ([System.IO.Path]::GetFullPath([string]$profileObj.localAppDataDir))
            if (Test-Path -LiteralPath $candLocal -PathType Container) {
                $sourceLocalAppDataDir = $candLocal
            }
        }
        if (-not [string]::IsNullOrWhiteSpace([string]$profileObj.iconPath)) {
            $candIcon = [string]$profileObj.iconPath
            if (
                (Test-Path -LiteralPath $candIcon -PathType Leaf) -and
                (Test-PathWithinDirectory -Path $candIcon -BaseDirectory $paths.LaunchersDir) -and
                [string]::Equals(([System.IO.Path]::GetExtension($candIcon)), '.ico', [System.StringComparison]::OrdinalIgnoreCase)
            ) {
                $icoItem = Get-Item -LiteralPath $candIcon -Force -ErrorAction SilentlyContinue
                if ($null -ne $icoItem -and (($icoItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -eq 0)) {
                    $sourceIconPath = Format-NormalizedPath -Path ([System.IO.Path]::GetFullPath($candIcon))
                }
            }
        }
        if ($IncludeClaudeConfig) {
            if ([string]::IsNullOrWhiteSpace([string]$profileObj.claudeConfigDir)) {
                throw ("Profile '{0}' does not have a paired CLAUDE_CONFIG_DIR." -f $profileObj.name)
            }
            $candCfg = Format-NormalizedPath -Path ([System.IO.Path]::GetFullPath([string]$profileObj.claudeConfigDir))
            if (-not (Test-Path -LiteralPath $candCfg -PathType Container)) {
                throw ("Paired CLAUDE_CONFIG_DIR does not exist: '{0}'" -f $candCfg)
            }
            $sourceClaudeConfigDir = $candCfg
        }
    }

    $lock = Test-ProfileLockfile -UserDataDir $sourceUserDataDir
    if ($lock.IsRunning) {
        $label = if ($DefaultProfile) { 'Default Claude Desktop profile' } else { ("Profile '{0}'" -f $profileName) }
        throw ("{0} at '{1}' is currently running (lockfile is locked). Close that Claude Desktop window before exporting so profile data is captured cleanly." -f $label, $sourceUserDataDir)
    }

    $timestamp = (Get-Date).ToString('yyyyMMdd-HHmmss')
    $defaultFileName = 'claude-profile-{0}-{1}.zip' -f $profileSlug, $timestamp
    $resolvedOutput = ''
    if ([string]::IsNullOrWhiteSpace($OutputPath)) {
        $resolvedOutput = Format-NormalizedPath -Path ([System.IO.Path]::GetFullPath((Join-Path (Get-Location).Path $defaultFileName)))
    }
    else {
        $candidateOut = Format-NormalizedPath -Path ([System.IO.Path]::GetFullPath($OutputPath))
        if (Test-Path -LiteralPath $candidateOut -PathType Container) {
            $resolvedOutput = Format-NormalizedPath -Path (Join-Path $candidateOut $defaultFileName)
        }
        else {
            $resolvedOutput = $candidateOut
        }
    }

    foreach ($srcDirCheck in @($sourceUserDataDir, $sourceLocalAppDataDir, $sourceClaudeConfigDir)) {
        if (-not [string]::IsNullOrWhiteSpace($srcDirCheck) -and $resolvedOutput.StartsWith(($srcDirCheck + '\'), [System.StringComparison]::OrdinalIgnoreCase)) {
            throw 'Output archive path cannot be inside a directory being exported.'
        }
    }
    if ((Test-Path -LiteralPath $resolvedOutput -PathType Leaf) -and -not $Force) {
        throw ("Output archive already exists: '{0}'. Pass --force to overwrite it." -f $resolvedOutput)
    }

    if (-not $PSCmdlet.ShouldProcess($resolvedOutput, ('Export Claude profile ({0}) to ZIP archive' -f $profileSlug))) {
        return [pscustomobject]@{
            Exported             = $false
            OutputPath           = $resolvedOutput
            SourceType           = $sourceType
            SourceKind           = $sourceKind
            SourcePath           = $sourceUserDataDir
            ProfileName          = $profileName
            ProfileSlug          = $profileSlug
            CacheExcluded        = (-not [bool]$IncludeCache)
            IncludedLocalAppData = $false
            IncludedIcon         = $false
            IncludedClaudeConfig = $false
            FilesIncluded        = 0
            FilesSkipped         = 0
            Skipped              = @()
            ArchiveSizeBytes     = 0
        }
    }

    Initialize-ZipCompressionAssembly

    $outParent = Split-Path -Path $resolvedOutput -Parent
    if (-not [string]::IsNullOrWhiteSpace($outParent) -and -not (Test-Path -LiteralPath $outParent)) {
        New-Item -ItemType Directory -Path $outParent -Force | Out-Null
    }

    $tmpZipPath = '{0}.{1}.tmp' -f $resolvedOutput, ([guid]::NewGuid().ToString('N'))
    $zip = $null
    $totalIncluded = 0
    $allSkipped = New-Object 'System.Collections.Generic.List[string]'
    $longPathEntries = New-Object 'System.Collections.Generic.List[object]'
    $includedLocalAppData = $false
    $includedIcon = $false
    $includedClaudeConfig = $false

    try {
        $zip = [System.IO.Compression.ZipFile]::Open($tmpZipPath, [System.IO.Compression.ZipArchiveMode]::Create)

        $excludeLocalInsideUserData = ''
        if (-not [string]::IsNullOrWhiteSpace($sourceLocalAppDataDir) -and $sourceLocalAppDataDir.StartsWith(($sourceUserDataDir + '\'), [System.StringComparison]::OrdinalIgnoreCase)) {
            $excludeLocalInsideUserData = $sourceLocalAppDataDir
        }

        $userRes = Add-DirectoryToZipArchive `
            -ZipArchive $zip `
            -SourceDir $sourceUserDataDir `
            -EntryPrefix 'user-data' `
            -IncludeCache:$IncludeCache `
            -ExcludeSubPath $excludeLocalInsideUserData `
            -LongPathMap $longPathEntries

        $totalIncluded += $userRes.FilesIncluded
        foreach ($s in @($userRes.Skipped)) { $allSkipped.Add($s) | Out-Null }

        if (-not [string]::IsNullOrWhiteSpace($sourceLocalAppDataDir)) {
            $localRes = Add-DirectoryToZipArchive `
                -ZipArchive $zip `
                -SourceDir $sourceLocalAppDataDir `
                -EntryPrefix 'local-appdata' `
                -IncludeCache:$IncludeCache `
                -LongPathMap $longPathEntries

            $totalIncluded += $localRes.FilesIncluded
            $includedLocalAppData = $true
            foreach ($s in @($localRes.Skipped)) { $allSkipped.Add('local-appdata/' + $s) | Out-Null }
        }

        if (-not [string]::IsNullOrWhiteSpace($sourceIconPath)) {
            $iconEntry = $zip.CreateEntry('icon.ico', [System.IO.Compression.CompressionLevel]::Optimal)
            $srcIco = $null
            $dstIco = $null
            try {
                $srcIco = [System.IO.File]::OpenRead($sourceIconPath)
                $dstIco = $iconEntry.Open()
                $srcIco.CopyTo($dstIco)
                $includedIcon = $true
            }
            finally {
                if ($null -ne $dstIco) { $dstIco.Dispose() }
                if ($null -ne $srcIco) { $srcIco.Dispose() }
            }
        }

        if (-not [string]::IsNullOrWhiteSpace($sourceClaudeConfigDir)) {
            $cfgRes = Add-DirectoryToZipArchive `
                -ZipArchive $zip `
                -SourceDir $sourceClaudeConfigDir `
                -EntryPrefix 'claude-config' `
                -IncludeCache:$IncludeCache `
                -LongPathMap $longPathEntries

            $totalIncluded += $cfgRes.FilesIncluded
            $includedClaudeConfig = $true
            foreach ($s in @($cfgRes.Skipped)) { $allSkipped.Add('claude-config/' + $s) | Out-Null }
        }

        $manifestPayload = [ordered]@{
            format          = $script:ArchiveFormatId
            schemaVersion   = $script:ArchiveSchemaVersion
            exportedAt      = (Get-Date).ToUniversalTime().ToString('o')
            sourceType      = $sourceType
            sourceKind      = $sourceKind
            profile         = [ordered]@{
                name                = $profileName
                slug                = if ($DefaultProfile) { $null } else { $profileSlug }
                color               = $profileColor
                isolateLocalAppData = $isolateLocalAppData
                hasCustomIcon       = $includedIcon
                hasLocalAppData     = $includedLocalAppData
                hasClaudeConfig     = $includedClaudeConfig
            }
            cacheExcluded   = (-not [bool]$IncludeCache)
            filesIncluded   = $totalIncluded
            filesSkipped    = $allSkipped.Count
            longPathEntries = @($longPathEntries.ToArray())
        }
        $manifestJson = (ConvertTo-Json -InputObject $manifestPayload -Depth 6) + "`n"
        $manifestEntry = $zip.CreateEntry($script:ArchiveManifestName, [System.IO.Compression.CompressionLevel]::Optimal)
        $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
        $writer = New-Object System.IO.StreamWriter($manifestEntry.Open(), $utf8NoBom)
        try {
            $writer.Write($manifestJson)
        }
        finally {
            $writer.Dispose()
        }

        $zip.Dispose()
        $zip = $null

        if (Test-Path -LiteralPath $resolvedOutput -PathType Leaf) {
            [System.IO.File]::Replace($tmpZipPath, $resolvedOutput, [NullString]::Value)
        }
        else {
            [System.IO.File]::Move($tmpZipPath, $resolvedOutput)
        }
    }
    finally {
        if ($null -ne $zip) {
            $zip.Dispose()
        }
        if (Test-Path -LiteralPath $tmpZipPath) {
            Remove-Item -LiteralPath $tmpZipPath -Force -ErrorAction SilentlyContinue
        }
    }

    $archiveSize = (Get-Item -LiteralPath $resolvedOutput).Length
    return [pscustomobject]@{
        Exported             = $true
        OutputPath           = $resolvedOutput
        SourceType           = $sourceType
        SourceKind           = $sourceKind
        SourcePath           = $sourceUserDataDir
        ProfileName          = $profileName
        ProfileSlug          = $profileSlug
        CacheExcluded        = (-not [bool]$IncludeCache)
        IncludedLocalAppData = $includedLocalAppData
        IncludedIcon         = $includedIcon
        IncludedClaudeConfig = $includedClaudeConfig
        FilesIncluded        = $totalIncluded
        FilesSkipped         = $allSkipped.Count
        LongPathEntriesCount = $longPathEntries.Count
        Skipped              = @($allSkipped.ToArray())
        ArchiveSizeBytes     = $archiveSize
    }
}

function Resolve-PreReplaceBackupPath {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Slug,

        [AllowNull()]
        [AllowEmptyString()]
        [string]$BackupPath = ''
    )
    $timestamp = (Get-Date).ToString('yyyyMMdd-HHmmss')
    $defaultFileName = 'claude-profile-{0}-backup-{1}.zip' -f $Slug, $timestamp
    if ([string]::IsNullOrWhiteSpace($BackupPath)) {
        return (Format-NormalizedPath -Path ([System.IO.Path]::GetFullPath((Join-Path (Get-Location).Path $defaultFileName))))
    }
    $candidate = Format-NormalizedPath -Path ([System.IO.Path]::GetFullPath($BackupPath))
    if (Test-Path -LiteralPath $candidate -PathType Container) {
        return (Format-NormalizedPath -Path (Join-Path $candidate $defaultFileName))
    }
    return $candidate
}

function Import-ClaudeFixProfile {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)]
        [string]$ArchivePath,

        [string]$Name = '',

        [switch]$Replace,

        [switch]$Backup,

        [string]$BackupPath = '',

        [switch]$IncludeCache,

        [switch]$Force,

        [string]$UserDataDir = '',

        [switch]$IsolateLocalAppData,

        [string]$LocalAppDataDir = '',

        [string]$ClaudeConfigDir = '',

        [string]$Color = '',

        [string]$IconPath = '',

        [string]$IconLabel = '',

        [switch]$NoDesktop,

        [string]$InstallRoot = (Join-Path $env:USERPROFILE '.claude-fix'),

        [string]$ProfilesRoot = (Join-Path $env:APPDATA 'Claude-Profiles'),

        [string]$StartMenuProgramsDir = ([System.Environment]::GetFolderPath('Programs')),

        [string]$DesktopDir = ([System.Environment]::GetFolderPath('Desktop')),

        [string]$CSharpSourceRoot = (Join-Path (Split-Path -Path $PSScriptRoot -Parent) 'CSharp'),

        [string]$UserProfile = $env:USERPROFILE
    )
    $wantsBackup = [bool]($Backup -or -not [string]::IsNullOrWhiteSpace($BackupPath))
    if ($wantsBackup -and -not $Replace) {
        throw 'Option --backup / --backup-path can only be used with --replace.'
    }

    $info = Get-ClaudeFixArchiveInfo -ArchivePath $ArchivePath

    $resolvedName = $Name.Trim()
    if ([string]::IsNullOrWhiteSpace($resolvedName)) {
        if (
            $info.IsStructured -and
            $null -ne $info.Manifest -and
            $info.Manifest.PSObject.Properties['sourceType'] -and
            [string]$info.Manifest.sourceType -eq 'managed' -and
            $info.Manifest.PSObject.Properties['profile'] -and
            $null -ne $info.Manifest.profile -and
            $info.Manifest.profile.PSObject.Properties['name'] -and
            -not [string]::IsNullOrWhiteSpace([string]$info.Manifest.profile.name)
        ) {
            $resolvedName = ([string]$info.Manifest.profile.name).Trim()
        }
        else {
            throw 'Profile name is required when importing a default profile export or raw ZIP archive. Run: claude-fix import <ZipPath> <Name>'
        }
    }

    $slug = ConvertTo-ProfileSlug -Name $resolvedName
    $paths = Get-ClaudeFixPath -InstallRoot $InstallRoot -ProfilesRoot $ProfilesRoot
    $config = Get-ClaudeFixConfig -ConfigPath $paths.ConfigPath -ProfilesRoot $paths.ProfilesRoot

    $existing = Get-ClaudeFixProfile -Config $config -NameOrSlug $slug
    if ($null -eq $existing) {
        $existing = Get-ClaudeFixProfile -Config $config -NameOrSlug $resolvedName
    }

    if ($null -ne $existing -and -not $Replace) {
        throw ("Profile '{0}' (slug '{1}') already exists. Pass --replace to overwrite its data directory, or specify a different profile name." -f $existing.name, $existing.slug)
    }

    if ($null -ne $existing) {
        if (-not [string]::IsNullOrWhiteSpace($UserDataDir)) {
            $normReqDir = Format-NormalizedPath -Path ([System.IO.Path]::GetFullPath($UserDataDir))
            $normExistDir = Format-NormalizedPath -Path ([System.IO.Path]::GetFullPath([string]$existing.userDataDir))
            if (-not [string]::Equals($normReqDir, $normExistDir, [System.StringComparison]::OrdinalIgnoreCase)) {
                throw ("Cannot change --user-data-dir when replacing existing profile '{0}'. Remove the profile first or omit --user-data-dir." -f $existing.name)
            }
        }
        $lock = Test-ProfileLockfile -UserDataDir ([string]$existing.userDataDir)
        if ($lock.IsRunning) {
            throw ("Profile '{0}' at '{1}' is currently running (lockfile is locked). Close that Claude Desktop window before replacing it." -f $existing.name, $existing.userDataDir)
        }
    }

    if (-not [string]::IsNullOrWhiteSpace($Color) -and -not (Test-ValidHexColor -Color $Color)) {
        throw ("Invalid hex color '{0}'. Expected #RRGGBB format (e.g. #4A90D9)." -f $Color)
    }
    if (-not [string]::IsNullOrWhiteSpace($IconPath) -and -not (Test-Path -LiteralPath $IconPath -PathType Leaf)) {
        throw ("Icon source file not found: '{0}'" -f $IconPath)
    }

    $manifestIsolateLocalEarly = $false
    if (
        $info.IsStructured -and
        $null -ne $info.Manifest -and
        $info.Manifest.PSObject.Properties['profile'] -and
        $null -ne $info.Manifest.profile -and
        $info.Manifest.profile.PSObject.Properties['isolateLocalAppData']
    ) {
        $manifestIsolateLocalEarly = [bool]$info.Manifest.profile.isolateLocalAppData
    }

    if ($null -eq $existing) {
        $candidateUserDataDir = if (-not [string]::IsNullOrWhiteSpace($UserDataDir)) {
            Format-NormalizedPath -Path ([System.IO.Path]::GetFullPath($UserDataDir))
        }
        else {
            Format-NormalizedPath -Path (Join-Path ([string]$config.profilesRoot) $slug)
        }
        if (-not (Test-SafeManagedProfileDataDir -Path $candidateUserDataDir -InstallRoot $paths.InstallRoot -ProfilesRoot ([string]$config.profilesRoot))) {
            throw ("Refusing to use unsafe or protected directory as profile userDataDir: '{0}'." -f $candidateUserDataDir)
        }

        $candidateLocalAppDataDir = ''
        if ($IsolateLocalAppData -or $manifestIsolateLocalEarly) {
            $candidateLocalAppDataDir = if (-not [string]::IsNullOrWhiteSpace($LocalAppDataDir)) {
                Format-NormalizedPath -Path ([System.IO.Path]::GetFullPath($LocalAppDataDir))
            }
            else {
                Format-NormalizedPath -Path (Join-Path $candidateUserDataDir 'LocalAppData')
            }
            if (-not (Test-SafeManagedProfileDataDir -Path $candidateLocalAppDataDir -InstallRoot $paths.InstallRoot -ProfilesRoot ([string]$config.profilesRoot))) {
                throw ("Refusing to use unsafe or protected directory as profile localAppDataDir: '{0}'." -f $candidateLocalAppDataDir)
            }
        }

        $importPathConflict = Find-ProfilePathConflict -Config $config -UserDataDir $candidateUserDataDir -LocalAppDataDir $candidateLocalAppDataDir
        if ($null -ne $importPathConflict) {
            throw $importPathConflict.Message
        }

        if (
            (Test-Path -LiteralPath $candidateUserDataDir -PathType Container) -and
            (@(Get-ChildItem -LiteralPath $candidateUserDataDir -Force -ErrorAction SilentlyContinue).Count -gt 0)
        ) {
            throw ("Target profile data directory already exists and is not empty: '{0}'. Remove or move it first, or choose a different profile name or --user-data-dir." -f $candidateUserDataDir)
        }
    }
    elseif (($IsolateLocalAppData -or ($manifestIsolateLocalEarly -and $info.HasLocalAppData)) -and [string]::IsNullOrWhiteSpace([string]$existing.localAppDataDir) -and -not [string]::IsNullOrWhiteSpace($LocalAppDataDir)) {
        $candReplaceLocal = Format-NormalizedPath -Path ([System.IO.Path]::GetFullPath($LocalAppDataDir))
        if (-not (Test-SafeManagedProfileDataDir -Path $candReplaceLocal -InstallRoot $paths.InstallRoot -ProfilesRoot ([string]$config.profilesRoot))) {
            throw ("Refusing to use unsafe or protected directory as profile localAppDataDir: '{0}'." -f $candReplaceLocal)
        }
        $replacePathConflict = Find-ProfilePathConflict -Config $config -UserDataDir ([string]$existing.userDataDir) -LocalAppDataDir $candReplaceLocal -ExcludeSlug ([string]$existing.slug)
        if ($null -ne $replacePathConflict) {
            throw $replacePathConflict.Message
        }
    }

    if (-not $PSCmdlet.ShouldProcess($resolvedName, ('Import Claude profile archive {0}' -f $info.ArchivePath))) {
        return [pscustomobject]@{
            Profile                    = $existing
            Imported                   = $false
            Replaced                   = ($null -ne $existing)
            ArchivePath                = $info.ArchivePath
            ArchiveFormat              = $info.Format
            BackupPath                 = $null
            BackupResult               = $null
            FilesExtracted             = 0
            LocalAppDataFilesExtracted = 0
            ClaudeConfigFilesExtracted = 0
            ArchiveHasClaudeConfig     = $info.HasClaudeConfig
            ClaudeConfigRestored       = $false
            Skipped                    = @()
            Artifacts                  = $null
        }
    }

    # Stage extraction into temp before touching existing profile data or config.json.
    $stageRoot = Join-Path ([System.IO.Path]::GetTempPath()) ('claude-fix-import-' + [guid]::NewGuid().ToString('N'))
    $stageUserData = Join-Path $stageRoot 'user-data'
    $stageLocalAppData = Join-Path $stageRoot 'local-appdata'
    $stageClaudeConfig = Join-Path $stageRoot 'claude-config'
    $stageIconPath = ''
    $allSkipped = New-Object 'System.Collections.Generic.List[string]'

    $userDataCount = 0
    $localAppDataCount = 0
    $claudeConfigCount = 0

    try {
        $null = New-ProtectedDirectory -Path $stageRoot -UserProfile $UserProfile
        New-Item -ItemType Directory -Path $stageUserData -Force | Out-Null
        $zip = [System.IO.Compression.ZipFile]::OpenRead($info.ArchivePath)
        try {
            $userPrefix = if ($info.IsStructured) { 'user-data/' } else { $info.RawStripPrefix }
            $uRes = Expand-ZipPrefixToDirectory -ZipArchive $zip -EntryPrefix $userPrefix -DestinationDir $stageUserData -LongPathEntries $info.LongPathEntries
            $userDataCount = $uRes.FilesExtracted
            foreach ($s in @($uRes.Skipped)) { $allSkipped.Add($s) | Out-Null }

            if ($info.IsStructured -and $info.HasLocalAppData) {
                $lRes = Expand-ZipPrefixToDirectory -ZipArchive $zip -EntryPrefix 'local-appdata/' -DestinationDir $stageLocalAppData -LongPathEntries $info.LongPathEntries
                $localAppDataCount = $lRes.FilesExtracted
                foreach ($s in @($lRes.Skipped)) { $allSkipped.Add('local-appdata/' + $s) | Out-Null }
            }

            if ($info.IsStructured -and $info.HasIcon -and [string]::IsNullOrWhiteSpace($IconPath) -and [string]::IsNullOrWhiteSpace($Color) -and [string]::IsNullOrWhiteSpace($IconLabel)) {
                $icoEntry = $zip.GetEntry('icon.ico')
                if ($null -ne $icoEntry) {
                    $stageIconPath = Join-Path $stageRoot 'icon.ico'
                    $srcIco = $null
                    $dstIco = $null
                    try {
                        $srcIco = $icoEntry.Open()
                        $dstIco = [System.IO.File]::Open($stageIconPath, [System.IO.FileMode]::Create, [System.IO.FileAccess]::Write, [System.IO.FileShare]::None)
                        $null = Copy-StreamBounded -SourceStream $srcIco -DestinationStream $dstIco -MaxBytes $script:MaxArchiveIconBytes -ContextLabel 'Archive icon.ico'
                    }
                    finally {
                        if ($null -ne $dstIco) { $dstIco.Dispose() }
                        if ($null -ne $srcIco) { $srcIco.Dispose() }
                    }
                }
            }

            if ($info.IsStructured -and $info.HasClaudeConfig -and -not [string]::IsNullOrWhiteSpace($ClaudeConfigDir)) {
                $cRes = Expand-ZipPrefixToDirectory -ZipArchive $zip -EntryPrefix 'claude-config/' -DestinationDir $stageClaudeConfig -LongPathEntries $info.LongPathEntries
                $claudeConfigCount = $cRes.FilesExtracted
                foreach ($s in @($cRes.Skipped)) { $allSkipped.Add('claude-config/' + $s) | Out-Null }
            }
        }
        finally {
            $zip.Dispose()
        }

        $manifestColor = ''
        $manifestIsolateLocal = $false
        if ($info.IsStructured -and $null -ne $info.Manifest -and $info.Manifest.PSObject.Properties['profile'] -and $null -ne $info.Manifest.profile) {
            if ($info.Manifest.profile.PSObject.Properties['color'] -and (Test-ValidHexColor -Color ([string]$info.Manifest.profile.color))) {
                $manifestColor = ([string]$info.Manifest.profile.color).ToUpperInvariant()
            }
            if ($info.Manifest.profile.PSObject.Properties['isolateLocalAppData']) {
                $manifestIsolateLocal = [bool]$info.Manifest.profile.isolateLocalAppData
            }
        }

        $effectiveIconPath = if (-not [string]::IsNullOrWhiteSpace($IconPath)) { $IconPath } else { $stageIconPath }
        $isReplacing = ($null -ne $existing)
        $profileObj = $null
        $shimResult = $null
        $claudeConfigRestored = $false
        $backupResult = $null
        $resolvedBackupPath = $null

        if ($isReplacing) {
            $profileObj = $existing

            if ($wantsBackup -and -not [string]::IsNullOrWhiteSpace([string]$profileObj.userDataDir) -and (Test-Path -LiteralPath ([string]$profileObj.userDataDir) -PathType Container)) {
                $backupTargetPath = Resolve-PreReplaceBackupPath -Slug ([string]$profileObj.slug) -BackupPath $BackupPath
                $includeExistingCliCfg = (
                    -not [string]::IsNullOrWhiteSpace($ClaudeConfigDir) -and
                    -not [string]::IsNullOrWhiteSpace([string]$profileObj.claudeConfigDir) -and
                    (Test-Path -LiteralPath ([string]$profileObj.claudeConfigDir) -PathType Container)
                )
                $backupResult = Export-ClaudeFixProfile `
                    -NameOrSlug ([string]$profileObj.slug) `
                    -OutputPath $backupTargetPath `
                    -IncludeCache:$IncludeCache `
                    -IncludeClaudeConfig:$includeExistingCliCfg `
                    -Force:$Force `
                    -InstallRoot $paths.InstallRoot `
                    -ProfilesRoot $paths.ProfilesRoot
                $resolvedBackupPath = $backupResult.OutputPath
            }

            if (-not [string]::IsNullOrWhiteSpace($Color)) {
                $profileObj.color = $Color.ToUpperInvariant()
            }
            if ($IsolateLocalAppData -or ($manifestIsolateLocal -and $info.HasLocalAppData)) {
                $profileObj.isolateLocalAppData = $true
                if ([string]::IsNullOrWhiteSpace([string]$profileObj.localAppDataDir)) {
                    $profileObj.localAppDataDir = if (-not [string]::IsNullOrWhiteSpace($LocalAppDataDir)) {
                        Format-NormalizedPath -Path ([System.IO.Path]::GetFullPath($LocalAppDataDir))
                    }
                    else {
                        Format-NormalizedPath -Path (Join-Path ([string]$profileObj.userDataDir) 'LocalAppData')
                    }
                }
            }

            $null = New-ProtectedDirectory -Path ([string]$profileObj.userDataDir) -UserProfile $UserProfile
            $null = Copy-StagedDirectoryWithRollback -StagedDir $stageUserData -TargetDir ([string]$profileObj.userDataDir) -ReplaceExisting

            if ($profileObj.isolateLocalAppData -and -not [string]::IsNullOrWhiteSpace([string]$profileObj.localAppDataDir)) {
                $null = New-ProtectedDirectory -Path ([string]$profileObj.localAppDataDir) -UserProfile $UserProfile
                if (Test-Path -LiteralPath $stageLocalAppData -PathType Container) {
                    $null = Copy-StagedDirectoryWithRollback -StagedDir $stageLocalAppData -TargetDir ([string]$profileObj.localAppDataDir) -ReplaceExisting
                }
            }

            if (-not [string]::IsNullOrWhiteSpace($ClaudeConfigDir)) {
                $normCliCfg = Format-NormalizedPath -Path ([System.IO.Path]::GetFullPath($ClaudeConfigDir))
                $profileObj.claudeConfigDir = $normCliCfg
                $null = New-ProtectedDirectory -Path $normCliCfg -UserProfile $UserProfile
                if (Test-Path -LiteralPath $stageClaudeConfig -PathType Container) {
                    $null = Copy-StagedDirectoryWithRollback -StagedDir $stageClaudeConfig -TargetDir $normCliCfg -ReplaceExisting
                    $claudeConfigRestored = $true
                }
                $cliCheck = Resolve-ClaudeCodeCli
                if ($cliCheck.Found) {
                    $shimResult = New-ProfileCliShim -Slug ([string]$profileObj.slug) -ClaudeConfigDir $normCliCfg -BinDir $paths.BinDir -CliPath $cliCheck.Path
                    if ($null -ne $shimResult -and $shimResult.Created) {
                        $null = Initialize-ClaudeFixUserPath -BinDir $paths.BinDir -WhatIf:$WhatIfPreference
                    }
                }
            }

            $keepExistingIcon = [string]::IsNullOrWhiteSpace($effectiveIconPath) -and [string]::IsNullOrWhiteSpace($Color) -and [string]::IsNullOrWhiteSpace($IconLabel)
            $artifacts = Invoke-BuildProfileArtifact `
                -ProfileObject $profileObj `
                -CSharpSourceRoot $CSharpSourceRoot `
                -StartMenuProgramsDir $StartMenuProgramsDir `
                -DesktopDir $DesktopDir `
                -CustomIconPath $effectiveIconPath `
                -IconLabel $IconLabel `
                -ExpectedLaunchersDir $paths.LaunchersDir `
                -KeepExistingIcon:$keepExistingIcon `
                -NoDesktop:$NoDesktop

            Save-ClaudeFixConfig -Config $config -ConfigPath $paths.ConfigPath
        }
        else {
            $effectiveColor = if (-not [string]::IsNullOrWhiteSpace($Color)) { $Color } else { $manifestColor }
            $effectiveIsolateLocal = [bool]($IsolateLocalAppData -or $manifestIsolateLocal)

            $profileObj = Add-ClaudeFixProfile `
                -Config $config `
                -Name $resolvedName `
                -UserDataDir $UserDataDir `
                -IsolateLocalAppData:$effectiveIsolateLocal `
                -LocalAppDataDir $LocalAppDataDir `
                -ClaudeConfigDir $ClaudeConfigDir `
                -Color $effectiveColor `
                -InstallRoot $paths.InstallRoot

            $null = New-ProtectedDirectory -Path ([string]$profileObj.userDataDir) -UserProfile $UserProfile
            $null = Copy-ProfileDataDirectory -SourceDir $stageUserData -DestinationDir ([string]$profileObj.userDataDir)

            if ($profileObj.isolateLocalAppData -and -not [string]::IsNullOrWhiteSpace([string]$profileObj.localAppDataDir)) {
                $null = New-ProtectedDirectory -Path ([string]$profileObj.localAppDataDir) -UserProfile $UserProfile
                if (Test-Path -LiteralPath $stageLocalAppData -PathType Container) {
                    $null = Copy-ProfileDataDirectory -SourceDir $stageLocalAppData -DestinationDir ([string]$profileObj.localAppDataDir)
                }
            }

            if (-not [string]::IsNullOrWhiteSpace([string]$profileObj.claudeConfigDir)) {
                $null = New-ProtectedDirectory -Path ([string]$profileObj.claudeConfigDir) -UserProfile $UserProfile
                if (Test-Path -LiteralPath $stageClaudeConfig -PathType Container) {
                    $null = Copy-ProfileDataDirectory -SourceDir $stageClaudeConfig -DestinationDir ([string]$profileObj.claudeConfigDir)
                    $claudeConfigRestored = $true
                }
                $cliCheck = Resolve-ClaudeCodeCli
                if ($cliCheck.Found) {
                    $shimResult = New-ProfileCliShim -Slug ([string]$profileObj.slug) -ClaudeConfigDir ([string]$profileObj.claudeConfigDir) -BinDir $paths.BinDir -CliPath $cliCheck.Path
                    if ($null -ne $shimResult -and $shimResult.Created) {
                        $null = Initialize-ClaudeFixUserPath -BinDir $paths.BinDir -WhatIf:$WhatIfPreference
                    }
                }
            }

            $artifacts = Invoke-BuildProfileArtifact `
                -ProfileObject $profileObj `
                -CSharpSourceRoot $CSharpSourceRoot `
                -StartMenuProgramsDir $StartMenuProgramsDir `
                -DesktopDir $DesktopDir `
                -CustomIconPath $iconSourceToUse `
                -ExpectedLaunchersDir $paths.LaunchersDir `
                -KeepExistingIcon:$keepIcon `
                -NoDesktop:$NoDesktop

            Save-ClaudeFixConfig -Config $config -ConfigPath $paths.ConfigPath
        }

        $null = Initialize-ClaudeFixPicker `
            -InstallRoot $paths.InstallRoot `
            -ProfilesRoot $paths.ProfilesRoot `
            -StartMenuProgramsDir $StartMenuProgramsDir `
            -DesktopDir $DesktopDir `
            -CSharpSourceRoot $CSharpSourceRoot `
            -NoDesktop:$NoDesktop

        return [pscustomobject]@{
            Profile                    = $profileObj
            Imported                   = $true
            Replaced                   = $isReplacing
            ArchivePath                = $info.ArchivePath
            ArchiveFormat              = $info.Format
            BackupPath                 = $resolvedBackupPath
            BackupResult               = $backupResult
            FilesExtracted             = $userDataCount
            LocalAppDataFilesExtracted = $localAppDataCount
            ClaudeConfigFilesExtracted = $claudeConfigCount
            ArchiveHasClaudeConfig     = $info.HasClaudeConfig
            ClaudeConfigRestored       = $claudeConfigRestored
            ShimResult                 = $shimResult
            Skipped                    = @($allSkipped.ToArray())
            Artifacts                  = $artifacts
        }
    }
    finally {
        Remove-TempDirectoryTree -LiteralPath $stageRoot
    }
}

function Import-ClaudeFixArchiveToDefault {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)]
        [string]$ArchivePath,

        [string]$TargetDataDir = '',

        [switch]$Replace,

        [switch]$Backup,

        [string]$BackupPath = '',

        [switch]$IncludeCache,

        [switch]$Force,

        [string]$LocalAppData = $env:LOCALAPPDATA,

        [string]$AppData = $env:APPDATA
    )
    $wantsBackup = [bool]($Backup -or -not [string]::IsNullOrWhiteSpace($BackupPath))
    if ($wantsBackup -and -not $Replace) {
        throw 'Option --backup / --backup-path can only be used with --replace.'
    }

    $info = Get-ClaudeFixArchiveInfo -ArchivePath $ArchivePath

    $resolvedTarget = ''
    $targetKind = 'Explicit'
    if (-not [string]::IsNullOrWhiteSpace($TargetDataDir)) {
        $resolvedTarget = Format-NormalizedPath -Path ([System.IO.Path]::GetFullPath($TargetDataDir))
    }
    else {
        $found = Find-DefaultClaudeDataDir -LocalAppData $LocalAppData -AppData $AppData
        if (-not $found.Found) {
            throw 'Could not locate an existing default Claude Desktop profile directory. Launch Claude Desktop once first, or pass --target-dir <Path> explicitly.'
        }
        $resolvedTarget = $found.Path
        $targetKind = $found.Kind
    }

    if (-not (Test-SafeDefaultTargetDir -Path $resolvedTarget)) {
        throw ("Refusing to import into unsafe or protected directory: '{0}'" -f $resolvedTarget)
    }

    $lock = Test-ProfileLockfile -UserDataDir $resolvedTarget
    if ($lock.IsRunning) {
        throw ("Default Claude Desktop profile at '{0}' is currently running (lockfile is locked). Close Claude Desktop before importing into the default profile." -f $resolvedTarget)
    }

    $hasExistingItems = (Test-Path -LiteralPath $resolvedTarget -PathType Container) -and (@(Get-ChildItem -LiteralPath $resolvedTarget -Force -ErrorAction SilentlyContinue).Count -gt 0)
    if ($hasExistingItems -and -not $Replace) {
        throw ("Default Claude Desktop profile at '{0}' already contains data. Close Claude Desktop, optionally back it up with 'claude-fix export --default', and re-run with --replace to overwrite it." -f $resolvedTarget)
    }

    if (-not $PSCmdlet.ShouldProcess($resolvedTarget, ('Restore Claude profile archive {0} into default profile' -f $info.ArchivePath))) {
        return [pscustomobject]@{
            Imported       = $false
            Replaced       = $hasExistingItems
            ArchivePath    = $info.ArchivePath
            ArchiveFormat  = $info.Format
            BackupPath     = $null
            BackupResult   = $null
            TargetPath     = $resolvedTarget
            TargetKind     = $targetKind
            FilesExtracted = 0
            Skipped        = @()
        }
    }

    $stageRoot = Join-Path ([System.IO.Path]::GetTempPath()) ('claude-fix-import-default-' + [guid]::NewGuid().ToString('N'))
    $stageUserData = Join-Path $stageRoot 'user-data'

    try {
        $null = New-ProtectedDirectory -Path $stageRoot
        New-Item -ItemType Directory -Path $stageUserData -Force | Out-Null
        $zip = [System.IO.Compression.ZipFile]::OpenRead($info.ArchivePath)
        try {
            $userPrefix = if ($info.IsStructured) { 'user-data/' } else { $info.RawStripPrefix }
            $uRes = Expand-ZipPrefixToDirectory -ZipArchive $zip -EntryPrefix $userPrefix -DestinationDir $stageUserData -LongPathEntries $info.LongPathEntries
        }
        finally {
            $zip.Dispose()
        }

        $backupResult = $null
        $resolvedBackupPath = $null
        if ($wantsBackup -and $hasExistingItems) {
            $backupTargetPath = Resolve-PreReplaceBackupPath -Slug 'default' -BackupPath $BackupPath
            $backupResult = Export-ClaudeFixProfile `
                -DefaultProfile `
                -SourceDataDir $resolvedTarget `
                -OutputPath $backupTargetPath `
                -IncludeCache:$IncludeCache `
                -Force:$Force `
                -LocalAppData $LocalAppData `
                -AppData $AppData
            $resolvedBackupPath = $backupResult.OutputPath
        }

        $null = Copy-StagedDirectoryWithRollback -StagedDir $stageUserData -TargetDir $resolvedTarget -ReplaceExisting:$hasExistingItems

        return [pscustomobject]@{
            Imported       = $true
            Replaced       = $hasExistingItems
            ArchivePath    = $info.ArchivePath
            ArchiveFormat  = $info.Format
            BackupPath     = $resolvedBackupPath
            BackupResult   = $backupResult
            TargetPath     = $resolvedTarget
            TargetKind     = $targetKind
            FilesExtracted = $uRes.FilesExtracted
            Skipped        = $uRes.Skipped
        }
    }
    finally {
        Remove-TempDirectoryTree -LiteralPath $stageRoot
    }
}

Export-ModuleMember -Function @(
    'Test-ArchiveSafeEntryPath',
    'Test-SafeDefaultTargetDir',
    'Expand-ZipPrefixToDirectory',
    'Get-ClaudeFixArchiveInfo',
    'Export-ClaudeFixProfile',
    'Import-ClaudeFixProfile',
    'Import-ClaudeFixArchiveToDefault'
)
