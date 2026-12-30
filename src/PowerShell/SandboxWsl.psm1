# Copyright (c) 2026 Shazron Abdullah (shaztechio)
# SPDX-License-Identifier: MIT

<#
.SYNOPSIS
    WSL2 + WSLg sandbox provisioning, isolation verification, updates, and single-folder
    mounting for claude-fix-windows (Windows 10/11 Home, Pro, Enterprise, and Education).
#>

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if (-not (Get-Module -Name 'Config')) {
    Import-Module (Join-Path $PSScriptRoot 'Config.psm1') -Global
}

$script:DefaultSandboxDistroName = 'claude-fix-sandbox'
$script:DefaultSandboxLinuxUser = 'claude'
$script:DefaultSandboxBaseDistro = 'Ubuntu-24.04'
$script:MicrosoftWslManifestUrl = 'https://raw.githubusercontent.com/microsoft/WSL/master/distributions/DistributionInfo.json'

function ConvertTo-WslOutputText {
    param(
        [AllowNull()]
        [AllowEmptyString()]
        [string]$RawText = ''
    )
    if ([string]::IsNullOrEmpty($RawText)) {
        return ''
    }
    $clean = $RawText.Replace([string][char]0, '').Replace([string][char]0xFEFF, '')
    return $clean.Replace("`r`n", "`n").Replace("`r", "`n")
}

function Test-ValidSandboxDistroName {
    param(
        [AllowNull()]
        [AllowEmptyString()]
        [string]$Name
    )
    if ([string]::IsNullOrWhiteSpace($Name)) {
        return $false
    }
    if ($Name -cnotmatch '^claude-fix-[a-z0-9][a-z0-9_-]{0,50}$') {
        return $false
    }
    return $true
}

function Test-ValidSandboxLinuxUser {
    param(
        [AllowNull()]
        [AllowEmptyString()]
        [string]$UserName
    )
    if ([string]::IsNullOrWhiteSpace($UserName)) {
        return $false
    }
    return ($UserName -cmatch '^[a-z_][a-z0-9_-]{0,31}$')
}

function Get-WslSandboxConfContent {
    param(
        [string]$LinuxUser = $script:DefaultSandboxLinuxUser
    )
    if (-not (Test-ValidSandboxLinuxUser -UserName $LinuxUser)) {
        throw ("Invalid sandbox Linux username: '{0}'" -f $LinuxUser)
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

function Get-WslSandboxLauncherScriptContent {
    $lines = @(
        '#!/usr/bin/env bash',
        'set -euo pipefail',
        'url_bridge=0',
        'if [[ "${1:-}" == "--url-bridge" ]]; then',
        '  url_bridge=1',
        '  shift',
        'fi',
        'if [[ $# -lt 1 ]]; then',
        '  echo "Usage: claude-fix-launch [--url-bridge] <slug> [-- <claude-uri>]" >&2',
        '  exit 2',
        'fi',
        'slug="$1"',
        'shift',
        'if [[ ! "$slug" =~ ^[a-z0-9][a-z0-9-]{0,62}$ ]]; then',
        '  echo "Invalid slug: $slug" >&2',
        '  exit 2',
        'fi',
        'uid="$(id -u)"',
        'if [[ -z "${XDG_RUNTIME_DIR:-}" && -d "/run/user/$uid" ]]; then',
        '  export XDG_RUNTIME_DIR="/run/user/$uid"',
        'fi',
        'if [[ -z "${DBUS_SESSION_BUS_ADDRESS:-}" && -S "/run/user/$uid/bus" ]]; then',
        '  export DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$uid/bus"',
        'fi',
        'profiles_root="$HOME/.claude-profiles"',
        'mkdir -p "$profiles_root"',
        'chmod 700 "$profiles_root"',
        'if command -v gnome-keyring-daemon >/dev/null 2>&1; then',
        '  keyring_unlocked=0',
        '  if command -v busctl >/dev/null 2>&1; then',
        '    if [[ "$(busctl --user get-property org.freedesktop.secrets /org/freedesktop/secrets/aliases/default org.freedesktop.Secret.Collection Locked 2>/dev/null || true)" == "b false" ]]; then',
        '      keyring_unlocked=1',
        '    fi',
        '  fi',
        '  if [[ "$keyring_unlocked" -eq 0 ]]; then',
        '    keyfile="$profiles_root/.keyring-pass"',
        '    if [[ ! -f "$keyfile" ]]; then',
        '      (umask 077; head -c 32 /dev/urandom | od -An -tx1 | tr -d " \n" > "$keyfile")',
        '      chmod 600 "$keyfile"',
        '    fi',
        '    printf "%s\n" "$(cat "$keyfile")" | gnome-keyring-daemon --replace --unlock --components=secrets --daemonize >/dev/null 2>&1 || true',
        '  fi',
        'fi',
        'profile_dir="$profiles_root/$slug"',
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
        'extra_flags=(--password-store=gnome-libsecret)',
        'if [[ -n "${WAYLAND_DISPLAY:-}" ]]; then',
        '  extra_flags+=(--ozone-platform=wayland --enable-features=UseOzonePlatform)',
        'fi',
        'if [[ "$url_bridge" -eq 1 && -z "$uri" ]]; then',
        '  fifo_dir="/run/user/$uid"',
        '  if [[ ! -d "$fifo_dir" || ! -w "$fifo_dir" ]]; then',
        '    fifo_dir="$profile_dir"',
        '  fi',
        '  url_fifo="$fifo_dir/claude-fix-url-$$.fifo"',
        '  rm -f "$url_fifo"',
        '  mkfifo -m 600 "$url_fifo"',
        '  exec 3<>"$url_fifo"',
        '  export CLAUDE_FIX_URL_FIFO="$url_fifo"',
        '  (',
        '    while IFS= read -r line <&3; do',
        '      printf "%s\n" "$line"',
        '    done',
        '  ) &',
        '  relay_pid=$!',
        '  cleanup_bridge() {',
        '    kill "$relay_pid" 2>/dev/null || true',
        '    exec 3>&- 2>/dev/null || true',
        '    rm -f "$url_fifo" 2>/dev/null || true',
        '  }',
        '  trap cleanup_bridge EXIT INT TERM',
        '  claude-desktop "--user-data-dir=$profile_dir" "${extra_flags[@]}" >/dev/null 2>&1 3>&- || true',
        '  exit 0',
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

function Get-WslSandboxStatusScriptContent {
    $lines = @(
        '#!/usr/bin/env bash',
        'set -euo pipefail',
        'for slug in "$@"; do',
        '  if [[ ! "$slug" =~ ^[a-z0-9][a-z0-9-]{0,62}$ ]]; then continue; fi',
        '  profile_dir="$HOME/.claude-profiles/$slug"',
        '  running=0',
        '  lock_exists=0',
        '  if [[ -e "$profile_dir/SingletonLock" || -L "$profile_dir/SingletonLock" || -e "$profile_dir/lockfile" ]]; then',
        '    lock_exists=1',
        '  fi',
        '  if pgrep -f "user-data-dir=$profile_dir([[:space:]]|\$)" >/dev/null 2>&1; then',
        '    running=1',
        '  fi',
        '  echo "$slug=$running:$lock_exists"',
        'done',
        ''
    )
    return ($lines -join "`n")
}

function Get-WslSandboxXdgOpenScriptContent {
    $lines = @(
        '#!/usr/bin/env bash',
        'set -euo pipefail',
        'url="${1:-}"',
        'if [[ ! "$url" =~ ^https?:// ]]; then',
        '  echo "Blocked non-HTTP(S) URL in sandbox xdg-open." >&2',
        '  exit 1',
        'fi',
        'if [[ "$url" =~ ^https:// && -n "${CLAUDE_FIX_URL_FIFO:-}" && -p "$CLAUDE_FIX_URL_FIFO" ]]; then',
        '  if timeout 2 bash -c ''printf "__CLAUDE_FIX_OPEN_URL__:%s\n" "$1" > "$2"'' _ "$url" "$CLAUDE_FIX_URL_FIFO" 2>/dev/null; then',
        '    exit 0',
        '  fi',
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

function Get-WslConfigPrivacyInfo {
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

function Resolve-WslImageFromManifest {
    param(
        [Parameter(Mandatory = $true)]
        [object]$ManifestObject,

        [string]$BaseDistroName = $script:DefaultSandboxBaseDistro,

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
            if ([string]::IsNullOrWhiteSpace($fileName)) {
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

function Resolve-UbuntuWslImageFromSum {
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
            return [pscustomobject]@{
                Source   = $BaseUrl
                FileName = $Matches[2]
                Url      = ($BaseUrl.TrimEnd('/') + '/' + $Matches[2])
                Sha256   = $Matches[1].ToLowerInvariant()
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

function Get-WslSandboxProvisionArgumentList {
    param(
        [Parameter(Mandatory = $true)]
        [string]$DistroName,

        [Parameter(Mandatory = $true)]
        [string]$InstallDir,

        [Parameter(Mandatory = $true)]
        [string]$LocalImagePath
    )
    if (-not (Test-ValidSandboxDistroName -Name $DistroName)) {
        throw ("Invalid sandbox distro name '{0}'. Must match '^claude-fix-[a-z0-9][a-z0-9_-]{{0,50}}$'." -f $DistroName)
    }
    if ([string]::IsNullOrWhiteSpace($InstallDir)) {
        throw 'InstallDir must not be empty.'
    }
    if ([string]::IsNullOrWhiteSpace($LocalImagePath)) {
        throw 'LocalImagePath must not be empty.'
    }

    $ext = ([System.IO.Path]::GetExtension($LocalImagePath)).ToLowerInvariant()
    if ($ext -eq '.wsl') {
        return @('--install', '--from-file', $LocalImagePath, '--name', $DistroName, '--location', $InstallDir, '--no-launch', '--version', '2')
    }
    return @('--import', $DistroName, $InstallDir, $LocalImagePath, '--version', '2')
}

function ConvertTo-WslSandboxMountName {
    param(
        [Parameter(Mandatory = $true)]
        [string]$NameOrPath
    )
    $raw = $NameOrPath.Trim()
    if ($raw -match '^[A-Za-z]:[\\/]' -or $raw.Contains('\') -or $raw.Contains('/')) {
        $raw = Split-Path -Path (Format-NormalizedPath -Path $raw) -Leaf
    }
    $lower = $raw.ToLowerInvariant()
    $slug = [regex]::Replace($lower, '[^a-z0-9._-]+', '-').Trim('-', '.')
    if ([string]::IsNullOrWhiteSpace($slug) -or $slug.Length -gt 63) {
        throw ("Could not derive a valid Linux mount name from '{0}'." -f $NameOrPath)
    }
    if ($slug -eq '.' -or $slug -eq '..') {
        throw ("Invalid mount name '{0}'." -f $NameOrPath)
    }
    return $slug
}

function Test-SafeSandboxMountHostPath {
    param(
        [AllowNull()]
        [AllowEmptyString()]
        [string]$HostPath
    )
    if ([string]::IsNullOrWhiteSpace($HostPath)) {
        return $false
    }
    $trimmed = $HostPath.Trim()
    if ($trimmed -notmatch '^[A-Za-z]:[\\/]') {
        return $false
    }
    if ($trimmed -match '(^|[\\/])\.\.([\\/]|$)') {
        return $false
    }

    $full = $null
    $root = $null
    try {
        $full = [System.IO.Path]::GetFullPath($trimmed)
        $root = [System.IO.Path]::GetPathRoot($full)
    }
    catch {
        return $false
    }
    if ([string]::IsNullOrWhiteSpace($full) -or [string]::IsNullOrWhiteSpace($root)) {
        return $false
    }
    $normFull = Format-NormalizedPath -Path $full
    $normRoot = Format-NormalizedPath -Path $root
    if ([string]::Equals($normFull, $normRoot, [System.StringComparison]::OrdinalIgnoreCase)) {
        return $false
    }

    $protected = @(Get-ProtectedSystemDirectoryPath -IncludeDefaultClaudeDir)
    $normPrefix = $normFull + '\'
    foreach ($prot in $protected) {
        try {
            $normProt = Format-NormalizedPath -Path ([System.IO.Path]::GetFullPath($prot))
            if ([string]::Equals($normFull, $normProt, [System.StringComparison]::OrdinalIgnoreCase)) {
                return $false
            }
            # Reject mounting a parent directory that encompasses protected system/user roots.
            if ($normProt.StartsWith($normPrefix, [System.StringComparison]::OrdinalIgnoreCase)) {
                return $false
            }
        }
        catch {
            Write-Verbose ("Skipping protected path candidate '{0}': {1}" -f $prot, $_.Exception.Message)
        }
    }

    # Refuse mounting inside Windows/ProgramFiles trees.
    foreach ($envName in @('WINDIR', 'SystemRoot', 'ProgramFiles', 'ProgramFiles(x86)', 'ProgramW6432')) {
        $sysDir = [System.Environment]::GetEnvironmentVariable($envName)
        if (-not [string]::IsNullOrWhiteSpace($sysDir)) {
            $normSys = Format-NormalizedPath -Path ([System.IO.Path]::GetFullPath($sysDir))
            if ($normFull.StartsWith(($normSys + '\'), [System.StringComparison]::OrdinalIgnoreCase)) {
                return $false
            }
        }
    }

    return $true
}

function Get-WslSandboxExecutablePath {
    $sys32 = Join-Path $env:WINDIR 'System32\wsl.exe'
    if (Test-Path -LiteralPath $sys32 -PathType Leaf) {
        return $sys32
    }
    $cmd = Get-Command -Name 'wsl.exe' -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($null -ne $cmd -and -not [string]::IsNullOrWhiteSpace($cmd.Source)) {
        return $cmd.Source
    }
    return $null
}

function Invoke-WslSandboxCommand {
    param(
        [Parameter(Mandatory = $true)]
        [string[]]$Arguments,

        [AllowNull()]
        [string]$StandardInput = $null,

        [int]$TimeoutMs = 120000
    )
    $wslExe = Get-WslSandboxExecutablePath
    if ([string]::IsNullOrEmpty($wslExe)) {
        return [pscustomobject]@{
            Success  = $false
            ExitCode = -1
            StdOut   = ''
            StdErr   = 'wsl.exe was not found on this machine. Install WSL2 via "wsl --install --no-distribution".'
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

        $stdout = ConvertTo-WslOutputText -RawText $stdoutTask.GetAwaiter().GetResult()
        $stderr = ConvertTo-WslOutputText -RawText $stderrTask.GetAwaiter().GetResult()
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

function Write-WslSandboxFile {
    param(
        [Parameter(Mandatory = $true)]
        [string]$DistroName,

        [Parameter(Mandatory = $true)]
        [string]$LinuxPath,

        [Parameter(Mandatory = $true)]
        [string]$Content,

        [string]$ModeOctal = '0644'
    )
    if (-not (Test-ValidSandboxDistroName -Name $DistroName)) {
        throw ("Refusing to write inside non-claude-fix distro '{0}'." -f $DistroName)
    }
    if ($LinuxPath -cnotmatch '^/[A-Za-z0-9._/-]+$') {
        throw ("Unsafe Linux target path: '{0}'" -f $LinuxPath)
    }
    if ($ModeOctal -cnotmatch '^[0-7]{3,4}$') {
        throw ("Invalid octal mode: '{0}'" -f $ModeOctal)
    }

    $cleanContent = ($Content.TrimStart([char]0xFEFF) -replace "`r`n", "`n" -replace "`r", "`n")
    $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
    $b64 = [System.Convert]::ToBase64String($utf8NoBom.GetBytes($cleanContent))
    $cmd = ('base64 -d > "{0}" && chmod {1} "{0}"' -f $LinuxPath, $ModeOctal)
    $res = Invoke-WslSandboxCommand -Arguments @('-d', $DistroName, '-u', 'root', '--', 'bash', '-ec', $cmd) -StandardInput ($b64 + "`n") -TimeoutMs 30000
    if (-not $res.Success) {
        throw ("Failed writing '{0}' inside '{1}': {2}" -f $LinuxPath, $DistroName, $res.StdErr)
    }
}

function Get-WslSandboxDistroList {
    param(
        [switch]$RunningOnly
    )
    $argsList = if ($RunningOnly) { @('--list', '--running', '--quiet') } else { @('--list', '--quiet') }
    $res = Invoke-WslSandboxCommand -Arguments $argsList -TimeoutMs 15000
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

function Get-HostClaudeUmberFinchAudit {
    $packages = @()
    try {
        $packages = @(Get-AppxPackage -Name '*Claude*' -ErrorAction SilentlyContinue | Sort-Object Version -Descending)
    }
    catch {
        Write-Verbose ("Get-AppxPackage failed: {0}" -f $_.Exception.Message)
    }

    $detected = New-Object 'System.Collections.Generic.List[object]'
    foreach ($pkg in $packages) {
        $umberFound = $false
        $umberPath = ''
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
        $detected.Add([pscustomobject]@{
            Name            = [string]$pkg.Name
            Version         = [string]$pkg.Version
            InstallLocation = [string]$pkg.InstallLocation
            UmberFinchFound = $umberFound
            UmberFinchPath  = $umberPath
        }) | Out-Null
    }

    $affected = @($detected | Where-Object { $_.UmberFinchFound })
    return [pscustomobject]@{
        Packages        = @($detected.ToArray())
        UmberFinchFound = ($affected.Count -gt 0)
        AffectedPaths   = @($affected | ForEach-Object { $_.UmberFinchPath })
    }
}

function Get-VerifiedSandboxWslImage {
    param(
        [Parameter(Mandatory = $true)]
        [string]$CacheDir,

        [string]$BaseDistroName = $script:DefaultSandboxBaseDistro,

        [string]$OverrideRootfsPath = ''
    )
    if (-not [string]::IsNullOrWhiteSpace($OverrideRootfsPath)) {
        if (-not (Test-Path -LiteralPath $OverrideRootfsPath -PathType Leaf)) {
            throw ("Specified --rootfs file does not exist: '{0}'" -f $OverrideRootfsPath)
        }
        return [System.IO.Path]::GetFullPath($OverrideRootfsPath)
    }

    if (-not (Test-Path -LiteralPath $CacheDir)) {
        New-Item -ItemType Directory -Path $CacheDir -Force | Out-Null
    }

    $spec = $null
    $prevProgress = $ProgressPreference
    try {
        $ProgressPreference = 'SilentlyContinue'

        try {
            Write-Host ("Resolving '{0}' image from Microsoft DistributionInfo.json..." -f $BaseDistroName)
            $manifestResp = Invoke-WebRequest -Uri $script:MicrosoftWslManifestUrl -TimeoutSec 25 -UseBasicParsing
            $manifestObj = $manifestResp.Content | ConvertFrom-Json
            $spec = Resolve-WslImageFromManifest -ManifestObject $manifestObj -BaseDistroName $BaseDistroName
        }
        catch {
            Write-Verbose ("Microsoft manifest lookup failed: {0}" -f $_.Exception.Message)
        }

        if ($null -eq $spec -and [string]::Equals($BaseDistroName, 'Ubuntu-24.04', [System.StringComparison]::OrdinalIgnoreCase)) {
            $archNorm = if ([string]::IsNullOrWhiteSpace($env:PROCESSOR_ARCHITECTURE)) { 'AMD64' } else { $env:PROCESSOR_ARCHITECTURE.Trim().ToUpperInvariant() }
            $canonicalBase = if ($archNorm -eq 'ARM64') { 'https://cdimages.ubuntu.com/releases/24.04/release' } else { 'https://releases.ubuntu.com/24.04' }
            $sumsUrl = $canonicalBase + '/SHA256SUMS'
            Write-Host ("Falling back to Canonical SHA256SUMS ({0})..." -f $sumsUrl)
            $sumsResp = Invoke-WebRequest -Uri $sumsUrl -TimeoutSec 25 -UseBasicParsing
            $sumsLines = @($sumsResp.Content -split "`r?`n")
            $spec = Resolve-UbuntuWslImageFromSum -Sha256Lines $sumsLines -BaseUrl $canonicalBase
        }

        if ($null -eq $spec) {
            throw ("Could not resolve an official WSL image URL + SHA256 for '{0}'. Pass --rootfs with a local .wsl or .tar.gz file." -f $BaseDistroName)
        }

        $imagePath = Join-Path $CacheDir $spec.FileName
        if (Test-Path -LiteralPath $imagePath -PathType Leaf) {
            $existingHash = (Get-FileHash -LiteralPath $imagePath -Algorithm SHA256).Hash.ToLowerInvariant()
            if ($existingHash -eq $spec.Sha256) {
                Write-Host ("Reusing verified cached image: {0}" -f $spec.FileName)
                return $imagePath
            }
        }

        Write-Host ("Downloading {0} from {1}..." -f $spec.FileName, $spec.Url)
        Invoke-WebRequest -Uri $spec.Url -OutFile $imagePath -UseBasicParsing

        $actualHash = (Get-FileHash -LiteralPath $imagePath -Algorithm SHA256).Hash.ToLowerInvariant()
        if ($actualHash -ne $spec.Sha256) {
            Remove-Item -LiteralPath $imagePath -Force -ErrorAction SilentlyContinue
            throw ("SHA256 mismatch for '{0}'. Expected {1}, got {2}." -f $spec.FileName, $spec.Sha256, $actualHash)
        }
        Write-Host ("Verified image SHA256 ({0}...)." -f $actualHash.Substring(0, 16)) -ForegroundColor Green
        return $imagePath
    }
    finally {
        $ProgressPreference = $prevProgress
    }
}

function Invoke-WslSandboxIsolationProbe {
    param(
        [Parameter(Mandatory = $true)]
        [string]$DistroName,

        [string]$LinuxUser = $script:DefaultSandboxLinuxUser
    )
    $probeScript = @(
        'set -u',
        'echo "WHOAMI=$(whoami)"',
        'echo "UID=$(id -u)"',
        'if [[ -d /mnt/c ]] && [[ -n "$(ls -A /mnt/c 2>/dev/null)" ]]; then echo "MNT_C=EXPOSED"; else echo "MNT_C=BLOCKED"; fi',
        'if command -v powershell.exe >/dev/null 2>&1 || /mnt/c/Windows/System32/WindowsPowerShell/v1.0/powershell.exe -NoProfile -Command "1" >/dev/null 2>&1; then echo "INTEROP=EXPOSED"; else echo "INTEROP=BLOCKED"; fi',
        'if echo "$PATH" | grep -qi "/mnt/"; then echo "WIN_PATH=EXPOSED"; else echo "WIN_PATH=BLOCKED"; fi',
        'if [[ -d /mnt/wslg ]]; then echo "WSLG=AVAILABLE"; else echo "WSLG=MISSING"; fi',
        'if command -v claude-desktop >/dev/null 2>&1; then echo "CLAUDE_BIN=$(command -v claude-desktop)"; else echo "CLAUDE_BIN=MISSING"; fi',
        'dpkg-query -W -f=''CLAUDE_VER=${Version}\n'' claude-desktop 2>/dev/null || echo "CLAUDE_VER=none"'
    ) -join "`n"

    $res = Invoke-WslSandboxCommand -Arguments @('-d', $DistroName, '-u', $LinuxUser, '--', 'bash', '-s') -StandardInput $probeScript -TimeoutMs 60000
    if (-not $res.Success) {
        return [pscustomobject]@{
            Success = $false
            AllPass = $false
            Error   = $res.StdErr
            Checks  = @()
            ClaudeVersion = ''
        }
    }

    $kv = @{}
    foreach ($line in ($res.StdOut -split "`n")) {
        if ($line -match '^([A-Z0-9_]+)=(.*)$') {
            $kv[$Matches[1]] = $Matches[2].Trim()
        }
    }

    $checks = @(
        [pscustomobject]@{ Name = 'Non-root user'; Value = ("{0} (uid={1})" -f $kv['WHOAMI'], $kv['UID']); Pass = ($kv['WHOAMI'] -eq $LinuxUser -and $kv['UID'] -ne '0') },
        [pscustomobject]@{ Name = 'Host C:\ hidden (automount=false)'; Value = $kv['MNT_C']; Pass = ($kv['MNT_C'] -eq 'BLOCKED') },
        [pscustomobject]@{ Name = 'Windows .exe blocked (interop=false)'; Value = $kv['INTEROP']; Pass = ($kv['INTEROP'] -eq 'BLOCKED') },
        [pscustomobject]@{ Name = 'Windows PATH stripped'; Value = $kv['WIN_PATH']; Pass = ($kv['WIN_PATH'] -eq 'BLOCKED') },
        [pscustomobject]@{ Name = 'WSLg GUI bridge'; Value = $kv['WSLG']; Pass = ($kv['WSLG'] -eq 'AVAILABLE') },
        [pscustomobject]@{ Name = 'Linux claude-desktop'; Value = $kv['CLAUDE_BIN']; Pass = ($kv['CLAUDE_BIN'] -ne 'MISSING' -and -not [string]::IsNullOrWhiteSpace($kv['CLAUDE_BIN'])) }
    )
    $allPass = (@($checks | Where-Object { -not $_.Pass }).Count -eq 0)

    return [pscustomobject]@{
        Success       = $true
        AllPass       = $allPass
        Error         = ''
        Checks        = $checks
        ClaudeVersion = if ($kv.ContainsKey('CLAUDE_VER')) { $kv['CLAUDE_VER'] } else { '' }
    }
}

function Get-ClaudeFixWslSandboxStatus {
    param(
        [string]$InstallRoot = (Join-Path $env:USERPROFILE '.claude-fix'),

        [string]$ProfilesRoot = (Join-Path $env:APPDATA 'Claude-Profiles'),

        [switch]$ProbeIsolation
    )
    $paths = Get-ClaudeFixPath -InstallRoot $InstallRoot -ProfilesRoot $ProfilesRoot
    $config = Get-ClaudeFixConfig -ConfigPath $paths.ConfigPath -ProfilesRoot $paths.ProfilesRoot
    $sandboxCfg = if ($config.PSObject.Properties['sandbox'] -and $null -ne $config.sandbox) { $config.sandbox } else { $null }

    $distroName = if ($null -ne $sandboxCfg -and -not [string]::IsNullOrWhiteSpace([string]$sandboxCfg.wslDistroName)) {
        [string]$sandboxCfg.wslDistroName
    }
    else {
        $script:DefaultSandboxDistroName
    }
    $linuxUser = if ($null -ne $sandboxCfg -and -not [string]::IsNullOrWhiteSpace([string]$sandboxCfg.wslUser)) {
        [string]$sandboxCfg.wslUser
    }
    else {
        $script:DefaultSandboxLinuxUser
    }

    $wslExe = Get-WslSandboxExecutablePath
    $wslAvailable = -not [string]::IsNullOrEmpty($wslExe)
    $wslPrivacy = Get-WslConfigPrivacyInfo

    $distroExists = $false
    $distroRunning = $false
    $listError = ''
    if ($wslAvailable) {
        $allDistros = Get-WslSandboxDistroList
        if ($allDistros.Success) {
            $distroExists = ($allDistros.Distros -contains $distroName)
        }
        else {
            $listError = $allDistros.Error
        }
        if ($distroExists) {
            $runningDistros = Get-WslSandboxDistroList -RunningOnly
            if ($runningDistros.Success) {
                $distroRunning = ($runningDistros.Distros -contains $distroName)
            }
        }
    }

    $isolation = $null
    if ($ProbeIsolation -and $distroExists) {
        $isolation = Invoke-WslSandboxIsolationProbe -DistroName $distroName -LinuxUser $linuxUser
    }

    $sandboxProfiles = @($config.profiles | Where-Object { $null -ne $_ -and [string]::Equals([string]$_.sandboxMode, 'wsl2', [System.StringComparison]::OrdinalIgnoreCase) })
    $mounts = if ($null -ne $sandboxCfg -and $null -ne $sandboxCfg.mounts) { @($sandboxCfg.mounts) } else { @() }

    return [pscustomobject]@{
        Configured      = ($null -ne $sandboxCfg)
        WslAvailable    = $wslAvailable
        WslExecutable   = $wslExe
        DistroName      = $distroName
        LinuxUser       = $linuxUser
        DistroExists    = $distroExists
        DistroRunning   = $distroRunning
        DistroListError = $listError
        WslConfig       = $wslPrivacy
        SandboxProfiles = @($sandboxProfiles | ForEach-Object { [string]$_.slug })
        Mounts          = $mounts
        Isolation       = $isolation
    }
}

function Initialize-ClaudeFixWslSandbox {
    param(
        [string]$InstallRoot = (Join-Path $env:USERPROFILE '.claude-fix'),

        [string]$ProfilesRoot = (Join-Path $env:APPDATA 'Claude-Profiles'),

        [string]$DistroName = $script:DefaultSandboxDistroName,

        [string]$BaseDistro = $script:DefaultSandboxBaseDistro,

        [string]$RootfsPath = '',

        [switch]$SkipClaudeInstall
    )
    if (-not (Test-ValidSandboxDistroName -Name $DistroName)) {
        throw ("Invalid sandbox distro name '{0}'. Must start with 'claude-fix-' and use lowercase letters, digits, '-' or '_'." -f $DistroName)
    }

    $wslExe = Get-WslSandboxExecutablePath
    if ([string]::IsNullOrEmpty($wslExe)) {
        throw 'WSL2 (wsl.exe) was not found. Run "wsl --install --no-distribution" in an elevated terminal, reboot, and re-run "claude-fix sandbox init".'
    }

    $existing = Get-WslSandboxDistroList
    if (-not $existing.Success) {
        throw ("Could not list WSL distros: {0}" -f $existing.Error)
    }
    if ($existing.Distros -contains $DistroName) {
        throw ("WSL2 sandbox distro '{0}' already exists. Use 'claude-fix sandbox status', 'claude-fix sandbox update', or 'claude-fix sandbox remove' first." -f $DistroName)
    }

    $paths = Get-ClaudeFixPath -InstallRoot $InstallRoot -ProfilesRoot $ProfilesRoot
    $null = New-ProtectedDirectory -Path $paths.InstallRoot
    $sandboxRoot = $paths.SandboxDir
    $cacheDir = Join-Path $sandboxRoot 'cache'
    $distroDir = Join-Path $sandboxRoot 'distro'
    foreach ($dir in @($sandboxRoot, $cacheDir, $distroDir)) {
        if (-not (Test-Path -LiteralPath $dir)) {
            New-Item -ItemType Directory -Path $dir -Force | Out-Null
        }
    }

    $localImage = Get-VerifiedSandboxWslImage -CacheDir $cacheDir -BaseDistroName $BaseDistro -OverrideRootfsPath $RootfsPath
    $provArgs = Get-WslSandboxProvisionArgumentList -DistroName $DistroName -InstallDir $distroDir -LocalImagePath $localImage

    Write-Host ("Provisioning isolated WSL2 distro '{0}' offline into '{1}'..." -f $DistroName, $distroDir)
    $importRes = Invoke-WslSandboxCommand -Arguments $provArgs -TimeoutMs 600000
    if (-not $importRes.Success) {
        throw ("WSL2 distro provisioning failed (Exit {0}): {1} {2}" -f $importRes.ExitCode, $importRes.StdOut, $importRes.StdErr)
    }

    Write-Host 'Locking down /etc/wsl.conf (automount=false, interop=false, appendWindowsPath=false, user=claude)...'
    Write-WslSandboxFile -DistroName $DistroName -LinuxPath '/etc/wsl.conf' -Content (Get-WslSandboxConfContent -LinuxUser $script:DefaultSandboxLinuxUser) -ModeOctal '0644'

    $setupUserCmd = 'id -u claude >/dev/null 2>&1 || useradd -m -s /bin/bash claude; mkdir -p /home/claude/.claude-profiles /home/claude/workspace; chown -R claude:claude /home/claude/.claude-profiles /home/claude/workspace; chmod 700 /home/claude/.claude-profiles'
    $userRes = Invoke-WslSandboxCommand -Arguments @('-d', $DistroName, '-u', 'root', '--', 'bash', '-ec', $setupUserCmd) -TimeoutMs 60000
    if (-not $userRes.Success) {
        throw ("Failed creating non-root sandbox user: {0}" -f $userRes.StdErr)
    }

    Write-WslSandboxFile -DistroName $DistroName -LinuxPath '/usr/local/bin/claude-fix-launch' -Content (Get-WslSandboxLauncherScriptContent) -ModeOctal '0755'
    Write-WslSandboxFile -DistroName $DistroName -LinuxPath '/usr/local/bin/claude-fix-status' -Content (Get-WslSandboxStatusScriptContent) -ModeOctal '0755'
    Write-WslSandboxFile -DistroName $DistroName -LinuxPath '/usr/local/bin/xdg-open' -Content (Get-WslSandboxXdgOpenScriptContent) -ModeOctal '0755'

    $null = Invoke-WslSandboxCommand -Arguments @('--terminate', $DistroName) -TimeoutMs 30000

    if (-not $SkipClaudeInstall) {
        Write-Host 'Installing official Linux Claude Desktop & WSLg clipboard bridge via APT (this may take 1-3 minutes)...'
        $aptScript = @(
            'set -euo pipefail',
            'export DEBIAN_FRONTEND=noninteractive',
            'apt-get update -qq',
            'apt-get install -y -qq ca-certificates curl gnupg libsecret-1-0 libsecret-tools gnome-keyring dbus-x11 wl-clipboard xclip zenity',
            'install -d -m 0755 /usr/share/keyrings',
            'curl -fsSLo /usr/share/keyrings/claude-desktop-archive-keyring.asc https://downloads.claude.ai/claude-desktop/key.asc',
            'echo "deb [signed-by=/usr/share/keyrings/claude-desktop-archive-keyring.asc] https://downloads.claude.ai/claude-desktop/apt/stable stable main" > /etc/apt/sources.list.d/claude-desktop.list',
            'apt-get update -qq',
            'apt-get install -y claude-desktop'
        ) -join "`n"
        $aptRes = Invoke-WslSandboxCommand -Arguments @('-d', $DistroName, '-u', 'root', '--', 'bash', '-s') -StandardInput $aptScript -TimeoutMs 600000
        if (-not $aptRes.Success) {
            throw ("Failed installing Linux claude-desktop inside '{0}' (Exit {1}): {2}" -f $DistroName, $aptRes.ExitCode, $aptRes.StdErr)
        }
    }

    $config = Get-ClaudeFixConfig -ConfigPath $paths.ConfigPath -ProfilesRoot $paths.ProfilesRoot
    $config.sandbox = [pscustomobject]@{
        wslDistroName    = $DistroName
        wslUser          = $script:DefaultSandboxLinuxUser
        baseDistro       = $BaseDistro
        oauthBrowserMode = 'host'
        mounts           = @()
    }
    Save-ClaudeFixConfig -Config $config -ConfigPath $paths.ConfigPath

    $probe = Invoke-WslSandboxIsolationProbe -DistroName $DistroName -LinuxUser $script:DefaultSandboxLinuxUser
    return [pscustomobject]@{
        DistroName = $DistroName
        LinuxUser  = $script:DefaultSandboxLinuxUser
        InstallDir = $distroDir
        Isolation  = $probe
        WslConfig  = (Get-WslConfigPrivacyInfo)
    }
}

function Update-ClaudeFixWslSandbox {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [string]$InstallRoot = (Join-Path $env:USERPROFILE '.claude-fix'),

        [string]$ProfilesRoot = (Join-Path $env:APPDATA 'Claude-Profiles')
    )
    $status = Get-ClaudeFixWslSandboxStatus -InstallRoot $InstallRoot -ProfilesRoot $ProfilesRoot
    if (-not $status.DistroExists) {
        throw ("WSL2 sandbox distro '{0}' is not initialized. Run 'claude-fix sandbox init' first." -f $status.DistroName)
    }
    if (-not $PSCmdlet.ShouldProcess($status.DistroName, 'Update launcher wrappers and Linux claude-desktop inside WSL2 sandbox')) {
        return [pscustomobject]@{
            DistroName    = $status.DistroName
            ClaudeVersion = ''
        }
    }

    Write-Host ("Refreshing launcher wrappers and updating Linux claude-desktop inside '{0}'..." -f $status.DistroName)
    Write-WslSandboxFile -DistroName $status.DistroName -LinuxPath '/usr/local/bin/claude-fix-launch' -Content (Get-WslSandboxLauncherScriptContent) -ModeOctal '0755'
    Write-WslSandboxFile -DistroName $status.DistroName -LinuxPath '/usr/local/bin/claude-fix-status' -Content (Get-WslSandboxStatusScriptContent) -ModeOctal '0755'
    Write-WslSandboxFile -DistroName $status.DistroName -LinuxPath '/usr/local/bin/xdg-open' -Content (Get-WslSandboxXdgOpenScriptContent) -ModeOctal '0755'

    $updateScript = @(
        'set -euo pipefail',
        'export DEBIAN_FRONTEND=noninteractive',
        'apt-get update -qq',
        'apt-get install -y -qq libsecret-tools gnome-keyring',
        'apt-get install -y --only-upgrade claude-desktop || apt-get install -y claude-desktop',
        'dpkg-query -W -f=''${Version}\n'' claude-desktop'
    ) -join "`n"
    $res = Invoke-WslSandboxCommand -Arguments @('-d', $status.DistroName, '-u', 'root', '--', 'bash', '-s') -StandardInput $updateScript -TimeoutMs 300000
    if (-not $res.Success) {
        throw ("Failed updating claude-desktop inside '{0}': {1}" -f $status.DistroName, $res.StdErr)
    }
    $lines = @($res.StdOut -split "`n" | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    $newVersion = if ($lines.Count -gt 0) { $lines[$lines.Count - 1].Trim() } else { 'unknown' }

    return [pscustomobject]@{
        DistroName    = $status.DistroName
        ClaudeVersion = $newVersion
    }
}

function Mount-ClaudeFixWslFolder {
    param(
        [Parameter(Mandatory = $true)]
        [string]$HostPath,

        [string]$MountName = '',

        [switch]$ReadOnly,

        [string]$InstallRoot = (Join-Path $env:USERPROFILE '.claude-fix'),

        [string]$ProfilesRoot = (Join-Path $env:APPDATA 'Claude-Profiles')
    )
    if (-not (Test-SafeSandboxMountHostPath -HostPath $HostPath)) {
        throw ("Refusing to mount protected or unsafe host directory '{0}' into the sandbox. Pick a specific project folder." -f $HostPath)
    }
    $fullHost = Format-NormalizedPath -Path ([System.IO.Path]::GetFullPath($HostPath))
    if (-not (Test-Path -LiteralPath $fullHost -PathType Container)) {
        throw ("Host directory does not exist: '{0}'" -f $fullHost)
    }
    $hostItem = Get-Item -LiteralPath $fullHost -Force -ErrorAction Stop
    if (($hostItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
        throw ("Refusing to mount NTFS junction/symlink '{0}' into the sandbox." -f $fullHost)
    }

    $status = Get-ClaudeFixWslSandboxStatus -InstallRoot $InstallRoot -ProfilesRoot $ProfilesRoot
    if (-not $status.DistroExists) {
        throw ("WSL2 sandbox distro '{0}' is not initialized. Run 'claude-fix sandbox init' first." -f $status.DistroName)
    }

    $safeName = ConvertTo-WslSandboxMountName -NameOrPath $(if ([string]::IsNullOrWhiteSpace($MountName)) { $fullHost } else { $MountName })
    $guestPath = '/home/' + $status.LinuxUser + '/workspace/' + $safeName

    $mountOpts = 'metadata,uid=1000,gid=1000,umask=022'
    if ($ReadOnly) {
        $mountOpts = 'ro,' + $mountOpts
    }

    $mountScript = @(
        'set -euo pipefail',
        'host_path="$1"',
        'guest_path="$2"',
        'opts="$3"',
        'mkdir -p "$guest_path"',
        'chown 1000:1000 "$guest_path"',
        'if mountpoint -q "$guest_path"; then umount "$guest_path"; fi',
        'mount -t drvfs "$host_path" "$guest_path" -o "$opts"'
    ) -join "`n"
    $res = Invoke-WslSandboxCommand -Arguments @('-d', $status.DistroName, '-u', 'root', '--', 'bash', '-ec', $mountScript, '_', $fullHost, $guestPath, $mountOpts) -TimeoutMs 30000
    if (-not $res.Success) {
        throw ("Failed mounting '{0}' at '{1}': {2}" -f $fullHost, $guestPath, $res.StdErr)
    }

    $paths = Get-ClaudeFixPath -InstallRoot $InstallRoot -ProfilesRoot $ProfilesRoot
    $config = Get-ClaudeFixConfig -ConfigPath $paths.ConfigPath -ProfilesRoot $paths.ProfilesRoot
    if ($null -eq $config.sandbox) {
        $config.sandbox = [pscustomobject]@{
            wslDistroName    = $status.DistroName
            wslUser          = $status.LinuxUser
            baseDistro       = $script:DefaultSandboxBaseDistro
            oauthBrowserMode = 'host'
            mounts           = @()
        }
    }
    $kept = @($config.sandbox.mounts | Where-Object { $null -ne $_ -and -not [string]::Equals([string]$_.guestPath, $guestPath, [System.StringComparison]::OrdinalIgnoreCase) })
    $entry = [pscustomobject]@{
        name      = $safeName
        hostPath  = $fullHost
        guestPath = $guestPath
        readOnly  = [bool]$ReadOnly
    }
    $config.sandbox.mounts = @($kept) + @($entry)
    Save-ClaudeFixConfig -Config $config -ConfigPath $paths.ConfigPath

    return $entry
}

function Dismount-ClaudeFixWslFolder {
    param(
        [Parameter(Mandatory = $true)]
        [string]$MountNameOrPath,

        [string]$InstallRoot = (Join-Path $env:USERPROFILE '.claude-fix'),

        [string]$ProfilesRoot = (Join-Path $env:APPDATA 'Claude-Profiles')
    )
    $status = Get-ClaudeFixWslSandboxStatus -InstallRoot $InstallRoot -ProfilesRoot $ProfilesRoot
    $paths = Get-ClaudeFixPath -InstallRoot $InstallRoot -ProfilesRoot $ProfilesRoot
    $config = Get-ClaudeFixConfig -ConfigPath $paths.ConfigPath -ProfilesRoot $paths.ProfilesRoot

    $needle = $MountNameOrPath.Trim()
    $normNeedle = if ($needle -match '^[A-Za-z]:[\\/]') { Format-NormalizedPath -Path ([System.IO.Path]::GetFullPath($needle)) } else { $needle }
    $targetGuest = ''
    $remaining = New-Object 'System.Collections.Generic.List[object]'

    if ($null -ne $config.sandbox -and $null -ne $config.sandbox.mounts) {
        foreach ($m in @($config.sandbox.mounts)) {
            if ($null -eq $m) { continue }
            $matchesEntry = (
                [string]::Equals([string]$m.name, $needle, [System.StringComparison]::OrdinalIgnoreCase) -or
                [string]::Equals([string]$m.guestPath, $needle, [System.StringComparison]::OrdinalIgnoreCase) -or
                [string]::Equals((Format-NormalizedPath -Path ([string]$m.hostPath)), $normNeedle, [System.StringComparison]::OrdinalIgnoreCase)
            )
            if ($matchesEntry) {
                $targetGuest = [string]$m.guestPath
            }
            else {
                $remaining.Add($m) | Out-Null
            }
        }
    }

    if ([string]::IsNullOrWhiteSpace($targetGuest)) {
        $safeName = ConvertTo-WslSandboxMountName -NameOrPath $needle
        $targetGuest = '/home/' + $status.LinuxUser + '/workspace/' + $safeName
    }

    if ($status.DistroExists) {
        $umountScript = 'set -euo pipefail; gp="$1"; if mountpoint -q "$gp"; then umount "$gp"; fi; if [[ -d "$gp" ]]; then rmdir "$gp" 2>/dev/null || true; fi'
        $res = Invoke-WslSandboxCommand -Arguments @('-d', $status.DistroName, '-u', 'root', '--', 'bash', '-ec', $umountScript, '_', $targetGuest) -TimeoutMs 30000
        if (-not $res.Success) {
            throw ("Failed unmounting '{0}': {1}" -f $targetGuest, $res.StdErr)
        }
    }

    if ($null -ne $config.sandbox) {
        $config.sandbox.mounts = @($remaining.ToArray())
        Save-ClaudeFixConfig -Config $config -ConfigPath $paths.ConfigPath
    }

    return [pscustomobject]@{
        DistroName = $status.DistroName
        GuestPath  = $targetGuest
    }
}

function Remove-ClaudeFixWslSandbox {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [string]$InstallRoot = (Join-Path $env:USERPROFILE '.claude-fix'),

        [string]$ProfilesRoot = (Join-Path $env:APPDATA 'Claude-Profiles'),

        [switch]$KeepCache
    )
    $status = Get-ClaudeFixWslSandboxStatus -InstallRoot $InstallRoot -ProfilesRoot $ProfilesRoot
    if (-not (Test-ValidSandboxDistroName -Name $status.DistroName)) {
        throw ("Refusing to unregister '{0}': only 'claude-fix-*' sandbox distros may be removed." -f $status.DistroName)
    }

    $unregistered = $false
    if ($status.DistroExists) {
        if ($PSCmdlet.ShouldProcess($status.DistroName, 'Terminate and unregister WSL2 sandbox distro')) {
            $null = Invoke-WslSandboxCommand -Arguments @('--terminate', $status.DistroName) -TimeoutMs 30000
            $res = Invoke-WslSandboxCommand -Arguments @('--unregister', $status.DistroName) -TimeoutMs 60000
            if (-not $res.Success) {
                throw ("Failed unregistering '{0}': {1}" -f $status.DistroName, $res.StdErr)
            }
            $unregistered = $true
        }
    }

    $paths = Get-ClaudeFixPath -InstallRoot $InstallRoot -ProfilesRoot $ProfilesRoot
    $targets = if ($KeepCache) { @((Join-Path $paths.SandboxDir 'distro')) } else { @($paths.SandboxDir) }
    foreach ($dirToRemove in $targets) {
        if (-not (Test-Path -LiteralPath $dirToRemove)) {
            continue
        }
        $rootItem = Get-Item -LiteralPath $dirToRemove -Force -ErrorAction Stop
        if (($rootItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
            if ($PSCmdlet.ShouldProcess($dirToRemove, 'Detach sandbox directory reparse point')) {
                [System.IO.Directory]::Delete($dirToRemove, $false)
            }
            continue
        }
        if ($PSCmdlet.ShouldProcess($dirToRemove, 'Remove sandbox directory')) {
            $stack = New-Object 'System.Collections.Generic.Stack[string]'
            $stack.Push($dirToRemove)
            while ($stack.Count -gt 0) {
                $curr = $stack.Pop()
                foreach ($child in @(Get-ChildItem -LiteralPath $curr -Directory -Force -ErrorAction Stop)) {
                    if (($child.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
                        [System.IO.Directory]::Delete($child.FullName, $false)
                    }
                    else {
                        $stack.Push($child.FullName)
                    }
                }
            }
            Remove-Item -LiteralPath $dirToRemove -Recurse -Force -ErrorAction Stop
        }
    }

    $config = Get-ClaudeFixConfig -ConfigPath $paths.ConfigPath -ProfilesRoot $paths.ProfilesRoot
    if ($null -ne $config.sandbox) {
        $config.sandbox = $null
        Save-ClaudeFixConfig -Config $config -ConfigPath $paths.ConfigPath
    }

    return [pscustomobject]@{
        DistroName   = $status.DistroName
        Unregistered = $unregistered
    }
}

Export-ModuleMember -Function @(
    'ConvertTo-WslOutputText',
    'Test-ValidSandboxDistroName',
    'Test-ValidSandboxLinuxUser',
    'Get-WslSandboxConfContent',
    'Get-WslSandboxLauncherScriptContent',
    'Get-WslSandboxStatusScriptContent',
    'Get-WslSandboxXdgOpenScriptContent',
    'Get-WslConfigPrivacyInfo',
    'Resolve-WslImageFromManifest',
    'Resolve-UbuntuWslImageFromSum',
    'Get-WslSandboxProvisionArgumentList',
    'ConvertTo-WslSandboxMountName',
    'Test-SafeSandboxMountHostPath',
    'Get-WslSandboxExecutablePath',
    'Invoke-WslSandboxCommand',
    'Write-WslSandboxFile',
    'Get-WslSandboxDistroList',
    'Get-HostClaudeUmberFinchAudit',
    'Invoke-WslSandboxIsolationProbe',
    'Get-ClaudeFixWslSandboxStatus',
    'Initialize-ClaudeFixWslSandbox',
    'Update-ClaudeFixWslSandbox',
    'Mount-ClaudeFixWslFolder',
    'Dismount-ClaudeFixWslFolder',
    'Remove-ClaudeFixWslSandbox'
)
