# Copyright (c) 2026 Shazron Abdullah (shaztechio)
# SPDX-License-Identifier: MIT

<#
.SYNOPSIS
    WSL2 + WSLg sandbox provisioning, isolation verification, updates, and single-folder
    mounting for claude-fix-windows (Windows 10/11 Home, Pro, Enterprise, and Education).
#>

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

foreach ($reqMod in @('Config', 'Compiler')) {
    if (-not (Get-Module -Name $reqMod)) {
        Import-Module (Join-Path $PSScriptRoot ($reqMod + '.psm1')) -Global
    }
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
    if ([string]::Equals($UserName, 'root', [System.StringComparison]::OrdinalIgnoreCase)) {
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

function Get-WslSandboxGschemaOverrideContent {
    $lines = @(
        '[org.gnome.desktop.wm.preferences]',
        'button-layout='':minimize,maximize''',
        ''
    )
    return ($lines -join "`n")
}

function Get-WslSandboxGschemaCompileSnippet {
    $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
    $b64 = [System.Convert]::ToBase64String($utf8NoBom.GetBytes((Get-WslSandboxGschemaOverrideContent)))
    $lines = @(
        'if [[ -d /usr/share/glib-2.0/schemas ]]; then',
        ('  printf "%s" "{0}" | base64 -d > /usr/share/glib-2.0/schemas/99-claude-fix.gschema.override' -f $b64),
        '  chmod 0644 /usr/share/glib-2.0/schemas/99-claude-fix.gschema.override',
        '  if command -v glib-compile-schemas >/dev/null 2>&1; then',
        '    glib-compile-schemas /usr/share/glib-2.0/schemas >/dev/null 2>&1 || true',
        '  fi',
        'fi'
    )
    return ($lines -join "`n")
}

function Get-WslSandboxLauncherScriptContent {
    $lines = @(
        '#!/usr/bin/env bash',
        'set -euo pipefail',
        'url_bridge=0',
        'claude_config_dir=""',
        'while [[ $# -gt 0 ]]; do',
        '  case "$1" in',
        '    --url-bridge)',
        '      url_bridge=1',
        '      shift',
        '      ;;',
        '    --config-dir)',
        '      if [[ $# -lt 2 ]]; then',
        '        echo "Option --config-dir requires a path" >&2',
        '        exit 2',
        '      fi',
        '      claude_config_dir="$2"',
        '      shift 2',
        '      ;;',
        '    *)',
        '      break',
        '      ;;',
        '  esac',
        'done',
        'if [[ $# -lt 1 ]]; then',
        '  echo "Usage: claude-fix-launch [--url-bridge] [--config-dir <dir>] <slug> [-- <claude-uri>]" >&2',
        '  exit 2',
        'fi',
        'slug="$1"',
        'shift',
        'if [[ ! "$slug" =~ ^[a-z0-9][a-z0-9-]{0,62}$ ]]; then',
        '  echo "Invalid slug: $slug" >&2',
        '  exit 2',
        'fi',
        'if [[ -n "$claude_config_dir" ]]; then',
        '  case "$claude_config_dir" in',
        '    "$HOME"|"$HOME"/*) ;;',
        '    *) echo "Invalid CLAUDE_CONFIG_DIR outside HOME" >&2; exit 2 ;;',
        '  esac',
        '  case "/$claude_config_dir/" in',
        '    *"/.."/*|*"/."/*) echo "Invalid CLAUDE_CONFIG_DIR traversal" >&2; exit 2 ;;',
        '  esac',
        '  mkdir -p "$claude_config_dir"',
        '  chmod 700 "$claude_config_dir"',
        '  export CLAUDE_CONFIG_DIR="$claude_config_dir"',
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
        'for gtk_dir in "$xdg_root/config/gtk-3.0" "$xdg_root/config/gtk-4.0"; do',
        '  mkdir -p "$gtk_dir"',
        '  gtk_ini="$gtk_dir/settings.ini"',
        '  if [[ ! -f "$gtk_ini" ]]; then',
        '    printf "[Settings]\ngtk-decoration-layout=:minimize,maximize\n" > "$gtk_ini"',
        '  elif grep -q "^[[:space:]]*gtk-decoration-layout[[:space:]]*=[[:space:]]*:minimize,maximize,close[[:space:]]*$" "$gtk_ini" 2>/dev/null; then',
        '    sed -i "s/^[[:space:]]*gtk-decoration-layout[[:space:]]*=[[:space:]]*:minimize,maximize,close[[:space:]]*$/gtk-decoration-layout=:minimize,maximize/" "$gtk_ini"',
        '  elif ! grep -q "^[[:space:]]*gtk-decoration-layout[[:space:]]*=" "$gtk_ini" 2>/dev/null; then',
        '    if grep -q "^\[Settings\]" "$gtk_ini" 2>/dev/null; then',
        '      printf "\ngtk-decoration-layout=:minimize,maximize\n" >> "$gtk_ini"',
        '    else',
        '      printf "\n[Settings]\ngtk-decoration-layout=:minimize,maximize\n" >> "$gtk_ini"',
        '    fi',
        '  fi',
        'done',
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
        '  extra_flags+=(--ozone-platform=wayland --enable-features=UseOzonePlatform,WaylandWindowDecorations)',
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

function Get-WslSandboxCliScriptContent {
    $lines = @(
        '#!/usr/bin/env bash',
        'set -euo pipefail',
        'slug=""',
        'config_dir=""',
        'guest_cwd=""',
        'url_fifo=""',
        'while [[ $# -gt 0 ]]; do',
        '  case "$1" in',
        '    --slug)',
        '      if [[ $# -lt 2 ]]; then echo "Missing --slug value" >&2; exit 2; fi',
        '      slug="$2"',
        '      shift 2',
        '      ;;',
        '    --config-dir)',
        '      if [[ $# -lt 2 ]]; then echo "Missing --config-dir value" >&2; exit 2; fi',
        '      config_dir="$2"',
        '      shift 2',
        '      ;;',
        '    --cwd)',
        '      if [[ $# -lt 2 ]]; then echo "Missing --cwd value" >&2; exit 2; fi',
        '      guest_cwd="$2"',
        '      shift 2',
        '      ;;',
        '    --url-fifo)',
        '      if [[ $# -lt 2 ]]; then echo "Missing --url-fifo value" >&2; exit 2; fi',
        '      url_fifo="$2"',
        '      shift 2',
        '      ;;',
        '    --)',
        '      shift',
        '      break',
        '      ;;',
        '    *)',
        '      break',
        '      ;;',
        '  esac',
        'done',
        'if [[ ! "$slug" =~ ^[a-z0-9][a-z0-9-]{0,62}$ ]]; then',
        '  echo "Invalid slug: $slug" >&2',
        '  exit 2',
        'fi',
        'profile_dir="$HOME/.claude-profiles/$slug"',
        'xdg_root="$profile_dir/xdg"',
        'mkdir -p "$profile_dir" "$xdg_root/config" "$xdg_root/cache" "$xdg_root/data"',
        'chmod 700 "$profile_dir"',
        'export XDG_CONFIG_HOME="$xdg_root/config"',
        'export XDG_CACHE_HOME="$xdg_root/cache"',
        'export XDG_DATA_HOME="$xdg_root/data"',
        'if [[ -n "$url_fifo" ]]; then',
        '  expected_prefix="$HOME/.claude-profiles/$slug/"',
        '  case "$url_fifo" in',
        '    "$expected_prefix"*)',
        '      fifo_name="${url_fifo#"$expected_prefix"}"',
        '      if [[ "$fifo_name" =~ ^url-[0-9a-f]{16}\.fifo$ ]]; then',
        '        export CLAUDE_FIX_URL_FIFO="$url_fifo"',
        '        export BROWSER="/usr/local/bin/xdg-open"',
        '      fi',
        '      ;;',
        '  esac',
        'fi',
        'if [[ -z "$config_dir" ]]; then',
        '  config_dir="$HOME/.claude-profiles/$slug/claude-config"',
        'fi',
        'case "$config_dir" in',
        '  "$HOME"|"$HOME"/*) ;;',
        '  *) echo "Invalid CLAUDE_CONFIG_DIR outside HOME" >&2; exit 2 ;;',
        'esac',
        'case "/$config_dir/" in',
        '  *"/.."/*|*"/."/*) echo "Invalid CLAUDE_CONFIG_DIR traversal" >&2; exit 2 ;;',
        'esac',
        'mkdir -p "$config_dir"',
        'chmod 700 "$config_dir"',
        'export CLAUDE_CONFIG_DIR="$config_dir"',
        'export PATH="$HOME/.local/bin:/usr/local/bin:$PATH"',
        'if ! command -v claude >/dev/null 2>&1; then',
        '  echo "Linux Claude Code CLI (claude) is not installed inside this WSL2 sandbox." >&2',
        '  echo "Run ''claude-fix sandbox install-cli'' from Windows PowerShell to install it." >&2',
        '  exit 127',
        'fi',
        'target_cwd="$HOME/workspace"',
        'if [[ -n "$guest_cwd" ]]; then',
        '  case "$guest_cwd" in',
        '    "$HOME"|"$HOME"/*)',
        '      case "/$guest_cwd/" in',
        '        *"/.."/*|*"/."/*) ;;',
        '        *) target_cwd="$guest_cwd" ;;',
        '      esac',
        '      ;;',
        '  esac',
        'fi',
        'if [[ ! -d "$target_cwd" ]]; then',
        '  mkdir -p "$HOME/workspace" 2>/dev/null || true',
        '  if [[ -d "$HOME/workspace" ]]; then',
        '    target_cwd="$HOME/workspace"',
        '  else',
        '    target_cwd="$HOME"',
        '  fi',
        'fi',
        'cd "$target_cwd"',
        'exec claude "$@"',
        ''
    )
    return ($lines -join "`n")
}

function Get-WslSandboxUrlRelayScriptContent {
    $lines = @(
        '#!/usr/bin/env bash',
        'set -euo pipefail',
        'if [[ $# -ne 1 ]]; then',
        '  echo "Usage: claude-fix-url-relay <fifo-path>" >&2',
        '  exit 2',
        'fi',
        'url_fifo="$1"',
        'profiles_prefix="$HOME/.claude-profiles/"',
        'case "$url_fifo" in',
        '  "$profiles_prefix"*) ;;',
        '  *) echo "Invalid FIFO path" >&2; exit 2 ;;',
        'esac',
        'rel="${url_fifo#"$profiles_prefix"}"',
        'if [[ ! "$rel" =~ ^[a-z0-9][a-z0-9-]{0,62}/url-[0-9a-f]{16}\.fifo$ ]]; then',
        '  echo "Invalid FIFO path" >&2',
        '  exit 2',
        'fi',
        'fifo_dir="$(dirname "$url_fifo")"',
        'mkdir -p "$fifo_dir"',
        'chmod 700 "$fifo_dir"',
        'rm -f "$url_fifo"',
        'mkfifo -m 600 "$url_fifo"',
        'exec 3<>"$url_fifo"',
        '(',
        '  while IFS= read -r line <&3; do',
        '    printf "%s\n" "$line"',
        '  done',
        ') &',
        'relay_pid=$!',
        'cleanup_relay() {',
        '  kill "$relay_pid" 2>/dev/null || true',
        '  exec 3>&- 2>/dev/null || true',
        '  rm -f "$url_fifo" 2>/dev/null || true',
        '}',
        'trap cleanup_relay EXIT INT TERM',
        'printf "__CLAUDE_FIX_RELAY_READY__\n"',
        'cat >/dev/null || true',
        ''
    )
    return ($lines -join "`n")
}

function Get-WslSandboxXdgOpenScriptContent {
    $lines = @(
        '#!/usr/bin/env bash',
        'set -euo pipefail',
        'url="${1:-}"',
        'if [[ ! "$url" =~ ^https?:// ]] || [[ "$url" =~ [[:cntrl:][:space:]] ]]; then',
        '  echo "Blocked non-HTTP(S) or malformed URL in sandbox xdg-open." >&2',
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
        [string]$HostPath,

        [string]$InstallRoot = '',

        [string]$ProfilesRoot = ''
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
    if ($trimmed.IndexOf(';') -ge 0 -or $trimmed -match '[\x00-\x1F\x7F]') {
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

    # Refuse mounting inside Windows/ProgramFiles trees or claude-fix/Claude config & profile trees
    # (exposing installRoot/bin/app or profile data to the sandbox breaks host isolation).
    $forbiddenTrees = New-Object 'System.Collections.Generic.List[string]'
    foreach ($envName in @('WINDIR', 'SystemRoot', 'ProgramFiles', 'ProgramFiles(x86)', 'ProgramW6432')) {
        $sysDir = [System.Environment]::GetEnvironmentVariable($envName)
        if (-not [string]::IsNullOrWhiteSpace($sysDir)) {
            $forbiddenTrees.Add($sysDir) | Out-Null
        }
    }
    if (-not [string]::IsNullOrWhiteSpace($env:USERPROFILE)) {
        $forbiddenTrees.Add((Join-Path $env:USERPROFILE '.claude-fix')) | Out-Null
        $forbiddenTrees.Add((Join-Path $env:USERPROFILE '.claude')) | Out-Null
        $forbiddenTrees.Add((Join-Path $env:USERPROFILE '.ssh')) | Out-Null
        $forbiddenTrees.Add((Join-Path $env:USERPROFILE '.aws')) | Out-Null
        $forbiddenTrees.Add((Join-Path $env:USERPROFILE '.gnupg')) | Out-Null
    }
    if (-not [string]::IsNullOrWhiteSpace($env:APPDATA)) {
        $forbiddenTrees.Add((Join-Path $env:APPDATA 'Claude')) | Out-Null
        $forbiddenTrees.Add((Join-Path $env:APPDATA 'Claude-Profiles')) | Out-Null
    }
    if (-not [string]::IsNullOrWhiteSpace($env:LOCALAPPDATA)) {
        $forbiddenTrees.Add((Join-Path $env:LOCALAPPDATA 'Claude')) | Out-Null
        $forbiddenTrees.Add((Join-Path $env:LOCALAPPDATA 'Claude-Data')) | Out-Null
        $forbiddenTrees.Add((Join-Path $env:LOCALAPPDATA 'AnthropicClaude')) | Out-Null
    }
    if (-not [string]::IsNullOrWhiteSpace($InstallRoot)) {
        $forbiddenTrees.Add($InstallRoot) | Out-Null
    }
    if (-not [string]::IsNullOrWhiteSpace($ProfilesRoot)) {
        $forbiddenTrees.Add($ProfilesRoot) | Out-Null
    }
    foreach ($tree in $forbiddenTrees) {
        try {
            $normTree = Format-NormalizedPath -Path ([System.IO.Path]::GetFullPath($tree))
            if ([string]::Equals($normFull, $normTree, [System.StringComparison]::OrdinalIgnoreCase) -or
                $normFull.StartsWith(($normTree + '\'), [System.StringComparison]::OrdinalIgnoreCase) -or
                $normTree.StartsWith($normPrefix, [System.StringComparison]::OrdinalIgnoreCase)) {
                return $false
            }
        }
        catch {
            Write-Verbose ("Skipping forbidden tree candidate '{0}': {1}" -f $tree, $_.Exception.Message)
        }
    }

    return $true
}

function Test-HostPathHasReparsePointAncestor {
    param(
        [Parameter(Mandatory = $true)]
        [string]$FullPath
    )
    $norm = Format-NormalizedPath -Path ([System.IO.Path]::GetFullPath($FullPath))
    $root = Format-NormalizedPath -Path ([System.IO.Path]::GetPathRoot($norm))
    $curr = $norm
    while (-not [string]::IsNullOrWhiteSpace($curr) -and -not [string]::Equals($curr, $root, [System.StringComparison]::OrdinalIgnoreCase)) {
        if (Test-Path -LiteralPath $curr) {
            $item = Get-Item -LiteralPath $curr -Force -ErrorAction Stop
            if (($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
                return $true
            }
        }
        $parent = Split-Path -Path $curr -Parent
        if ([string]::IsNullOrWhiteSpace($parent) -or [string]::Equals($parent, $curr, [System.StringComparison]::OrdinalIgnoreCase)) {
            break
        }
        $curr = Format-NormalizedPath -Path $parent
    }
    return $false
}

function Test-TrustedWslExecutablePath {
    param(
        [AllowNull()]
        [AllowEmptyString()]
        [string]$Path
    )
    if ([string]::IsNullOrWhiteSpace($Path)) {
        return $false
    }
    try {
        if (-not [System.IO.Path]::IsPathRooted($Path)) {
            return $false
        }
        $norm = Format-NormalizedPath -Path ([System.IO.Path]::GetFullPath($Path))
    }
    catch {
        return $false
    }

    $trustedCandidates = New-Object 'System.Collections.Generic.List[string]'
    foreach ($winEnv in @('WINDIR', 'SystemRoot')) {
        $w = [System.Environment]::GetEnvironmentVariable($winEnv)
        if (-not [string]::IsNullOrWhiteSpace($w)) {
            $trustedCandidates.Add((Format-NormalizedPath -Path ([System.IO.Path]::GetFullPath((Join-Path $w 'System32\wsl.exe'))))) | Out-Null
        }
    }
    foreach ($pfEnv in @('ProgramFiles', 'ProgramW6432')) {
        $pf = [System.Environment]::GetEnvironmentVariable($pfEnv)
        if (-not [string]::IsNullOrWhiteSpace($pf)) {
            $trustedCandidates.Add((Format-NormalizedPath -Path ([System.IO.Path]::GetFullPath((Join-Path $pf 'WSL\wsl.exe'))))) | Out-Null
        }
    }

    foreach ($cand in $trustedCandidates) {
        if ([string]::Equals($norm, $cand, [System.StringComparison]::OrdinalIgnoreCase)) {
            return $true
        }
    }
    return $false
}

function Get-WslSandboxExecutablePath {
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
    if ($LinuxPath -cnotmatch '^/[A-Za-z0-9._/-]+$' -or $LinuxPath -match '(^|/)\.\.(/|$)' -or $LinuxPath -match '//') {
        throw ("Unsafe Linux target path: '{0}'" -f $LinuxPath)
    }
    if ($ModeOctal -cnotmatch '^[0-7]{3,4}$') {
        throw ("Invalid octal mode: '{0}'" -f $ModeOctal)
    }

    $cleanContent = ($Content.TrimStart([char]0xFEFF) -replace "`r`n", "`n" -replace "`r", "`n")
    $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
    $b64 = [System.Convert]::ToBase64String($utf8NoBom.GetBytes($cleanContent))
    $res = Invoke-WslSandboxCommand -Arguments @('-d', $DistroName, '-u', 'root', '--exec', '/bin/bash', '-ec', 'if [[ -L "$1" ]]; then echo "Refusing symlink target: $1" >&2; exit 1; fi; base64 -d > "$1" && chmod "$2" "$1"', '_', $LinuxPath, $ModeOctal) -StandardInput ($b64 + "`n") -TimeoutMs 30000
    if (-not $res.Success) {
        throw ("Failed writing '{0}' inside '{1}': {2}" -f $LinuxPath, $DistroName, $res.StdErr)
    }
}

function Test-WslNoDistroMessage {
    param(
        [AllowNull()]
        [AllowEmptyString()]
        [string]$Text = ''
    )
    if ([string]::IsNullOrWhiteSpace($Text)) {
        return $false
    }
    return (
        $Text -match '(?i)has no installed distributions' -or
        $Text -match '(?i)no installed distributions' -or
        $Text -match '(?i)no running distributions' -or
        $Text -match '(?i)WSL_E_DEFAULT_DISTRO_NOT_FOUND' -or
        $Text -match '(?i)WSL_E_DISTRO_NOT_FOUND'
    )
}

function ConvertFrom-WslDistroListResult {
    param(
        [Parameter(Mandatory = $true)]
        [object]$CommandResult
    )
    $stdout = if ($null -ne $CommandResult.StdOut) { [string]$CommandResult.StdOut } else { '' }
    $stderr = if ($null -ne $CommandResult.StdErr) { [string]$CommandResult.StdErr } else { '' }
    $combined = ($stdout + "`n" + $stderr).Trim()

    # Fresh WSL2 installs (e.g., "wsl --install --no-distribution") or idle VMs return a
    # non-zero exit code with a "no installed/running distributions" notice. Treat as an empty list.
    if (Test-WslNoDistroMessage -Text $combined) {
        return [pscustomobject]@{
            Success = $true
            Distros = @()
            Error   = ''
        }
    }

    if (-not $CommandResult.Success) {
        return [pscustomobject]@{
            Success = $false
            Distros = @()
            Error   = if (-not [string]::IsNullOrWhiteSpace($stderr)) { $stderr } else { $stdout }
        }
    }

    $names = @($stdout -split "`n" | ForEach-Object { $_.Trim() } | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    return [pscustomobject]@{
        Success = $true
        Distros = $names
        Error   = ''
    }
}

function Get-WslSandboxDistroList {
    param(
        [switch]$RunningOnly
    )
    $argsList = if ($RunningOnly) { @('--list', '--running', '--quiet') } else { @('--list', '--quiet') }
    $res = Invoke-WslSandboxCommand -Arguments $argsList -TimeoutMs 15000
    return (ConvertFrom-WslDistroListResult -CommandResult $res)
}

function ConvertFrom-WslVersionOutput {
    param(
        [AllowNull()]
        [AllowEmptyString()]
        [string]$RawOutput = ''
    )
    $text = ConvertTo-WslOutputText -RawText $RawOutput
    $wslVersion = ''
    $wslgVersion = ''
    $kernelVersion = ''
    $windowsVersion = ''

    foreach ($rawLine in ($text -split "`n")) {
        $line = $rawLine.Trim()
        if ([string]::IsNullOrWhiteSpace($line)) {
            continue
        }
        if ([string]::IsNullOrEmpty($wslgVersion) -and $line -match '(?i)wslg[^:]*:\s*([0-9]+(?:\.[0-9]+){1,3})') {
            $wslgVersion = $Matches[1].Trim()
        }
        elseif ([string]::IsNullOrEmpty($wslVersion) -and $line -match '(?i)\bwsl(?!g)[^:]*:\s*([0-9]+(?:\.[0-9]+){1,3})') {
            $wslVersion = $Matches[1].Trim()
        }
        elseif ([string]::IsNullOrEmpty($kernelVersion) -and $line -match '(?i)kernel[^:]*:\s*([^\r\n]+)') {
            $kernelVersion = $Matches[1].Trim()
        }
        elseif ([string]::IsNullOrEmpty($windowsVersion) -and $line -match '(?i)windows[^:]*:\s*([0-9]+(?:\.[0-9]+){1,3})') {
            $windowsVersion = $Matches[1].Trim()
        }
    }

    $supportsFromFile = $false
    $parsedWslVersion = $null
    if (-not [string]::IsNullOrEmpty($wslVersion)) {
        $v = $null
        if ([System.Version]::TryParse($wslVersion, [ref]$v)) {
            $parsedWslVersion = $v
            $supportsFromFile = ($v -ge [System.Version]'2.4.4')
        }
    }

    return [pscustomobject]@{
        WslVersion       = $wslVersion
        ParsedWslVersion = $parsedWslVersion
        WslgVersion      = $wslgVersion
        KernelVersion    = $kernelVersion
        WindowsVersion   = $windowsVersion
        HasWslg          = (-not [string]::IsNullOrWhiteSpace($wslgVersion))
        SupportsFromFile = $supportsFromFile
    }
}

function Resolve-WslSandboxReadiness {
    param(
        [bool]$WslExeFound = $false,

        [AllowNull()]
        [AllowEmptyString()]
        [string]$WslExecutable = '',

        [int]$WindowsBuild = 0,

        [bool]$VersionCommandSuccess = $false,

        [AllowNull()]
        [AllowEmptyString()]
        [string]$VersionStdOut = '',

        [AllowNull()]
        [AllowEmptyString()]
        [string]$VersionStdErr = '',

        [AllowNull()]
        [object]$HypervisorPresent = $null,

        [AllowNull()]
        [object]$VirtualizationFirmwareEnabled = $null,

        [bool]$AllowLegacyImport = $false
    )
    $parsed = ConvertFrom-WslVersionOutput -RawOutput $VersionStdOut
    $combinedErr = (($VersionStdOut + "`n" + $VersionStdErr).Trim())
    $firstErrLine = ''
    if (-not [string]::IsNullOrWhiteSpace($combinedErr)) {
        $errLines = @($combinedErr -split "`n" | ForEach-Object { $_.Trim() } | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
        if ($errLines.Count -gt 0) {
            $firstErrLine = $errLines[0]
        }
    }

    $state = 'Ready'
    $summary = ''
    $remediation = ''
    $canBootstrap = $false
    $bootstrapAction = ''
    $bootstrapCommand = ''
    $requiresReboot = $false

    if ($WindowsBuild -gt 0 -and $WindowsBuild -lt 19044) {
        $state = 'WindowsVersionUnsupported'
        $summary = ("Windows build {0} does not support WSL2 + WSLg GUI apps (requires Windows 10 21H2 / Build 19044+ or Windows 11)." -f $WindowsBuild)
        $remediation = 'Update Windows to Windows 10 22H2+ or Windows 11, or use native Windows multi-profile mode ("claude-fix setup").'
    }
    elseif (-not $WslExeFound) {
        $state = 'WslNotInstalled'
        $summary = 'WSL2 (wsl.exe) is not installed on this machine.'
        $remediation = 'Run "claude-fix sandbox install-wsl" (or run "wsl --install --no-distribution" as Administrator), reboot Windows, then re-run "claude-fix sandbox init".'
        $canBootstrap = $true
        $bootstrapAction = 'install'
        $bootstrapCommand = 'wsl --install --no-distribution'
        $requiresReboot = $true
    }
    elseif (-not $VersionCommandSuccess) {
        if ($combinedErr -match '(?i)HCS_E_HYPERV_NOT_INSTALLED|WSL_E_VIRTUAL_MACHINE_PLATFORM_REQUIRED|HCS_E_SERVICE_NOT_AVAILABLE|0x80370102|Virtual Machine Platform|virtualization in the BIOS|not supported with your current machine configuration') {
            $state = 'VirtualizationDisabled'
            $summary = 'Windows virtualization (Virtual Machine Platform / BIOS VT-x or AMD-V) is not enabled for WSL2.'
            $remediation = 'Enable Intel VT-x / AMD-V in BIOS/UEFI and enable the "Virtual Machine Platform" Windows feature (or run "wsl --install --no-distribution" as Administrator), then reboot. Or use native mode via "claude-fix setup".'
            $requiresReboot = $true
        }
        elseif ($combinedErr -match '(?i)WSL_E_WSL_OPTIONAL_COMPONENT_REQUIRED|optional component is not enabled|Windows Subsystem for Linux is not installed|install by running.*wsl|not installed.*wsl') {
            $state = 'WslNotInstalled'
            $summary = 'WSL2 is not installed yet (only the built-in Windows wsl.exe stub is present).'
            $remediation = 'Run "claude-fix sandbox install-wsl" (or run "wsl --install --no-distribution" as Administrator), reboot Windows, then re-run "claude-fix sandbox init".'
            $canBootstrap = $true
            $bootstrapAction = 'install'
            $bootstrapCommand = 'wsl --install --no-distribution'
            $requiresReboot = $true
        }
        elseif ($combinedErr -match '(?i)0x800701bc|requires an update to its kernel|Invalid command line option.*--version|Usage:\s*wsl\.exe') {
            $state = 'UpdateRequired'
            $summary = 'An older inbox WSL installation was detected (missing modern WSL2/WSLg features).'
            $remediation = 'Run "claude-fix sandbox install-wsl" (or run "wsl --update" as Administrator) to upgrade to modern WSL2 + WSLg.'
            $canBootstrap = $true
            $bootstrapAction = 'update'
            $bootstrapCommand = 'wsl --update'
        }
        elseif (($HypervisorPresent -is [bool] -and -not $HypervisorPresent) -and ($VirtualizationFirmwareEnabled -is [bool] -and -not $VirtualizationFirmwareEnabled)) {
            $state = 'VirtualizationDisabled'
            $summary = 'Hardware virtualization (Intel VT-x / AMD-V) appears disabled in BIOS/UEFI.'
            $remediation = 'Enable Intel VT-x / AMD-V (SVM) in BIOS/UEFI, reboot, and run "claude-fix sandbox install-wsl" (or use native mode via "claude-fix setup").'
            $requiresReboot = $true
        }
        else {
            $state = 'UnknownError'
            $errDetail = if ([string]::IsNullOrWhiteSpace($firstErrLine)) { 'wsl.exe --version failed.' } else { $firstErrLine }
            $summary = ("WSL2 is not ready ({0})." -f $errDetail)
            $remediation = 'Run "claude-fix sandbox install-wsl" (or run "wsl --install --no-distribution" as Administrator) and reboot Windows, or use native mode via "claude-fix setup".'
            $canBootstrap = $true
            $bootstrapAction = 'install'
            $bootstrapCommand = 'wsl --install --no-distribution'
            $requiresReboot = $true
        }
    }
    elseif (($HypervisorPresent -is [bool] -and -not $HypervisorPresent) -and ($VirtualizationFirmwareEnabled -is [bool] -and -not $VirtualizationFirmwareEnabled)) {
        $state = 'VirtualizationDisabled'
        $summary = 'WSL is installed, but hardware virtualization (Intel VT-x / AMD-V) appears disabled in BIOS/UEFI.'
        $remediation = 'Enable Intel VT-x / AMD-V (SVM) in BIOS/UEFI and ensure the "Virtual Machine Platform" Windows feature is enabled, then reboot (or use native mode via "claude-fix setup").'
        $requiresReboot = $true
    }
    elseif (-not $parsed.HasWslg) {
        $state = 'UpdateRequired'
        $verText = if ([string]::IsNullOrEmpty($parsed.WslVersion)) { 'unknown version' } else { ('v' + $parsed.WslVersion) }
        $summary = ("WSL ({0}) is installed, but WSLg GUI support was not detected." -f $verText)
        $remediation = 'Run "claude-fix sandbox install-wsl" (or run "wsl --update" as Administrator) to install WSLg GUI support.'
        $canBootstrap = $true
        $bootstrapAction = 'update'
        $bootstrapCommand = 'wsl --update'
    }
    elseif ((-not $AllowLegacyImport) -and (-not [string]::IsNullOrEmpty($parsed.WslVersion)) -and (-not $parsed.SupportsFromFile)) {
        $state = 'UpdateRequired'
        $summary = ("WSL {0} is outdated (WSL 2.4.4+ is required for offline .wsl image provisioning)." -f $parsed.WslVersion)
        $remediation = 'Run "claude-fix sandbox install-wsl" (or run "wsl --update" as Administrator) to upgrade WSL2, or pass --rootfs with a local .tar.gz archive.'
        $canBootstrap = $true
        $bootstrapAction = 'update'
        $bootstrapCommand = 'wsl --update'
    }
    else {
        $state = 'Ready'
        $wslTag = if ([string]::IsNullOrEmpty($parsed.WslVersion)) { 'installed' } else { ('v' + $parsed.WslVersion) }
        $wslgTag = if ([string]::IsNullOrEmpty($parsed.WslgVersion)) { 'available' } else { ('v' + $parsed.WslgVersion) }
        $summary = ("WSL2 ({0}) and WSLg ({1}) are ready." -f $wslTag, $wslgTag)
    }

    return [pscustomobject]@{
        Ready                 = ($state -eq 'Ready')
        State                 = $state
        WslExeFound           = $WslExeFound
        WslExecutable         = $WslExecutable
        WslVersion            = $parsed.WslVersion
        WslgVersion           = $parsed.WslgVersion
        KernelVersion         = $parsed.KernelVersion
        SupportsFromFile      = $parsed.SupportsFromFile
        WindowsBuild          = $WindowsBuild
        HypervisorPresent     = $HypervisorPresent
        VirtualizationEnabled = $VirtualizationFirmwareEnabled
        Summary               = $summary
        Remediation           = $remediation
        CanBootstrap          = $canBootstrap
        BootstrapAction       = $bootstrapAction
        BootstrapCommand      = $bootstrapCommand
        RequiresReboot        = $requiresReboot
        RawError              = if ($state -eq 'Ready') { '' } else { $combinedErr }
    }
}

function Get-WslSandboxReadiness {
    param(
        [bool]$AllowLegacyImport = $false
    )
    $wslExe = Get-WslSandboxExecutablePath
    $wslFound = -not [string]::IsNullOrEmpty($wslExe)

    $winBuild = 0
    try {
        $regBuild = (Get-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' -Name 'CurrentBuildNumber' -ErrorAction Stop).CurrentBuildNumber
        $parsedBuild = 0
        if ([int]::TryParse([string]$regBuild, [ref]$parsedBuild)) {
            $winBuild = $parsedBuild
        }
    }
    catch {
        try {
            $winBuild = [int][System.Environment]::OSVersion.Version.Build
        }
        catch {
            $winBuild = 0
        }
    }

    $hypervisorPresent = $null
    $virtFirmwareEnabled = $null
    try {
        $cs = Get-CimInstance -ClassName 'Win32_ComputerSystem' -Property 'HypervisorPresent' -ErrorAction Stop
        if ($null -ne $cs -and $null -ne $cs.HypervisorPresent) {
            $hypervisorPresent = [bool]$cs.HypervisorPresent
        }
    }
    catch {
        Write-Verbose ("Skipping Win32_ComputerSystem virtualization probe: {0}" -f $_.Exception.Message)
    }
    if ($hypervisorPresent -ne $true) {
        try {
            $cpu = Get-CimInstance -ClassName 'Win32_Processor' -Property 'VirtualizationFirmwareEnabled' -ErrorAction Stop | Select-Object -First 1
            if ($null -ne $cpu -and $null -ne $cpu.VirtualizationFirmwareEnabled) {
                $virtFirmwareEnabled = [bool]$cpu.VirtualizationFirmwareEnabled
            }
        }
        catch {
            Write-Verbose ("Skipping Win32_Processor virtualization probe: {0}" -f $_.Exception.Message)
        }
    }

    $verSuccess = $false
    $verOut = ''
    $verErr = ''
    if ($wslFound) {
        $verRes = Invoke-WslSandboxCommand -Arguments @('--version') -TimeoutMs 15000
        $verSuccess = [bool]$verRes.Success
        $verOut = [string]$verRes.StdOut
        $verErr = [string]$verRes.StdErr
    }

    return (Resolve-WslSandboxReadiness `
            -WslExeFound $wslFound `
            -WslExecutable ([string]$wslExe) `
            -WindowsBuild $winBuild `
            -VersionCommandSuccess $verSuccess `
            -VersionStdOut $verOut `
            -VersionStdErr $verErr `
            -HypervisorPresent $hypervisorPresent `
            -VirtualizationFirmwareEnabled $virtFirmwareEnabled `
            -AllowLegacyImport $AllowLegacyImport)
}

function Install-ClaudeFixWslPrerequisite {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [ValidateSet('Auto', 'Install', 'Update')]
        [string]$Action = 'Auto',

        [AllowNull()]
        [object]$ReadinessInfo = $null,

        [AllowNull()]
        [scriptblock]$ElevatedRunner = $null
    )
    $readiness = if ($null -ne $ReadinessInfo) { $ReadinessInfo } else { Get-WslSandboxReadiness }

    $resolvedAction = $Action
    if ($resolvedAction -eq 'Auto') {
        if ($readiness.Ready) {
            return [pscustomobject]@{
                Action         = 'None'
                Command        = ''
                AlreadyReady   = $true
                Launched       = $false
                Canceled       = $false
                Succeeded      = $true
                ExitCode       = 0
                RequiresReboot = $false
                Readiness      = $readiness
                Message        = ($readiness.Summary + ' Run "claude-fix sandbox init" or "claude-fix setup --sandbox" next.')
            }
        }
        if (-not $readiness.CanBootstrap) {
            return [pscustomobject]@{
                Action         = 'None'
                Command        = ''
                AlreadyReady   = $false
                Launched       = $false
                Canceled       = $false
                Succeeded      = $false
                ExitCode       = -1
                RequiresReboot = [bool]$readiness.RequiresReboot
                Readiness      = $readiness
                Message        = ($readiness.Summary + ' ' + $readiness.Remediation)
            }
        }
        $resolvedAction = if ($readiness.BootstrapAction -eq 'update') { 'Update' } else { 'Install' }
    }

    $wslExe = $null
    if (-not [string]::IsNullOrWhiteSpace([string]$readiness.WslExecutable) -and (Test-TrustedWslExecutablePath -Path ([string]$readiness.WslExecutable))) {
        $wslExe = [string]$readiness.WslExecutable
    }
    else {
        $detected = Get-WslSandboxExecutablePath
        if (-not [string]::IsNullOrEmpty($detected)) {
            $wslExe = $detected
        }
        else {
            $winDir = if (-not [string]::IsNullOrWhiteSpace($env:WINDIR)) { $env:WINDIR } else { 'C:\Windows' }
            $wslExe = Join-Path $winDir 'System32\wsl.exe'
        }
    }

    $argList = if ($resolvedAction -eq 'Update') { @('--update') } else { @('--install', '--no-distribution') }
    $displayCmd = 'wsl ' + ($argList -join ' ')
    $requiresReboot = ($resolvedAction -eq 'Install')

    if (-not $PSCmdlet.ShouldProcess($displayCmd, 'Run elevated WSL2 prerequisite command')) {
        return [pscustomobject]@{
            Action         = $resolvedAction
            Command        = $displayCmd
            AlreadyReady   = $false
            Launched       = $false
            Canceled       = $false
            Succeeded      = $false
            ExitCode       = 0
            RequiresReboot = $requiresReboot
            Readiness      = $readiness
            Message        = ("Skipped elevated command '{0}'." -f $displayCmd)
        }
    }

    $exitCode = -1
    try {
        if ($null -ne $ElevatedRunner) {
            $exitCode = [int](& $ElevatedRunner $wslExe $argList)
        }
        else {
            if (-not (Test-TrustedWslExecutablePath -Path $wslExe) -or -not (Test-Path -LiteralPath $wslExe -PathType Leaf)) {
                throw ("Trusted Windows wsl.exe was not found at '{0}'. Run 'wsl --install --no-distribution' manually from an Administrator PowerShell." -f $wslExe)
            }
            $proc = Start-Process -FilePath $wslExe -ArgumentList $argList -Verb RunAs -Wait -PassThru -ErrorAction Stop
            $exitCode = if ($null -ne $proc) { [int]$proc.ExitCode } else { 0 }
        }
    }
    catch {
        $win32 = $_.Exception
        if ($null -ne $win32.InnerException) {
            $win32 = $win32.InnerException
        }
        $isCanceled = (
            ($win32 -is [System.ComponentModel.Win32Exception] -and $win32.NativeErrorCode -eq 1223) -or
            ($_.Exception.Message -match '(?i)canceled by the user|cancelled by the user')
        )
        if ($isCanceled) {
            return [pscustomobject]@{
                Action         = $resolvedAction
                Command        = $displayCmd
                AlreadyReady   = $false
                Launched       = $false
                Canceled       = $true
                Succeeded      = $false
                ExitCode       = 1223
                RequiresReboot = $requiresReboot
                Readiness      = $readiness
                Message        = ('Administrator prompt was canceled. You can run "{0}" manually in an Administrator PowerShell, or use native mode via "claude-fix setup".' -f $displayCmd)
            }
        }
        throw ("Failed to launch elevated '{0}': {1}" -f $displayCmd, $_.Exception.Message)
    }

    $succeeded = ($exitCode -eq 0)
    $msg = if ($succeeded -and $resolvedAction -eq 'Install') {
        'WSL2 installation finished. Please reboot Windows, then run "claude-fix setup --sandbox" (or "claude-fix sandbox init").'
    }
    elseif ($succeeded -and $resolvedAction -eq 'Update') {
        'WSL2 update finished. You can now run "claude-fix setup --sandbox" (or "claude-fix sandbox init").'
    }
    else {
        ('Command "{0}" exited with code {1}. If WSL prompted for a reboot or Windows feature update, reboot Windows and re-run "claude-fix sandbox status".' -f $displayCmd, $exitCode)
    }

    return [pscustomobject]@{
        Action         = $resolvedAction
        Command        = $displayCmd
        AlreadyReady   = $false
        Launched       = $true
        Canceled       = $false
        Succeeded      = $succeeded
        ExitCode       = $exitCode
        RequiresReboot = $requiresReboot
        Readiness      = $readiness
        Message        = $msg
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
    if (-not (Test-ValidSandboxDistroName -Name $DistroName)) {
        throw ("Refusing to run isolation probes inside non-claude-fix distro '{0}'." -f $DistroName)
    }
    if (-not (Test-ValidSandboxLinuxUser -UserName $LinuxUser)) {
        throw ("Invalid sandbox Linux username: '{0}'" -f $LinuxUser)
    }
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

    $res = Invoke-WslSandboxCommand -Arguments @('-d', $DistroName, '-u', $LinuxUser, '--exec', '/bin/bash', '-s') -StandardInput $probeScript -TimeoutMs 60000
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

        [switch]$ProbeIsolation,

        [AllowNull()]
        [object]$ReadinessInfo = $null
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

    $readiness = if ($null -ne $ReadinessInfo) { $ReadinessInfo } else { Get-WslSandboxReadiness }
    $wslExe = [string]$readiness.WslExecutable
    $wslAvailable = [bool]$readiness.WslExeFound
    $wslPrivacy = Get-WslConfigPrivacyInfo

    $distroExists = $false
    $distroRunning = $false
    $listError = ''
    if ($readiness.Ready) {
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
    else {
        $listError = [string]$readiness.Summary
    }

    $isolation = $null
    if ($ProbeIsolation -and $distroExists) {
        $isolation = Invoke-WslSandboxIsolationProbe -DistroName $distroName -LinuxUser $linuxUser
    }

    $sandboxProfiles = @($config.profiles | Where-Object { $null -ne $_ -and [string]::Equals([string]$_.sandboxMode, 'wsl2', [System.StringComparison]::OrdinalIgnoreCase) })
    $mounts = if ($null -ne $sandboxCfg -and $null -ne $sandboxCfg.mounts) { @($sandboxCfg.mounts) } else { @() }
    $state = Get-ClaudeFixState -StatePath $paths.StatePath

    return [pscustomobject]@{
        Configured           = ($null -ne $sandboxCfg)
        WslAvailable         = $wslAvailable
        WslReady             = [bool]$readiness.Ready
        WslVersion           = [string]$readiness.WslVersion
        WslgVersion          = [string]$readiness.WslgVersion
        WslExecutable        = $wslExe
        Readiness            = $readiness
        DistroName           = $distroName
        LinuxUser            = $linuxUser
        DistroExists         = $distroExists
        DistroRunning        = $distroRunning
        DistroListError      = $listError
        WslConfig            = $wslPrivacy
        SandboxProfiles      = @($sandboxProfiles | ForEach-Object { [string]$_.slug })
        Mounts               = $mounts
        Isolation            = $isolation
        CloseNoticeDismissed = [bool]$state.dismissedWslgCloseNotice
    }
}

function Get-ClaudeFixWslSandboxList {
    param(
        [string]$InstallRoot = (Join-Path $env:USERPROFILE '.claude-fix'),

        [string]$ProfilesRoot = (Join-Path $env:APPDATA 'Claude-Profiles'),

        [AllowNull()]
        [object]$ReadinessInfo = $null,

        [AllowNull()]
        [string[]]$InstalledDistros = $null,

        [AllowNull()]
        [string[]]$RunningDistros = $null,

        [AllowNull()]
        [hashtable]$ProfileRunningMap = $null
    )
    $paths = Get-ClaudeFixPath -InstallRoot $InstallRoot -ProfilesRoot $ProfilesRoot
    $config = Get-ClaudeFixConfig -ConfigPath $paths.ConfigPath -ProfilesRoot $paths.ProfilesRoot
    $sandboxCfg = if ($config.PSObject.Properties['sandbox'] -and $null -ne $config.sandbox) { $config.sandbox } else { $null }

    $configuredDistro = if ($null -ne $sandboxCfg -and -not [string]::IsNullOrWhiteSpace([string]$sandboxCfg.wslDistroName)) {
        [string]$sandboxCfg.wslDistroName
    }
    else {
        ''
    }
    $linuxUser = if ($null -ne $sandboxCfg -and -not [string]::IsNullOrWhiteSpace([string]$sandboxCfg.wslUser)) {
        [string]$sandboxCfg.wslUser
    }
    else {
        $script:DefaultSandboxLinuxUser
    }

    $readiness = if ($null -ne $ReadinessInfo) { $ReadinessInfo } else { Get-WslSandboxReadiness }

    $allManagedNames = @()
    $runningManagedNames = @()
    $listError = ''

    if ($null -ne $InstalledDistros) {
        $allManagedNames = @($InstalledDistros | Where-Object { Test-ValidSandboxDistroName -Name $_ })
        if ($null -ne $RunningDistros) {
            $runningManagedNames = @($RunningDistros | Where-Object { Test-ValidSandboxDistroName -Name $_ })
        }
    }
    elseif ($readiness.Ready) {
        $allRes = Get-WslSandboxDistroList
        if ($allRes.Success) {
            $allManagedNames = @($allRes.Distros | Where-Object { Test-ValidSandboxDistroName -Name $_ })
            if ($allManagedNames.Count -gt 0) {
                $runRes = Get-WslSandboxDistroList -RunningOnly
                if ($runRes.Success) {
                    $runningManagedNames = @($runRes.Distros | Where-Object { Test-ValidSandboxDistroName -Name $_ })
                }
            }
        }
        else {
            $listError = $allRes.Error
        }
    }
    else {
        $listError = [string]$readiness.Summary
    }

    $distroEntries = New-Object 'System.Collections.Generic.List[object]'
    foreach ($name in $allManagedNames) {
        $isCfg = (-not [string]::IsNullOrEmpty($configuredDistro)) -and [string]::Equals($name, $configuredDistro, [System.StringComparison]::OrdinalIgnoreCase)
        $distroEntries.Add([pscustomobject]@{
            Name       = [string]$name
            Running    = [bool]($runningManagedNames -contains $name)
            Configured = [bool]$isCfg
        }) | Out-Null
    }

    $wslProfilesRaw = @($config.profiles | Where-Object {
        $null -ne $_ -and [string]::Equals([string]$_.sandboxMode, 'wsl2', [System.StringComparison]::OrdinalIgnoreCase)
    })

    $wslRunningMap = @{}
    if ($null -ne $ProfileRunningMap) {
        $wslRunningMap = $ProfileRunningMap
    }
    elseif ($null -eq $InstalledDistros -and $wslProfilesRaw.Count -gt 0) {
        $probeDistro = if (-not [string]::IsNullOrEmpty($configuredDistro)) { $configuredDistro } else { $script:DefaultSandboxDistroName }
        if ($runningManagedNames -contains $probeDistro) {
            $slugs = @($wslProfilesRaw | ForEach-Object { [string]$_.slug })
            $probeArgs = @('-d', $probeDistro, '-u', $linuxUser, '--exec', '/usr/local/bin/claude-fix-status') + $slugs
            $probeRes = Invoke-WslSandboxCommand -Arguments $probeArgs -TimeoutMs 5000
            if ($probeRes.Success -and -not [string]::IsNullOrWhiteSpace($probeRes.StdOut)) {
                foreach ($line in ($probeRes.StdOut -split "`n")) {
                    if ($line -match '^([a-z0-9][a-z0-9-]{0,62})=([01]):([01])$') {
                        $wslRunningMap[$Matches[1]] = ($Matches[2] -eq '1')
                    }
                }
            }
        }
    }

    $profileEntries = New-Object 'System.Collections.Generic.List[object]'
    foreach ($prof in $wslProfilesRaw) {
        $slug = [string]$prof.slug
        $profileEntries.Add([pscustomobject]@{
            Name            = [string]$prof.name
            Slug            = $slug
            Running         = [bool]($wslRunningMap.ContainsKey($slug) -and [bool]$wslRunningMap[$slug])
            WslUserDataDir  = if ($prof.PSObject.Properties['wslUserDataDir']) { [string]$prof.wslUserDataDir } else { '' }
            LauncherExePath = if ($prof.PSObject.Properties['launcherExePath']) { [string]$prof.launcherExePath } else { '' }
        }) | Out-Null
    }

    $mounts = if ($null -ne $sandboxCfg -and $null -ne $sandboxCfg.mounts) { @($sandboxCfg.mounts) } else { @() }

    return [pscustomobject]@{
        Configured            = ($null -ne $sandboxCfg)
        WslReady              = [bool]$readiness.Ready
        ConfiguredDistro      = $configuredDistro
        DefaultDistroName     = $script:DefaultSandboxDistroName
        Distros               = @($distroEntries.ToArray())
        Profiles              = @($profileEntries.ToArray())
        Mounts                = $mounts
        DistroListError       = $listError
        Readiness             = $readiness
    }
}

function Initialize-ClaudeFixWslSandbox {
    param(
        [string]$InstallRoot = (Join-Path $env:USERPROFILE '.claude-fix'),

        [string]$ProfilesRoot = (Join-Path $env:APPDATA 'Claude-Profiles'),

        [string]$DistroName = $script:DefaultSandboxDistroName,

        [string]$BaseDistro = $script:DefaultSandboxBaseDistro,

        [string]$RootfsPath = '',

        [switch]$SkipClaudeInstall,

        [switch]$WithCli,

        [AllowNull()]
        [object]$ReadinessInfo = $null
    )
    if (-not (Test-ValidSandboxDistroName -Name $DistroName)) {
        throw ("Invalid sandbox distro name '{0}'. Must start with 'claude-fix-' and use lowercase letters, digits, '-' or '_'." -f $DistroName)
    }

    $allowLegacyImport = (-not [string]::IsNullOrWhiteSpace($RootfsPath)) -and (-not ([System.IO.Path]::GetExtension($RootfsPath).Equals('.wsl', [System.StringComparison]::OrdinalIgnoreCase)))
    $readiness = if ($null -ne $ReadinessInfo) { $ReadinessInfo } else { Get-WslSandboxReadiness -AllowLegacyImport $allowLegacyImport }
    if (-not $readiness.Ready) {
        $msg = $readiness.Summary
        if (-not [string]::IsNullOrWhiteSpace([string]$readiness.Remediation)) {
            $msg = ($msg + ' ' + $readiness.Remediation)
        }
        throw $msg
    }

    $existing = Get-WslSandboxDistroList
    if (-not $existing.Success) {
        throw ("Could not list WSL distros: {0}" -f $existing.Error)
    }

    $paths = Get-ClaudeFixPath -InstallRoot $InstallRoot -ProfilesRoot $ProfilesRoot
    $config = Get-ClaudeFixConfig -ConfigPath $paths.ConfigPath -ProfilesRoot $paths.ProfilesRoot
    $distroExistsAlready = ($existing.Distros -contains $DistroName)

    $isAlreadyConfigured = (
        $config.PSObject.Properties['sandbox'] -and
        $null -ne $config.sandbox -and
        [string]::Equals([string]$config.sandbox.wslDistroName, $DistroName, [System.StringComparison]::OrdinalIgnoreCase)
    )
    if ($distroExistsAlready -and $isAlreadyConfigured) {
        throw ("WSL2 sandbox distro '{0}' already exists and is configured. Use 'claude-fix sandbox status', 'claude-fix sandbox update', or 'claude-fix sandbox remove' first." -f $DistroName)
    }

    $null = New-ProtectedDirectory -Path $paths.InstallRoot
    $sandboxRoot = $paths.SandboxDir
    $cacheDir = Join-Path $sandboxRoot 'cache'
    $distroDir = Join-Path $sandboxRoot 'distro'

    if ($distroExistsAlready) {
        Write-Host ("Found existing unconfigured WSL2 sandbox distro '{0}'; re-attaching and verifying lockdown..." -f $DistroName)
    }
    else {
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
    }

    Write-Host 'Locking down /etc/wsl.conf (automount=false, interop=false, appendWindowsPath=false, user=claude)...'
    Write-WslSandboxFile -DistroName $DistroName -LinuxPath '/etc/wsl.conf' -Content (Get-WslSandboxConfContent -LinuxUser $script:DefaultSandboxLinuxUser) -ModeOctal '0644'

    $setupUserCmd = @(
        'set -euo pipefail',
        'id -u claude >/dev/null 2>&1 || useradd -m -s /bin/bash claude',
        'for d in /home/claude /home/claude/.claude-profiles /home/claude/workspace; do',
        '  if [[ -L "$d" ]]; then echo "Refusing symlink at $d" >&2; exit 1; fi',
        'done',
        'mkdir -p /home/claude/.claude-profiles /home/claude/workspace',
        'for d in /home/claude/.claude-profiles /home/claude/workspace; do',
        '  if [[ -L "$d" || ! -d "$d" ]]; then echo "Refusing non-directory at $d" >&2; exit 1; fi',
        'done',
        'chown -RPh claude:claude /home/claude/.claude-profiles',
        'chown -h root:root /home/claude/workspace',
        'chmod 0755 /home/claude/workspace',
        'chmod 700 /home/claude/.claude-profiles',
        (Get-WslSandboxGschemaCompileSnippet)
    ) -join "`n"
    $userRes = Invoke-WslSandboxCommand -Arguments @('-d', $DistroName, '-u', 'root', '--exec', '/bin/bash', '-s') -StandardInput ($setupUserCmd + "`n") -TimeoutMs 60000
    if (-not $userRes.Success) {
        throw ("Failed creating non-root sandbox user: {0}" -f $userRes.StdErr)
    }

    Write-WslSandboxFile -DistroName $DistroName -LinuxPath '/usr/local/bin/claude-fix-launch' -Content (Get-WslSandboxLauncherScriptContent) -ModeOctal '0755'
    Write-WslSandboxFile -DistroName $DistroName -LinuxPath '/usr/local/bin/claude-fix-status' -Content (Get-WslSandboxStatusScriptContent) -ModeOctal '0755'
    Write-WslSandboxFile -DistroName $DistroName -LinuxPath '/usr/local/bin/claude-fix-cli' -Content (Get-WslSandboxCliScriptContent) -ModeOctal '0755'
    Write-WslSandboxFile -DistroName $DistroName -LinuxPath '/usr/local/bin/claude-fix-url-relay' -Content (Get-WslSandboxUrlRelayScriptContent) -ModeOctal '0755'
    Write-WslSandboxFile -DistroName $DistroName -LinuxPath '/usr/local/bin/xdg-open' -Content (Get-WslSandboxXdgOpenScriptContent) -ModeOctal '0755'

    $null = Invoke-WslSandboxCommand -Arguments @('--terminate', $DistroName) -TimeoutMs 30000

    $needClaudeInstall = -not $SkipClaudeInstall
    if ($needClaudeInstall -and $distroExistsAlready) {
        $binCheck = Invoke-WslSandboxCommand -Arguments @('-d', $DistroName, '-u', $script:DefaultSandboxLinuxUser, '--exec', '/bin/bash', '-ec', 'command -v claude-desktop >/dev/null 2>&1') -TimeoutMs 30000
        if ($binCheck.Success) {
            $needClaudeInstall = $false
        }
    }

    if ($needClaudeInstall) {
        Write-Host 'Installing official Linux Claude Desktop & WSLg clipboard bridge via APT (this may take 1-3 minutes)...'
        $aptScript = @(
            'set -euo pipefail',
            'export DEBIAN_FRONTEND=noninteractive',
            'apt-get update -qq',
            'apt-get install -y -qq ca-certificates curl gnupg libsecret-1-0 libsecret-tools gnome-keyring gsettings-desktop-schemas dbus-x11 wl-clipboard xclip zenity',
            'install -d -m 0755 /usr/share/keyrings',
            'curl --proto ''=https'' --tlsv1.2 -fsSLo /usr/share/keyrings/claude-desktop-archive-keyring.asc https://downloads.claude.ai/claude-desktop/key.asc',
            'echo "deb [signed-by=/usr/share/keyrings/claude-desktop-archive-keyring.asc] https://downloads.claude.ai/claude-desktop/apt/stable stable main" > /etc/apt/sources.list.d/claude-desktop.list',
            'apt-get update -qq',
            'apt-get install -y claude-desktop',
            (Get-WslSandboxGschemaCompileSnippet)
        ) -join "`n"
        $aptRes = Invoke-WslSandboxCommand -Arguments @('-d', $DistroName, '-u', 'root', '--exec', '/bin/bash', '-s') -StandardInput $aptScript -TimeoutMs 600000
        if (-not $aptRes.Success) {
            throw ("Failed installing Linux claude-desktop inside '{0}' (Exit {1}): {2}" -f $DistroName, $aptRes.ExitCode, $aptRes.StdErr)
        }
    }

    $existingMounts = if ($config.PSObject.Properties['sandbox'] -and $null -ne $config.sandbox -and $null -ne $config.sandbox.mounts) {
        @($config.sandbox.mounts)
    }
    else {
        @()
    }
    $config.sandbox = [pscustomobject]@{
        wslDistroName    = $DistroName
        wslUser          = $script:DefaultSandboxLinuxUser
        baseDistro       = $BaseDistro
        oauthBrowserMode = 'host'
        mounts           = $existingMounts
    }
    Save-ClaudeFixConfig -Config $config -ConfigPath $paths.ConfigPath

    $cliInstallResult = $null
    if ($WithCli) {
        $cliInstallResult = Install-ClaudeFixWslCli -InstallRoot $InstallRoot -ProfilesRoot $ProfilesRoot
    }

    $probe = Invoke-WslSandboxIsolationProbe -DistroName $DistroName -LinuxUser $script:DefaultSandboxLinuxUser
    return [pscustomobject]@{
        DistroName = $DistroName
        LinuxUser  = $script:DefaultSandboxLinuxUser
        InstallDir = $distroDir
        Reattached = [bool]$distroExistsAlready
        CliInstall = $cliInstallResult
        Isolation  = $probe
        WslConfig  = (Get-WslConfigPrivacyInfo)
    }
}

function Get-WslSandboxClaudeCliStatus {
    param(
        [string]$InstallRoot = (Join-Path $env:USERPROFILE '.claude-fix'),

        [string]$ProfilesRoot = (Join-Path $env:APPDATA 'Claude-Profiles'),

        [switch]$AllowBoot
    )
    $status = Get-ClaudeFixWslSandboxStatus -InstallRoot $InstallRoot -ProfilesRoot $ProfilesRoot
    if (-not $status.DistroExists) {
        return [pscustomobject]@{
            Checked   = $false
            Installed = $false
            Version   = ''
            Path      = ''
        }
    }
    if (-not $status.DistroRunning -and -not $AllowBoot) {
        return [pscustomobject]@{
            Checked   = $false
            Installed = $false
            Version   = ''
            Path      = ''
        }
    }
    if (-not (Test-ValidSandboxDistroName -Name $status.DistroName) -or -not (Test-ValidSandboxLinuxUser -UserName $status.LinuxUser)) {
        return [pscustomobject]@{
            Checked   = $false
            Installed = $false
            Version   = ''
            Path      = ''
        }
    }

    $probeScript = @(
        'set -euo pipefail',
        'export PATH="$HOME/.local/bin:/usr/local/bin:$PATH"',
        'bin="$(command -v claude 2>/dev/null || true)"',
        'if [[ -z "$bin" ]]; then',
        '  echo "INSTALLED=0"',
        '  exit 0',
        'fi',
        'ver="$("$bin" --version 2>/dev/null | head -n 1 || true)"',
        'echo "INSTALLED=1"',
        'echo "PATH=$bin"',
        'echo "VERSION=$ver"'
    ) -join "`n"
    $res = Invoke-WslSandboxCommand -Arguments @('-d', $status.DistroName, '-u', $status.LinuxUser, '--exec', '/bin/bash', '-s') -StandardInput ($probeScript + "`n") -TimeoutMs 15000
    if (-not $res.Success) {
        return [pscustomobject]@{
            Checked   = $false
            Installed = $false
            Version   = ''
            Path      = ''
        }
    }

    $installed = $false
    $cliPath = ''
    $cliVersion = ''
    foreach ($line in ($res.StdOut -split "`n")) {
        $t = $line.Trim()
        if ($t -eq 'INSTALLED=1') { $installed = $true }
        elseif ($t.StartsWith('PATH=', [System.StringComparison]::Ordinal)) { $cliPath = $t.Substring(5).Trim() }
        elseif ($t.StartsWith('VERSION=', [System.StringComparison]::Ordinal)) { $cliVersion = $t.Substring(8).Trim() }
    }

    return [pscustomobject]@{
        Checked   = $true
        Installed = $installed
        Version   = $cliVersion
        Path      = $cliPath
    }
}

function Install-ClaudeFixWslCli {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [string]$InstallRoot = (Join-Path $env:USERPROFILE '.claude-fix'),

        [string]$ProfilesRoot = (Join-Path $env:APPDATA 'Claude-Profiles')
    )
    $status = Get-ClaudeFixWslSandboxStatus -InstallRoot $InstallRoot -ProfilesRoot $ProfilesRoot
    if (-not $status.DistroExists) {
        throw ("WSL2 sandbox distro '{0}' is not initialized. Run 'claude-fix sandbox init' first." -f $status.DistroName)
    }
    if (-not (Test-ValidSandboxDistroName -Name $status.DistroName)) {
        throw ("Refusing to install CLI into non-claude-fix distro '{0}'." -f $status.DistroName)
    }
    if (-not (Test-ValidSandboxLinuxUser -UserName $status.LinuxUser)) {
        throw ("Invalid sandbox Linux username: '{0}'" -f $status.LinuxUser)
    }

    if (-not $PSCmdlet.ShouldProcess($status.DistroName, 'Install Linux Claude Code CLI inside WSL2 sandbox')) {
        return [pscustomobject]@{
            DistroName = $status.DistroName
            LinuxUser  = $status.LinuxUser
            Installed  = $false
            Version    = ''
            Path       = ''
        }
    }

    Write-WslSandboxFile -DistroName $status.DistroName -LinuxPath '/usr/local/bin/claude-fix-cli' -Content (Get-WslSandboxCliScriptContent) -ModeOctal '0755'
    Write-WslSandboxFile -DistroName $status.DistroName -LinuxPath '/usr/local/bin/claude-fix-url-relay' -Content (Get-WslSandboxUrlRelayScriptContent) -ModeOctal '0755'

    Write-Host ("Installing Linux Claude Code CLI inside '{0}' as '{1}'..." -f $status.DistroName, $status.LinuxUser)
    $installScript = @(
        'set -euo pipefail',
        'export PATH="$HOME/.local/bin:/usr/local/bin:$PATH"',
        'curl --proto ''=https'' --tlsv1.2 -fsSL https://claude.ai/install.sh | bash',
        'bin="$(command -v claude || true)"',
        'if [[ -z "$bin" && -x "$HOME/.local/bin/claude" ]]; then bin="$HOME/.local/bin/claude"; fi',
        'if [[ -z "$bin" ]]; then echo "claude binary not found after install" >&2; exit 1; fi',
        'ver="$("$bin" --version 2>/dev/null | head -n 1 || true)"',
        'echo "PATH=$bin"',
        'echo "VERSION=$ver"'
    ) -join "`n"

    $res = Invoke-WslSandboxCommand -Arguments @('-d', $status.DistroName, '-u', $status.LinuxUser, '--exec', '/bin/bash', '-s') -StandardInput ($installScript + "`n") -TimeoutMs 300000
    if (-not $res.Success) {
        throw ("Failed installing Linux Claude Code CLI inside '{0}' (Exit {1}): {2}" -f $status.DistroName, $res.ExitCode, $res.StdErr)
    }

    $cliPath = ''
    $cliVersion = ''
    foreach ($line in ($res.StdOut -split "`n")) {
        $t = $line.Trim()
        if ($t.StartsWith('PATH=', [System.StringComparison]::Ordinal)) { $cliPath = $t.Substring(5).Trim() }
        elseif ($t.StartsWith('VERSION=', [System.StringComparison]::Ordinal)) { $cliVersion = $t.Substring(8).Trim() }
    }

    return [pscustomobject]@{
        DistroName = $status.DistroName
        LinuxUser  = $status.LinuxUser
        Installed  = $true
        Version    = $cliVersion
        Path       = $cliPath
    }
}

function Update-ClaudeFixWslSandbox {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [string]$InstallRoot = (Join-Path $env:USERPROFILE '.claude-fix'),

        [string]$ProfilesRoot = (Join-Path $env:APPDATA 'Claude-Profiles'),

        [string]$CSharpSourceRoot = (Join-Path (Split-Path -Path $PSScriptRoot -Parent) 'CSharp')
    )
    $status = Get-ClaudeFixWslSandboxStatus -InstallRoot $InstallRoot -ProfilesRoot $ProfilesRoot
    if (-not $status.DistroExists) {
        throw ("WSL2 sandbox distro '{0}' is not initialized. Run 'claude-fix sandbox init' first." -f $status.DistroName)
    }
    if (-not (Test-ValidSandboxDistroName -Name $status.DistroName)) {
        throw ("Refusing to update non-claude-fix distro '{0}'." -f $status.DistroName)
    }
    if (-not (Test-ValidSandboxLinuxUser -UserName $status.LinuxUser)) {
        throw ("Invalid sandbox Linux username: '{0}'" -f $status.LinuxUser)
    }
    if (-not $PSCmdlet.ShouldProcess($status.DistroName, 'Update launcher wrappers and Linux claude-desktop inside WSL2 sandbox')) {
        return [pscustomobject]@{
            DistroName       = $status.DistroName
            ClaudeVersion    = ''
            LaunchersRebuilt = 0
        }
    }

    Write-Host ("Refreshing launcher wrappers and updating Linux claude-desktop inside '{0}'..." -f $status.DistroName)
    Write-WslSandboxFile -DistroName $status.DistroName -LinuxPath '/usr/local/bin/claude-fix-launch' -Content (Get-WslSandboxLauncherScriptContent) -ModeOctal '0755'
    Write-WslSandboxFile -DistroName $status.DistroName -LinuxPath '/usr/local/bin/claude-fix-status' -Content (Get-WslSandboxStatusScriptContent) -ModeOctal '0755'
    Write-WslSandboxFile -DistroName $status.DistroName -LinuxPath '/usr/local/bin/claude-fix-cli' -Content (Get-WslSandboxCliScriptContent) -ModeOctal '0755'
    Write-WslSandboxFile -DistroName $status.DistroName -LinuxPath '/usr/local/bin/claude-fix-url-relay' -Content (Get-WslSandboxUrlRelayScriptContent) -ModeOctal '0755'
    Write-WslSandboxFile -DistroName $status.DistroName -LinuxPath '/usr/local/bin/xdg-open' -Content (Get-WslSandboxXdgOpenScriptContent) -ModeOctal '0755'

    $updateScript = @(
        'set -euo pipefail',
        'export DEBIAN_FRONTEND=noninteractive',
        'apt-get update -qq',
        'apt-get install -y -qq libsecret-tools gnome-keyring gsettings-desktop-schemas',
        'apt-get install -y --only-upgrade claude-desktop || apt-get install -y claude-desktop',
        (Get-WslSandboxGschemaCompileSnippet),
        'dpkg-query -W -f=''${Version}\n'' claude-desktop'
    ) -join "`n"
    $res = Invoke-WslSandboxCommand -Arguments @('-d', $status.DistroName, '-u', 'root', '--exec', '/bin/bash', '-s') -StandardInput $updateScript -TimeoutMs 300000
    if (-not $res.Success) {
        throw ("Failed updating claude-desktop inside '{0}': {1}" -f $status.DistroName, $res.StdErr)
    }
    $lines = @($res.StdOut -split "`n" | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    $newVersion = if ($lines.Count -gt 0) { $lines[$lines.Count - 1].Trim() } else { 'unknown' }

    $launchersRebuilt = 0
    $paths = Get-ClaudeFixPath -InstallRoot $InstallRoot -ProfilesRoot $ProfilesRoot
    if (Test-Path -LiteralPath $paths.ConfigPath -PathType Leaf) {
        $sharedDir = Join-Path $CSharpSourceRoot 'Shared'
        $launcherProgram = Join-Path $CSharpSourceRoot 'Launcher\Program.cs'
        if ((Test-Path -LiteralPath $sharedDir -PathType Container) -and (Test-Path -LiteralPath $launcherProgram -PathType Leaf)) {
            $cfg = Get-ClaudeFixConfig -ConfigPath $paths.ConfigPath -ProfilesRoot $paths.ProfilesRoot
            $sharedSources = @(Get-ChildItem -LiteralPath $sharedDir -Filter '*.cs' -File | Sort-Object Name | Select-Object -ExpandProperty FullName)
            $launcherSources = @($sharedSources) + @($launcherProgram)
            foreach ($prof in @($cfg.profiles)) {
                if ($null -eq $prof -or -not [string]::Equals([string]$prof.sandboxMode, 'wsl2', [System.StringComparison]::OrdinalIgnoreCase)) {
                    continue
                }
                $launcherExe = [string]$prof.launcherExePath
                if ([string]::IsNullOrWhiteSpace($launcherExe) -or -not (Test-Path -LiteralPath $launcherExe -PathType Leaf)) {
                    continue
                }
                if (-not (Test-PathWithinDirectory -Path $launcherExe -BaseDirectory $paths.LaunchersDir)) {
                    continue
                }
                if (-not [string]::Equals(([System.IO.Path]::GetExtension($launcherExe)), '.exe', [System.StringComparison]::OrdinalIgnoreCase)) {
                    continue
                }
                $item = Get-Item -LiteralPath $launcherExe -Force -ErrorAction SilentlyContinue
                if ($null -eq $item -or (($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0)) {
                    continue
                }
                $icoArg = ''
                if ($prof.PSObject.Properties['iconPath'] -and -not [string]::IsNullOrWhiteSpace([string]$prof.iconPath)) {
                    $candIco = [string]$prof.iconPath
                    if (
                        (Test-Path -LiteralPath $candIco -PathType Leaf) -and
                        (Test-PathWithinDirectory -Path $candIco -BaseDirectory $paths.LaunchersDir) -and
                        [string]::Equals(([System.IO.Path]::GetExtension($candIco)), '.ico', [System.StringComparison]::OrdinalIgnoreCase)
                    ) {
                        $icoItem = Get-Item -LiteralPath $candIco -Force -ErrorAction SilentlyContinue
                        if ($null -ne $icoItem -and (($icoItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -eq 0)) {
                            $icoArg = $candIco
                        }
                    }
                }
                $comp = Invoke-CscCompile `
                    -SourceFiles $launcherSources `
                    -OutputPath $launcherExe `
                    -Target 'winexe' `
                    -References @('System.Runtime.Serialization.dll', 'System.Xml.dll', 'System.Windows.Forms.dll', 'System.Drawing.dll') `
                    -Win32Icon $icoArg `
                    -Optimize `
                    -NoThrow
                if ($comp.Success) {
                    $launchersRebuilt++
                }
                else {
                    Write-Warning ("Could not rebuild WSL2 profile launcher '{0}': {1}" -f $launcherExe, $comp.Output)
                }
            }
        }
    }

    $cliUpdated = $false
    $cliUpdateScript = @(
        'set -euo pipefail',
        'export PATH="$HOME/.local/bin:/usr/local/bin:$PATH"',
        'if command -v claude >/dev/null 2>&1; then',
        '  claude update >/dev/null 2>&1 || true',
        '  echo "CLI_UPDATED=1"',
        'fi'
    ) -join "`n"
    $cliUpdRes = Invoke-WslSandboxCommand -Arguments @('-d', $status.DistroName, '-u', $status.LinuxUser, '--exec', '/bin/bash', '-s') -StandardInput ($cliUpdateScript + "`n") -TimeoutMs 120000
    if ($cliUpdRes.Success -and $cliUpdRes.StdOut -match 'CLI_UPDATED=1') {
        $cliUpdated = $true
    }

    $wslCliRebuilt = $false
    if (Test-Path -LiteralPath $paths.WslCliExePath -PathType Leaf) {
        $wslSharedDir = Join-Path $CSharpSourceRoot 'Shared'
        $wslCliSrc = Join-Path $CSharpSourceRoot 'WslCli\Program.cs'
        if ((Test-Path -LiteralPath $wslSharedDir -PathType Container) -and (Test-Path -LiteralPath $wslCliSrc -PathType Leaf)) {
            $wslSharedFiles = @(Get-ChildItem -LiteralPath $wslSharedDir -Filter '*.cs' -File | Sort-Object Name | Select-Object -ExpandProperty FullName)
            $wslComp = Invoke-CscCompile `
                -SourceFiles (@($wslSharedFiles) + @($wslCliSrc)) `
                -OutputPath $paths.WslCliExePath `
                -Target 'exe' `
                -References @('System.Runtime.Serialization.dll', 'System.Xml.dll') `
                -Optimize `
                -NoThrow
            if ($wslComp.Success) {
                $wslCliRebuilt = $true
            }
            else {
                Write-Warning ("Could not rebuild claude-wsl-cli.exe: {0}" -f $wslComp.Output)
            }
        }
    }

    return [pscustomobject]@{
        DistroName       = $status.DistroName
        ClaudeVersion    = $newVersion
        LaunchersRebuilt = $launchersRebuilt
        CliUpdated       = $cliUpdated
        WslCliRebuilt    = $wslCliRebuilt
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
    if (-not (Test-SafeSandboxMountHostPath -HostPath $HostPath -InstallRoot $InstallRoot -ProfilesRoot $ProfilesRoot)) {
        throw ("Refusing to mount protected or unsafe host directory '{0}' into the sandbox. Pick a specific project folder." -f $HostPath)
    }
    $fullHost = Format-NormalizedPath -Path ([System.IO.Path]::GetFullPath($HostPath))
    if (-not (Test-Path -LiteralPath $fullHost -PathType Container)) {
        throw ("Host directory does not exist: '{0}'" -f $fullHost)
    }
    if (Test-HostPathHasReparsePointAncestor -FullPath $fullHost) {
        throw ("Refusing to mount NTFS junction/symlink '{0}' (or a path traversing one) into the sandbox." -f $fullHost)
    }

    $status = Get-ClaudeFixWslSandboxStatus -InstallRoot $InstallRoot -ProfilesRoot $ProfilesRoot
    if (-not $status.DistroExists) {
        throw ("WSL2 sandbox distro '{0}' is not initialized. Run 'claude-fix sandbox init' first." -f $status.DistroName)
    }
    if (-not (Test-ValidSandboxDistroName -Name $status.DistroName)) {
        throw ("Refusing to mount a host folder into non-claude-fix distro '{0}'." -f $status.DistroName)
    }
    if (-not (Test-ValidSandboxLinuxUser -UserName $status.LinuxUser)) {
        throw ("Invalid sandbox Linux username: '{0}'" -f $status.LinuxUser)
    }

    $safeName = ConvertTo-WslSandboxMountName -NameOrPath $(if ([string]::IsNullOrWhiteSpace($MountName)) { $fullHost } else { $MountName })
    $guestPath = '/home/' + $status.LinuxUser + '/workspace/' + $safeName
    $readOnlyFlag = if ($ReadOnly) { '1' } else { '0' }

    $mountScript = @(
        'set -euo pipefail',
        'host_path="$1"',
        'linux_user="$2"',
        'mount_name="$3"',
        'read_only="$4"',
        'home_dir="/home/$linux_user"',
        'ws_dir="$home_dir/workspace"',
        'guest_path="$ws_dir/$mount_name"',
        'if [[ -L /home || -L "$home_dir" || ! -d "$home_dir" ]]; then',
        '  echo "Refusing symlinked or missing sandbox home directory: $home_dir" >&2',
        '  exit 1',
        'fi',
        'if [[ -L "$ws_dir" ]]; then',
        '  echo "Refusing symlinked sandbox workspace directory: $ws_dir" >&2',
        '  exit 1',
        'fi',
        'uid="$(id -u "$linux_user")"',
        'gid="$(id -g "$linux_user")"',
        'if [[ ! -d "$ws_dir" ]]; then',
        '  mkdir -m 0755 "$ws_dir"',
        'fi',
        'if [[ -L "$ws_dir" || ! -d "$ws_dir" ]]; then',
        '  echo "Refusing symlinked sandbox workspace directory: $ws_dir" >&2',
        '  exit 1',
        'fi',
        'if ! mountpoint -q "$ws_dir"; then',
        '  mount --bind "$ws_dir" "$ws_dir"',
        'fi',
        'if [[ -L /home || -L "$home_dir" || -L "$ws_dir" || ! -d "$ws_dir" ]]; then',
        '  echo "Refusing symlinked sandbox workspace directory: $ws_dir" >&2',
        '  exit 1',
        'fi',
        'resolved_ws="$(realpath -- "$ws_dir")"',
        'if [[ "$resolved_ws" != "$ws_dir" ]]; then',
        '  echo "Refusing canonical path mismatch for sandbox workspace directory: $resolved_ws" >&2',
        '  exit 1',
        'fi',
        'chown -h root:root "$ws_dir"',
        'chmod 0755 "$ws_dir"',
        'if [[ -L "$guest_path" ]]; then',
        '  echo "Refusing symlinked sandbox mount target: $guest_path" >&2',
        '  exit 1',
        'fi',
        'if mountpoint -q "$guest_path"; then',
        '  resolved_existing="$(realpath -- "$guest_path")"',
        '  if [[ "$resolved_existing" != "$guest_path" ]]; then',
        '    echo "Refusing canonical path mismatch on existing mount: $resolved_existing" >&2',
        '    exit 1',
        '  fi',
        '  umount "$guest_path"',
        'fi',
        'if [[ -L "$guest_path" ]]; then',
        '  echo "Refusing symlinked sandbox mount target: $guest_path" >&2',
        '  exit 1',
        'fi',
        'if [[ ! -d "$guest_path" ]]; then',
        '  mkdir -m 0755 "$guest_path"',
        'fi',
        'if [[ -L "$ws_dir" || -L "$guest_path" || ! -d "$guest_path" ]]; then',
        '  echo "Refusing invalid sandbox mount target: $guest_path" >&2',
        '  exit 1',
        'fi',
        'resolved_guest="$(realpath -- "$guest_path")"',
        'if [[ "$resolved_guest" != "$guest_path" ]]; then',
        '  echo "Refusing canonical path mismatch for sandbox mount target: $resolved_guest" >&2',
        '  exit 1',
        'fi',
        'chown -h "$uid:$gid" "$guest_path"',
        'opts="metadata,uid=${uid},gid=${gid},umask=022"',
        'if [[ "$read_only" == "1" ]]; then',
        '  opts="ro,${opts}"',
        'fi',
        'mount -t drvfs -o "$opts" -- "$host_path" "$guest_path"'
    ) -join "`n"
    $res = Invoke-WslSandboxCommand -Arguments @('-d', $status.DistroName, '-u', 'root', '--exec', '/bin/bash', '-s', '--', $fullHost, $status.LinuxUser, $safeName, $readOnlyFlag) -StandardInput ($mountScript + "`n") -TimeoutMs 30000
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

    if (-not (Test-ValidSandboxLinuxUser -UserName $status.LinuxUser)) {
        throw ("Invalid sandbox Linux username: '{0}'" -f $status.LinuxUser)
    }

    if ([string]::IsNullOrWhiteSpace($targetGuest)) {
        $safeName = ConvertTo-WslSandboxMountName -NameOrPath $needle
        $targetGuest = '/home/' + $status.LinuxUser + '/workspace/' + $safeName
    }

    # Only ever unmount/rmdir inside the configured non-root user's managed /home/<user>/workspace/<name>
    # mount root, even if config.json records a tampered guestPath (SEC-18).
    $expectedGuestPattern = '^/home/' + [regex]::Escape($status.LinuxUser) + '/workspace/[A-Za-z0-9_][A-Za-z0-9._-]{0,62}$'
    if ($targetGuest -cnotmatch $expectedGuestPattern) {
        throw ("Refusing to unmount unmanaged sandbox guest path '{0}'." -f $targetGuest)
    }

    if ($status.DistroExists) {
        if (-not (Test-ValidSandboxDistroName -Name $status.DistroName)) {
            throw ("Refusing to run unmount inside non-claude-fix distro '{0}'." -f $status.DistroName)
        }
        $umountScript = @(
            'set -euo pipefail',
            'gp="$1"',
            'ws_dir="$(dirname "$gp")"',
            'home_dir="$(dirname "$ws_dir")"',
            'if [[ -L /home || -L "$home_dir" || -L "$ws_dir" || -L "$gp" ]]; then',
            '  echo "Refusing symlink in sandbox unmount path: $gp" >&2',
            '  exit 1',
            'fi',
            'if [[ -d "$ws_dir" ]]; then',
            '  if ! mountpoint -q "$ws_dir"; then',
            '    mount --bind "$ws_dir" "$ws_dir"',
            '  fi',
            '  resolved_ws="$(realpath -- "$ws_dir")"',
            '  if [[ -L "$ws_dir" || "$resolved_ws" != "$ws_dir" ]]; then',
            '    echo "Refusing canonical path mismatch for sandbox workspace directory: $resolved_ws" >&2',
            '    exit 1',
            '  fi',
            '  chown -h root:root "$ws_dir"',
            '  chmod 0755 "$ws_dir"',
            'fi',
            'if [[ -L "$gp" ]]; then',
            '  echo "Refusing symlink in sandbox unmount path: $gp" >&2',
            '  exit 1',
            'fi',
            'if [[ -e "$gp" ]]; then',
            '  resolved_gp="$(realpath -- "$gp")"',
            '  if [[ "$resolved_gp" != "$gp" ]]; then',
            '    echo "Refusing canonical path mismatch for sandbox unmount target: $resolved_gp" >&2',
            '    exit 1',
            '  fi',
            'fi',
            'if mountpoint -q "$gp"; then umount "$gp"; fi',
            'if [[ ! -L "$gp" && -d "$gp" ]]; then rmdir "$gp" 2>/dev/null || true; fi'
        ) -join "`n"
        $res = Invoke-WslSandboxCommand -Arguments @('-d', $status.DistroName, '-u', 'root', '--exec', '/bin/bash', '-s', '--', $targetGuest) -StandardInput ($umountScript + "`n") -TimeoutMs 30000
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
    'Test-WslNoDistroMessage',
    'ConvertFrom-WslDistroListResult',
    'ConvertFrom-WslVersionOutput',
    'Resolve-WslSandboxReadiness',
    'Get-WslSandboxReadiness',
    'Install-ClaudeFixWslPrerequisite',
    'Get-WslSandboxConfContent',
    'Get-WslSandboxGschemaOverrideContent',
    'Get-WslSandboxLauncherScriptContent',
    'Get-WslSandboxStatusScriptContent',
    'Get-WslSandboxCliScriptContent',
    'Get-WslSandboxUrlRelayScriptContent',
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
    'Get-ClaudeFixWslSandboxList',
    'Initialize-ClaudeFixWslSandbox',
    'Get-WslSandboxClaudeCliStatus',
    'Install-ClaudeFixWslCli',
    'Update-ClaudeFixWslSandbox',
    'Mount-ClaudeFixWslFolder',
    'Dismount-ClaudeFixWslFolder',
    'Remove-ClaudeFixWslSandbox'
)
