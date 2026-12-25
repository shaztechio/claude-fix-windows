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

function Resolve-ReleaseTag {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Repo,

        [Parameter(Mandatory = $true)]
        [string]$RequestedVersion
    )
    if (-not [string]::Equals($RequestedVersion, 'latest', [System.StringComparison]::OrdinalIgnoreCase)) {
        if ($RequestedVersion.StartsWith('v', [System.StringComparison]::OrdinalIgnoreCase)) {
            return $RequestedVersion
        }
        return ('v' + $RequestedVersion)
    }

    $apiUrl = 'https://api.github.com/repos/{0}/releases/latest' -f $Repo
    $headers = @{ 'User-Agent' = 'claude-fix-windows-installer' }
    $release = Invoke-RestMethod -Uri $apiUrl -Headers $headers -ErrorAction Stop
    if ($null -eq $release -or [string]::IsNullOrWhiteSpace([string]$release.tag_name)) {
        throw ("Could not determine the latest release tag from '{0}'." -f $apiUrl)
    }
    return [string]$release.tag_name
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
    # Ensure TLS 1.2 is enabled on Windows PowerShell 5.1
    try {
        [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.ServicePointManager]::SecurityProtocol -bor [System.Net.SecurityProtocolType]::Tls12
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

        Write-Host 'Verifying SHA256 checksum...'
        $check = Test-ReleaseArchiveChecksum -ArchivePath $zipPath -ChecksumsPath $sumsPath -ArchiveFileName $zipName
        if (-not $check.Valid) {
            throw ("SHA256 checksum mismatch for '{0}'! Expected {1}, got {2}. Aborting install." -f $zipName, $check.Expected, $check.Actual)
        }
        Write-Host ('Checksum verified ({0}...).' -f $check.Actual.Substring(0, 12)) -ForegroundColor Green

        Expand-Archive -LiteralPath $zipPath -DestinationPath $extractDir -Force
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
