# Copyright (c) 2026 Shazron Abdullah (shaztechio)
# SPDX-License-Identifier: MIT

<#
.SYNOPSIS
    Generates microsoft/winget-pkgs multi-file manifest YAMLs for claude-fix-windows.

.DESCRIPTION
    Creates version, installer (zip + portable claude-fix.exe), and defaultLocale
    WinGet 1.10.0 manifests under <OutputDir>\manifests\<first-letter>\<publisher>\<package>\<version>\.

.EXAMPLE
    .\scripts\New-WingetManifest.ps1 -Version 1.0.1 -InstallerSha256 <64-hex-sha256>
#>
[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [string]$Version = '',

    [string]$InstallerSha256 = '',

    [string]$InstallerUrl = '',

    [string]$OutputDir = (Join-Path (Get-Location).Path 'winget-manifests'),

    [string]$PackageIdentifier = 'shaztechio.ClaudeFix',

    [string]$ReleaseDate = ((Get-Date).ToUniversalTime().ToString('yyyy-MM-dd'))
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function New-ClaudeFixWingetManifest {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)]
        [string]$Version,

        [Parameter(Mandatory = $true)]
        [string]$InstallerSha256,

        [string]$InstallerUrl = '',

        [string]$OutputDir = (Join-Path (Get-Location).Path 'winget-manifests'),

        [string]$PackageIdentifier = 'shaztechio.ClaudeFix',

        [string]$ReleaseDate = ((Get-Date).ToUniversalTime().ToString('yyyy-MM-dd'))
    )

    $cleanVersion = $Version.Trim()
    if ($cleanVersion.StartsWith('v') -or $cleanVersion.StartsWith('V')) {
        $cleanVersion = $cleanVersion.Substring(1)
    }
    if ($cleanVersion -notmatch '^[0-9]+\.[0-9]+\.[0-9]+(-[A-Za-z0-9._-]+)?$') {
        throw ("Invalid semantic version '{0}'. Expected format such as '1.0.1' or 'v1.0.1'." -f $Version)
    }

    $cleanSha = $InstallerSha256.Trim().ToUpperInvariant()
    if ($cleanSha -notmatch '^[0-9A-F]{64}$') {
        throw ("Invalid SHA256 hash '{0}'. Expected 64 hexadecimal characters." -f $InstallerSha256)
    }

    $cleanId = $PackageIdentifier.Trim()
    if ($cleanId -notmatch '^[A-Za-z0-9][A-Za-z0-9-]*\.[A-Za-z0-9][A-Za-z0-9.-]*$') {
        throw ("Invalid WinGet PackageIdentifier '{0}'." -f $PackageIdentifier)
    }

    if ($ReleaseDate -notmatch '^[0-9]{4}-[0-9]{2}-[0-9]{2}$') {
        throw ("Invalid ReleaseDate '{0}'. Expected YYYY-MM-DD." -f $ReleaseDate)
    }

    $tag = 'v' + $cleanVersion
    $resolvedUrl = if (-not [string]::IsNullOrWhiteSpace($InstallerUrl)) {
        $InstallerUrl.Trim()
    }
    else {
        'https://github.com/shaztechio/claude-fix-windows/releases/download/{0}/claude-fix-windows-{0}.zip' -f $tag
    }
    if ($resolvedUrl -notmatch '^https://' -or $resolvedUrl -match '[\x00-\x1F\x7F\s"''`]') {
        throw ("InstallerUrl must be a valid single-line https:// URL without whitespace or control characters. Got: '{0}'" -f $resolvedUrl)
    }
    $parsedUrl = $null
    if (-not [System.Uri]::TryCreate($resolvedUrl, [System.UriKind]::Absolute, [ref]$parsedUrl) -or
        -not [string]::Equals($parsedUrl.Scheme, 'https', [System.StringComparison]::OrdinalIgnoreCase) -or
        [string]::IsNullOrWhiteSpace($parsedUrl.Host)) {
        throw ("InstallerUrl must be a valid absolute https:// URL. Got: '{0}'" -f $resolvedUrl)
    }

    $idParts = $cleanId -split '\.'
    $firstLetter = $idParts[0].Substring(0, 1).ToLowerInvariant()
    $manifestDir = Join-Path $OutputDir (Join-Path 'manifests' (Join-Path $firstLetter (Join-Path ($idParts -join '\') $cleanVersion)))

    $versionFile = Join-Path $manifestDir ($cleanId + '.yaml')
    $installerFile = Join-Path $manifestDir ($cleanId + '.installer.yaml')
    $localeFile = Join-Path $manifestDir ($cleanId + '.locale.en-US.yaml')

    $versionYaml = @(
        '# yaml-language-server: $schema=https://aka.ms/winget-manifest.version.1.10.0.schema.json',
        '',
        ('PackageIdentifier: {0}' -f $cleanId),
        ('PackageVersion: {0}' -f $cleanVersion),
        'DefaultLocale: en-US',
        'ManifestType: version',
        'ManifestVersion: 1.10.0',
        ''
    ) -join "`n"

    $installerYaml = @(
        '# yaml-language-server: $schema=https://aka.ms/winget-manifest.installer.1.10.0.schema.json',
        '',
        ('PackageIdentifier: {0}' -f $cleanId),
        ('PackageVersion: {0}' -f $cleanVersion),
        'InstallerType: zip',
        'NestedInstallerType: portable',
        'NestedInstallerFiles:',
        '  - RelativeFilePath: claude-fix.exe',
        '    PortableCommandAlias: claude-fix',
        'ArchiveBinariesDependOnPath: true',
        'UpgradeBehavior: install',
        'Commands:',
        '  - claude-fix',
        ('ReleaseDate: {0}' -f $ReleaseDate),
        'Installers:',
        '  - Architecture: neutral',
        ('    InstallerUrl: {0}' -f $resolvedUrl),
        ('    InstallerSha256: {0}' -f $cleanSha),
        'ManifestType: installer',
        'ManifestVersion: 1.10.0',
        ''
    ) -join "`n"

    $localeYaml = @(
        '# yaml-language-server: $schema=https://aka.ms/winget-manifest.defaultLocale.1.10.0.schema.json',
        '',
        ('PackageIdentifier: {0}' -f $cleanId),
        ('PackageVersion: {0}' -f $cleanVersion),
        'PackageLocale: en-US',
        'Publisher: Shazron Abdullah (shaztechio)',
        'PublisherUrl: https://github.com/shaztechio',
        'PublisherSupportUrl: https://github.com/shaztechio/claude-fix-windows/issues',
        'Author: Shazron Abdullah',
        'PackageName: claude-fix-windows',
        'PackageUrl: https://github.com/shaztechio/claude-fix-windows',
        'License: MIT',
        'LicenseUrl: https://github.com/shaztechio/claude-fix-windows/blob/main/LICENSE',
        'Copyright: Copyright (c) 2026 Shazron Abdullah (shaztechio)',
        'ShortDescription: Isolated multi-profile switcher, taskbar/tray icon customizer, and claude:// OAuth router for Claude Desktop on Windows.',
        'Description: |-',
        '  Run multiple isolated Claude Desktop accounts simultaneously on Windows (e.g., Work, Personal, Client), each with distinct taskbar and system tray icons, an OAuth/connector Profile Chooser for claude:// links, paired Claude Code CLI configurations (CLAUDE_CONFIG_DIR), and portable ZIP backups—without modifying the official Claude Desktop app.',
        'Moniker: claude-fix',
        'Tags:',
        '  - claude',
        '  - claude-desktop',
        '  - claude-code',
        '  - multi-profile',
        '  - oauth',
        '  - productivity',
        ('ReleaseNotesUrl: https://github.com/shaztechio/claude-fix-windows/releases/tag/{0}' -f $tag),
        'ManifestType: defaultLocale',
        'ManifestVersion: 1.10.0',
        ''
    ) -join "`n"

    if (-not $PSCmdlet.ShouldProcess($manifestDir, ('Generate WinGet 1.10.0 manifests for {0} {1}' -f $cleanId, $cleanVersion))) {
        return [pscustomobject]@{
            Created           = $false
            PackageIdentifier = $cleanId
            PackageVersion    = $cleanVersion
            ManifestDir       = $manifestDir
            Files             = @($versionFile, $installerFile, $localeFile)
        }
    }

    New-Item -ItemType Directory -Path $manifestDir -Force | Out-Null
    $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($versionFile, $versionYaml, $utf8NoBom)
    [System.IO.File]::WriteAllText($installerFile, $installerYaml, $utf8NoBom)
    [System.IO.File]::WriteAllText($localeFile, $localeYaml, $utf8NoBom)

    return [pscustomobject]@{
        Created           = $true
        PackageIdentifier = $cleanId
        PackageVersion    = $cleanVersion
        ManifestDir       = $manifestDir
        Files             = @($versionFile, $installerFile, $localeFile)
    }
}

if ($MyInvocation.InvocationName -ne '.') {
    if ([string]::IsNullOrWhiteSpace($Version)) {
        throw 'Parameter -Version is required (e.g. 1.0.1 or v1.0.1).'
    }
    if ([string]::IsNullOrWhiteSpace($InstallerSha256)) {
        throw 'Parameter -InstallerSha256 is required (64-character SHA256 hex string).'
    }
    $res = New-ClaudeFixWingetManifest `
        -Version $Version `
        -InstallerSha256 $InstallerSha256 `
        -InstallerUrl $InstallerUrl `
        -OutputDir $OutputDir `
        -PackageIdentifier $PackageIdentifier `
        -ReleaseDate $ReleaseDate `
        -WhatIf:$WhatIfPreference

    if ($res.Created) {
        Write-Host ('Generated WinGet manifests for {0} {1} in {2}' -f $res.PackageIdentifier, $res.PackageVersion, $res.ManifestDir) -ForegroundColor Green
        foreach ($f in $res.Files) {
            Write-Host ('  - {0}' -f $f)
        }
    }
}
