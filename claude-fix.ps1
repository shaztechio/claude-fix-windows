# Copyright (c) 2026 Shazron Abdullah (shaztechio)
# SPDX-License-Identifier: MIT

<#
.SYNOPSIS
    Main CLI entrypoint for claude-fix-windows.

.DESCRIPTION
    Manages isolated multi-profile Claude Desktop installations, Claude Code pairing,
    and claude:// OAuth/connector routing on Windows 10/11 (PowerShell 5.1 & 7+).

.EXAMPLE
    .\claude-fix.ps1 doctor

.EXAMPLE
    .\claude-fix.ps1 status

.EXAMPLE
    .\claude-fix.ps1 list --json
#>
[CmdletBinding()]
param(
    [Parameter(Position = 0)]
    [string]$Command = 'help',

    [Parameter(ValueFromRemainingArguments = $true)]
    [string[]]$CommandArgs = @()
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$script:ClaudeFixVersion = '0.1.0-phase1'
$script:ModuleRoot = Join-Path $PSScriptRoot 'src\PowerShell'

Import-Module (Join-Path $script:ModuleRoot 'Config.psm1') -Force
Import-Module (Join-Path $script:ModuleRoot 'ClaudeDiscovery.psm1') -Force
Import-Module (Join-Path $script:ModuleRoot 'Compiler.psm1') -Force
Import-Module (Join-Path $script:ModuleRoot 'Doctor.psm1') -Force

function Get-ClaudeFixUsageText {
    return @"
claude-fix-windows v$script:ClaudeFixVersion
Isolated multi-profile switcher & OAuth router for Claude Desktop on Windows.

Usage:
  claude-fix <command> [options]

Available Commands:
  doctor                  Diagnose Claude Desktop, csc.exe, claude:// protocol, PATH, and config
  list                    List configured profiles, paths, running state, and paired CLAUDE_CONFIG_DIR
  status                  Show resolved Claude Desktop, claude:// handler status, and profile summary
  help                    Show this help message
  version                 Show version information

Planned Commands (Phases 2-4):
  create <Name...>        Create isolated profile launcher, icon, and shortcuts (Phase 2)
  remove <Name>           Remove a profile launcher and shortcuts (Phase 2)
  import-default <Name>   Import existing default Claude Desktop profile (Phase 2)
  oauth-router <action>   Manage claude:// OAuth router: on | off | status (Phase 3)
  config-dir <Prof> <Dir> Pair or unpair CLAUDE_CONFIG_DIR and CLI shims (Phase 4)
  clean [--purge-data]    Remove all claude-fix artifacts and restore registry (Phase 4)

Global Options:
  --json                  Output structured JSON (supported by doctor, list, status)
  --install-root <Path>   Override installation root (default: %USERPROFILE%\.claude-fix)
  --profiles-root <Path>  Override profiles root (default: %APPDATA%\Claude-Profiles)
"@
}

function ConvertFrom-CliArgumentList {
    param(
        [string[]]$RawArgs = @()
    )
    $asJson = $false
    $installRoot = Join-Path $env:USERPROFILE '.claude-fix'
    $profilesRoot = Join-Path $env:APPDATA 'Claude-Profiles'
    $positional = New-Object 'System.Collections.Generic.List[string]'

    for ($i = 0; $i -lt $RawArgs.Count; $i++) {
        $arg = $RawArgs[$i]
        switch -Regex ($arg) {
            '^(--json|-Json)$' {
                $asJson = $true
            }
            '^(--install-root|-InstallRoot)$' {
                if (($i + 1) -ge $RawArgs.Count) {
                    throw 'Option --install-root requires a path value.'
                }
                $i++
                $installRoot = $RawArgs[$i]
            }
            '^(--profiles-root|-ProfilesRoot)$' {
                if (($i + 1) -ge $RawArgs.Count) {
                    throw 'Option --profiles-root requires a path value.'
                }
                $i++
                $profilesRoot = $RawArgs[$i]
            }
            default {
                $positional.Add($arg) | Out-Null
            }
        }
    }

    return [pscustomobject]@{
        AsJson       = $asJson
        InstallRoot  = $installRoot
        ProfilesRoot = $profilesRoot
        Positional   = @($positional.ToArray())
    }
}

function Get-ProfileStatusEntry {
    param(
        [Parameter(Mandatory = $true)]
        [object]$Config,

        [AllowNull()]
        [object]$State = $null
    )
    $lastUsed = if ($null -ne $State -and $State.PSObject.Properties['lastUsedProfile']) { [string]$State.lastUsedProfile } else { '' }
    $rows = New-Object 'System.Collections.Generic.List[object]'
    foreach ($prof in @($Config.profiles)) {
        if ($null -eq $prof) { continue }
        $lock = if (-not [string]::IsNullOrWhiteSpace([string]$prof.userDataDir)) {
            Test-ProfileLockfile -UserDataDir ([string]$prof.userDataDir)
        }
        else {
            [pscustomobject]@{ IsRunning = $false; Detail = 'unset' }
        }
        $rows.Add([pscustomobject]@{
            Name                = [string]$prof.name
            Slug                = [string]$prof.slug
            Running             = [bool]$lock.IsRunning
            LastUsed            = [string]::Equals([string]$prof.slug, $lastUsed, [System.StringComparison]::OrdinalIgnoreCase)
            UserDataDir         = [string]$prof.userDataDir
            IsolateLocalAppData = [bool]$prof.isolateLocalAppData
            ClaudeConfigDir     = $prof.claudeConfigDir
            Color               = [string]$prof.color
        }) | Out-Null
    }
    return @($rows.ToArray())
}

function Invoke-ClaudeFixCli {
    param(
        [string]$SubCommand = 'help',

        [string[]]$SubArgs = @(),

        [string]$RegistrySoftwareRoot = 'HKCU:\Software'
    )
    $normalizedCmd = if ([string]::IsNullOrWhiteSpace($SubCommand)) { 'help' } else { $SubCommand.Trim().ToLowerInvariant() }

    if ($normalizedCmd -in @('help', '-h', '--help', '/?')) {
        Write-Host (Get-ClaudeFixUsageText)
        return 0
    }
    if ($normalizedCmd -in @('version', '-v', '--version')) {
        Write-Host ('claude-fix-windows {0}' -f $script:ClaudeFixVersion)
        return 0
    }

    $opts = $null
    try {
        $opts = ConvertFrom-CliArgumentList -RawArgs $SubArgs
    }
    catch {
        Write-Error $_.Exception.Message
        return 2
    }

    $paths = Get-ClaudeFixPath -InstallRoot $opts.InstallRoot -ProfilesRoot $opts.ProfilesRoot

    switch ($normalizedCmd) {
        'doctor' {
            $report = Invoke-ClaudeFixDoctor `
                -InstallRoot $paths.InstallRoot `
                -ProfilesRoot $paths.ProfilesRoot `
                -RegistrySoftwareRoot $RegistrySoftwareRoot
            if ($opts.AsJson) {
                Write-Output ($report | ConvertTo-Json -Depth 8)
            }
            else {
                Write-Host (Format-ClaudeFixDoctorReport -Report $report)
            }
            if ($report.Summary.Healthy) { return 0 } else { return 1 }
        }

        'list' {
            $config = Get-ClaudeFixConfig -ConfigPath $paths.ConfigPath -ProfilesRoot $paths.ProfilesRoot
            $state = Get-ClaudeFixState -StatePath $paths.StatePath
            $rows = @(Get-ProfileStatusEntry -Config $config -State $state)

            if ($opts.AsJson) {
                Write-Output ([pscustomobject]@{
                        installRoot = $paths.InstallRoot
                        profiles    = $rows
                    } | ConvertTo-Json -Depth 6)
                return 0
            }

            if ($rows.Count -eq 0) {
                Write-Host 'No profiles configured yet.'
                return 0
            }

            foreach ($r in $rows) {
                $statusText = if ($r.Running) { 'running' } else { 'stopped' }
                $lastTag = if ($r.LastUsed) { ' [last-used]' } else { '' }
                $cfgDir = if (-not [string]::IsNullOrWhiteSpace([string]$r.ClaudeConfigDir)) { [string]$r.ClaudeConfigDir } else { '<default>' }
                Write-Host ('- {0} ({1}) [{2}]{3}' -f $r.Name, $r.Slug, $statusText, $lastTag)
                Write-Host ('    Data:            {0}' -f $r.UserDataDir)
                Write-Host ('    CLAUDE_CONFIG:   {0}' -f $cfgDir)
                Write-Host ('    Color:           {0} | IsolateLocalAppData: {1}' -f $r.Color, $r.IsolateLocalAppData)
            }
            return 0
        }

        'status' {
            $config = Get-ClaudeFixConfig -ConfigPath $paths.ConfigPath -ProfilesRoot $paths.ProfilesRoot
            $state = Get-ClaudeFixState -StatePath $paths.StatePath
            $rows = @(Get-ProfileStatusEntry -Config $config -State $state)
            $manualOverride = if ($config.PSObject.Properties['claudeExePath']) { [string]$config.claudeExePath } else { '' }
            $discovery = Get-ClaudeDesktopInstallation -ManualOverridePath $manualOverride
            $proto = Get-ClaudeProtocolStatus -RegistrySoftwareRoot $RegistrySoftwareRoot -RouterExePath $paths.RouterExePath

            $payload = [pscustomobject]@{
                version        = $script:ClaudeFixVersion
                installRoot    = $paths.InstallRoot
                claudeDesktop  = $discovery.Selected
                protocolStatus = $proto.EffectiveStatus
                lastUsed       = $state.lastUsedProfile
                profiles       = $rows
            }

            if ($opts.AsJson) {
                Write-Output ($payload | ConvertTo-Json -Depth 8)
                return 0
            }

            $claudeText = if ($null -ne $discovery.Selected) {
                ('{0} ({1})' -f $discovery.Selected.Path, $discovery.Selected.Kind)
            }
            else {
                '<not found>'
            }
            Write-Host ('claude-fix-windows v{0}' -f $script:ClaudeFixVersion)
            Write-Host ('  Claude Desktop:   {0}' -f $claudeText)
            Write-Host ('  claude:// Router: {0}' -f $proto.EffectiveStatus)
            Write-Host ('  Profiles:         {0} configured ({1} running)' -f $rows.Count, @($rows | Where-Object { $_.Running }).Count)
            if (-not [string]::IsNullOrWhiteSpace([string]$state.lastUsedProfile)) {
                Write-Host ('  Last Used:        {0}' -f $state.lastUsedProfile)
            }
            return 0
        }

        'create' {
            Write-Host "Command 'create' is planned for Phase 2 (C# WinExe launchers, icons, and shortcuts)." -ForegroundColor Yellow
            return 2
        }
        'remove' {
            Write-Host "Command 'remove' is planned for Phase 2." -ForegroundColor Yellow
            return 2
        }
        'import-default' {
            Write-Host "Command 'import-default' is planned for Phase 2." -ForegroundColor Yellow
            return 2
        }
        'oauth-router' {
            Write-Host "Command 'oauth-router' is planned for Phase 3 (claude:// OAuth router & registry registration)." -ForegroundColor Yellow
            return 2
        }
        'config-dir' {
            Write-Host "Command 'config-dir' is planned for Phase 4 (Claude Code CLI shims & pairing)." -ForegroundColor Yellow
            return 2
        }
        'clean' {
            Write-Host "Command 'clean' is planned for Phase 4. In the meantime, use .\uninstall.ps1." -ForegroundColor Yellow
            return 2
        }
        default {
            Write-Host ("Unknown command: '{0}'. Run 'claude-fix help' for usage." -f $SubCommand) -ForegroundColor Red
            return 2
        }
    }
}

if ($MyInvocation.InvocationName -ne '.') {
    $exitCode = Invoke-ClaudeFixCli -SubCommand $Command -SubArgs $CommandArgs
    exit $exitCode
}
