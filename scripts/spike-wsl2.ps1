# Copyright (c) 2026 Shazron Abdullah (shaztechio)
# SPDX-License-Identifier: MIT

<#
.SYNOPSIS
    Phase 0 diagnostic spike for WSL2 + WSLg sandboxing of Claude Desktop on Windows 10/11.

.DESCRIPTION
    Safely inspects WSL2/WSLg readiness, existing WSL distros, .wslconfig privacy settings
    (such as networkingMode=mirrored), and host Claude Desktop build/umber-finch.bin status.
    Optionally provisions an isolated throwaway Ubuntu 24.04 WSL2 distro (claude-fix-wsl-spike)
    with hardened /etc/wsl.conf (automount=false, interop=false, appendWindowsPath=false,
    non-root user), installs Anthropic's official Linux claude-desktop package via APT,
    verifies host isolation, tests multi-profile --user-data-dir + claude:// forwarding,
    and cleanly unregisters the throwaway distro on Cleanup.

.PARAMETER Mode
    Inspect (read-only), Provision (create isolated throwaway WSL2 distro + install Linux Claude Desktop),
    VerifyIsolation (run containment probes inside the throwaway distro), LaunchTest (launch two
    throwaway profiles inside WSL2 and optionally test claude:// forwarding), or Cleanup.

.PARAMETER DistroName
    Name of the throwaway WSL2 distro. Must begin with 'claude-fix-' so user distros are never touched.

.PARAMETER SpikeRoot
    Temporary host directory for the throwaway distro VHDX, cached rootfs tarball, and report.md.

.PARAMETER BaseDistro
    Online WSL distribution identifier to install when -RootfsPath is omitted (default: Ubuntu-24.04).

.PARAMETER RootfsPath
    Optional local path to a .wsl or .tar/.tar.gz/.tar.xz rootfs archive (skips online download).

.PARAMETER SkipClaudeInstall
    When running Provision, stop after locking down /etc/wsl.conf and creating the non-root user
    without installing claude-desktop via APT.

.PARAMETER TestSecondInstance
    When running LaunchTest, forward a test claude:// URI one-way from Windows via wsl.exe into
    ProfileA and measure whether the secondary process exits cleanly.

.PARAMETER WaitSeconds
    Seconds to wait after launching each throwaway profile during LaunchTest.

.PARAMETER Force
    When running Cleanup, remove -SpikeRoot even if wsl.exe distro status checks fail.
#>
[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [ValidateSet('Inspect', 'Provision', 'VerifyIsolation', 'LaunchTest', 'Cleanup')]
    [string]$Mode = 'Inspect',

    [string]$DistroName = 'claude-fix-wsl-spike',

    [string]$SpikeRoot = (Join-Path $env:TEMP 'claude-fix-wsl-spike'),

    [string]$BaseDistro = 'Ubuntu-24.04',

    [string]$RootfsPath = '',

    [switch]$SkipClaudeInstall,

    [switch]$TestSecondInstance,

    [int]$WaitSeconds = 8,

    [switch]$Force
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$script:ReportLines = New-Object 'System.Collections.Generic.List[string]'
$script:SandboxUser = 'claude'
$script:MicrosoftWslManifestUrl = 'https://raw.githubusercontent.com/microsoft/WSL/master/distributions/DistributionInfo.json'

function Format-NormalizedPath {
    param(
        [AllowNull()]
        [AllowEmptyString()]
        [string]$Path
    )
    if ([string]::IsNullOrWhiteSpace($Path)) {
        return ''
    }
    $trimmed = $Path.Trim()
    if ($trimmed -match '^[A-Za-z]:[\\/]$') {
        return ($trimmed.Substring(0, 2) + '\')
    }
    return $trimmed.Replace('/', '\').TrimEnd('\')
}

function Format-RedactedReportLine {
    param(
        [AllowNull()]
        [AllowEmptyString()]
        [string]$Line = '',

        [AllowNull()]
        [AllowEmptyString()]
        [string]$UserProfile = $env:USERPROFILE,

        [AllowNull()]
        [AllowEmptyString()]
        [string]$UserName = $env:USERNAME
    )
    if ([string]::IsNullOrEmpty($Line)) {
        return ''
    }
    $redacted = $Line
    if (-not [string]::IsNullOrWhiteSpace($UserProfile)) {
        $normProfile = $UserProfile.TrimEnd('\', '/')
        if (-not [string]::IsNullOrWhiteSpace($normProfile)) {
            $escapedProfile = [regex]::Escape($normProfile)
            $redacted = [regex]::Replace($redacted, '(?i)' + $escapedProfile, '%USERPROFILE%')
            $slashProfile = [regex]::Escape($normProfile.Replace('\', '/'))
            $redacted = [regex]::Replace($redacted, '(?i)' + $slashProfile, '%USERPROFILE%')
        }
    }
    if (-not [string]::IsNullOrWhiteSpace($UserName) -and $UserName.Length -ge 2) {
        $escapedUser = [regex]::Escape($UserName)
        $redacted = [regex]::Replace($redacted, '(?i)(?<=[\\/]Users[\\/])' + $escapedUser + '(?=$|[\\/''"\s`])', '<redacted-user>')
    }
    return $redacted
}

function Add-ReportLine {
    param(
        [AllowEmptyString()]
        [string]$Line = ''
    )
    $redactedLine = Format-RedactedReportLine -Line $Line
    $script:ReportLines.Add($redactedLine) | Out-Null
    Write-Host $Line
}

function Write-SpikeReport {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path
    )
    $parent = Split-Path -Path $Path -Parent
    if (-not (Test-Path -LiteralPath $parent)) {
        New-Item -ItemType Directory -Path $parent -Force | Out-Null
    }
    $script:ReportLines | Set-Content -LiteralPath $Path -Encoding UTF8
    Write-Host ''
    Write-Host ("Report saved to: {0}" -f $Path) -ForegroundColor Green
}

function ConvertTo-WslNormalizedText {
    param(
        [AllowNull()]
        [AllowEmptyString()]
        [string]$RawText = ''
    )
    if ([string]::IsNullOrEmpty($RawText)) {
        return ''
    }
    # Strip NUL bytes (UTF-16LE artifacts from older wsl.exe builds) and UTF-8/16 BOM characters.
    $clean = $RawText.Replace([string][char]0, '').Replace([string][char]0xFEFF, '')
    return $clean.Replace("`r`n", "`n").Replace("`r", "`n")
}

function Test-ValidWslDistroName {
    param(
        [AllowNull()]
        [AllowEmptyString()]
        [string]$Name,

        [switch]$RequireClaudeFixPrefix
    )
    if ([string]::IsNullOrWhiteSpace($Name)) {
        return $false
    }
    if ($Name -cnotmatch '^[a-z0-9][a-z0-9_-]{1,62}$') {
        return $false
    }
    if ($RequireClaudeFixPrefix -and (-not $Name.StartsWith('claude-fix-', [System.StringComparison]::Ordinal))) {
        return $false
    }
    return $true
}

function Test-ValidSpikeSlug {
    param(
        [AllowNull()]
        [AllowEmptyString()]
        [string]$Slug
    )
    if ([string]::IsNullOrWhiteSpace($Slug)) {
        return $false
    }
    return ($Slug -cmatch '^[a-z0-9][a-z0-9-]{0,62}$')
}

function Test-ValidClaudeUri {
    param(
        [AllowNull()]
        [AllowEmptyString()]
        [string]$Candidate
    )
    if ([string]::IsNullOrWhiteSpace($Candidate) -or $Candidate.Length -gt 16384) {
        return $false
    }
    if (-not $Candidate.StartsWith('claude://', [System.StringComparison]::OrdinalIgnoreCase)) {
        return $false
    }
    foreach ($ch in $Candidate.ToCharArray()) {
        $code = [int]$ch
        if ($code -le 0x1F -or ($code -ge 0x7F -and $code -le 0x9F) -or $ch -eq '"' -or [char]::IsWhiteSpace($ch)) {
            return $false
        }
    }
    $parsed = $null
    if (-not [System.Uri]::TryCreate($Candidate, [System.UriKind]::Absolute, [ref]$parsed)) {
        return $false
    }
    return [string]::Equals($parsed.Scheme, 'claude', [System.StringComparison]::OrdinalIgnoreCase)
}

function ConvertTo-Win32CommandLineArgument {
    param(
        [AllowNull()]
        [AllowEmptyString()]
        [string]$Argument = '',

        [switch]$AlwaysQuote
    )
    if ($null -eq $Argument) {
        return '""'
    }
    if ($Argument.IndexOfAny([char[]]@([char]0, [char]10, [char]13)) -ge 0) {
        throw 'Command-line argument contains disallowed control characters (NUL, CR, or LF).'
    }
    if ($Argument.Length -eq 0) {
        return '""'
    }
    if (-not $AlwaysQuote -and $Argument -notmatch '[\s"]') {
        return $Argument
    }

    $sb = New-Object System.Text.StringBuilder
    $null = $sb.Append('"')
    $backslashes = 0
    foreach ($ch in $Argument.ToCharArray()) {
        if ($ch -eq '\') {
            $backslashes++
        }
        elseif ($ch -eq '"') {
            $null = $sb.Append('\', ($backslashes * 2) + 1)
            $null = $sb.Append('"')
            $backslashes = 0
        }
        else {
            if ($backslashes -gt 0) {
                $null = $sb.Append('\', $backslashes)
                $backslashes = 0
            }
            $null = $sb.Append($ch)
        }
    }
    if ($backslashes -gt 0) {
        $null = $sb.Append('\', $backslashes * 2)
    }
    $null = $sb.Append('"')
    return $sb.ToString()
}

function Format-WslLaunchArgumentList {
    param(
        [Parameter(Mandatory = $true)]
        [string]$TargetDistroName,

        [Parameter(Mandatory = $true)]
        [string]$ProfileSlug,

        [string]$LinuxUser = $script:SandboxUser,

        [AllowNull()]
        [AllowEmptyString()]
        [string]$ClaudeUri = ''
    )
    if (-not (Test-ValidWslDistroName -Name $TargetDistroName -RequireClaudeFixPrefix)) {
        throw ("Unsafe or non-claude-fix distro name: '{0}'" -f $TargetDistroName)
    }
    if (-not (Test-ValidSpikeSlug -Slug $ProfileSlug)) {
        throw ("Invalid profile slug: '{0}'" -f $ProfileSlug)
    }
    if ($LinuxUser -cnotmatch '^[a-z_][a-z0-9_-]{0,31}$' -or [string]::Equals($LinuxUser, 'root', [System.StringComparison]::OrdinalIgnoreCase)) {
        throw ("Invalid or privileged Linux username: '{0}'" -f $LinuxUser)
    }

    $tokens = New-Object 'System.Collections.Generic.List[string]'
    $tokens.Add('-d')
    $tokens.Add((ConvertTo-Win32CommandLineArgument -Argument $TargetDistroName))
    $tokens.Add('-u')
    $tokens.Add((ConvertTo-Win32CommandLineArgument -Argument $LinuxUser))
    $tokens.Add('--exec')
    $tokens.Add('/usr/local/bin/claude-fix-spike-launch')
    $tokens.Add((ConvertTo-Win32CommandLineArgument -Argument $ProfileSlug))

    if (-not [string]::IsNullOrEmpty($ClaudeUri)) {
        if (-not (Test-ValidClaudeUri -Candidate $ClaudeUri)) {
            throw ("Invalid or unsafe claude:// URI: '{0}'" -f $ClaudeUri)
        }
        $tokens.Add('--')
        $tokens.Add((ConvertTo-Win32CommandLineArgument -Argument $ClaudeUri -AlwaysQuote))
    }

    return ($tokens -join ' ')
}

function Get-HardenedWslConfContent {
    param(
        [string]$LinuxUser = $script:SandboxUser
    )
    if ($LinuxUser -cnotmatch '^[a-z_][a-z0-9_-]{0,31}$' -or [string]::Equals($LinuxUser, 'root', [System.StringComparison]::OrdinalIgnoreCase)) {
        throw ("Invalid or privileged Linux username: '{0}'" -f $LinuxUser)
    }
    $lines = @(
        '[boot]',
        'systemd=true',
        '',
        '[automount]',
        'enabled=false',
        '',
        '[interop]',
        'enabled=false',
        'appendWindowsPath=false',
        '',
        '[user]',
        ('default=' + $LinuxUser),
        ''
    )
    return ($lines -join "`n")
}

function Get-WslSpikeLauncherScriptContent {
    $lines = @(
        '#!/usr/bin/env bash',
        'set -euo pipefail',
        'if [[ $# -lt 1 ]]; then',
        '  echo "Usage: claude-fix-spike-launch <slug> [-- <claude-uri>]" >&2',
        '  exit 2',
        'fi',
        'slug="$1"',
        'shift',
        'if [[ ! "$slug" =~ ^[a-z0-9][a-z0-9-]{0,62}$ ]]; then',
        '  echo "Invalid slug: $slug" >&2',
        '  exit 2',
        'fi',
        'profile_dir="$HOME/.claude-spike/$slug"',
        'xdg_root="$profile_dir/xdg"',
        'mkdir -p "$profile_dir" "$xdg_root/config" "$xdg_root/cache" "$xdg_root/data"',
        'chmod 700 "$profile_dir"',
        'export XDG_CONFIG_HOME="$xdg_root/config"',
        'export XDG_CACHE_HOME="$xdg_root/cache"',
        'export XDG_DATA_HOME="$xdg_root/data"',
        'uri=""',
        'if [[ $# -gt 0 ]]; then',
        '  if [[ $# -eq 2 && "$1" == "--" ]]; then',
        '    uri="$2"',
        '  else',
        '    echo "Unexpected extra arguments" >&2',
        '    exit 2',
        '  fi',
        '  if [[ "$uri" != claude://* ]]; then',
        '    echo "Invalid URI scheme" >&2',
        '    exit 2',
        '  fi',
        'fi',
        'if ! command -v claude-desktop >/dev/null 2>&1; then',
        '  echo "claude-desktop binary is not installed in this distro." >&2',
        '  exit 127',
        'fi',
        'extra_flags=(--password-store=basic)',
        'if [[ -n "${WAYLAND_DISPLAY:-}" ]]; then',
        '  extra_flags+=(--ozone-platform=wayland --enable-features=UseOzonePlatform)',
        'fi',
        'if [[ -n "$uri" ]]; then',
        '  exec claude-desktop "--user-data-dir=$profile_dir" "${extra_flags[@]}" -- "$uri"',
        'else',
        '  exec claude-desktop "--user-data-dir=$profile_dir" "${extra_flags[@]}"',
        'fi',
        ''
    )
    return ($lines -join "`n")
}

function Get-WslXdgOpenBridgeScriptContent {
    $lines = @(
        '#!/usr/bin/env bash',
        'set -euo pipefail',
        'url="${1:-}"',
        'if [[ ! "$url" =~ ^https?:// ]]; then',
        '  echo "Blocked non-HTTP(S) URL in sandbox xdg-open." >&2',
        '  exit 1',
        'fi',
        'copied=0',
        'if command -v wl-copy >/dev/null 2>&1 && [[ -n "${WAYLAND_DISPLAY:-}" ]]; then',
        '  if printf "%s" "$url" | wl-copy 2>/dev/null; then copied=1; fi',
        'fi',
        'if [[ "$copied" -eq 0 ]] && command -v xclip >/dev/null 2>&1 && [[ -n "${DISPLAY:-}" ]]; then',
        '  if printf "%s" "$url" | xclip -selection clipboard 2>/dev/null; then copied=1; fi',
        'fi',
        'if command -v zenity >/dev/null 2>&1; then',
        '  msg="$(printf "Sign-in URL copied to your Windows clipboard!\n\nPaste (Ctrl+V) into your Windows browser to sign in:\n\n%s" "$url")"',
        '  zenity --info --width=540 --title="claude-fix Sandbox Sign-In" --no-markup --text="$msg" >/dev/null 2>&1 &',
        'fi',
        'exit 0',
        ''
    )
    return ($lines -join "`n")
}

function Get-WslConfigPrivacyStatus {
    param(
        [string]$WslConfigPath = (Join-Path $env:USERPROFILE '.wslconfig')
    )
    $exists = $false
    $networkingMode = 'nat (default)'
    $isMirrored = $false
    $nestedVirtualization = 'default'
    $readError = ''

    try {
        $exists = Test-Path -LiteralPath $WslConfigPath -PathType Leaf -ErrorAction Stop
        if ($exists) {
            $inWsl2Section = $false
            $rawLines = @(Get-Content -LiteralPath $WslConfigPath -ErrorAction Stop)
            foreach ($rawLine in $rawLines) {
                $trimmed = $rawLine.Trim()
                if ([string]::IsNullOrWhiteSpace($trimmed) -or $trimmed.StartsWith('#') -or $trimmed.StartsWith(';')) {
                    continue
                }
                if ($trimmed -match '^\[([^\]]+)\]$') {
                    $sectionName = $Matches[1].Trim()
                    $inWsl2Section = [string]::Equals($sectionName, 'wsl2', [System.StringComparison]::OrdinalIgnoreCase)
                    continue
                }
                if (-not $inWsl2Section) {
                    continue
                }
                if ($trimmed -match '^([^=]+)=(.*)$') {
                    $key = $Matches[1].Trim()
                    $val = ($Matches[2] -replace '[#;].*$', '').Trim()
                    if ([string]::Equals($key, 'networkingMode', [System.StringComparison]::OrdinalIgnoreCase)) {
                        $networkingMode = $val
                        $isMirrored = [string]::Equals($val, 'mirrored', [System.StringComparison]::OrdinalIgnoreCase)
                    }
                    elseif ([string]::Equals($key, 'nestedVirtualization', [System.StringComparison]::OrdinalIgnoreCase)) {
                        $nestedVirtualization = $val
                    }
                }
            }
        }
    }
    catch {
        $readError = $_.Exception.Message
    }

    return [pscustomobject]@{
        Path                 = $WslConfigPath
        Exists               = $exists
        NetworkingMode       = $networkingMode
        IsMirrored           = $isMirrored
        NestedVirtualization = $nestedVirtualization
        Error                = $readError
    }
}

function Resolve-WslImageFromDistributionInfo {
    param(
        [Parameter(Mandatory = $true)]
        [object]$ManifestObject,

        [string]$BaseDistroName = 'Ubuntu-24.04',

        [string]$Architecture = $env:PROCESSOR_ARCHITECTURE
    )
    if ($null -eq $ManifestObject -or $null -eq $ManifestObject.PSObject.Properties['ModernDistributions']) {
        return $null
    }
    $archNorm = if ([string]::IsNullOrWhiteSpace($Architecture)) { 'AMD64' } else { $Architecture.Trim().ToUpperInvariant() }
    $urlPropName = if ($archNorm -eq 'ARM64') { 'Arm64Url' } elseif ($archNorm -eq 'AMD64' -or $archNorm -eq 'X86_64') { 'Amd64Url' } else { throw ("Unsupported architecture: '{0}'" -f $Architecture) }

    $modern = $ManifestObject.ModernDistributions
    foreach ($familyProp in $modern.PSObject.Properties) {
        $entries = @($familyProp.Value)
        foreach ($entry in $entries) {
            if ($null -eq $entry -or $null -eq $entry.PSObject.Properties['Name']) {
                continue
            }
            if (-not [string]::Equals([string]$entry.Name, $BaseDistroName, [System.StringComparison]::OrdinalIgnoreCase)) {
                continue
            }
            if ($null -eq $entry.PSObject.Properties[$urlPropName]) {
                continue
            }
            $archObj = $entry.$urlPropName
            if ($null -eq $archObj -or [string]::IsNullOrWhiteSpace([string]$archObj.Url) -or [string]::IsNullOrWhiteSpace([string]$archObj.Sha256)) {
                continue
            }
            $url = ([string]$archObj.Url).Trim()
            $sha = ([string]$archObj.Sha256).Trim().ToLowerInvariant()
            if (-not $url.StartsWith('https://', [System.StringComparison]::OrdinalIgnoreCase) -or $sha -cnotmatch '^[0-9a-f]{64}$') {
                continue
            }
            $uriObj = $null
            if (-not [System.Uri]::TryCreate($url, [System.UriKind]::Absolute, [ref]$uriObj)) {
                continue
            }
            $fileName = [System.IO.Path]::GetFileName($uriObj.AbsolutePath)
            if ([string]::IsNullOrWhiteSpace($fileName) -or $fileName -eq '.' -or $fileName -eq '..' -or $fileName -cnotmatch '^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$') {
                $fileName = ($BaseDistroName.ToLowerInvariant() + '-' + $archNorm.ToLowerInvariant() + '.wsl')
            }
            return [pscustomobject]@{
                Source   = 'Microsoft DistributionInfo.json'
                FileName = $fileName
                Url      = $url
                Sha256   = $sha
            }
        }
    }
    return $null
}

function Resolve-UbuntuImageFromReleaseSum {
    param(
        [Parameter(Mandatory = $true)]
        [string[]]$Sha256Lines,

        [Parameter(Mandatory = $true)]
        [string]$BaseUrl,

        [string]$Architecture = $env:PROCESSOR_ARCHITECTURE
    )
    $archNorm = if ([string]::IsNullOrWhiteSpace($Architecture)) { 'AMD64' } else { $Architecture.Trim().ToUpperInvariant() }
    $archToken = if ($archNorm -eq 'ARM64') { 'arm64' } elseif ($archNorm -eq 'AMD64' -or $archNorm -eq 'X86_64') { 'amd64' } else { throw ("Unsupported architecture: '{0}'" -f $Architecture) }

    $wslPattern = ('^([0-9a-fA-F]{64})\s+\*?([^\s/\\]+-wsl-' + [regex]::Escape($archToken) + '\.wsl)$')
    $tarPattern = ('^([0-9a-fA-F]{64})\s+\*?([^\s/\\]+-wsl-' + [regex]::Escape($archToken) + '\.rootfs\.tar\.gz)$')

    $fallbackMatch = $null
    foreach ($line in $Sha256Lines) {
        $trimmed = if ($null -eq $line) { '' } else { $line.Trim() }
        if ($trimmed -match $wslPattern) {
            $sha = $Matches[1].ToLowerInvariant()
            $fileName = $Matches[2]
            return [pscustomobject]@{
                Source   = $BaseUrl
                FileName = $fileName
                Url      = ($BaseUrl.TrimEnd('/') + '/' + $fileName)
                Sha256   = $sha
            }
        }
        if ($null -eq $fallbackMatch -and $trimmed -match $tarPattern) {
            $fallbackMatch = [pscustomobject]@{
                Source   = $BaseUrl
                FileName = $Matches[2]
                Url      = ($BaseUrl.TrimEnd('/') + '/' + $Matches[2])
                Sha256   = $Matches[1].ToLowerInvariant()
            }
        }
    }
    return $fallbackMatch
}

function Get-WslProvisionArgumentList {
    param(
        [Parameter(Mandatory = $true)]
        [string]$TargetDistroName,

        [Parameter(Mandatory = $true)]
        [string]$InstallDir,

        [string]$BaseDistroName = 'Ubuntu-24.04',

        [AllowNull()]
        [AllowEmptyString()]
        [string]$LocalImagePath = ''
    )
    if (-not (Test-ValidWslDistroName -Name $TargetDistroName -RequireClaudeFixPrefix)) {
        throw ("Refusing to provision distro '{0}': spike distro name must start with 'claude-fix-'." -f $TargetDistroName)
    }
    if ([string]::IsNullOrWhiteSpace($InstallDir)) {
        throw 'InstallDir must not be empty.'
    }

    if (-not [string]::IsNullOrWhiteSpace($LocalImagePath)) {
        $ext = ([System.IO.Path]::GetExtension($LocalImagePath)).ToLowerInvariant()
        if ($ext -eq '.wsl') {
            return @('--install', '--from-file', $LocalImagePath, '--name', $TargetDistroName, '--location', $InstallDir, '--no-launch', '--version', '2')
        }
        return @('--import', $TargetDistroName, $InstallDir, $LocalImagePath, '--version', '2')
    }

    if ([string]::IsNullOrWhiteSpace($BaseDistroName) -or ($BaseDistroName -cnotmatch '^[A-Za-z0-9][A-Za-z0-9._-]{1,62}$')) {
        throw ("Invalid -BaseDistro name: '{0}'" -f $BaseDistroName)
    }

    return @('--install', $BaseDistroName, '--name', $TargetDistroName, '--location', $InstallDir, '--no-launch', '--version', '2')
}

function Test-SafeDeletionPath {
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

    $protected = New-Object 'System.Collections.Generic.List[string]'
    foreach ($candidate in @(
            $env:USERPROFILE,
            $env:APPDATA,
            $env:LOCALAPPDATA,
            $env:TEMP,
            $env:TMP,
            $env:WINDIR,
            $env:ProgramFiles,
            ${env:ProgramFiles(x86)},
            $env:ProgramData
        )) {
        if (-not [string]::IsNullOrWhiteSpace($candidate)) {
            $protected.Add($candidate) | Out-Null
        }
    }
    if (-not [string]::IsNullOrWhiteSpace($env:APPDATA)) {
        $protected.Add((Join-Path $env:APPDATA 'Claude')) | Out-Null
    }
    foreach ($special in @('Desktop', 'MyDocuments', 'Programs', 'StartMenu', 'Startup')) {
        $sp = [System.Environment]::GetFolderPath($special)
        if (-not [string]::IsNullOrWhiteSpace($sp)) {
            $protected.Add($sp) | Out-Null
        }
    }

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
            Write-Verbose ("Skipping protected path candidate '{0}': {1}" -f $prot, $_.Exception.Message)
        }
    }

    return $true
}

function Remove-DirectorySafely {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)]
        [string]$LiteralPath,

        [Parameter(Mandatory = $true)]
        [string]$Reason
    )
    if (-not (Test-SafeDeletionPath -Path $LiteralPath)) {
        Write-Warning ("Refusing to delete unsafe or protected path: '{0}'" -f $LiteralPath)
        return $false
    }
    $fullPath = Format-NormalizedPath -Path ([System.IO.Path]::GetFullPath($LiteralPath))
    if (-not (Test-Path -LiteralPath $fullPath)) {
        return $false
    }
    if (-not $PSCmdlet.ShouldProcess($fullPath, $Reason)) {
        return $false
    }

    $rootItem = Get-Item -LiteralPath $fullPath -Force -ErrorAction Stop
    if (($rootItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
        [System.IO.Directory]::Delete($fullPath, $false)
        return $true
    }

    # Detach child directory junctions/reparse points first so PS 5.1 Remove-Item never traverses outside.
    $stack = New-Object 'System.Collections.Generic.Stack[string]'
    $stack.Push($fullPath)
    while ($stack.Count -gt 0) {
        $curr = $stack.Pop()
        $children = @(Get-ChildItem -LiteralPath $curr -Directory -Force -ErrorAction Stop)
        foreach ($child in $children) {
            if (($child.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
                [System.IO.Directory]::Delete($child.FullName, $false)
            }
            else {
                $stack.Push($child.FullName)
            }
        }
    }

    Remove-Item -LiteralPath $fullPath -Recurse -Force -ErrorAction Stop
    return $true
}

function Get-WslExecutablePath {
    $candidates = New-Object 'System.Collections.Generic.List[string]'
    if (-not [string]::IsNullOrWhiteSpace($env:WINDIR)) {
        $candidates.Add((Join-Path $env:WINDIR 'System32\wsl.exe')) | Out-Null
    }
    foreach ($pfEnv in @('ProgramFiles', 'ProgramW6432')) {
        $pf = [System.Environment]::GetEnvironmentVariable($pfEnv)
        if (-not [string]::IsNullOrWhiteSpace($pf)) {
            $candidates.Add((Join-Path $pf 'WSL\wsl.exe')) | Out-Null
        }
    }
    foreach ($cand in $candidates) {
        if (Test-Path -LiteralPath $cand -PathType Leaf) {
            return $cand
        }
    }
    return $null
}

function Invoke-WslProcess {
    param(
        [Parameter(Mandatory = $true)]
        [string[]]$Arguments,

        [AllowNull()]
        [string]$StandardInput = $null,

        [int]$TimeoutMs = 120000
    )
    $wslExe = Get-WslExecutablePath
    if ([string]::IsNullOrEmpty($wslExe)) {
        return [pscustomobject]@{
            Success  = $false
            ExitCode = -1
            StdOut   = ''
            StdErr   = 'wsl.exe was not found on this machine.'
        }
    }

    $escapedArgs = @($Arguments | ForEach-Object { ConvertTo-Win32CommandLineArgument -Argument $_ })
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $wslExe
    $psi.Arguments = ($escapedArgs -join ' ')
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.RedirectStandardInput = ($null -ne $StandardInput)
    $psi.EnvironmentVariables['WSL_UTF8'] = '1'

    $proc = New-Object System.Diagnostics.Process
    $proc.StartInfo = $psi
    try {
        $null = $proc.Start()
        if ($null -ne $StandardInput) {
            $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
            $bytes = $utf8NoBom.GetBytes($StandardInput)
            $proc.StandardInput.BaseStream.Write($bytes, 0, $bytes.Length)
            $proc.StandardInput.BaseStream.Flush()
            $proc.StandardInput.Close()
        }

        $stdoutTask = $proc.StandardOutput.ReadToEndAsync()
        $stderrTask = $proc.StandardError.ReadToEndAsync()
        $exited = $proc.WaitForExit($TimeoutMs)
        if (-not $exited) {
            try { $proc.Kill() } catch { Write-Verbose 'Could not kill timed-out wsl.exe process.' }
            return [pscustomobject]@{
                Success  = $false
                ExitCode = -2
                StdOut   = ''
                StdErr   = ("wsl.exe timed out after {0} ms." -f $TimeoutMs)
            }
        }

        $stdout = ConvertTo-WslNormalizedText -RawText $stdoutTask.GetAwaiter().GetResult()
        $stderr = ConvertTo-WslNormalizedText -RawText $stderrTask.GetAwaiter().GetResult()
        return [pscustomobject]@{
            Success  = ($proc.ExitCode -eq 0)
            ExitCode = $proc.ExitCode
            StdOut   = $stdout.Trim()
            StdErr   = $stderr.Trim()
        }
    }
    finally {
        $proc.Dispose()
    }
}

function Get-WslDistroList {
    param(
        [switch]$RunningOnly
    )
    $argsList = if ($RunningOnly) { @('--list', '--running', '--quiet') } else { @('--list', '--quiet') }
    $res = Invoke-WslProcess -Arguments $argsList -TimeoutMs 15000
    if (-not $res.Success) {
        return [pscustomobject]@{
            Success = $false
            Distros = @()
            Error   = if (-not [string]::IsNullOrWhiteSpace($res.StdErr)) { $res.StdErr } else { $res.StdOut }
        }
    }
    $names = @($res.StdOut -split "`n" | ForEach-Object { $_.Trim() } | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    return [pscustomobject]@{
        Success = $true
        Distros = $names
        Error   = ''
    }
}

function Get-HostClaudeAuditInfo {
    $packages = @()
    try {
        $packages = @(Get-AppxPackage -Name '*Claude*' -ErrorAction SilentlyContinue | Sort-Object Version -Descending)
    }
    catch {
        Write-Verbose ("Get-AppxPackage failed: {0}" -f $_.Exception.Message)
    }

    $results = New-Object 'System.Collections.Generic.List[object]'
    foreach ($pkg in $packages) {
        $umberPath = ''
        $umberFound = $false
        if (-not [string]::IsNullOrWhiteSpace($pkg.InstallLocation) -and (Test-Path -LiteralPath $pkg.InstallLocation)) {
            $candidates = @(
                (Join-Path $pkg.InstallLocation 'app\resources\umber-finch.bin'),
                (Join-Path $pkg.InstallLocation 'resources\umber-finch.bin'),
                (Join-Path $pkg.InstallLocation 'app\resources\umberfinch.bin')
            )
            foreach ($cand in $candidates) {
                if (Test-Path -LiteralPath $cand -PathType Leaf) {
                    $umberFound = $true
                    $umberPath = $cand
                    break
                }
            }
        }
        $results.Add([pscustomobject]@{
            Name            = $pkg.Name
            Version         = [string]$pkg.Version
            InstallLocation = [string]$pkg.InstallLocation
            UmberFinchFound = $umberFound
            UmberFinchPath  = $umberPath
        }) | Out-Null
    }
    return @($results.ToArray())
}

function Invoke-WslInspect {
    param(
        [Parameter(Mandatory = $true)]
        [string]$TargetDistroName
    )
    Add-ReportLine '# claude-fix-windows Phase 0 WSL2 Sandbox Spike Report'
    Add-ReportLine ''
    Add-ReportLine '> **Privacy notice:** Local `%USERPROFILE%` paths and Windows usernames are automatically redacted before saving `report.md`.'
    Add-ReportLine ''
    Add-ReportLine ('- **Timestamp (UTC):** {0}' -f [DateTime]::UtcNow.ToString('o'))
    Add-ReportLine ('- **Mode:** `{0}`' -f $Mode)
    Add-ReportLine ('- **Target Spike Distro:** `{0}`' -f $TargetDistroName)
    Add-ReportLine ('- **PowerShell:** `{0}` ({1})' -f $PSVersionTable.PSVersion, $PSVersionTable.PSEdition)

    try {
        $os = Get-CimInstance -ClassName Win32_OperatingSystem -ErrorAction Stop
        Add-ReportLine ('- **Windows OS:** {0} (Version `{1}`, Build `{2}`, Arch `{3}`)' -f $os.Caption, $os.Version, $os.BuildNumber, $env:PROCESSOR_ARCHITECTURE)
    }
    catch {
        Add-ReportLine ('- **Windows OS:** (CIM unavailable: {0})' -f $_.Exception.Message)
    }
    Add-ReportLine ''

    Add-ReportLine '## 1. WSL2 & WSLg Readiness'
    $wslExe = Get-WslExecutablePath
    if ([string]::IsNullOrEmpty($wslExe)) {
        Add-ReportLine '- **wsl.exe:** NOT FOUND. Run `wsl --install --no-distribution` in an elevated terminal and reboot.'
    }
    else {
        Add-ReportLine ('- **wsl.exe:** `{0}`' -f $wslExe)
        $verRes = Invoke-WslProcess -Arguments @('--version') -TimeoutMs 15000
        if ($verRes.Success -and -not [string]::IsNullOrWhiteSpace($verRes.StdOut)) {
            Add-ReportLine '- **wsl --version:**'
            foreach ($line in ($verRes.StdOut -split "`n")) {
                if (-not [string]::IsNullOrWhiteSpace($line)) {
                    Add-ReportLine ('  - {0}' -f $line.Trim())
                }
            }
        }
        else {
            $statusRes = Invoke-WslProcess -Arguments @('--status') -TimeoutMs 15000
            Add-ReportLine ('- **wsl --status (Exit {0}):** {1}' -f $statusRes.ExitCode, ($statusRes.StdOut -replace "`n", ' | '))
        }

        $allDistros = Get-WslDistroList
        $runningDistros = Get-WslDistroList -RunningOnly
        if ($allDistros.Success) {
            $listSummary = if ($allDistros.Distros.Count -gt 0) { ($allDistros.Distros -join ', ') } else { '(none)' }
            $spikeExists = ($allDistros.Distros -contains $TargetDistroName)
            Add-ReportLine ('- **Installed distros:** {0}' -f $listSummary)
            Add-ReportLine ('- **Spike distro `{0}` exists:** `{1}`' -f $TargetDistroName, $spikeExists)
        }
        else {
            Add-ReportLine ('- **Installed distros:** Error ({0})' -f $allDistros.Error)
        }
        if ($runningDistros.Success) {
            $runSummary = if ($runningDistros.Distros.Count -gt 0) { ($runningDistros.Distros -join ', ') } else { '(none)' }
            Add-ReportLine ('- **Running distros:** {0}' -f $runSummary)
        }
    }
    Add-ReportLine ''

    Add-ReportLine '## 2. Global `.wslconfig` Privacy Check'
    $wslCfg = Get-WslConfigPrivacyStatus
    if (-not [string]::IsNullOrWhiteSpace($wslCfg.Error)) {
        Add-ReportLine ('- **Could not inspect `%USERPROFILE%\.wslconfig`:** {0}' -f $wslCfg.Error)
    }
    else {
        Add-ReportLine ('- **File exists (`%USERPROFILE%\.wslconfig`):** `{0}`' -f $wslCfg.Exists)
        Add-ReportLine ('- **networkingMode:** `{0}`' -f $wslCfg.NetworkingMode)
        if ($wslCfg.IsMirrored) {
            Add-ReportLine '- **WARNING:** `networkingMode=mirrored` shares host Windows loopback/listening ports with WSL2. For strongest isolation, remove `networkingMode=mirrored` or set `networkingMode=nat`.'
        }
        Add-ReportLine ('- **nestedVirtualization:** `{0}`' -f $wslCfg.NestedVirtualization)
    }
    Add-ReportLine ''

    Add-ReportLine '## 3. Host Windows Claude Desktop Audit'
    $hostAudit = @(Get-HostClaudeAuditInfo)
    if ($hostAudit.Count -eq 0) {
        Add-ReportLine '- No MSIX Claude Desktop package detected on the Windows host.'
    }
    else {
        foreach ($pkg in $hostAudit) {
            Add-ReportLine ('- **Package:** `{0}` version `{1}`' -f $pkg.Name, $pkg.Version)
            Add-ReportLine ('  - **`umber-finch.bin` present on disk:** `{0}`' -f $pkg.UmberFinchFound)
            if ($pkg.UmberFinchFound) {
                Add-ReportLine ('  - **WARNING:** Found `{0}` — update Claude Desktop to `v20.3155.2` or later.' -f $pkg.UmberFinchPath)
            }
        }
    }
    Add-ReportLine ''
}

function Get-VerifiedWslImage {
    param(
        [Parameter(Mandatory = $true)]
        [string]$RootPath,

        [string]$BaseDistroName = 'Ubuntu-24.04',

        [string]$OverrideRootfsPath = ''
    )
    if (-not [string]::IsNullOrWhiteSpace($OverrideRootfsPath)) {
        if (-not (Test-Path -LiteralPath $OverrideRootfsPath -PathType Leaf)) {
            throw ("Specified -RootfsPath does not exist: '{0}'" -f $OverrideRootfsPath)
        }
        return [System.IO.Path]::GetFullPath($OverrideRootfsPath)
    }

    if (-not (Test-Path -LiteralPath $RootPath)) {
        New-Item -ItemType Directory -Path $RootPath -Force | Out-Null
    }

    $spec = $null
    $prevProgress = $ProgressPreference
    try {
        $ProgressPreference = 'SilentlyContinue'
        try {
            $tlsProtocols = [System.Net.SecurityProtocolType]::Tls12
            if ([System.Enum]::IsDefined([System.Net.SecurityProtocolType], 'Tls13')) {
                $tlsProtocols = $tlsProtocols -bor [System.Net.SecurityProtocolType]::Tls13
            }
            [System.Net.ServicePointManager]::SecurityProtocol = $tlsProtocols
        }
        catch {
            Write-Verbose ("Could not enforce TLS 1.2+ SecurityProtocol: {0}" -f $_.Exception.Message)
        }

        try {
            Add-ReportLine ('- Resolving `{0}` image from Microsoft `DistributionInfo.json`...' -f $BaseDistroName)
            $manifestResp = Invoke-WebRequest -Uri $script:MicrosoftWslManifestUrl -TimeoutSec 25 -UseBasicParsing
            $manifestObj = $manifestResp.Content | ConvertFrom-Json
            $spec = Resolve-WslImageFromDistributionInfo -ManifestObject $manifestObj -BaseDistroName $BaseDistroName
        }
        catch {
            Add-ReportLine ('- Microsoft manifest lookup failed ({0}); trying Canonical Ubuntu 24.04 fallback...' -f $_.Exception.Message)
        }

        if ($null -eq $spec -and [string]::Equals($BaseDistroName, 'Ubuntu-24.04', [System.StringComparison]::OrdinalIgnoreCase)) {
            $archNorm = if ([string]::IsNullOrWhiteSpace($env:PROCESSOR_ARCHITECTURE)) { 'AMD64' } else { $env:PROCESSOR_ARCHITECTURE.Trim().ToUpperInvariant() }
            $canonicalBase = if ($archNorm -eq 'ARM64') { 'https://cdimages.ubuntu.com/releases/24.04/release' } else { 'https://releases.ubuntu.com/24.04' }
            $sumsUrl = $canonicalBase + '/SHA256SUMS'
            Add-ReportLine ('- Fetching Canonical `SHA256SUMS` from `{0}`...' -f $sumsUrl)
            $sumsResp = Invoke-WebRequest -Uri $sumsUrl -TimeoutSec 25 -UseBasicParsing
            $sumsLines = @($sumsResp.Content -split "`r?`n")
            $spec = Resolve-UbuntuImageFromReleaseSum -Sha256Lines $sumsLines -BaseUrl $canonicalBase
        }

        if ($null -eq $spec) {
            throw ("Could not resolve an official WSL image URL + SHA256 for '{0}'. Pass -RootfsPath with a local .wsl or .tar.gz image." -f $BaseDistroName)
        }

        $imagePath = Join-Path $RootPath $spec.FileName
        if (Test-Path -LiteralPath $imagePath -PathType Leaf) {
            $existingHash = (Get-FileHash -LiteralPath $imagePath -Algorithm SHA256).Hash.ToLowerInvariant()
            if ($existingHash -eq $spec.Sha256) {
                Add-ReportLine ('- Reusing verified cached WSL image: `{0}` (SHA256 matches).' -f $spec.FileName)
                return $imagePath
            }
            Add-ReportLine '- Cached WSL image hash mismatch; re-downloading...'
        }

        Add-ReportLine ('- Downloading `{0}` from `{1}` (via PowerShell HTTPS; bypasses wsl.exe WinINet)...' -f $spec.FileName, $spec.Url)
        Invoke-WebRequest -Uri $spec.Url -OutFile $imagePath -UseBasicParsing

        $actualHash = (Get-FileHash -LiteralPath $imagePath -Algorithm SHA256).Hash.ToLowerInvariant()
        if ($actualHash -ne $spec.Sha256) {
            Remove-Item -LiteralPath $imagePath -Force -ErrorAction SilentlyContinue
            throw ("SHA256 mismatch for '{0}'. Expected {1}, got {2}." -f $spec.FileName, $spec.Sha256, $actualHash)
        }
        Add-ReportLine ('- Verified image SHA256 (`{0}...`, source: `{1}`).' -f $actualHash.Substring(0, 16), $spec.Source)
        return $imagePath
    }
    finally {
        $ProgressPreference = $prevProgress
    }
}

function Write-WslLinuxFile {
    param(
        [Parameter(Mandatory = $true)]
        [string]$TargetDistroName,

        [Parameter(Mandatory = $true)]
        [string]$LinuxPath,

        [Parameter(Mandatory = $true)]
        [string]$Content,

        [string]$ModeOctal = '0644'
    )
    if ($LinuxPath -cnotmatch '^/[A-Za-z0-9._/-]+$') {
        throw ("Unsafe Linux target path: '{0}'" -f $LinuxPath)
    }
    if ($ModeOctal -cnotmatch '^[0-7]{3,4}$') {
        throw ("Invalid octal mode: '{0}'" -f $ModeOctal)
    }
    # Normalize to LF-only and strip any leading UTF-8 BOM, then transfer via pure ASCII base64
    # so Linux shebang scripts (#!) are guaranteed byte-exact with zero BOM/CRLF artifacts.
    $cleanContent = ($Content.TrimStart([char]0xFEFF) -replace "`r`n", "`n" -replace "`r", "`n")
    $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
    $b64 = [System.Convert]::ToBase64String($utf8NoBom.GetBytes($cleanContent))
    $cmd = ('base64 -d > "{0}" && chmod {1} "{0}"' -f $LinuxPath, $ModeOctal)
    $res = Invoke-WslProcess -Arguments @('-d', $TargetDistroName, '-u', 'root', '--', 'bash', '-ec', $cmd) -StandardInput ($b64 + "`n") -TimeoutMs 30000
    if (-not $res.Success) {
        throw ("Failed writing '{0}' inside '{1}': {2}" -f $LinuxPath, $TargetDistroName, $res.StdErr)
    }
}

function Invoke-WslProvision {
    param(
        [Parameter(Mandatory = $true)]
        [string]$TargetDistroName,

        [Parameter(Mandatory = $true)]
        [string]$RootPath,

        [string]$BaseDistroName = 'Ubuntu-24.04',

        [string]$OverrideRootfsPath = '',

        [switch]$SkipClaude
    )
    Add-ReportLine '## 4. Provisioning Throwaway WSL2 Sandbox Distro'
    if (-not (Test-ValidWslDistroName -Name $TargetDistroName -RequireClaudeFixPrefix)) {
        throw ("Refusing to provision distro '{0}': spike distro name must start with 'claude-fix-'." -f $TargetDistroName)
    }

    $existing = Get-WslDistroList
    if (-not $existing.Success) {
        throw ("Could not list WSL distros: {0}" -f $existing.Error)
    }
    if ($existing.Distros -contains $TargetDistroName) {
        throw ("Distro '{0}' already exists. Run -Mode VerifyIsolation, -Mode LaunchTest, or -Mode Cleanup first." -f $TargetDistroName)
    }

    $resolvedLocalImage = Get-VerifiedWslImage -RootPath $RootPath -BaseDistroName $BaseDistroName -OverrideRootfsPath $OverrideRootfsPath

    $installDir = Join-Path $RootPath 'distro'
    if (-not (Test-Path -LiteralPath $installDir)) {
        New-Item -ItemType Directory -Path $installDir -Force | Out-Null
    }

    $provArgs = Get-WslProvisionArgumentList -TargetDistroName $TargetDistroName -InstallDir $installDir -BaseDistroName $BaseDistroName -LocalImagePath $resolvedLocalImage
    Add-ReportLine ('- Provisioning `{0}` offline from `{1}` into `{2}` (WSL 2)...' -f $TargetDistroName, $resolvedLocalImage, $installDir)

    $importRes = Invoke-WslProcess -Arguments $provArgs -TimeoutMs 600000
    if (-not $importRes.Success) {
        throw ("WSL provisioning failed (Exit {0}): {1} {2}" -f $importRes.ExitCode, $importRes.StdOut, $importRes.StdErr)
    }
    Add-ReportLine '- Distro provisioning succeeded.'

    Add-ReportLine '- Writing hardened `/etc/wsl.conf` (`automount=false`, `interop=false`, `appendWindowsPath=false`, `default=claude`)...'
    $wslConf = Get-HardenedWslConfContent -LinuxUser $script:SandboxUser
    Write-WslLinuxFile -TargetDistroName $TargetDistroName -LinuxPath '/etc/wsl.conf' -Content $wslConf -ModeOctal '0644'

    Add-ReportLine ('- Creating non-root user `{0}` and installing `/usr/local/bin/claude-fix-spike-launch`...' -f $script:SandboxUser)
    $setupUserCmd = 'id -u claude >/dev/null 2>&1 || useradd -m -s /bin/bash claude; mkdir -p /home/claude/.claude-spike; chown -R claude:claude /home/claude/.claude-spike; chmod 700 /home/claude/.claude-spike'
    $userRes = Invoke-WslProcess -Arguments @('-d', $TargetDistroName, '-u', 'root', '--', 'bash', '-ec', $setupUserCmd) -TimeoutMs 60000
    if (-not $userRes.Success) {
        throw ("Failed creating non-root user: {0}" -f $userRes.StdErr)
    }

    Write-WslLinuxFile -TargetDistroName $TargetDistroName -LinuxPath '/usr/local/bin/claude-fix-spike-launch' -Content (Get-WslSpikeLauncherScriptContent) -ModeOctal '0755'
    Write-WslLinuxFile -TargetDistroName $TargetDistroName -LinuxPath '/usr/local/bin/xdg-open' -Content (Get-WslXdgOpenBridgeScriptContent) -ModeOctal '0755'

    Add-ReportLine '- Terminating spike distro so `/etc/wsl.conf` takes effect cleanly...'
    $termRes = Invoke-WslProcess -Arguments @('--terminate', $TargetDistroName) -TimeoutMs 30000
    if (-not $termRes.Success) {
        Add-ReportLine ('- Warning: `wsl --terminate` returned Exit {0}: {1}' -f $termRes.ExitCode, $termRes.StdErr)
    }

    if (-not $SkipClaude) {
        Add-ReportLine '- Installing Anthropic official Linux `claude-desktop` APT repository & package (this may take 1-3 minutes)...'
        $aptInstallScript = @(
            'set -euo pipefail',
            'export DEBIAN_FRONTEND=noninteractive',
            'apt-get update -qq',
            'apt-get install -y -qq ca-certificates curl gnupg libsecret-1-0 gnome-keyring dbus-x11 wl-clipboard xclip zenity',
            'install -d -m 0755 /usr/share/keyrings',
            'curl --proto ''=https'' --tlsv1.2 -fsSLo /usr/share/keyrings/claude-desktop-archive-keyring.asc https://downloads.claude.ai/claude-desktop/key.asc',
            'echo "deb [signed-by=/usr/share/keyrings/claude-desktop-archive-keyring.asc] https://downloads.claude.ai/claude-desktop/apt/stable stable main" > /etc/apt/sources.list.d/claude-desktop.list',
            'apt-get update -qq',
            'apt-get install -y claude-desktop'
        ) -join "`n"
        $aptRes = Invoke-WslProcess -Arguments @('-d', $TargetDistroName, '-u', 'root', '--', 'bash', '-s') -StandardInput $aptInstallScript -TimeoutMs 600000
        if (-not $aptRes.Success) {
            Add-ReportLine ('- **APT install FAILED (Exit {0}):**' -f $aptRes.ExitCode)
            if (-not [string]::IsNullOrWhiteSpace($aptRes.StdErr)) {
                Add-ReportLine ('  - StdErr: `{0}`' -f ($aptRes.StdErr -replace "`n", ' | '))
            }
            throw 'Failed installing claude-desktop inside spike distro.'
        }
        Add-ReportLine '- Installed `claude-desktop` inside spike distro.'
    }
    else {
        Add-ReportLine '- Skipped `claude-desktop` APT installation (`-SkipClaudeInstall`).'
    }
    Add-ReportLine ''
}

function Invoke-WslVerifyIsolation {
    param(
        [Parameter(Mandatory = $true)]
        [string]$TargetDistroName
    )
    Add-ReportLine '## 5. Isolation Verification Probes (Inside WSL2 Sandbox)'
    $probeScript = @(
        'set -u',
        'echo "WHOAMI=$(whoami)"',
        'echo "UID=$(id -u)"',
        'if [[ -d /mnt/c ]] && [[ -n "$(ls -A /mnt/c 2>/dev/null)" ]]; then echo "MNT_C=EXPOSED"; else echo "MNT_C=BLOCKED"; fi',
        'if command -v powershell.exe >/dev/null 2>&1 || /mnt/c/Windows/System32/WindowsPowerShell/v1.0/powershell.exe -NoProfile -Command "1" >/dev/null 2>&1; then echo "INTEROP=EXPOSED"; else echo "INTEROP=BLOCKED"; fi',
        'if echo "$PATH" | grep -qi "/mnt/"; then echo "WIN_PATH=EXPOSED"; else echo "WIN_PATH=BLOCKED"; fi',
        'if [[ -d /mnt/wslg ]]; then echo "WSLG=AVAILABLE"; else echo "WSLG=MISSING"; fi',
        'echo "DISPLAY=${DISPLAY:-unset}"',
        'echo "WAYLAND_DISPLAY=${WAYLAND_DISPLAY:-unset}"',
        'if command -v claude-desktop >/dev/null 2>&1; then echo "CLAUDE_BIN=$(command -v claude-desktop)"; else echo "CLAUDE_BIN=MISSING"; fi',
        'if [[ -r /sys/class/dmi/id/sys_vendor ]]; then echo "DMI_VENDOR=$(cat /sys/class/dmi/id/sys_vendor 2>/dev/null)"; else echo "DMI_VENDOR=UNAVAILABLE"; fi',
        'echo "WSL_CONF_AUTOMOUNT=$(grep -i "^enabled=" /etc/wsl.conf | head -n 1 || true)"'
    ) -join "`n"

    $probeRes = Invoke-WslProcess -Arguments @('-d', $TargetDistroName, '-u', $script:SandboxUser, '--', 'bash', '-s') -StandardInput $probeScript -TimeoutMs 60000
    if (-not $probeRes.Success) {
        Add-ReportLine ('- **Probe failed (Exit {0}):** {1}' -f $probeRes.ExitCode, $probeRes.StdErr)
        return
    }

    $kv = @{}
    foreach ($line in ($probeRes.StdOut -split "`n")) {
        if ($line -match '^([A-Z0-9_]+)=(.*)$') {
            $kv[$Matches[1]] = $Matches[2].Trim()
        }
    }

    $checks = @(
        [pscustomobject]@{ Check = 'Non-root user (`claude`)'; Value = ("{0} (uid={1})" -f $kv['WHOAMI'], $kv['UID']); Pass = ($kv['WHOAMI'] -eq $script:SandboxUser -and $kv['UID'] -ne '0') },
        [pscustomobject]@{ Check = 'Windows `C:\` hidden (`automount=false`)'; Value = $kv['MNT_C']; Pass = ($kv['MNT_C'] -eq 'BLOCKED') },
        [pscustomobject]@{ Check = 'Windows `.exe` blocked (`interop=false`)'; Value = $kv['INTEROP']; Pass = ($kv['INTEROP'] -eq 'BLOCKED') },
        [pscustomobject]@{ Check = 'Windows `PATH` stripped (`appendWindowsPath=false`)'; Value = $kv['WIN_PATH']; Pass = ($kv['WIN_PATH'] -eq 'BLOCKED') },
        [pscustomobject]@{ Check = 'WSLg GUI bridge available'; Value = ("{0} (DISPLAY={1}, WAYLAND={2})" -f $kv['WSLG'], $kv['DISPLAY'], $kv['WAYLAND_DISPLAY']); Pass = ($kv['WSLG'] -eq 'AVAILABLE') },
        [pscustomobject]@{ Check = 'Linux `claude-desktop` installed'; Value = $kv['CLAUDE_BIN']; Pass = ($kv['CLAUDE_BIN'] -ne 'MISSING' -and -not [string]::IsNullOrWhiteSpace($kv['CLAUDE_BIN'])) }
    )

    foreach ($c in $checks) {
        $badge = if ($c.Pass) { 'PASS' } else { 'FAIL' }
        Add-ReportLine ('- **[{0}] {1}:** `{2}`' -f $badge, $c.Check, $c.Value)
    }
    if ($kv.ContainsKey('DMI_VENDOR')) {
        Add-ReportLine ('- **DMI vendor visible inside VM:** `{0}`' -f $kv['DMI_VENDOR'])
    }
    Add-ReportLine ''
}

function Invoke-WslSpikeProfileLaunch {
    param(
        [Parameter(Mandatory = $true)]
        [string]$TargetDistroName,

        [Parameter(Mandatory = $true)]
        [string]$ProfileSlug,

        [string]$ClaudeUri = ''
    )
    $wslExe = Get-WslExecutablePath
    if ([string]::IsNullOrEmpty($wslExe)) {
        throw 'wsl.exe not found.'
    }
    $argString = Format-WslLaunchArgumentList -TargetDistroName $TargetDistroName -ProfileSlug $ProfileSlug -ClaudeUri $ClaudeUri

    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $wslExe
    $psi.Arguments = $argString
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.EnvironmentVariables['WSL_UTF8'] = '1'

    $proc = [System.Diagnostics.Process]::Start($psi)
    return [pscustomobject]@{
        Process   = $proc
        ProcessId = if ($null -ne $proc) { $proc.Id } else { $null }
        Arguments = $argString
    }
}

function Invoke-WslLaunchTest {
    param(
        [Parameter(Mandatory = $true)]
        [string]$TargetDistroName,

        [int]$DelaySeconds = 8,

        [switch]$RunSecondInstanceTest
    )
    Add-ReportLine '## 6. Multi-Profile Launch & One-Way OAuth Forwarding Test (WSL2)'
    $p1 = Invoke-WslSpikeProfileLaunch -TargetDistroName $TargetDistroName -ProfileSlug 'profile-a'
    Add-ReportLine ('- Launched **profile-a** via `wsl.exe` (Host PID `{0}`)' -f $p1.ProcessId)
    Start-Sleep -Seconds $DelaySeconds

    $p2 = Invoke-WslSpikeProfileLaunch -TargetDistroName $TargetDistroName -ProfileSlug 'profile-b'
    Add-ReportLine ('- Launched **profile-b** via `wsl.exe` (Host PID `{0}`)' -f $p2.ProcessId)
    Start-Sleep -Seconds $DelaySeconds

    $statusScript = @(
        'for s in profile-a profile-b; do',
        '  d="$HOME/.claude-spike/$s"',
        '  lock="none"',
        '  if [[ -e "$d/SingletonLock" || -L "$d/SingletonLock" ]]; then lock="SingletonLock"; elif [[ -e "$d/lockfile" ]]; then lock="lockfile"; fi',
        '  pids="$(pgrep -f "user-data-dir=$d" | tr "\n" "," | sed "s/,$//")"',
        '  echo "PROFILE=$s|LOCK=$lock|PIDS=${pids:-none}"',
        'done'
    ) -join "`n"
    $st = Invoke-WslProcess -Arguments @('-d', $TargetDistroName, '-u', $script:SandboxUser, '--', 'bash', '-s') -StandardInput $statusScript -TimeoutMs 20000
    if ($st.Success) {
        foreach ($line in ($st.StdOut -split "`n")) {
            if (-not [string]::IsNullOrWhiteSpace($line)) {
                Add-ReportLine ('- Observed inside WSL2: `{0}`' -f $line.Trim())
            }
        }
    }

    if ($RunSecondInstanceTest) {
        Add-ReportLine '### One-Way `claude://` Forwarding Test (Windows -> WSL2)'
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        $p3 = Invoke-WslSpikeProfileLaunch -TargetDistroName $TargetDistroName -ProfileSlug 'profile-a' -ClaudeUri 'claude://claude-fix-spike-test'
        $exited = $p3.Process.WaitForExit(10000)
        $sw.Stop()
        if ($exited) {
            Add-ReportLine ('- Forwarded URI process (Host PID `{0}`) exited in **{1} ms** with ExitCode `{2}` (expected quick handoff to `profile-a`).' -f $p3.ProcessId, $sw.ElapsedMilliseconds, $p3.Process.ExitCode)
        }
        else {
            Add-ReportLine ('- Forwarded URI process (Host PID `{0}`) did NOT exit within 10s.' -f $p3.ProcessId)
        }
    }
    Add-ReportLine ''
}

function Invoke-WslCleanup {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)]
        [string]$TargetDistroName,

        [Parameter(Mandatory = $true)]
        [string]$RootPath,

        [switch]$ForceCleanup
    )
    if (-not (Test-ValidWslDistroName -Name $TargetDistroName -RequireClaudeFixPrefix)) {
        throw ("Refusing to unregister '{0}': cleanup only permits distros starting with 'claude-fix-'." -f $TargetDistroName)
    }

    $distros = Get-WslDistroList
    if (-not $distros.Success -and -not $ForceCleanup) {
        Write-Warning ("Could not inspect WSL distros ({0}). Pass -Force to proceed with directory cleanup." -f $distros.Error)
        return
    }

    if ($distros.Success -and ($distros.Distros -contains $TargetDistroName)) {
        if ($PSCmdlet.ShouldProcess($TargetDistroName, 'Unregister throwaway WSL2 spike distro')) {
            Write-Host ("Terminating and unregistering throwaway WSL2 distro: {0}" -f $TargetDistroName)
            $null = Invoke-WslProcess -Arguments @('--terminate', $TargetDistroName) -TimeoutMs 30000
            $unreg = Invoke-WslProcess -Arguments @('--unregister', $TargetDistroName) -TimeoutMs 60000
            if (-not $unreg.Success) {
                throw ("Failed to unregister '{0}': {1}" -f $TargetDistroName, $unreg.StdErr)
            }
            Write-Host ("Unregistered WSL2 distro: {0}" -f $TargetDistroName) -ForegroundColor Green
        }
    }
    else {
        Write-Host ("WSL2 distro '{0}' is not registered." -f $TargetDistroName)
    }

    if (Test-Path -LiteralPath $RootPath) {
        if (Remove-DirectorySafely -LiteralPath $RootPath -Reason 'Remove Phase 0 WSL2 spike directory') {
            Write-Host ("Removed spike directory: {0}" -f $RootPath) -ForegroundColor Green
        }
    }
    else {
        Write-Host ("Spike directory does not exist: {0}" -f $RootPath)
    }
}

if ($MyInvocation.InvocationName -ne '.') {
    if (-not (Test-ValidWslDistroName -Name $DistroName -RequireClaudeFixPrefix)) {
        throw ("Invalid -DistroName '{0}'. Spike distro names must match '^claude-fix-[a-z0-9_-]+$'." -f $DistroName)
    }

    if ($Mode -eq 'Cleanup') {
        Invoke-WslCleanup -TargetDistroName $DistroName -RootPath $SpikeRoot -ForceCleanup:$Force
    }
    else {
        Invoke-WslInspect -TargetDistroName $DistroName
        if ($Mode -eq 'Provision') {
            Invoke-WslProvision -TargetDistroName $DistroName -RootPath $SpikeRoot -BaseDistroName $BaseDistro -OverrideRootfsPath $RootfsPath -SkipClaude:$SkipClaudeInstall
            Invoke-WslVerifyIsolation -TargetDistroName $DistroName
        }
        elseif ($Mode -eq 'VerifyIsolation') {
            Invoke-WslVerifyIsolation -TargetDistroName $DistroName
        }
        elseif ($Mode -eq 'LaunchTest') {
            Invoke-WslVerifyIsolation -TargetDistroName $DistroName
            Invoke-WslLaunchTest -TargetDistroName $DistroName -DelaySeconds $WaitSeconds -RunSecondInstanceTest:$TestSecondInstance
        }

        $reportPath = Join-Path $SpikeRoot 'report.md'
        Write-SpikeReport -Path $reportPath
    }
}
