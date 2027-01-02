# Copyright (c) 2026 Shazron Abdullah (shaztechio)
# SPDX-License-Identifier: MIT

<#
.SYNOPSIS
    One-line web bootstrapper for claude-fix-windows.

.DESCRIPTION
    Downloads the latest (or specified) GitHub Release archive for claude-fix-windows,
    verifies its SHA256 checksum against SHA256SUMS.txt before extracting, installs into
    %USERPROFILE%\.claude-fix, refreshes PATH in the current session, and launches the
    guided interactive setup wizard (unless -NoInteractive or $env:CLAUDE_FIX_NO_INTERACTIVE=1).

.EXAMPLE
    irm https://github.com/shaztechio/claude-fix-windows/releases/latest/download/install-web.ps1 | iex
#>
[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [string]$Version = $(if (-not [string]::IsNullOrWhiteSpace($env:CLAUDE_FIX_VERSION)) { $env:CLAUDE_FIX_VERSION } else { 'latest' }),

    [string]$Repository = 'shaztechio/claude-fix-windows',

    [string]$InstallRoot = (Join-Path $env:USERPROFILE '.claude-fix'),

    [string]$ProfilesRoot = (Join-Path $env:APPDATA 'Claude-Profiles'),

    [switch]$NoInteractive
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Get-ExpectedArchiveChecksum {
    param(
        [Parameter(Mandatory = $true)]
        [string]$ChecksumsContent,

        [Parameter(Mandatory = $true)]
        [string]$FileName
    )
    foreach ($line in ($ChecksumsContent -split "`r?`n")) {
        $trimmed = $line.Trim()
        if ([string]::IsNullOrWhiteSpace($trimmed)) {
            continue
        }
        if ($trimmed -match '^([0-9a-fA-F]{64})\s+\*?(.+)$') {
            $hash = $Matches[1].ToLowerInvariant()
            $name = $Matches[2].Trim()
            if ([string]::Equals($name, $FileName, [System.StringComparison]::OrdinalIgnoreCase)) {
                return $hash
            }
        }
    }
    return $null
}

function Test-ReleaseArchiveChecksum {
    param(
        [Parameter(Mandatory = $true)]
        [string]$ArchivePath,

        [Parameter(Mandatory = $true)]
        [string]$ChecksumsPath,

        [string]$ArchiveFileName = ''
    )
    if (-not (Test-Path -LiteralPath $ArchivePath -PathType Leaf)) {
        throw ("Release archive not found at '{0}'." -f $ArchivePath)
    }
    if (-not (Test-Path -LiteralPath $ChecksumsPath -PathType Leaf)) {
        throw ("Checksums file not found at '{0}'." -f $ChecksumsPath)
    }

    $fileName = if (-not [string]::IsNullOrWhiteSpace($ArchiveFileName)) {
        $ArchiveFileName
    }
    else {
        Split-Path -Path $ArchivePath -Leaf
    }

    $sumsText = Get-Content -LiteralPath $ChecksumsPath -Raw -Encoding UTF8 -ErrorAction Stop
    $expected = Get-ExpectedArchiveChecksum -ChecksumsContent $sumsText -FileName $fileName
    if ([string]::IsNullOrWhiteSpace($expected)) {
        throw ("Checksum entry for '{0}' was not found in '{1}'." -f $fileName, $ChecksumsPath)
    }

    $actual = (Get-FileHash -LiteralPath $ArchivePath -Algorithm SHA256).Hash.ToLowerInvariant()
    $matched = [string]::Equals($actual, $expected, [System.StringComparison]::OrdinalIgnoreCase)
    return [pscustomobject]@{
        Valid    = $matched
        FileName = $fileName
        Expected = $expected
        Actual   = $actual
    }
}

function Test-ValidReleaseRepository {
    param(
        [AllowNull()]
        [AllowEmptyString()]
        [string]$Repo
    )
    if ([string]::IsNullOrWhiteSpace($Repo)) {
        return $false
    }
    if ($Repo -notmatch '^([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+)$') {
        return $false
    }
    $owner = $Matches[1]
    $name = $Matches[2]
    if ($owner -match '^\.+$' -or $name -match '^\.+$') {
        return $false
    }
    return $true
}

function Test-ValidReleaseTag {
    param(
        [AllowNull()]
        [AllowEmptyString()]
        [string]$Tag
    )
    if ([string]::IsNullOrWhiteSpace($Tag)) {
        return $false
    }
    return ($Tag -match '^v[0-9]+\.[0-9]+\.[0-9]+(-[A-Za-z0-9._-]+)?$')
}

function Test-SafeReleaseArchiveEntryPath {
    param(
        [AllowNull()]
        [AllowEmptyString()]
        [string]$EntryFullName
    )
    if ([string]::IsNullOrWhiteSpace($EntryFullName)) {
        return $false
    }
    if ($EntryFullName.StartsWith('/') -or $EntryFullName.StartsWith('\') -or $EntryFullName -match '^[A-Za-z]:') {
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

    $reservedPattern = '^(?i)(CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])(\.|$)'
    foreach ($seg in @($trimmed -split '/')) {
        if ([string]::IsNullOrWhiteSpace($seg)) {
            return $false
        }
        if ($seg -eq '.' -or $seg -eq '..') {
            return $false
        }
        if ($seg.IndexOfAny([char[]]@('<', '>', ':', '"', '|', '?', '*')) -ge 0) {
            return $false
        }
        if ($seg.EndsWith(' ') -or $seg.EndsWith('.')) {
            return $false
        }
        $cleanSeg = $seg.TrimEnd('.', ' ')
        if ([string]::IsNullOrWhiteSpace($cleanSeg) -or $cleanSeg -eq '.' -or $cleanSeg -eq '..') {
            return $false
        }
        if ($seg -match $reservedPattern) {
            return $false
        }
    }

    return $true
}

function Expand-ReleaseArchiveSafely {
    param(
        [Parameter(Mandatory = $true)]
        [string]$ArchivePath,

        [Parameter(Mandatory = $true)]
        [string]$DestinationDir
    )
    Add-Type -AssemblyName System.IO.Compression -ErrorAction Stop
    Add-Type -AssemblyName System.IO.Compression.FileSystem -ErrorAction Stop

    $normDst = ([System.IO.Path]::GetFullPath($DestinationDir)).Replace('/', '\').TrimEnd('\')
    New-Item -ItemType Directory -Path $normDst -Force | Out-Null
    $normDstPrefix = $normDst + '\'

    $zip = [System.IO.Compression.ZipFile]::OpenRead($ArchivePath)
    try {
        $maxEntries = 2000
        $maxTotalBytes = 100MB
        $entryCount = 0
        $totalBytes = [int64]0

        foreach ($entry in $zip.Entries) {
            $entryCount++
            if ($entryCount -gt $maxEntries) {
                throw ("Release archive exceeds maximum allowed entry count ({0})." -f $maxEntries)
            }
            if (-not (Test-SafeReleaseArchiveEntryPath -EntryFullName $entry.FullName)) {
                throw ("Release archive contains an unsafe entry path: '{0}'" -f $entry.FullName)
            }
            $normName = $entry.FullName.Replace('\', '/')
            if ($normName.EndsWith('/') -and [string]::IsNullOrEmpty($entry.Name)) {
                continue
            }

            $destFile = [System.IO.Path]::GetFullPath((Join-Path $normDst ($normName.Replace('/', '\'))))
            if (-not $destFile.StartsWith($normDstPrefix, [System.StringComparison]::OrdinalIgnoreCase)) {
                throw ("Release archive entry escapes destination directory: '{0}'" -f $entry.FullName)
            }

            $parentDir = Split-Path -Path $destFile -Parent
            if (-not [string]::IsNullOrWhiteSpace($parentDir) -and -not (Test-Path -LiteralPath $parentDir)) {
                New-Item -ItemType Directory -Path $parentDir -Force | Out-Null
            }

            $srcStream = $null
            $dstStream = $null
            try {
                $srcStream = $entry.Open()
                $dstStream = [System.IO.File]::Open($destFile, [System.IO.FileMode]::Create, [System.IO.FileAccess]::Write, [System.IO.FileShare]::None)
                $buffer = New-Object byte[] 65536
                while (($read = $srcStream.Read($buffer, 0, $buffer.Length)) -gt 0) {
                    $totalBytes += $read
                    if ($totalBytes -gt $maxTotalBytes) {
                        throw ("Release archive exceeds maximum allowed uncompressed size ({0} bytes)." -f $maxTotalBytes)
                    }
                    $dstStream.Write($buffer, 0, $read)
                }
            }
            finally {
                if ($null -ne $dstStream) { $dstStream.Dispose() }
                if ($null -ne $srcStream) { $srcStream.Dispose() }
            }
        }
    }
    finally {
        $zip.Dispose()
    }
}

function Resolve-ReleaseTag {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Repo,

        [Parameter(Mandatory = $true)]
        [string]$RequestedVersion
    )
    if (-not (Test-ValidReleaseRepository -Repo $Repo)) {
        throw ("Invalid GitHub repository '{0}'. Expected '<owner>/<repo>'." -f $Repo)
    }

    if (-not [string]::Equals($RequestedVersion, 'latest', [System.StringComparison]::OrdinalIgnoreCase)) {
        $candidate = if ($RequestedVersion.StartsWith('v', [System.StringComparison]::OrdinalIgnoreCase)) {
            $RequestedVersion
        }
        else {
            'v' + $RequestedVersion
        }
        if (-not (Test-ValidReleaseTag -Tag $candidate)) {
            throw ("Invalid release version '{0}'. Expected semantic version tag such as 'v1.0.0'." -f $RequestedVersion)
        }
        return $candidate
    }

    $apiUrl = 'https://api.github.com/repos/{0}/releases/latest' -f $Repo
    $headers = @{ 'User-Agent' = 'claude-fix-windows-installer' }
    $release = Invoke-RestMethod -Uri $apiUrl -Headers $headers -ErrorAction Stop
    if ($null -eq $release -or [string]::IsNullOrWhiteSpace([string]$release.tag_name)) {
        throw ("Could not determine the latest release tag from '{0}'." -f $apiUrl)
    }
    $resolvedTag = ([string]$release.tag_name).Trim()
    if (-not (Test-ValidReleaseTag -Tag $resolvedTag)) {
        throw ("GitHub API returned an invalid release tag '{0}'." -f $resolvedTag)
    }
    return $resolvedTag
}

function Invoke-ClaudeFixWebInstall {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [string]$TargetVersion = 'latest',

        [string]$Repo = 'shaztechio/claude-fix-windows',

        [string]$TargetInstallRoot = (Join-Path $env:USERPROFILE '.claude-fix'),

        [string]$TargetProfilesRoot = (Join-Path $env:APPDATA 'Claude-Profiles'),

        [switch]$SkipInteractive
    )
    # Enforce TLS 1.2+ (disabling legacy SSL3/TLS 1.0/1.1) on Windows PowerShell 5.1
    try {
        $tlsProtocols = [System.Net.SecurityProtocolType]::Tls12
        if ([System.Enum]::IsDefined([System.Net.SecurityProtocolType], 'Tls13')) {
            $tlsProtocols = $tlsProtocols -bor [System.Net.SecurityProtocolType]::Tls13
        }
        [System.Net.ServicePointManager]::SecurityProtocol = $tlsProtocols
    }
    catch {
        Write-Verbose ("Could not adjust TLS protocol settings: {0}" -f $_.Exception.Message)
    }

    Write-Host '=== claude-fix-windows Web Installer ===' -ForegroundColor Cyan
    $tag = Resolve-ReleaseTag -Repo $Repo -RequestedVersion $TargetVersion
    $zipName = 'claude-fix-windows-{0}.zip' -f $tag
    $baseUrl = 'https://github.com/{0}/releases/download/{1}' -f $Repo, $tag
    $zipUrl = '{0}/{1}' -f $baseUrl, $zipName
    $sumsUrl = '{0}/SHA256SUMS.txt' -f $baseUrl

    if (-not $PSCmdlet.ShouldProcess($TargetInstallRoot, ('Download and install claude-fix-windows {0}' -f $tag))) {
        return
    }

    $tempDir = Join-Path $env:TEMP ('claude-fix-web-' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $tempDir -Force | Out-Null

    try {
        $zipPath = Join-Path $tempDir $zipName
        $sumsPath = Join-Path $tempDir 'SHA256SUMS.txt'
        $extractDir = Join-Path $tempDir 'extracted'

        Write-Host ('Downloading {0}...' -f $zipName)
        Invoke-WebRequest -Uri $zipUrl -OutFile $zipPath -UseBasicParsing -ErrorAction Stop
        Invoke-WebRequest -Uri $sumsUrl -OutFile $sumsPath -UseBasicParsing -ErrorAction Stop

        # Note: SHA256SUMS.txt is fetched from the same GitHub Release origin, protecting
        # against download corruption/CDN mismatches (not upstream GitHub account compromise).
        Write-Host 'Verifying SHA256 checksum...'
        $check = Test-ReleaseArchiveChecksum -ArchivePath $zipPath -ChecksumsPath $sumsPath -ArchiveFileName $zipName
        if (-not $check.Valid) {
            throw ("SHA256 checksum mismatch for '{0}'! Expected {1}, got {2}. Aborting install." -f $zipName, $check.Expected, $check.Actual)
        }
        Write-Host ('Checksum verified ({0}...).' -f $check.Actual.Substring(0, 12)) -ForegroundColor Green

        Expand-ReleaseArchiveSafely -ArchivePath $zipPath -DestinationDir $extractDir
        Get-ChildItem -LiteralPath $extractDir -Recurse -File | ForEach-Object {
            Unblock-File -LiteralPath $_.FullName -ErrorAction SilentlyContinue
        }

        $installerScript = Join-Path $extractDir 'install.ps1'
        if (-not (Test-Path -LiteralPath $installerScript -PathType Leaf)) {
            throw ("Extracted archive does not contain install.ps1 at '{0}'." -f $installerScript)
        }

        $envNoInteractive = ($env:CLAUDE_FIX_NO_INTERACTIVE -eq '1' -or $env:CLAUDE_FIX_NO_INTERACTIVE -eq 'true')
        $runInteractive = (-not $SkipInteractive) -and (-not $envNoInteractive)

        & $installerScript `
            -InstallRoot $TargetInstallRoot `
            -ProfilesRoot $TargetProfilesRoot `
            -SourceRoot $extractDir `
            -Interactive:$runInteractive
    }
    finally {
        if (Test-Path -LiteralPath $tempDir) {
            Remove-Item -LiteralPath $tempDir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}

if ($MyInvocation.InvocationName -ne '.') {
    Invoke-ClaudeFixWebInstall `
        -TargetVersion $Version `
        -Repo $Repository `
        -TargetInstallRoot $InstallRoot `
        -TargetProfilesRoot $ProfilesRoot `
        -SkipInteractive:$NoInteractive `
        -WhatIf:$WhatIfPreference
}
