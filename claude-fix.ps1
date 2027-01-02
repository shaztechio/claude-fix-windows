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
    .\claude-fix.ps1 create Work Personal

.EXAMPLE
    .\claude-fix.ps1 list --json
#>
param(
    [Parameter(ValueFromRemainingArguments = $true)]
    [string[]]$CliArgs = @()
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$script:ClaudeFixVersion = '2.0.1'
$script:ModuleRoot = Join-Path $PSScriptRoot 'src\PowerShell'
$script:CSharpSourceRoot = Join-Path $PSScriptRoot 'src\CSharp'

Import-Module (Join-Path $script:ModuleRoot 'Config.psm1') -Force
Import-Module (Join-Path $script:ModuleRoot 'ClaudeDiscovery.psm1') -Force
Import-Module (Join-Path $script:ModuleRoot 'Compiler.psm1') -Force
Import-Module (Join-Path $script:ModuleRoot 'IconGenerator.psm1') -Force
Import-Module (Join-Path $script:ModuleRoot 'Shortcuts.psm1') -Force
Import-Module (Join-Path $script:ModuleRoot 'Shims.psm1') -Force
Import-Module (Join-Path $script:ModuleRoot 'Doctor.psm1') -Force
Import-Module (Join-Path $script:ModuleRoot 'Profiles.psm1') -Force
Import-Module (Join-Path $script:ModuleRoot 'ProfileArchive.psm1') -Force
Import-Module (Join-Path $script:ModuleRoot 'Registry.psm1') -Force
Import-Module (Join-Path $script:ModuleRoot 'Tray.psm1') -Force
Import-Module (Join-Path $script:ModuleRoot 'Setup.psm1') -Force
Import-Module (Join-Path $script:ModuleRoot 'SandboxWsl.psm1') -Force

function Get-ClaudeFixHelpCatalog {
    $categories = @(
        [pscustomobject]@{
            Title    = 'Setup & Profiles'
            Commands = @(
                [pscustomobject]@{
                    Name         = 'setup'
                    Aliases      = @()
                    Headline     = 'setup'
                    Summary      = 'Guided interactive setup (import/create profiles + enable claude:// router)'
                    SupportsJson = $false
                    Usage        = @(
                        'claude-fix setup [options]'
                    )
                    Subcommands  = @()
                    Options      = @(
                        [pscustomobject]@{ Syntax = '--sandbox [wsl2|none]'; Flags = @('--sandbox'); Description = 'Initialize WSL2 sandbox and create sandboxed profiles (defaults to wsl2 when passed; native when omitted)' }
                        [pscustomobject]@{ Syntax = '--no-desktop'; Flags = @('--no-desktop'); Description = 'Skip creating Desktop .lnk shortcut(s)' }
                    )
                    Examples     = @(
                        'claude-fix setup'
                        'claude-fix setup --sandbox'
                        'claude-fix setup --sandbox --no-desktop'
                    )
                },
                [pscustomobject]@{
                    Name         = 'create'
                    Aliases      = @()
                    Headline     = 'create <Name...>'
                    Summary      = 'Create isolated profile launcher(s), custom .ico badge, and shortcuts'
                    SupportsJson = $false
                    Usage        = @(
                        'claude-fix create <Name...> [options]'
                    )
                    Subcommands  = @()
                    Options      = @(
                        [pscustomobject]@{ Syntax = '--sandbox [wsl2|none]'; Flags = @('--sandbox'); Description = 'Run profile inside WSL2 sandbox (defaults to wsl2 when passed; omit or pass none for native)' }
                        [pscustomobject]@{ Syntax = '--color <#RRGGBB>'; Flags = @('--color'); Description = 'Custom badge hex color (single profile only)' }
                        [pscustomobject]@{ Syntax = '--icon <Path>'; Flags = @('--icon'); Description = 'Custom .ico/.png/.jpg/.bmp image file (single profile only)' }
                        [pscustomobject]@{ Syntax = '--label <Char>'; Flags = @('--label'); Description = 'Custom badge character for generated .ico (single profile only)' }
                        [pscustomobject]@{ Syntax = '--claude-config-dir <Path>'; Flags = @('--claude-config-dir'); Description = 'Pair a CLAUDE_CONFIG_DIR path and create claude-<slug> shims (single profile only)' }
                        [pscustomobject]@{ Syntax = '--host'; Flags = @('--host'); Description = 'Use Windows host Claude Code CLI shim instead of WSL2 sandbox shim (with --sandbox wsl2)' }
                        [pscustomobject]@{ Syntax = '--user-data-dir <Path>'; Flags = @('--user-data-dir'); Description = 'Custom --user-data-dir path (single profile only; native profiles)' }
                        [pscustomobject]@{ Syntax = '--isolate-localappdata'; Flags = @('--isolate-localappdata'); Description = 'Opt-in per-profile LOCALAPPDATA isolation (for older MSIX builds)' }
                        [pscustomobject]@{ Syntax = '--no-desktop'; Flags = @('--no-desktop'); Description = 'Skip creating Desktop .lnk shortcut(s)' }
                    )
                    Examples     = @(
                        'claude-fix create Work Personal'
                        'claude-fix create SandboxWork --sandbox'
                        'claude-fix create Work --color "#4A90D9" --claude-config-dir "$HOME\.claude-work"'
                    )
                },
                [pscustomobject]@{
                    Name         = 'import-default'
                    Aliases      = @()
                    Headline     = 'import-default <Name>'
                    Summary      = 'Copy existing default Claude Desktop profile into an isolated profile'
                    SupportsJson = $false
                    Usage        = @(
                        'claude-fix import-default <Name> [options]'
                    )
                    Subcommands  = @()
                    Options      = @(
                        [pscustomobject]@{ Syntax = '--color <#RRGGBB>'; Flags = @('--color'); Description = 'Custom badge hex color' }
                        [pscustomobject]@{ Syntax = '--icon <Path>'; Flags = @('--icon'); Description = 'Custom .ico/.png/.jpg/.bmp image file' }
                        [pscustomobject]@{ Syntax = '--label <Char>'; Flags = @('--label'); Description = 'Custom badge character for generated .ico' }
                        [pscustomobject]@{ Syntax = '--source-dir <Path>'; Flags = @('--source-dir'); Description = 'Explicit default profile directory to copy from' }
                        [pscustomobject]@{ Syntax = '--isolate-localappdata'; Flags = @('--isolate-localappdata'); Description = 'Opt-in per-profile LOCALAPPDATA isolation' }
                        [pscustomobject]@{ Syntax = '--no-desktop'; Flags = @('--no-desktop'); Description = 'Skip creating Desktop .lnk shortcut' }
                    )
                    Examples     = @(
                        'claude-fix import-default Personal'
                        'claude-fix import-default Work --color "#50A868" --no-desktop'
                    )
                },
                [pscustomobject]@{
                    Name         = 'launch'
                    Aliases      = @('open')
                    Headline     = 'launch [Name]'
                    Summary      = 'Open the Profile Picker dialog, or launch a profile directly (alias: open)'
                    SupportsJson = $false
                    Usage        = @(
                        'claude-fix launch [Profile] [options]'
                        'claude-fix open [Profile] [options]'
                    )
                    Subcommands  = @()
                    Options      = @(
                        [pscustomobject]@{ Syntax = '--rebuild'; Flags = @('--rebuild'); Description = 'Recompile claude-picker.exe before opening (when no profile name is given)' }
                    )
                    Examples     = @(
                        'claude-fix launch'
                        'claude-fix launch Work'
                        'claude-fix open personal'
                    )
                },
                [pscustomobject]@{
                    Name         = 'rename'
                    Aliases      = @()
                    Headline     = 'rename <Name> <NewName>'
                    Summary      = 'Rename a profile, update shortcuts/launcher/shims, and move default data dir'
                    SupportsJson = $true
                    Usage        = @(
                        'claude-fix rename <Profile> <NewName> [options]'
                    )
                    Subcommands  = @()
                    Options      = @(
                        [pscustomobject]@{ Syntax = '--keep-data-dir'; Flags = @('--keep-data-dir'); Description = 'Keep the existing userDataDir path instead of moving it to the new slug' }
                        [pscustomobject]@{ Syntax = '--keep-icon'; Flags = @('--keep-icon'); Description = 'Keep the current .ico file instead of regenerating a default letter badge' }
                        [pscustomobject]@{ Syntax = '--color <#RRGGBB>'; Flags = @('--color'); Description = 'Regenerate colored badge .ico with a new hex color' }
                        [pscustomobject]@{ Syntax = '--icon <Path>'; Flags = @('--icon'); Description = 'Replace icon from a custom .ico/.png/.jpg/.bmp/.gif/.exe file' }
                        [pscustomobject]@{ Syntax = '--label <Char>'; Flags = @('--label'); Description = 'Regenerate colored badge .ico with a custom letter/character' }
                        [pscustomobject]@{ Syntax = '--no-desktop'; Flags = @('--no-desktop'); Description = 'Remove/skip the Desktop .lnk shortcut' }
                        [pscustomobject]@{ Syntax = '--cli-path <Path>'; Flags = @('--cli-path'); Description = 'Explicit path to Claude Code CLI executable for regenerating shims' }
                    )
                    Examples     = @(
                        'claude-fix rename Work "Acme Corp"'
                        'claude-fix rename Work Consulting --keep-icon --keep-data-dir'
                    )
                },
                [pscustomobject]@{
                    Name         = 'remove'
                    Aliases      = @()
                    Headline     = 'remove <Name>'
                    Summary      = 'Remove a profile launcher, icon, shortcuts, shims, and config entry'
                    SupportsJson = $false
                    Usage        = @(
                        'claude-fix remove <Profile> [options]'
                    )
                    Subcommands  = @()
                    Options      = @(
                        [pscustomobject]@{ Syntax = '--purge-data'; Flags = @('--purge-data'); Description = 'Also delete the profile userDataDir / localAppDataDir (or WSL2 profile data)' }
                    )
                    Examples     = @(
                        'claude-fix remove OldClient'
                        'claude-fix remove OldClient --purge-data'
                    )
                }
            )
        },
        [pscustomobject]@{
            Title    = 'Icons & System Tray'
            Commands = @(
                [pscustomobject]@{
                    Name         = 'icon'
                    Aliases      = @()
                    Headline     = 'icon <Name> [ImagePath]'
                    Summary      = 'Change a profile icon or colored badge and rebuild its launcher'
                    SupportsJson = $false
                    Usage        = @(
                        'claude-fix icon <Profile> [ImagePath] [options]'
                    )
                    Subcommands  = @()
                    Options      = @(
                        [pscustomobject]@{ Syntax = '--icon <Path>'; Flags = @('--icon'); Description = 'Custom .ico/.png/.jpg/.bmp/.gif/.exe file (alternative to positional ImagePath)' }
                        [pscustomobject]@{ Syntax = '--default'; Flags = @('--default'); Description = 'Use the official Claude Desktop app icon' }
                        [pscustomobject]@{ Syntax = '--color <#RRGGBB>'; Flags = @('--color'); Description = 'Regenerate colored badge .ico with a new hex color' }
                        [pscustomobject]@{ Syntax = '--label <Char>'; Flags = @('--label'); Description = 'Regenerate colored badge .ico with a custom letter/character' }
                        [pscustomobject]@{ Syntax = '--rebuild'; Flags = @('--rebuild'); Description = 'Recompile launcher WinExe and refresh shortcuts keeping current icon' }
                        [pscustomobject]@{ Syntax = '--no-desktop'; Flags = @('--no-desktop'); Description = 'Skip creating/updating Desktop .lnk shortcut' }
                    )
                    Examples     = @(
                        'claude-fix icon Work --color "#2EA8A8" --label W'
                        'claude-fix icon Work C:\Icons\work.png'
                        'claude-fix icon Personal --default'
                    )
                },
                [pscustomobject]@{
                    Name         = 'tray'
                    Aliases      = @()
                    Headline     = 'tray [action]'
                    Summary      = 'Manage unified claude-fix system tray switcher (start|stop|status|autostart)'
                    SupportsJson = $true
                    Usage        = @(
                        'claude-fix tray [start|stop|status] [options]'
                        'claude-fix tray autostart <on|off> [--json]'
                    )
                    Subcommands  = @(
                        [pscustomobject]@{
                            Name        = 'start'
                            Headline    = 'start'
                            Summary     = 'Start claude-tray.exe background tray switcher'
                            Usage       = @('claude-fix tray start [--rebuild] [--keep-in-taskbar|--no-keep-in-taskbar] [--json]')
                            OptionFlags = @('--rebuild', '--keep-in-taskbar', '--no-keep-in-taskbar')
                            Examples    = @(
                                'claude-fix tray start'
                                'claude-fix tray start --no-keep-in-taskbar'
                            )
                        },
                        [pscustomobject]@{
                            Name        = 'stop'
                            Headline    = 'stop'
                            Summary     = 'Stop running claude-tray.exe process'
                            Usage       = @('claude-fix tray stop [--json]')
                            OptionFlags = @()
                            Examples    = @(
                                'claude-fix tray stop'
                            )
                        },
                        [pscustomobject]@{
                            Name        = 'status'
                            Headline    = 'status'
                            Summary     = 'Show tray running state, PID(s), binary path, and autostart status (default)'
                            Usage       = @('claude-fix tray status [--json]')
                            OptionFlags = @()
                            Examples    = @(
                                'claude-fix tray status'
                                'claude-fix tray status --json'
                            )
                        },
                        [pscustomobject]@{
                            Name        = 'autostart'
                            Headline    = 'autostart <on|off>'
                            Summary     = 'Enable or disable tray autostart on Windows sign-in'
                            Usage       = @('claude-fix tray autostart <on|off> [--json]')
                            OptionFlags = @()
                            Examples    = @(
                                'claude-fix tray autostart on'
                                'claude-fix tray autostart off'
                            )
                        }
                    )
                    Options      = @(
                        [pscustomobject]@{ Syntax = '--rebuild'; Flags = @('--rebuild'); Description = 'Recompile claude-tray.exe before starting (with start)' }
                        [pscustomobject]@{ Syntax = '--keep-in-taskbar'; Flags = @('--keep-in-taskbar'); Description = 'Keep closed (hidden-to-tray) profiles minimized in taskbar (with start, default)' }
                        [pscustomobject]@{ Syntax = '--no-keep-in-taskbar'; Flags = @('--no-keep-in-taskbar'); Description = 'Allow closed profiles to hide completely into system tray (with start)' }
                    )
                    Examples     = @(
                        'claude-fix tray start'
                        'claude-fix tray start --no-keep-in-taskbar'
                        'claude-fix tray autostart on'
                        'claude-fix tray status --json'
                    )
                }
            )
        },
        [pscustomobject]@{
            Title    = 'Backups'
            Commands = @(
                [pscustomobject]@{
                    Name         = 'export'
                    Aliases      = @()
                    Headline     = 'export <Prof|--default> [Zip]'
                    Summary      = 'Export a managed profile or default Claude Desktop profile to a .zip archive'
                    SupportsJson = $true
                    Usage        = @(
                        'claude-fix export <Profile> [OutputZipPath] [options]'
                        'claude-fix export --default [OutputZipPath] [options]'
                    )
                    Subcommands  = @()
                    Options      = @(
                        [pscustomobject]@{ Syntax = '--default'; Flags = @('--default'); Description = 'Export the default Claude Desktop profile instead of a managed profile' }
                        [pscustomobject]@{ Syntax = '--include-cache'; Flags = @('--include-cache'); Description = 'Include regenerable Chromium caches (excluded by default)' }
                        [pscustomobject]@{ Syntax = '--include-claude-config'; Flags = @('--include-claude-config'); Description = 'Also bundle the profile paired CLAUDE_CONFIG_DIR (managed profiles only)' }
                        [pscustomobject]@{ Syntax = '--source-dir <Path>'; Flags = @('--source-dir'); Description = 'Explicit default profile directory to export from (with --default)' }
                        [pscustomobject]@{ Syntax = '--force'; Flags = @('--force'); Description = 'Overwrite an existing output .zip file' }
                    )
                    Examples     = @(
                        'claude-fix export Work .\work-backup.zip'
                        'claude-fix export Work --include-claude-config'
                        'claude-fix export --default .\default-backup.zip'
                    )
                },
                [pscustomobject]@{
                    Name         = 'import'
                    Aliases      = @()
                    Headline     = 'import <Zip> [Name|--default]'
                    Summary      = 'Import a .zip archive as a managed profile or restore to the default profile'
                    SupportsJson = $true
                    Usage        = @(
                        'claude-fix import <ZipPath> [Name] [options]'
                        'claude-fix import <ZipPath> --default [options]'
                    )
                    Subcommands  = @()
                    Options      = @(
                        [pscustomobject]@{ Syntax = '--default'; Flags = @('--default'); Description = 'Restore the archive into the default Claude Desktop profile directory' }
                        [pscustomobject]@{ Syntax = '--replace'; Flags = @('--replace'); Description = 'Overwrite an existing stopped managed profile or non-empty default profile' }
                        [pscustomobject]@{ Syntax = '--backup[=<Path>]'; Flags = @('--backup'); Description = 'Before replacing, export current contents to a timestamped or explicit backup .zip (requires --replace)' }
                        [pscustomobject]@{ Syntax = '--backup-path <Path>'; Flags = @('--backup-path'); Description = 'Export pre-replace backup .zip to a specific file or directory (implies --backup)' }
                        [pscustomobject]@{ Syntax = '--include-cache'; Flags = @('--include-cache'); Description = 'When used with --backup, include Chromium caches in the pre-replace backup' }
                        [pscustomobject]@{ Syntax = '--force'; Flags = @('--force'); Description = 'When used with --backup / --backup-path, overwrite an existing backup .zip file' }
                        [pscustomobject]@{ Syntax = '--target-dir <Path>'; Flags = @('--target-dir'); Description = 'Explicit default profile directory to restore into (with --default)' }
                        [pscustomobject]@{ Syntax = '--color <#RRGGBB>'; Flags = @('--color'); Description = 'Custom badge hex color (managed profiles only)' }
                        [pscustomobject]@{ Syntax = '--icon <Path>'; Flags = @('--icon'); Description = 'Custom .ico/.png/.jpg/.bmp image file (managed profiles only)' }
                        [pscustomobject]@{ Syntax = '--label <Char>'; Flags = @('--label'); Description = 'Custom badge character for generated .ico (managed profiles only)' }
                        [pscustomobject]@{ Syntax = '--claude-config-dir <Path>'; Flags = @('--claude-config-dir'); Description = 'Pair (and restore bundled) CLAUDE_CONFIG_DIR (managed profiles only)' }
                        [pscustomobject]@{ Syntax = '--user-data-dir <Path>'; Flags = @('--user-data-dir'); Description = 'Custom --user-data-dir path (managed profiles only)' }
                        [pscustomobject]@{ Syntax = '--isolate-localappdata'; Flags = @('--isolate-localappdata'); Description = 'Opt-in per-profile LOCALAPPDATA isolation (managed profiles only)' }
                        [pscustomobject]@{ Syntax = '--no-desktop'; Flags = @('--no-desktop'); Description = 'Skip creating Desktop .lnk shortcut (managed profiles only)' }
                    )
                    Examples     = @(
                        'claude-fix import .\work-backup.zip Work'
                        'claude-fix import .\work-backup.zip Work --replace --backup'
                        'claude-fix import .\default-backup.zip --default --replace --backup'
                    )
                }
            )
        },
        [pscustomobject]@{
            Title    = 'Claude Code CLI & OAuth Routing'
            Commands = @(
                [pscustomobject]@{
                    Name         = 'config-dir'
                    Aliases      = @()
                    Headline     = 'config-dir <Prof> [Path|auto|default]'
                    Summary      = 'Pair or unpair CLAUDE_CONFIG_DIR and claude-<slug> CLI shims (WSL2-native for WSL2 profiles)'
                    SupportsJson = $false
                    Usage        = @(
                        'claude-fix config-dir <Profile> [Path|auto|default] [options]'
                    )
                    Subcommands  = @()
                    Options      = @(
                        [pscustomobject]@{ Syntax = '--host'; Flags = @('--host'); Description = 'Use Windows host Claude Code CLI shim for a WSL2 profile (runs outside sandbox)' }
                        [pscustomobject]@{ Syntax = '--cli-path <Path>'; Flags = @('--cli-path'); Description = 'Explicit path to Windows host Claude Code CLI executable' }
                    )
                    Examples     = @(
                        'claude-fix config-dir Work "$HOME\.claude-work"'
                        'claude-fix config-dir WorkWsl'
                        'claude-fix config-dir WorkWsl /home/claude/.claude-work'
                        'claude-fix config-dir WorkWsl "$HOME\.claude-work" --host'
                        'claude-fix config-dir Work default'
                    )
                },
                [pscustomobject]@{
                    Name         = 'oauth-router'
                    Aliases      = @()
                    Headline     = 'oauth-router [action]'
                    Summary      = 'Manage claude:// OAuth & connector link router (on|off|status)'
                    SupportsJson = $true
                    Usage        = @(
                        'claude-fix oauth-router [on|off|status] [options]'
                    )
                    Subcommands  = @(
                        [pscustomobject]@{
                            Name        = 'on'
                            Headline    = 'on'
                            Summary     = 'Compile and register claude-router.exe as the claude:// protocol handler'
                            Usage       = @('claude-fix oauth-router on [--open-default-apps] [--json]')
                            OptionFlags = @('--open-default-apps')
                            Examples    = @(
                                'claude-fix oauth-router on'
                                'claude-fix oauth-router on --open-default-apps'
                            )
                        },
                        [pscustomobject]@{
                            Name        = 'off'
                            Headline    = 'off'
                            Summary     = 'Unregister ClaudeFix.Router and restore backed-up registry entries'
                            Usage       = @('claude-fix oauth-router off [--force-restore] [--open-default-apps] [--json]')
                            OptionFlags = @('--open-default-apps', '--force-restore')
                            Examples    = @(
                                'claude-fix oauth-router off'
                                'claude-fix oauth-router off --force-restore'
                            )
                        },
                        [pscustomobject]@{
                            Name        = 'status'
                            Headline    = 'status'
                            Summary     = 'Show active claude:// protocol handler and UserChoice status (default)'
                            Usage       = @('claude-fix oauth-router status [--json]')
                            OptionFlags = @()
                            Examples    = @(
                                'claude-fix oauth-router status'
                                'claude-fix oauth-router status --json'
                            )
                        }
                    )
                    Options      = @(
                        [pscustomobject]@{ Syntax = '--open-default-apps'; Flags = @('--open-default-apps'); Description = 'Open Windows Default Apps settings when UserChoice needs updating (with on/off)' }
                        [pscustomobject]@{ Syntax = '--force-restore'; Flags = @('--force-restore'); Description = 'Restore backed-up Classes\claude even if overwritten by another app (with off)' }
                    )
                    Examples     = @(
                        'claude-fix oauth-router on --open-default-apps'
                        'claude-fix oauth-router status'
                        'claude-fix oauth-router off'
                    )
                }
            )
        },
        [pscustomobject]@{
            Title    = 'WSL2 Sandbox, Diagnostics & Uninstall'
            Commands = @(
                [pscustomobject]@{
                    Name         = 'sandbox'
                    Aliases      = @()
                    Headline     = 'sandbox <action>'
                    Summary      = 'Manage isolated WSL2 + WSLg sandbox for Linux Claude Desktop profiles'
                    SupportsJson = $true
                    Usage        = @(
                        'claude-fix sandbox <subcommand> [options]'
                    )
                    Subcommands  = @(
                        [pscustomobject]@{
                            Name        = 'init'
                            Headline    = 'init'
                            Summary     = 'Provision or re-attach the locked-down WSL2 sandbox distro and Linux Claude Desktop'
                            Usage       = @('claude-fix sandbox init [--distro-name <Name>] [--base-distro <Name>] [--rootfs <Path>] [--skip-claude-install] [--with-cli] [--json]')
                            OptionFlags = @('--distro-name', '--base-distro', '--rootfs', '--skip-claude-install', '--with-cli')
                            Examples    = @(
                                'claude-fix sandbox init'
                                'claude-fix sandbox init --with-cli'
                                'claude-fix sandbox init --distro-name claude-fix-work --base-distro Ubuntu-24.04'
                            )
                        },
                        [pscustomobject]@{
                            Name        = 'install-cli'
                            Headline    = 'install-cli'
                            Summary     = 'Install Linux Claude Code CLI inside the WSL2 sandbox distro'
                            Usage       = @('claude-fix sandbox install-cli [--json]')
                            OptionFlags = @()
                            Examples    = @(
                                'claude-fix sandbox install-cli'
                            )
                        },
                        [pscustomobject]@{
                            Name        = 'list'
                            Headline    = 'list'
                            Summary     = 'List claude-fix-* WSL2 distros, sandboxed profiles, and shared host mounts'
                            Usage       = @('claude-fix sandbox list [--json]')
                            OptionFlags = @()
                            Examples    = @(
                                'claude-fix sandbox list'
                                'claude-fix sandbox list --json'
                            )
                        },
                        [pscustomobject]@{
                            Name        = 'status'
                            Headline    = 'status'
                            Summary     = 'Show WSL2 readiness, distro state, .wslconfig networking mode, and mounts'
                            Usage       = @('claude-fix sandbox status [--probe] [--json]')
                            OptionFlags = @('--probe')
                            Examples    = @(
                                'claude-fix sandbox status'
                                'claude-fix sandbox status --probe'
                            )
                        },
                        [pscustomobject]@{
                            Name        = 'install-wsl'
                            Headline    = 'install-wsl'
                            Summary     = 'Install or update WSL2 prerequisites via wsl --install --no-distribution'
                            Usage       = @('claude-fix sandbox install-wsl [--json]')
                            OptionFlags = @()
                            Examples    = @(
                                'claude-fix sandbox install-wsl'
                            )
                        },
                        [pscustomobject]@{
                            Name        = 'update'
                            Headline    = 'update'
                            Summary     = 'Update Linux claude-desktop, wrapper scripts, and WSL2 profile launchers'
                            Usage       = @('claude-fix sandbox update [--json]')
                            OptionFlags = @()
                            Examples    = @(
                                'claude-fix sandbox update'
                            )
                        },
                        [pscustomobject]@{
                            Name        = 'mount'
                            Headline    = 'mount <HostFolderPath>'
                            Summary     = 'Bind-mount a host folder into /home/claude/workspace/<Name> inside the sandbox'
                            Usage       = @('claude-fix sandbox mount <HostFolderPath> [--mount-name <Name>] [--read-only] [--json]')
                            OptionFlags = @('--mount-name', '--read-only')
                            Examples    = @(
                                'claude-fix sandbox mount C:\Projects\Demo'
                                'claude-fix sandbox mount C:\Projects\Demo --mount-name demo --read-only'
                            )
                        },
                        [pscustomobject]@{
                            Name        = 'unmount'
                            Headline    = 'unmount <Name|HostPath|GuestPath>'
                            Summary     = 'Unmount a shared host folder by mount name, host path, or guest path'
                            Usage       = @('claude-fix sandbox unmount <MountName|HostPath|GuestPath> [--json]')
                            OptionFlags = @()
                            Examples    = @(
                                'claude-fix sandbox unmount demo'
                                'claude-fix sandbox unmount C:\Projects\Demo'
                            )
                        },
                        [pscustomobject]@{
                            Name        = 'reset-notice'
                            Headline    = 'reset-notice'
                            Summary     = 'Re-enable the dismissed WSLg close-button launch notice'
                            Usage       = @('claude-fix sandbox reset-notice [--json]')
                            OptionFlags = @()
                            Examples    = @(
                                'claude-fix sandbox reset-notice'
                            )
                        },
                        [pscustomobject]@{
                            Name        = 'remove'
                            Headline    = 'remove'
                            Summary     = 'Unregister the claude-fix-* WSL2 distro and clean up sandbox artifacts'
                            Usage       = @('claude-fix sandbox remove [--keep-cache] [--json]')
                            OptionFlags = @('--keep-cache')
                            Examples    = @(
                                'claude-fix sandbox remove'
                                'claude-fix sandbox remove --keep-cache'
                            )
                        }
                    )
                    Options      = @(
                        [pscustomobject]@{ Syntax = '--distro-name <Name>'; Flags = @('--distro-name'); Description = 'Custom claude-fix-* WSL2 distro name (with init; default: claude-fix-sandbox)' }
                        [pscustomobject]@{ Syntax = '--base-distro <Name>'; Flags = @('--base-distro'); Description = 'Base WSL distribution to install (with init; default: Ubuntu-24.04)' }
                        [pscustomobject]@{ Syntax = '--rootfs <Path>'; Flags = @('--rootfs'); Description = 'Local .wsl or .tar.gz image path for offline setup (with init)' }
                        [pscustomobject]@{ Syntax = '--skip-claude-install'; Flags = @('--skip-claude-install'); Description = 'Provision locked-down WSL2 distro without installing claude-desktop (with init)' }
                        [pscustomobject]@{ Syntax = '--with-cli'; Flags = @('--with-cli'); Description = 'Also install Linux Claude Code CLI inside the WSL2 sandbox (with init)' }
                        [pscustomobject]@{ Syntax = '--probe'; Flags = @('--probe'); Description = 'Run live isolation probes inside the WSL2 distro (with status)' }
                        [pscustomobject]@{ Syntax = '--mount-name <Name>'; Flags = @('--mount-name'); Description = 'Custom folder name under /home/claude/workspace/<Name> (with mount)' }
                        [pscustomobject]@{ Syntax = '--read-only'; Flags = @('--read-only'); Description = 'Mount the shared host folder read-only (with mount)' }
                        [pscustomobject]@{ Syntax = '--keep-cache'; Flags = @('--keep-cache'); Description = 'Keep cached .wsl image file when removing sandbox (with remove)' }
                    )
                    Examples     = @(
                        'claude-fix sandbox init'
                        'claude-fix sandbox status --probe'
                        'claude-fix sandbox mount C:\Projects\Demo --mount-name demo --read-only'
                        'claude-fix sandbox unmount demo'
                    )
                },
                [pscustomobject]@{
                    Name         = 'list'
                    Aliases      = @()
                    Headline     = 'list'
                    Summary      = 'List configured profiles, paths, running state, and paired CLAUDE_CONFIG_DIR'
                    SupportsJson = $true
                    Usage        = @(
                        'claude-fix list [--json]'
                    )
                    Subcommands  = @()
                    Options      = @()
                    Examples     = @(
                        'claude-fix list'
                        'claude-fix list --json'
                    )
                },
                [pscustomobject]@{
                    Name         = 'status'
                    Aliases      = @()
                    Headline     = 'status'
                    Summary      = 'Show resolved Claude Desktop, claude:// handler status, and profile summary'
                    SupportsJson = $true
                    Usage        = @(
                        'claude-fix status [--json]'
                    )
                    Subcommands  = @()
                    Options      = @()
                    Examples     = @(
                        'claude-fix status'
                        'claude-fix status --json'
                    )
                },
                [pscustomobject]@{
                    Name         = 'doctor'
                    Aliases      = @()
                    Headline     = 'doctor'
                    Summary      = 'Diagnose Claude Desktop, host audit, WSL2, claude:// protocol, PATH, and config'
                    SupportsJson = $true
                    Usage        = @(
                        'claude-fix doctor [--json]'
                    )
                    Subcommands  = @()
                    Options      = @()
                    Examples     = @(
                        'claude-fix doctor'
                        'claude-fix doctor --json'
                    )
                },
                [pscustomobject]@{
                    Name         = 'clean'
                    Aliases      = @()
                    Headline     = 'clean'
                    Summary      = 'Remove claude-fix artifacts, shortcuts, PATH entry, and restore registry'
                    SupportsJson = $false
                    Usage        = @(
                        'claude-fix clean [options]'
                    )
                    Subcommands  = @()
                    Options      = @(
                        [pscustomobject]@{ Syntax = '--purge-data'; Flags = @('--purge-data'); Description = 'Also delete isolated profile data directories' }
                        [pscustomobject]@{ Syntax = '--purge-sandbox'; Flags = @('--purge-sandbox'); Description = 'Also unregister the claude-fix-* WSL2 sandbox distro and delete sandbox files' }
                        [pscustomobject]@{ Syntax = '--force-restore'; Flags = @('--force-restore'); Description = 'Restore backed-up Classes\claude even if overwritten by another app' }
                        [pscustomobject]@{ Syntax = '--open-default-apps'; Flags = @('--open-default-apps'); Description = 'Open Windows Default Apps settings if UserChoice points to ClaudeFix.Router' }
                        [pscustomobject]@{ Syntax = '--remove-spike'; Flags = @('--remove-spike'); Description = 'Also delete %TEMP%\claude-fix-spike if present' }
                    )
                    Examples     = @(
                        'claude-fix clean'
                        'claude-fix clean --purge-data --purge-sandbox'
                    )
                },
                [pscustomobject]@{
                    Name         = 'help'
                    Aliases      = @()
                    Headline     = 'help [command]'
                    Summary      = 'Show general help, command help, or --all for the full flag reference'
                    SupportsJson = $false
                    Usage        = @(
                        'claude-fix help [command] [subcommand]'
                        'claude-fix help --all'
                    )
                    Subcommands  = @()
                    Options      = @(
                        [pscustomobject]@{ Syntax = '-a, --all'; Flags = @('--all'); Description = 'Show all commands with their subcommands and options in one view' }
                    )
                    Examples     = @(
                        'claude-fix help'
                        'claude-fix help create'
                        'claude-fix help sandbox mount'
                        'claude-fix help --all'
                    )
                },
                [pscustomobject]@{
                    Name         = 'version'
                    Aliases      = @()
                    Headline     = 'version'
                    Summary      = 'Show version information'
                    SupportsJson = $false
                    Usage        = @(
                        'claude-fix version'
                        'claude-fix --version'
                    )
                    Subcommands  = @()
                    Options      = @()
                    Examples     = @(
                        'claude-fix version'
                        'claude-fix --version'
                    )
                }
            )
        }
    )

    $globalOptions = @(
        [pscustomobject]@{ Syntax = '--json'; Flags = @('--json'); Description = 'Output structured JSON (doctor, list, status, rename, export, import, oauth-router, tray, sandbox)'; Hidden = $false }
        [pscustomobject]@{ Syntax = '--install-root <Path>'; Flags = @('--install-root'); Description = 'Override installation root (default: %USERPROFILE%\.claude-fix)'; Hidden = $false }
        [pscustomobject]@{ Syntax = '--profiles-root <Path>'; Flags = @('--profiles-root'); Description = 'Override profiles root (default: %APPDATA%\Claude-Profiles)'; Hidden = $false }
        [pscustomobject]@{ Syntax = '-h, --help'; Flags = @('--help'); Description = 'Show help for claude-fix or a specific command'; Hidden = $false }
        [pscustomobject]@{ Syntax = '--start-menu-dir <Path>'; Flags = @('--start-menu-dir'); Description = 'Override Start Menu Programs directory'; Hidden = $true }
        [pscustomobject]@{ Syntax = '--desktop-dir <Path>'; Flags = @('--desktop-dir'); Description = 'Override Desktop directory'; Hidden = $true }
    )

    return [pscustomobject]@{
        Categories    = $categories
        GlobalOptions = $globalOptions
    }
}

function Resolve-ClaudeFixHelpCommand {
    param(
        [AllowNull()]
        [AllowEmptyString()]
        [string]$Name = ''
    )
    if ([string]::IsNullOrWhiteSpace($Name)) {
        return $null
    }
    $target = $Name.Trim().ToLowerInvariant()
    $catalog = Get-ClaudeFixHelpCatalog
    foreach ($cat in @($catalog.Categories)) {
        foreach ($cmd in @($cat.Commands)) {
            if ([string]::Equals([string]$cmd.Name, $target, [System.StringComparison]::OrdinalIgnoreCase)) {
                return $cmd
            }
            foreach ($alias in @($cmd.Aliases)) {
                if ([string]::Equals([string]$alias, $target, [System.StringComparison]::OrdinalIgnoreCase)) {
                    return $cmd
                }
            }
        }
    }
    return $null
}

function Resolve-ClaudeFixHelpSubAction {
    param(
        [Parameter(Mandatory = $true)]
        [object]$CommandMeta,

        [AllowNull()]
        [AllowEmptyString()]
        [string]$SubAction = ''
    )
    if ([string]::IsNullOrWhiteSpace($SubAction)) {
        return $null
    }
    $target = $SubAction.Trim().ToLowerInvariant()
    foreach ($sub in @($CommandMeta.Subcommands)) {
        if ([string]::Equals([string]$sub.Name, $target, [System.StringComparison]::OrdinalIgnoreCase)) {
            return $sub
        }
    }
    return $null
}

function Format-ClaudeFixHelpColumnLine {
    param(
        [string]$Indent = '  ',
        [Parameter(Mandatory = $true)]
        [string]$Left,
        [Parameter(Mandatory = $true)]
        [string]$Right,
        [int]$Width = 30
    )
    if ($Left.Length -ge $Width) {
        return ('{0}{1}  {2}' -f $Indent, $Left, $Right)
    }
    return ('{0}{1}  {2}' -f $Indent, $Left.PadRight($Width), $Right)
}

function Get-ClaudeFixUsageText {
    param(
        [switch]$All
    )
    $catalog = Get-ClaudeFixHelpCatalog
    $lines = New-Object 'System.Collections.Generic.List[string]'
    $lines.Add(('claude-fix-windows v{0}' -f $script:ClaudeFixVersion)) | Out-Null
    $lines.Add('Isolated multi-profile switcher & OAuth router for Claude Desktop on Windows.') | Out-Null
    $lines.Add('') | Out-Null
    $lines.Add('Usage:') | Out-Null
    $lines.Add('  claude-fix <command> [options]') | Out-Null
    $lines.Add('  claude-fix <command> --help') | Out-Null

    foreach ($cat in @($catalog.Categories)) {
        $lines.Add('') | Out-Null
        $lines.Add(('{0}:' -f $cat.Title)) | Out-Null
        foreach ($cmd in @($cat.Commands)) {
            $lines.Add((Format-ClaudeFixHelpColumnLine -Indent '  ' -Left $cmd.Headline -Right $cmd.Summary -Width 32)) | Out-Null
            if ($All) {
                if (@($cmd.Subcommands).Count -gt 0) {
                    $subNames = (@($cmd.Subcommands) | ForEach-Object { [string]$_.Name }) -join ' | '
                    $lines.Add(('    Actions: {0}' -f $subNames)) | Out-Null
                }
                foreach ($opt in @($cmd.Options)) {
                    $lines.Add((Format-ClaudeFixHelpColumnLine -Indent '    ' -Left $opt.Syntax -Right $opt.Description -Width 26)) | Out-Null
                }
            }
        }
    }

    $lines.Add('') | Out-Null
    $lines.Add('Global Options:') | Out-Null
    foreach ($gOpt in @($catalog.GlobalOptions)) {
        if ([bool]$gOpt.Hidden) { continue }
        $lines.Add((Format-ClaudeFixHelpColumnLine -Indent '  ' -Left $gOpt.Syntax -Right $gOpt.Description -Width 24)) | Out-Null
    }

    if (-not $All) {
        $lines.Add('') | Out-Null
        $lines.Add("Run 'claude-fix <command> --help' for command options and examples, or 'claude-fix help --all' for all options.") | Out-Null
    }

    return ($lines.ToArray() -join [System.Environment]::NewLine)
}

function Get-ClaudeFixCommandUsageText {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Command,

        [AllowNull()]
        [AllowEmptyString()]
        [string]$SubAction = ''
    )
    $cmdMeta = Resolve-ClaudeFixHelpCommand -Name $Command
    if ($null -eq $cmdMeta) {
        return Get-ClaudeFixUsageText
    }
    $subMeta = Resolve-ClaudeFixHelpSubAction -CommandMeta $cmdMeta -SubAction $SubAction

    $lines = New-Object 'System.Collections.Generic.List[string]'
    $lines.Add('Usage:') | Out-Null
    $usageList = if ($null -ne $subMeta) { @($subMeta.Usage) } else { @($cmdMeta.Usage) }
    foreach ($u in $usageList) {
        $lines.Add(('  {0}' -f $u)) | Out-Null
    }

    if ($null -eq $subMeta -and @($cmdMeta.Subcommands).Count -gt 0) {
        $lines.Add('') | Out-Null
        $lines.Add('Subcommands:') | Out-Null
        foreach ($sub in @($cmdMeta.Subcommands)) {
            $lines.Add((Format-ClaudeFixHelpColumnLine -Indent '  ' -Left $sub.Headline -Right $sub.Summary -Width 32)) | Out-Null
        }
    }

    $selectedOpts = New-Object 'System.Collections.Generic.List[object]'
    if ($null -ne $subMeta) {
        $allowedFlags = @($subMeta.OptionFlags)
        foreach ($opt in @($cmdMeta.Options)) {
            $matched = $false
            foreach ($f in @($opt.Flags)) {
                if ($allowedFlags -contains $f) {
                    $matched = $true
                    break
                }
            }
            if ($matched) {
                $selectedOpts.Add($opt) | Out-Null
            }
        }
    }
    else {
        foreach ($opt in @($cmdMeta.Options)) {
            $selectedOpts.Add($opt) | Out-Null
        }
    }

    if ([bool]$cmdMeta.SupportsJson) {
        $selectedOpts.Add([pscustomobject]@{ Syntax = '--json'; Description = 'Output structured JSON result' }) | Out-Null
    }

    if ($selectedOpts.Count -gt 0) {
        $lines.Add('') | Out-Null
        $lines.Add('Options:') | Out-Null
        foreach ($opt in $selectedOpts) {
            $lines.Add((Format-ClaudeFixHelpColumnLine -Indent '  ' -Left $opt.Syntax -Right $opt.Description -Width 26)) | Out-Null
        }
    }

    $helpInvocation = if ($null -ne $subMeta) {
        ('claude-fix {0} {1} --help' -f $cmdMeta.Name, $subMeta.Name)
    }
    else {
        ('claude-fix {0} --help' -f $cmdMeta.Name)
    }
    $lines.Add('') | Out-Null
    $lines.Add(("Run '{0}' for examples and details." -f $helpInvocation)) | Out-Null

    return ($lines.ToArray() -join [System.Environment]::NewLine)
}

function Write-ClaudeFixCommandUsage {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Command,

        [AllowNull()]
        [AllowEmptyString()]
        [string]$SubAction = ''
    )
    Write-Host (Get-ClaudeFixCommandUsageText -Command $Command -SubAction $SubAction) -ForegroundColor Yellow
}

function Get-ClaudeFixCommandHelpText {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Command,

        [AllowNull()]
        [AllowEmptyString()]
        [string]$SubAction = ''
    )
    $cmdMeta = Resolve-ClaudeFixHelpCommand -Name $Command
    if ($null -eq $cmdMeta) {
        return Get-ClaudeFixUsageText
    }
    $subMeta = Resolve-ClaudeFixHelpSubAction -CommandMeta $cmdMeta -SubAction $SubAction
    $catalog = Get-ClaudeFixHelpCatalog

    $lines = New-Object 'System.Collections.Generic.List[string]'
    if ($null -ne $subMeta) {
        $lines.Add(('claude-fix {0} {1} - {2}' -f $cmdMeta.Name, $subMeta.Name, $subMeta.Summary)) | Out-Null
    }
    else {
        $lines.Add(('claude-fix {0} - {1}' -f $cmdMeta.Name, $cmdMeta.Summary)) | Out-Null
    }

    $lines.Add('') | Out-Null
    $lines.Add('Usage:') | Out-Null
    $usageList = if ($null -ne $subMeta) { @($subMeta.Usage) } else { @($cmdMeta.Usage) }
    foreach ($u in $usageList) {
        $lines.Add(('  {0}' -f $u)) | Out-Null
    }

    if ($null -eq $subMeta -and @($cmdMeta.Subcommands).Count -gt 0) {
        $lines.Add('') | Out-Null
        $lines.Add('Subcommands:') | Out-Null
        foreach ($sub in @($cmdMeta.Subcommands)) {
            $lines.Add((Format-ClaudeFixHelpColumnLine -Indent '  ' -Left $sub.Headline -Right $sub.Summary -Width 32)) | Out-Null
        }
    }

    $selectedOpts = New-Object 'System.Collections.Generic.List[object]'
    if ($null -ne $subMeta) {
        $allowedFlags = @($subMeta.OptionFlags)
        foreach ($opt in @($cmdMeta.Options)) {
            $matched = $false
            foreach ($f in @($opt.Flags)) {
                if ($allowedFlags -contains $f) {
                    $matched = $true
                    break
                }
            }
            if ($matched) {
                $selectedOpts.Add($opt) | Out-Null
            }
        }
    }
    else {
        foreach ($opt in @($cmdMeta.Options)) {
            $selectedOpts.Add($opt) | Out-Null
        }
    }

    if ($selectedOpts.Count -gt 0) {
        $lines.Add('') | Out-Null
        $lines.Add('Options:') | Out-Null
        foreach ($opt in $selectedOpts) {
            $lines.Add((Format-ClaudeFixHelpColumnLine -Indent '  ' -Left $opt.Syntax -Right $opt.Description -Width 26)) | Out-Null
        }
    }

    $lines.Add('') | Out-Null
    $lines.Add('Global Options:') | Out-Null
    foreach ($gOpt in @($catalog.GlobalOptions)) {
        if ([bool]$gOpt.Hidden) { continue }
        if ((@($gOpt.Flags) -contains '--json') -and (-not [bool]$cmdMeta.SupportsJson)) { continue }
        $gDesc = if (@($gOpt.Flags) -contains '--json') { 'Output structured JSON result' } else { $gOpt.Description }
        $lines.Add((Format-ClaudeFixHelpColumnLine -Indent '  ' -Left $gOpt.Syntax -Right $gDesc -Width 24)) | Out-Null
    }

    $examples = @(if ($null -ne $subMeta) { @($subMeta.Examples) } else { @($cmdMeta.Examples) })
    if ($examples.Count -gt 0) {
        $lines.Add('') | Out-Null
        $lines.Add('Examples:') | Out-Null
        foreach ($ex in $examples) {
            $lines.Add(('  {0}' -f $ex)) | Out-Null
        }
    }

    if ($null -eq $subMeta -and @($cmdMeta.Subcommands).Count -gt 0) {
        $lines.Add('') | Out-Null
        $lines.Add(("Run 'claude-fix {0} <subcommand> --help' for subcommand details." -f $cmdMeta.Name)) | Out-Null
    }

    return ($lines.ToArray() -join [System.Environment]::NewLine)
}

function Find-ClaudeFixHelpTarget {
    param(
        [AllowNull()]
        [string[]]$RawArgs = @()
    )
    $argList = @()
    if ($null -ne $RawArgs) {
        $argList = @($RawArgs)
    }

    $requested = $false
    $firstPositional = ''
    $valueFlagPattern = '^(--backup-path|-BackupPath|--distro-name|-DistroName|--base-distro|-BaseDistro|--rootfs|-Rootfs|--mount-name|-MountName|--install-root|-InstallRoot|--profiles-root|-ProfilesRoot|--color|-Color|--icon|-Icon|--label|-Label|--claude-config-dir|-ClaudeConfigDir|--user-data-dir|-UserDataDir|--source-dir|-SourceDir|--target-dir|-TargetDir|--cli-path|-CliPath|--start-menu-dir|-StartMenuDir|--desktop-dir|-DesktopDir)$'
    $helpFlagPattern = '^(--help|-h|-\?|/\?|-Help)$'

    for ($i = 0; $i -lt $argList.Count; $i++) {
        $arg = $argList[$i]
        if ($arg -eq '--') {
            break
        }
        if ($arg -match $helpFlagPattern) {
            $requested = $true
            continue
        }
        if ($arg -match '^(--sandbox|-Sandbox)$') {
            if (($i + 1) -lt $argList.Count) {
                $nextArg = $argList[$i + 1]
                if (($nextArg -notmatch $helpFlagPattern) -and (-not $nextArg.StartsWith('-')) -and (Test-ValidSandboxMode -Mode $nextArg)) {
                    $i++
                }
            }
            continue
        }
        if ($arg -match $valueFlagPattern) {
            if (($i + 1) -lt $argList.Count -and ($argList[$i + 1] -notmatch $helpFlagPattern) -and ($argList[$i + 1] -ne '--')) {
                $i++
            }
            continue
        }
        if ($arg.StartsWith('-') -and $arg.Length -gt 1) {
            continue
        }
        if ([string]::IsNullOrWhiteSpace($firstPositional)) {
            $firstPositional = $arg
        }
    }

    return [pscustomobject]@{
        Requested       = $requested
        FirstPositional = $firstPositional
    }
}

function ConvertFrom-CliArgumentList {
    param(
        [AllowNull()]
        [string[]]$RawArgs = @()
    )
    $argList = @()
    if ($null -ne $RawArgs) {
        $argList = @($RawArgs)
    }
    $asJson = $false
    $showHelp = $false
    $endOfOptions = $false
    $installRoot = Join-Path $env:USERPROFILE '.claude-fix'
    $profilesRoot = Join-Path $env:APPDATA 'Claude-Profiles'
    $color = ''
    $iconPath = ''
    $iconLabel = ''
    $claudeConfigDir = ''
    $userDataDir = ''
    $sourceDir = ''
    $targetDir = ''
    $backupPath = ''
    $cliPath = ''
    $isolateLocalAppData = $false
    $noDesktop = $false
    $purgeData = $false
    $purgeSandbox = $false
    $openDefaultApps = $false
    $forceRestore = $false
    $removeSpike = $false
    $rebuild = $false
    $useDefault = $false
    $includeCache = $false
    $includeClaudeConfig = $false
    $replace = $false
    $backup = $false
    $force = $false
    $keepInTaskbar = $false
    $noKeepInTaskbar = $false
    $keepDataDir = $false
    $keepIcon = $false
    $distroName = ''
    $baseDistro = ''
    $rootfsPath = ''
    $mountName = ''
    $sandboxMode = ''
    $readOnly = $false
    $skipClaudeInstall = $false
    $withCli = $false
    $hostCli = $false
    $keepCache = $false
    $probe = $false
    $startMenuDir = [System.Environment]::GetFolderPath('Programs')
    $desktopDir = [System.Environment]::GetFolderPath('Desktop')
    $positional = New-Object 'System.Collections.Generic.List[string]'

    for ($i = 0; $i -lt $argList.Count; $i++) {
        $arg = $argList[$i]
        if ($endOfOptions) {
            $positional.Add($arg) | Out-Null
            continue
        }
        switch -Regex ($arg) {
            '^--$' {
                $endOfOptions = $true
            }
            '^(--help|-h|-\?|/\?|-Help)$' {
                $showHelp = $true
            }
            '^(--json|-Json)$' {
                $asJson = $true
            }
            '^(--isolate-localappdata|-IsolateLocalAppData)$' {
                $isolateLocalAppData = $true
            }
            '^(--no-desktop|-NoDesktop)$' {
                $noDesktop = $true
            }
            '^(--purge-data|-PurgeData)$' {
                $purgeData = $true
            }
            '^(--purge-sandbox|-PurgeSandbox)$' {
                $purgeSandbox = $true
            }
            '^(--open-default-apps|-OpenDefaultApps)$' {
                $openDefaultApps = $true
            }
            '^(--force-restore|-ForceRestore)$' {
                $forceRestore = $true
            }
            '^(--remove-spike|-RemoveSpike)$' {
                $removeSpike = $true
            }
            '^(--rebuild|-Rebuild)$' {
                $rebuild = $true
            }
            '^(--default|-Default)$' {
                $useDefault = $true
            }
            '^(--include-cache|-IncludeCache)$' {
                $includeCache = $true
            }
            '^(--include-claude-config|-IncludeClaudeConfig)$' {
                $includeClaudeConfig = $true
            }
            '^(--replace|-Replace)$' {
                $replace = $true
            }
            '^(--backup|-Backup)$' {
                $backup = $true
            }
            '^--backup=(.+)$' {
                $backup = $true
                $backupPath = $Matches[1]
            }
            '^(--backup-path|-BackupPath)$' {
                if (($i + 1) -ge $argList.Count) { throw 'Option --backup-path requires a file or directory path.' }
                $i++; $backup = $true; $backupPath = $argList[$i]
            }
            '^(--force|-Force)$' {
                $force = $true
            }
            '^(--keep-in-taskbar|-KeepInTaskbar)$' {
                $keepInTaskbar = $true
            }
            '^(--no-keep-in-taskbar|-NoKeepInTaskbar)$' {
                $noKeepInTaskbar = $true
            }
            '^(--keep-data-dir|-KeepDataDir)$' {
                $keepDataDir = $true
            }
            '^(--keep-icon|-KeepIcon)$' {
                $keepIcon = $true
            }
            '^(--read-only|-ReadOnly)$' {
                $readOnly = $true
            }
            '^(--skip-claude-install|-SkipClaudeInstall)$' {
                $skipClaudeInstall = $true
            }
            '^(--with-cli|-WithCli)$' {
                $withCli = $true
            }
            '^(--host|-HostCli)$' {
                $hostCli = $true
            }
            '^(--keep-cache|-KeepCache)$' {
                $keepCache = $true
            }
            '^(--probe|-Probe)$' {
                $probe = $true
            }
            '^(--distro-name|-DistroName)$' {
                if (($i + 1) -ge $argList.Count) { throw 'Option --distro-name requires a claude-fix-* distro name.' }
                $i++; $distroName = $argList[$i]
            }
            '^(--base-distro|-BaseDistro)$' {
                if (($i + 1) -ge $argList.Count) { throw 'Option --base-distro requires a WSL distribution name.' }
                $i++; $baseDistro = $argList[$i]
            }
            '^(--rootfs|-Rootfs)$' {
                if (($i + 1) -ge $argList.Count) { throw 'Option --rootfs requires a file path.' }
                $i++; $rootfsPath = $argList[$i]
            }
            '^(--mount-name|-MountName)$' {
                if (($i + 1) -ge $argList.Count) { throw 'Option --mount-name requires a mount folder name.' }
                $i++; $mountName = $argList[$i]
            }
            '^(--sandbox|-Sandbox)=(.*)$' {
                $eqVal = $Matches[2]
                if ([string]::IsNullOrWhiteSpace($eqVal) -or -not (Test-ValidSandboxMode -Mode $eqVal)) {
                    throw ("Invalid --sandbox value '{0}'. Expected 'none' or 'wsl2'." -f $eqVal)
                }
                $sandboxMode = $eqVal.Trim().ToLowerInvariant()
            }
            '^(--sandbox|-Sandbox)$' {
                if (($i + 1) -lt $argList.Count) {
                    $nextArg = $argList[$i + 1]
                    if ([string]::IsNullOrWhiteSpace($nextArg)) {
                        throw "Invalid --sandbox value ''. Expected 'none' or 'wsl2'."
                    }
                    elseif ((-not $nextArg.StartsWith('-')) -and (Test-ValidSandboxMode -Mode $nextArg)) {
                        $i++
                        $sandboxMode = $nextArg.Trim().ToLowerInvariant()
                    }
                    else {
                        $sandboxMode = 'wsl2'
                    }
                }
                else {
                    $sandboxMode = 'wsl2'
                }
            }
            '^(--install-root|-InstallRoot)$' {
                if (($i + 1) -ge $argList.Count) { throw 'Option --install-root requires a path value.' }
                $i++; $installRoot = $argList[$i]
            }
            '^(--profiles-root|-ProfilesRoot)$' {
                if (($i + 1) -ge $argList.Count) { throw 'Option --profiles-root requires a path value.' }
                $i++; $profilesRoot = $argList[$i]
            }
            '^(--color|-Color)$' {
                if (($i + 1) -ge $argList.Count) { throw 'Option --color requires a #RRGGBB value.' }
                $i++; $color = $argList[$i]
            }
            '^(--icon|-Icon)$' {
                if (($i + 1) -ge $argList.Count) { throw 'Option --icon requires a file path.' }
                $i++; $iconPath = $argList[$i]
            }
            '^(--label|-Label)$' {
                if (($i + 1) -ge $argList.Count) { throw 'Option --label requires a character/label value.' }
                $i++; $iconLabel = $argList[$i]
            }
            '^(--claude-config-dir|-ClaudeConfigDir)$' {
                if (($i + 1) -ge $argList.Count) { throw 'Option --claude-config-dir requires a path value.' }
                $i++; $claudeConfigDir = $argList[$i]
            }
            '^(--user-data-dir|-UserDataDir)$' {
                if (($i + 1) -ge $argList.Count) { throw 'Option --user-data-dir requires a path value.' }
                $i++; $userDataDir = $argList[$i]
            }
            '^(--source-dir|-SourceDir)$' {
                if (($i + 1) -ge $argList.Count) { throw 'Option --source-dir requires a path value.' }
                $i++; $sourceDir = $argList[$i]
            }
            '^(--target-dir|-TargetDir)$' {
                if (($i + 1) -ge $argList.Count) { throw 'Option --target-dir requires a path value.' }
                $i++; $targetDir = $argList[$i]
            }
            '^(--cli-path|-CliPath)$' {
                if (($i + 1) -ge $argList.Count) { throw 'Option --cli-path requires a path value.' }
                $i++; $cliPath = $argList[$i]
            }
            '^(--start-menu-dir|-StartMenuDir)$' {
                if (($i + 1) -ge $argList.Count) { throw 'Option --start-menu-dir requires a path value.' }
                $i++; $startMenuDir = $argList[$i]
            }
            '^(--desktop-dir|-DesktopDir)$' {
                if (($i + 1) -ge $argList.Count) { throw 'Option --desktop-dir requires a path value.' }
                $i++; $desktopDir = $argList[$i]
            }
            default {
                if ($arg.StartsWith('-') -and $arg.Length -gt 1) {
                    throw ("Unknown option: '{0}'" -f $arg)
                }
                $positional.Add($arg) | Out-Null
            }
        }
    }

    return [pscustomobject]@{
        AsJson              = $asJson
        ShowHelp            = $showHelp
        InstallRoot         = $installRoot
        ProfilesRoot        = $profilesRoot
        Color               = $color
        IconPath            = $iconPath
        IconLabel           = $iconLabel
        ClaudeConfigDir     = $claudeConfigDir
        UserDataDir         = $userDataDir
        SourceDir           = $sourceDir
        TargetDir           = $targetDir
        BackupPath          = $backupPath
        CliPath             = $cliPath
        IsolateLocalAppData = $isolateLocalAppData
        NoDesktop           = $noDesktop
        PurgeData           = $purgeData
        PurgeSandbox        = $purgeSandbox
        OpenDefaultApps     = $openDefaultApps
        ForceRestore        = $forceRestore
        RemoveSpike         = $removeSpike
        Rebuild             = $rebuild
        UseDefault          = $useDefault
        IncludeCache        = $includeCache
        IncludeClaudeConfig = $includeClaudeConfig
        Replace             = $replace
        Backup              = $backup
        Force               = $force
        KeepInTaskbar       = $keepInTaskbar
        NoKeepInTaskbar     = $noKeepInTaskbar
        KeepDataDir         = $keepDataDir
        KeepIcon            = $keepIcon
        DistroName          = $distroName
        BaseDistro          = $baseDistro
        RootfsPath          = $rootfsPath
        MountName           = $mountName
        SandboxMode         = $sandboxMode
        ReadOnly            = $readOnly
        SkipClaudeInstall   = $skipClaudeInstall
        WithCli             = $withCli
        HostCli             = $hostCli
        KeepCache           = $keepCache
        Probe               = $probe
        StartMenuDir        = $startMenuDir
        DesktopDir          = $desktopDir
        Positional          = @($positional.ToArray())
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

    $wslRunningMap = @{}
    $wslSlugs = @($Config.profiles | Where-Object {
            $null -ne $_ -and [string]::Equals([string]$_.sandboxMode, 'wsl2', [System.StringComparison]::OrdinalIgnoreCase)
        } | ForEach-Object { [string]$_.slug })
    if ($wslSlugs.Count -gt 0) {
        $distroName = if ($Config.PSObject.Properties['sandbox'] -and $null -ne $Config.sandbox -and -not [string]::IsNullOrWhiteSpace([string]$Config.sandbox.wslDistroName)) {
            [string]$Config.sandbox.wslDistroName
        }
        else {
            'claude-fix-sandbox'
        }
        $linuxUser = if ($Config.PSObject.Properties['sandbox'] -and $null -ne $Config.sandbox -and -not [string]::IsNullOrWhiteSpace([string]$Config.sandbox.wslUser)) {
            [string]$Config.sandbox.wslUser
        }
        else {
            'claude'
        }
        $runningList = Get-WslSandboxDistroList -RunningOnly
        if ($runningList.Success -and ($runningList.Distros -contains $distroName)) {
            $probeArgs = @('-d', $distroName, '-u', $linuxUser, '--exec', '/usr/local/bin/claude-fix-status') + $wslSlugs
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

    $rows = New-Object 'System.Collections.Generic.List[object]'
    foreach ($prof in @($Config.profiles)) {
        if ($null -eq $prof) { continue }
        $sbMode = if ($prof.PSObject.Properties['sandboxMode'] -and -not [string]::IsNullOrWhiteSpace([string]$prof.sandboxMode)) { [string]$prof.sandboxMode } else { 'none' }
        $isWsl = [string]::Equals($sbMode, 'wsl2', [System.StringComparison]::OrdinalIgnoreCase)
        $isRunning = $false
        if ($isWsl) {
            $isRunning = ($wslRunningMap.ContainsKey([string]$prof.slug) -and [bool]$wslRunningMap[[string]$prof.slug])
        }
        elseif (-not [string]::IsNullOrWhiteSpace([string]$prof.userDataDir)) {
            $lock = Test-ProfileLockfile -UserDataDir ([string]$prof.userDataDir)
            $isRunning = [bool]$lock.IsRunning
        }
        $rows.Add([pscustomobject]@{
            Name                = [string]$prof.name
            Slug                = [string]$prof.slug
            Running             = $isRunning
            LastUsed            = [string]::Equals([string]$prof.slug, $lastUsed, [System.StringComparison]::OrdinalIgnoreCase)
            SandboxMode         = $sbMode
            WslUserDataDir      = if ($prof.PSObject.Properties['wslUserDataDir']) { $prof.wslUserDataDir } else { $null }
            UserDataDir         = [string]$prof.userDataDir
            IsolateLocalAppData = [bool]$prof.isolateLocalAppData
            ClaudeConfigDir     = $prof.claudeConfigDir
            ClaudeShimMode      = if ($prof.PSObject.Properties['claudeShimMode']) { $prof.claudeShimMode } else { $null }
            WslClaudeConfigDir  = if ($prof.PSObject.Properties['wslClaudeConfigDir']) { $prof.wslClaudeConfigDir } else { $null }
            Color               = [string]$prof.color
            LauncherExePath     = $prof.launcherExePath
        }) | Out-Null
    }
    return @($rows.ToArray())
}

function Write-ClaudeFixError {
    param(
        [AllowNull()]
        [AllowEmptyString()]
        [string]$Message = ''
    )
    $text = if ([string]::IsNullOrWhiteSpace($Message)) { 'Unknown error.' } else { $Message.Trim() }
    $line = 'Error: ' + $text
    if ([System.Console]::IsErrorRedirected) {
        [System.Console]::Error.WriteLine($line)
    }
    else {
        $prevColor = $null
        $colorSet = $false
        try {
            $prevColor = [System.Console]::ForegroundColor
            [System.Console]::ForegroundColor = [System.ConsoleColor]::Red
            $colorSet = $true
        }
        catch {
            $colorSet = $false
        }
        try {
            [System.Console]::Error.WriteLine($line)
        }
        finally {
            if ($colorSet) {
                try { [System.Console]::ForegroundColor = $prevColor } catch { Write-Verbose 'Could not restore console color.' }
            }
        }
    }
}

function Invoke-ClaudeFixCli {
    param(
        [string]$SubCommand = 'help',

        [AllowNull()]
        [string[]]$SubArgs = @(),

        [string]$RegistrySoftwareRoot = 'HKCU:\Software'
    )
    $safeSubArgs = @()
    if ($null -ne $SubArgs) {
        $safeSubArgs = @($SubArgs)
    }
    $normalizedCmd = if ([string]::IsNullOrWhiteSpace($SubCommand)) { 'help' } else { $SubCommand.Trim().ToLowerInvariant() }

    if ($normalizedCmd -in @('help', '-h', '--help', '-?', '/?')) {
        $showAll = $false
        $helpTopics = New-Object 'System.Collections.Generic.List[string]'
        foreach ($arg in $safeSubArgs) {
            if ($arg -match '^(--all|-a|-All)$') {
                $showAll = $true
                continue
            }
            if ($arg -match '^(--help|-h|-\?|/\?|-Help)$') {
                continue
            }
            if ($arg.StartsWith('-') -and $arg.Length -gt 1) {
                Write-ClaudeFixError -Message ("Unknown option: '{0}'" -f $arg)
                return 2
            }
            $helpTopics.Add($arg) | Out-Null
        }

        if ($showAll -and $helpTopics.Count -eq 0) {
            Write-Host (Get-ClaudeFixUsageText -All)
            return 0
        }
        if ($helpTopics.Count -eq 0) {
            Write-Host (Get-ClaudeFixUsageText)
            return 0
        }
        if ($helpTopics.Count -gt 2) {
            Write-ClaudeFixCommandUsage -Command 'help'
            return 2
        }

        $topicCmd = $helpTopics[0].Trim().ToLowerInvariant()
        if ($topicCmd -eq 'help' -and $helpTopics.Count -eq 1) {
            Write-Host (Get-ClaudeFixUsageText -All:$showAll)
            return 0
        }

        $topicMeta = Resolve-ClaudeFixHelpCommand -Name $topicCmd
        if ($null -eq $topicMeta) {
            Write-ClaudeFixError -Message ("Unknown command: '{0}'. Run 'claude-fix help' for usage." -f $helpTopics[0])
            return 2
        }

        if ($helpTopics.Count -eq 2) {
            $subMeta = Resolve-ClaudeFixHelpSubAction -CommandMeta $topicMeta -SubAction $helpTopics[1]
            if ($null -eq $subMeta) {
                Write-ClaudeFixError -Message ("Unknown subcommand '{0}' for '{1}'. Run 'claude-fix {1} --help' for usage." -f $helpTopics[1], $topicMeta.Name)
                return 2
            }
            Write-Host (Get-ClaudeFixCommandHelpText -Command $topicMeta.Name -SubAction $subMeta.Name)
            return 0
        }

        Write-Host (Get-ClaudeFixCommandHelpText -Command $topicMeta.Name)
        return 0
    }
    if ($normalizedCmd -in @('version', '-v', '--version')) {
        $verHelp = Find-ClaudeFixHelpTarget -RawArgs $safeSubArgs
        if ($verHelp.Requested) {
            Write-Host (Get-ClaudeFixCommandHelpText -Command 'version')
            return 0
        }
        Write-Host ('claude-fix-windows {0}' -f $script:ClaudeFixVersion)
        return 0
    }

    $knownCmdMeta = Resolve-ClaudeFixHelpCommand -Name $normalizedCmd
    if ($null -ne $knownCmdMeta) {
        $helpTarget = Find-ClaudeFixHelpTarget -RawArgs $safeSubArgs
        if ($helpTarget.Requested) {
            $matchedSubAction = ''
            if (-not [string]::IsNullOrWhiteSpace($helpTarget.FirstPositional) -and @($knownCmdMeta.Subcommands).Count -gt 0) {
                $subMeta = Resolve-ClaudeFixHelpSubAction -CommandMeta $knownCmdMeta -SubAction $helpTarget.FirstPositional
                if ($null -ne $subMeta) {
                    $matchedSubAction = [string]$subMeta.Name
                }
            }
            Write-Host (Get-ClaudeFixCommandHelpText -Command $knownCmdMeta.Name -SubAction $matchedSubAction)
            return 0
        }
    }

    $opts = $null
    try {
        $opts = ConvertFrom-CliArgumentList -RawArgs $safeSubArgs
    }
    catch {
        Write-ClaudeFixError -Message $_.Exception.Message
        return 2
    }

    $paths = Get-ClaudeFixPath -InstallRoot $opts.InstallRoot -ProfilesRoot $opts.ProfilesRoot

    switch ($normalizedCmd) {
        'setup' {
            if ($opts.Positional.Count -gt 0) {
                if (-not [string]::IsNullOrWhiteSpace($opts.SandboxMode)) {
                    Write-ClaudeFixError -Message ("Invalid --sandbox value '{0}'. Expected 'none' or 'wsl2' (or omit the value for 'wsl2')." -f $opts.Positional[0])
                }
                else {
                    Write-ClaudeFixCommandUsage -Command 'setup'
                }
                return 2
            }
            try {
                $setupSandbox = if ([string]::IsNullOrWhiteSpace($opts.SandboxMode)) { 'none' } else { $opts.SandboxMode.Trim().ToLowerInvariant() }
                $null = Invoke-ClaudeFixSetup `
                    -InstallRoot $paths.InstallRoot `
                    -ProfilesRoot $paths.ProfilesRoot `
                    -RegistrySoftwareRoot $RegistrySoftwareRoot `
                    -StartMenuProgramsDir $opts.StartMenuDir `
                    -DesktopDir $opts.DesktopDir `
                    -CSharpSourceRoot $script:CSharpSourceRoot `
                    -SandboxMode $setupSandbox `
                    -NoDesktop:$opts.NoDesktop
                return 0
            }
            catch {
                Write-ClaudeFixError -Message $_.Exception.Message
                return 1
            }
        }

        'create' {
            if ($opts.Positional.Count -eq 0) {
                Write-ClaudeFixCommandUsage -Command 'create'
                return 2
            }
            if ($opts.Positional.Count -gt 1 -and (
                    -not [string]::IsNullOrWhiteSpace($opts.Color) -or
                    -not [string]::IsNullOrWhiteSpace($opts.IconPath) -or
                    -not [string]::IsNullOrWhiteSpace($opts.IconLabel) -or
                    -not [string]::IsNullOrWhiteSpace($opts.ClaudeConfigDir) -or
                    -not [string]::IsNullOrWhiteSpace($opts.UserDataDir)
                )) {
                Write-ClaudeFixError -Message 'Options --color, --icon, --label, --claude-config-dir, and --user-data-dir can only be used when creating a single profile.'
                return 2
            }

            try {
                if (-not [string]::IsNullOrWhiteSpace($opts.IconPath) -and -not (Test-Path -LiteralPath $opts.IconPath -PathType Leaf)) {
                    throw ("Icon source file not found: '{0}'" -f $opts.IconPath)
                }

                $effectiveSandbox = if ([string]::IsNullOrWhiteSpace($opts.SandboxMode)) { 'none' } else { $opts.SandboxMode.Trim().ToLowerInvariant() }
                if (-not (Test-ValidSandboxMode -Mode $effectiveSandbox)) {
                    throw ("Invalid --sandbox value '{0}'. Expected 'none' or 'wsl2'." -f $opts.SandboxMode)
                }

                # Pre-validate the entire batch before creating any profile so a later conflict never leaves partial profiles behind.
                $existingCfg = Get-ClaudeFixConfig -ConfigPath $paths.ConfigPath -ProfilesRoot $paths.ProfilesRoot
                $simConfig = [pscustomobject]@{
                    schemaVersion = $existingCfg.schemaVersion
                    claudeExePath = $existingCfg.claudeExePath
                    profilesRoot  = $existingCfg.profilesRoot
                    sandbox       = $existingCfg.sandbox
                    profiles      = @($existingCfg.profiles)
                }
                foreach ($profileName in $opts.Positional) {
                    $simPairWsl = ($effectiveSandbox -eq 'wsl2' -and -not $opts.HostCli -and -not [string]::IsNullOrWhiteSpace($opts.ClaudeConfigDir))
                    $simProfile = Add-ClaudeFixProfile `
                        -Config $simConfig `
                        -Name $profileName `
                        -UserDataDir $opts.UserDataDir `
                        -IsolateLocalAppData:$opts.IsolateLocalAppData `
                        -ClaudeConfigDir $(if ($simPairWsl) { '' } else { $opts.ClaudeConfigDir }) `
                        -ClaudeShimMode $(if ($simPairWsl) { 'wsl2' } elseif (-not [string]::IsNullOrWhiteSpace($opts.ClaudeConfigDir)) { 'host' } else { '' }) `
                        -WslClaudeConfigDir $(if ($simPairWsl) { $opts.ClaudeConfigDir } else { '' }) `
                        -Color $opts.Color `
                        -SandboxMode $effectiveSandbox `
                        -InstallRoot $paths.InstallRoot

                    if ($effectiveSandbox -ne 'wsl2' -and (Test-Path -LiteralPath ([string]$simProfile.userDataDir) -PathType Container)) {
                        $simLock = Test-ProfileLockfile -UserDataDir ([string]$simProfile.userDataDir)
                        if ($simLock.IsRunning) {
                            throw ("Target profile data directory '{0}' is currently in use by a running Claude Desktop process (lockfile is locked)." -f $simProfile.userDataDir)
                        }
                    }
                }

                foreach ($profileName in $opts.Positional) {
                    $res = New-ClaudeFixManagedProfile `
                        -Name $profileName `
                        -InstallRoot $paths.InstallRoot `
                        -ProfilesRoot $paths.ProfilesRoot `
                        -UserDataDir $opts.UserDataDir `
                        -IsolateLocalAppData:$opts.IsolateLocalAppData `
                        -ClaudeConfigDir $opts.ClaudeConfigDir `
                        -HostCli:$opts.HostCli `
                        -Color $opts.Color `
                        -IconPath $opts.IconPath `
                        -IconLabel $opts.IconLabel `
                        -SandboxMode $effectiveSandbox `
                        -NoDesktop:$opts.NoDesktop `
                        -StartMenuProgramsDir $opts.StartMenuDir `
                        -DesktopDir $opts.DesktopDir `
                        -CSharpSourceRoot $script:CSharpSourceRoot

                    $p = $res.Profile
                    $sbSuffix = if ([string]::Equals([string]$p.sandboxMode, 'wsl2', [System.StringComparison]::OrdinalIgnoreCase)) { ' [WSL2 sandbox]' } else { '' }
                    Write-Host ("Created profile '{0}' (slug: {1}){2}" -f $p.name, $p.slug, $sbSuffix) -ForegroundColor Green
                    if ([string]::Equals([string]$p.sandboxMode, 'wsl2', [System.StringComparison]::OrdinalIgnoreCase)) {
                        Write-Host ("  WSL Data:  {0}" -f $p.wslUserDataDir)
                    }
                    else {
                        Write-Host ("  Data Dir:  {0}" -f $p.userDataDir)
                    }
                    Write-Host ("  Launcher:  {0}" -f $p.launcherExePath)
                    Write-Host ("  Icon:      {0} ({1})" -f $p.iconPath, $p.color)
                    foreach ($lnk in @($res.Artifacts.Shortcuts.CreatedPaths)) {
                        Write-Host ("  Shortcut:  {0}" -f $lnk)
                    }
                }
                return 0
            }
            catch {
                Write-ClaudeFixError -Message $_.Exception.Message
                return 1
            }
        }

        { $_ -in @('launch', 'open') } {
            if ($opts.Positional.Count -gt 1) {
                Write-ClaudeFixCommandUsage -Command 'launch'
                return 2
            }

            try {
                if ($opts.Positional.Count -eq 0) {
                    $null = Start-ClaudeFixPicker `
                        -InstallRoot $paths.InstallRoot `
                        -ProfilesRoot $paths.ProfilesRoot `
                        -CSharpSourceRoot $script:CSharpSourceRoot `
                        -Rebuild:$opts.Rebuild

                    Write-Host 'Opened Claude Profile Picker.' -ForegroundColor Green
                    return 0
                }

                $res = Start-ClaudeFixProfile `
                    -NameOrSlug $opts.Positional[0] `
                    -InstallRoot $paths.InstallRoot `
                    -ProfilesRoot $paths.ProfilesRoot

                Write-Host ("Launching Claude Desktop ({0})..." -f $res.Profile.name) -ForegroundColor Green
                return 0
            }
            catch {
                Write-ClaudeFixError -Message $_.Exception.Message
                return 1
            }
        }

        'icon' {
            if ($opts.Positional.Count -lt 1 -or $opts.Positional.Count -gt 2) {
                Write-ClaudeFixCommandUsage -Command 'icon'
                return 2
            }

            $srcIcon = if ($opts.Positional.Count -eq 2) { $opts.Positional[1] } else { $opts.IconPath }
            try {
                $res = Set-ClaudeFixProfileIcon `
                    -NameOrSlug $opts.Positional[0] `
                    -SourceIconPath $srcIcon `
                    -Color $opts.Color `
                    -Label $opts.IconLabel `
                    -Rebuild:$opts.Rebuild `
                    -UseDefaultIcon:$opts.UseDefault `
                    -NoDesktop:$opts.NoDesktop `
                    -InstallRoot $paths.InstallRoot `
                    -ProfilesRoot $paths.ProfilesRoot `
                    -StartMenuProgramsDir $opts.StartMenuDir `
                    -DesktopDir $opts.DesktopDir `
                    -CSharpSourceRoot $script:CSharpSourceRoot

                Write-Host ("Updated icon & rebuilt launcher for '{0}' (slug: {1})" -f $res.Profile.name, $res.Profile.slug) -ForegroundColor Green
                Write-Host ("  Icon:      {0} ({1})" -f $res.Profile.iconPath, $res.Profile.color)
                Write-Host ("  Launcher:  {0}" -f $res.Profile.launcherExePath)
                if (
                    $null -ne $res.Artifacts -and
                    $null -ne $res.Artifacts.Shortcuts -and
                    $res.Artifacts.Shortcuts.PSObject.Properties['UpdatedPinnedPaths'] -and
                    @($res.Artifacts.Shortcuts.UpdatedPinnedPaths).Count -gt 0
                ) {
                    Write-Host ("  Taskbar:   Refreshed {0} pinned shortcut(s)" -f @($res.Artifacts.Shortcuts.UpdatedPinnedPaths).Count)
                }
                return 0
            }
            catch {
                Write-ClaudeFixError -Message $_.Exception.Message
                return 1
            }
        }

        'remove' {
            if ($opts.Positional.Count -ne 1) {
                Write-ClaudeFixCommandUsage -Command 'remove'
                return 2
            }

            try {
                $res = Remove-ClaudeFixManagedProfile `
                    -NameOrSlug $opts.Positional[0] `
                    -InstallRoot $paths.InstallRoot `
                    -ProfilesRoot $paths.ProfilesRoot `
                    -PurgeData:$opts.PurgeData `
                    -StartMenuProgramsDir $opts.StartMenuDir `
                    -DesktopDir $opts.DesktopDir

                Write-Host ("Removed profile '{0}' (slug: {1})." -f $res.Profile.name, $res.Profile.slug) -ForegroundColor Green
                if ($res.PurgedData) {
                    Write-Host ("  Purged profile data directory: {0}" -f $res.Profile.userDataDir)
                }
                else {
                    Write-Host ("  Preserved profile data at: {0} (pass --purge-data to delete)" -f $res.Profile.userDataDir)
                }
                return 0
            }
            catch {
                Write-ClaudeFixError -Message $_.Exception.Message
                return 1
            }
        }

        'rename' {
            if ($opts.Positional.Count -ne 2) {
                Write-ClaudeFixCommandUsage -Command 'rename'
                return 2
            }

            try {
                $res = Rename-ClaudeFixManagedProfile `
                    -NameOrSlug $opts.Positional[0] `
                    -NewName $opts.Positional[1] `
                    -KeepDataDir:$opts.KeepDataDir `
                    -KeepIcon:$opts.KeepIcon `
                    -Color $opts.Color `
                    -IconPath $opts.IconPath `
                    -IconLabel $opts.IconLabel `
                    -NoDesktop:$opts.NoDesktop `
                    -CliPath $opts.CliPath `
                    -InstallRoot $paths.InstallRoot `
                    -ProfilesRoot $paths.ProfilesRoot `
                    -StartMenuProgramsDir $opts.StartMenuDir `
                    -DesktopDir $opts.DesktopDir `
                    -CSharpSourceRoot $script:CSharpSourceRoot

                if ($opts.AsJson) {
                    Write-Output ($res | ConvertTo-Json -Depth 6)
                    return 0
                }

                $p = $res.Profile
                Write-Host ("Renamed profile '{0}' ({1}) -> '{2}' ({3})" -f $res.OldName, $res.OldSlug, $p.name, $p.slug) -ForegroundColor Green
                if ($res.DataDirMoved) {
                    Write-Host ("  Data Dir:  {0} -> {1}" -f $res.OldUserDataDir, $p.userDataDir)
                }
                else {
                    Write-Host ("  Data Dir:  {0} (unchanged)" -f $p.userDataDir)
                }
                Write-Host ("  Launcher:  {0}" -f $p.launcherExePath)
                Write-Host ("  Icon:      {0} ({1})" -f $p.iconPath, $p.color)
                foreach ($lnk in @($res.Artifacts.Shortcuts.CreatedPaths)) {
                    Write-Host ("  Shortcut:  {0}" -f $lnk)
                }
                if ($res.ShimsUpdated -and $null -ne $res.ShimResult) {
                    Write-Host ("  CLI Shims: {0}, {1}" -f $res.ShimResult.CmdShimPath, $res.ShimResult.PsShimPath)
                }
                if (-not [string]::Equals($res.OldSlug, $p.slug, [System.StringComparison]::OrdinalIgnoreCase)) {
                    Write-Host '  Tip:       If the old profile was pinned to your Windows Taskbar, unpin the old icon and pin the new one.' -ForegroundColor Yellow
                }
                return 0
            }
            catch {
                Write-ClaudeFixError -Message $_.Exception.Message
                return 1
            }
        }

        'import-default' {
            if ($opts.Positional.Count -ne 1) {
                Write-ClaudeFixCommandUsage -Command 'import-default'
                return 2
            }

            try {
                $res = Import-ClaudeFixDefaultProfile `
                    -Name $opts.Positional[0] `
                    -SourceDataDir $opts.SourceDir `
                    -InstallRoot $paths.InstallRoot `
                    -ProfilesRoot $paths.ProfilesRoot `
                    -IsolateLocalAppData:$opts.IsolateLocalAppData `
                    -Color $opts.Color `
                    -IconPath $opts.IconPath `
                    -IconLabel $opts.IconLabel `
                    -NoDesktop:$opts.NoDesktop `
                    -StartMenuProgramsDir $opts.StartMenuDir `
                    -DesktopDir $opts.DesktopDir `
                    -CSharpSourceRoot $script:CSharpSourceRoot

                $p = $res.Profile
                Write-Host ("Imported default profile ({0}) into '{1}' (slug: {2})" -f $res.SourceKind, $p.name, $p.slug) -ForegroundColor Green
                Write-Host ("  Source:    {0} (unchanged)" -f $res.SourcePath)
                Write-Host ("  Data Dir:  {0} ({1} file(s) copied)" -f $p.userDataDir, $res.FilesCopied)
                Write-Host ("  Launcher:  {0}" -f $p.launcherExePath)
                foreach ($lnk in @($res.Artifacts.Shortcuts.CreatedPaths)) {
                    Write-Host ("  Shortcut:  {0}" -f $lnk)
                }
                return 0
            }
            catch {
                Write-ClaudeFixError -Message $_.Exception.Message
                return 1
            }
        }

        'export' {
            $exportName = ''
            $exportOutput = ''
            if ($opts.UseDefault) {
                if ($opts.Positional.Count -gt 1) {
                    Write-ClaudeFixCommandUsage -Command 'export'
                    return 2
                }
                if ($opts.Positional.Count -eq 1) {
                    $exportOutput = $opts.Positional[0]
                }
            }
            else {
                if ($opts.Positional.Count -lt 1 -or $opts.Positional.Count -gt 2) {
                    Write-ClaudeFixCommandUsage -Command 'export'
                    return 2
                }
                $exportName = $opts.Positional[0]
                if ($opts.Positional.Count -eq 2) {
                    $exportOutput = $opts.Positional[1]
                }
            }

            try {
                $res = Export-ClaudeFixProfile `
                    -NameOrSlug $exportName `
                    -DefaultProfile:$opts.UseDefault `
                    -SourceDataDir $opts.SourceDir `
                    -OutputPath $exportOutput `
                    -IncludeCache:$opts.IncludeCache `
                    -IncludeClaudeConfig:$opts.IncludeClaudeConfig `
                    -Force:$opts.Force `
                    -InstallRoot $paths.InstallRoot `
                    -ProfilesRoot $paths.ProfilesRoot

                if ($opts.AsJson) {
                    Write-Output ($res | ConvertTo-Json -Depth 6)
                    return 0
                }

                $targetLabel = if ($opts.UseDefault) { ('default profile ({0})' -f $res.SourceKind) } else { ("profile '{0}' (slug: {1})" -f $res.ProfileName, $res.ProfileSlug) }
                $sizeKb = [Math]::Round(($res.ArchiveSizeBytes / 1KB), 1)
                Write-Host ("Exported {0} to {1}" -f $targetLabel, $res.OutputPath) -ForegroundColor Green
                Write-Host ("  Source:    {0}" -f $res.SourcePath)
                Write-Host ("  Files:     {0} included, {1} skipped (caches excluded: {2})" -f $res.FilesIncluded, $res.FilesSkipped, $res.CacheExcluded)
                Write-Host ("  Size:      {0} KB" -f $sizeKb)
                if ($res.IncludedClaudeConfig) {
                    Write-Host '  Extras:    Included paired CLAUDE_CONFIG_DIR'
                }
                Write-Host '  Note:      Store this archive securely (contains session state and MCP configuration). Session cookies are DPAPI-encrypted to your current Windows user/machine.' -ForegroundColor Yellow
                return 0
            }
            catch {
                Write-ClaudeFixError -Message $_.Exception.Message
                return 1
            }
        }

        'import' {
            if (($opts.Backup -or -not [string]::IsNullOrWhiteSpace($opts.BackupPath)) -and -not $opts.Replace) {
                Write-ClaudeFixError -Message 'Option --backup / --backup-path can only be used with --replace.'
                return 2
            }

            if ($opts.UseDefault) {
                if ($opts.Positional.Count -ne 1) {
                    Write-ClaudeFixCommandUsage -Command 'import'
                    return 2
                }
                if (
                    -not [string]::IsNullOrWhiteSpace($opts.Color) -or
                    -not [string]::IsNullOrWhiteSpace($opts.IconPath) -or
                    -not [string]::IsNullOrWhiteSpace($opts.IconLabel) -or
                    -not [string]::IsNullOrWhiteSpace($opts.UserDataDir) -or
                    -not [string]::IsNullOrWhiteSpace($opts.ClaudeConfigDir) -or
                    $opts.IsolateLocalAppData -or
                    $opts.NoDesktop
                ) {
                    Write-ClaudeFixError -Message 'Managed profile options (--color, --icon, --label, --user-data-dir, --claude-config-dir, --isolate-localappdata, --no-desktop) cannot be used with --default.'
                    return 2
                }

                try {
                    $res = Import-ClaudeFixArchiveToDefault `
                        -ArchivePath $opts.Positional[0] `
                        -TargetDataDir $opts.TargetDir `
                        -Replace:$opts.Replace `
                        -Backup:$opts.Backup `
                        -BackupPath $opts.BackupPath `
                        -IncludeCache:$opts.IncludeCache `
                        -Force:$opts.Force

                    if ($opts.AsJson) {
                        Write-Output ($res | ConvertTo-Json -Depth 6)
                        return 0
                    }

                    $verb = if ($res.Replaced) { 'Restored' } else { 'Imported' }
                    Write-Host ("{0} archive into default Claude Desktop profile ({1})" -f $verb, $res.TargetKind) -ForegroundColor Green
                    Write-Host ("  Archive:   {0} ({1})" -f $res.ArchivePath, $res.ArchiveFormat)
                    if (-not [string]::IsNullOrWhiteSpace([string]$res.BackupPath)) {
                        Write-Host ("  Backup:    {0}" -f $res.BackupPath)
                    }
                    Write-Host ("  Target:    {0} ({1} file(s) extracted)" -f $res.TargetPath, $res.FilesExtracted)
                    return 0
                }
                catch {
                    Write-ClaudeFixError -Message $_.Exception.Message
                    return 1
                }
            }
            else {
                if ($opts.Positional.Count -lt 1 -or $opts.Positional.Count -gt 2) {
                    Write-ClaudeFixCommandUsage -Command 'import'
                    return 2
                }
                if (-not [string]::IsNullOrWhiteSpace($opts.TargetDir)) {
                    Write-ClaudeFixError -Message 'Option --target-dir can only be used with --default. Use --user-data-dir for managed profiles.'
                    return 2
                }

                $zipPath = $opts.Positional[0]
                $importName = if ($opts.Positional.Count -eq 2) { $opts.Positional[1] } else { '' }

                try {
                    $res = Import-ClaudeFixProfile `
                        -ArchivePath $zipPath `
                        -Name $importName `
                        -Replace:$opts.Replace `
                        -Backup:$opts.Backup `
                        -BackupPath $opts.BackupPath `
                        -IncludeCache:$opts.IncludeCache `
                        -Force:$opts.Force `
                        -UserDataDir $opts.UserDataDir `
                        -IsolateLocalAppData:$opts.IsolateLocalAppData `
                        -ClaudeConfigDir $opts.ClaudeConfigDir `
                        -Color $opts.Color `
                        -IconPath $opts.IconPath `
                        -IconLabel $opts.IconLabel `
                        -NoDesktop:$opts.NoDesktop `
                        -InstallRoot $paths.InstallRoot `
                        -ProfilesRoot $paths.ProfilesRoot `
                        -StartMenuProgramsDir $opts.StartMenuDir `
                        -DesktopDir $opts.DesktopDir `
                        -CSharpSourceRoot $script:CSharpSourceRoot

                    if ($opts.AsJson) {
                        Write-Output ($res | ConvertTo-Json -Depth 6)
                        return 0
                    }

                    $p = $res.Profile
                    $verb = if ($res.Replaced) { 'Replaced' } else { 'Imported' }
                    Write-Host ("{0} profile '{1}' (slug: {2}) from archive" -f $verb, $p.name, $p.slug) -ForegroundColor Green
                    Write-Host ("  Archive:   {0} ({1})" -f $res.ArchivePath, $res.ArchiveFormat)
                    if (-not [string]::IsNullOrWhiteSpace([string]$res.BackupPath)) {
                        Write-Host ("  Backup:    {0}" -f $res.BackupPath)
                    }
                    Write-Host ("  Data Dir:  {0} ({1} file(s) extracted)" -f $p.userDataDir, $res.FilesExtracted)
                    Write-Host ("  Launcher:  {0}" -f $p.launcherExePath)
                    foreach ($lnk in @($res.Artifacts.Shortcuts.CreatedPaths)) {
                        Write-Host ("  Shortcut:  {0}" -f $lnk)
                    }
                    if ($res.ClaudeConfigRestored) {
                        Write-Host ("  CLI Dir:   {0} ({1} file(s) restored)" -f $p.claudeConfigDir, $res.ClaudeConfigFilesExtracted)
                    }
                    elseif ($res.ArchiveHasClaudeConfig) {
                        Write-Host '  Note:      Archive also contains a bundled CLAUDE_CONFIG_DIR. Re-run with --replace --claude-config-dir <Path> if you want to restore it.' -ForegroundColor Yellow
                    }
                    return 0
                }
                catch {
                    Write-ClaudeFixError -Message $_.Exception.Message
                    return 1
                }
            }
        }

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
                $sbTag = if ([string]::Equals([string]$r.SandboxMode, 'wsl2', [System.StringComparison]::OrdinalIgnoreCase)) { ' [WSL2]' } else { '' }
                $lastTag = if ($r.LastUsed) { ' [last-used]' } else { '' }
                $cfgDir = if ($r.PSObject.Properties['WslClaudeConfigDir'] -and -not [string]::IsNullOrWhiteSpace([string]$r.WslClaudeConfigDir)) {
                    ('{0} [WSL2]' -f $r.WslClaudeConfigDir)
                }
                elseif (-not [string]::IsNullOrWhiteSpace([string]$r.ClaudeConfigDir)) {
                    if ([string]::Equals([string]$r.SandboxMode, 'wsl2', [System.StringComparison]::OrdinalIgnoreCase)) {
                        ('{0} [host]' -f $r.ClaudeConfigDir)
                    }
                    else {
                        [string]$r.ClaudeConfigDir
                    }
                }
                else {
                    '<default>'
                }
                Write-Host ('- {0} ({1}) [{2}]{3}{4}' -f $r.Name, $r.Slug, $statusText, $sbTag, $lastTag)
                if ([string]::Equals([string]$r.SandboxMode, 'wsl2', [System.StringComparison]::OrdinalIgnoreCase)) {
                    Write-Host ('    WSL Data:        {0}' -f $r.WslUserDataDir)
                }
                else {
                    Write-Host ('    Data:            {0}' -f $r.UserDataDir)
                }
                Write-Host ('    Launcher:        {0}' -f $r.LauncherExePath)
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

        'oauth-router' {
            $action = if ($opts.Positional.Count -gt 0) { $opts.Positional[0].Trim().ToLowerInvariant() } else { 'status' }
            try {
                switch ($action) {
                    'on' {
                        $res = Enable-ClaudeFixOAuthRouter `
                            -InstallRoot $paths.InstallRoot `
                            -ProfilesRoot $paths.ProfilesRoot `
                            -RegistrySoftwareRoot $RegistrySoftwareRoot `
                            -CSharpSourceRoot $script:CSharpSourceRoot `
                            -OpenDefaultApps:$opts.OpenDefaultApps

                        if ($opts.AsJson) {
                            Write-Output ($res | ConvertTo-Json -Depth 6)
                            return 0
                        }
                        Write-Host ('Enabled claude:// OAuth router: {0}' -f $res.RouterExePath) -ForegroundColor Green
                        Write-Host ('  Effective Status: {0}' -f $res.ProtocolStatus.EffectiveStatus)
                        if ($res.BackupResult.Created) {
                            Write-Host ('  Registry Backup:  {0}' -f $res.BackupResult.BackupPath)
                        }
                        if ($res.NeedsDefaultAppsSelection) {
                            Write-Host ''
                            Write-Host ("NOTE: Windows UserChoice is currently locked to '{0}'." -f $res.ProtocolStatus.ActiveUserChoice) -ForegroundColor Yellow
                            Write-Host 'To complete setup, open Settings > Apps > Default apps > Choose defaults by link type (claude) and select "Claude Fix Router" (or re-run with --open-default-apps).' -ForegroundColor Yellow
                        }
                        return 0
                    }
                    'off' {
                        $res = Disable-ClaudeFixOAuthRouter `
                            -InstallRoot $paths.InstallRoot `
                            -ProfilesRoot $paths.ProfilesRoot `
                            -RegistrySoftwareRoot $RegistrySoftwareRoot `
                            -ForceRestore:$opts.ForceRestore `
                            -OpenDefaultApps:$opts.OpenDefaultApps

                        if ($opts.AsJson) {
                            Write-Output ($res | ConvertTo-Json -Depth 6)
                            return 0
                        }
                        Write-Host 'Disabled claude:// OAuth router and restored registry.' -ForegroundColor Green
                        Write-Host ('  Restored Items:   {0} (skipped: {1})' -f $res.RestoreResult.RestoredCount, $res.RestoreResult.SkippedCount)
                        Write-Host ('  Effective Status: {0}' -f $res.ProtocolStatus.EffectiveStatus)
                        if ($res.StillSelectedInUserChoice) {
                            Write-Host ''
                            Write-Host 'NOTE: Windows Default Apps (UserChoice) still references ClaudeFix.Router. Re-select Claude Desktop in Default Apps (or re-run with --open-default-apps).' -ForegroundColor Yellow
                        }
                        return 0
                    }
                    'status' {
                        $proto = Get-ClaudeProtocolStatus -RegistrySoftwareRoot $RegistrySoftwareRoot -RouterExePath $paths.RouterExePath
                        if ($opts.AsJson) {
                            Write-Output ($proto | ConvertTo-Json -Depth 6)
                            return 0
                        }
                        Write-Host 'claude:// OAuth Router Status'
                        Write-Host ('  Effective Status: {0}' -f $proto.EffectiveStatus)
                        Write-Host ('  Router Binary:    {0} (Exists={1})' -f $proto.RouterExePath, $proto.RouterBinaryExists)
                        Write-Host ('  ProgID Registered:{0}' -f $proto.ProgIdRegistered)
                        Write-Host ('  HKCU Fallback:    {0}' -f $proto.HkcuFallbackPointsToRouter)
                        if (-not [string]::IsNullOrWhiteSpace([string]$proto.ActiveUserChoice)) {
                            Write-Host ('  UserChoice ProgId:{0}' -f $proto.ActiveUserChoice)
                        }
                        return 0
                    }
                    default {
                        Write-ClaudeFixCommandUsage -Command 'oauth-router'
                        return 2
                    }
                }
            }
            catch {
                Write-ClaudeFixError -Message $_.Exception.Message
                return 1
            }
        }
        'tray' {
            $action = if ($opts.Positional.Count -gt 0) { $opts.Positional[0].Trim().ToLowerInvariant() } else { 'status' }
            $runRegPath = Join-Path $RegistrySoftwareRoot 'Microsoft\Windows\CurrentVersion\Run'
            try {
                switch ($action) {
                    'start' {
                        $res = Start-ClaudeFixTray `
                            -InstallRoot $paths.InstallRoot `
                            -ProfilesRoot $paths.ProfilesRoot `
                            -CSharpSourceRoot $script:CSharpSourceRoot `
                            -Rebuild:$opts.Rebuild `
                            -KeepInTaskbar:$opts.KeepInTaskbar `
                            -NoKeepInTaskbar:$opts.NoKeepInTaskbar

                        if ($opts.AsJson) {
                            Write-Output ($res | ConvertTo-Json -Depth 6)
                            return 0
                        }
                        if ($res.AlreadyRunning) {
                            Write-Host ('claude-fix tray switcher is already running: {0}' -f $res.TrayExePath) -ForegroundColor Yellow
                        }
                        else {
                            Write-Host ('Started claude-fix tray switcher: {0}' -f $res.TrayExePath) -ForegroundColor Green
                        }
                        return 0
                    }
                    'stop' {
                        $res = Stop-ClaudeFixTray `
                            -InstallRoot $paths.InstallRoot `
                            -ProfilesRoot $paths.ProfilesRoot

                        if ($opts.AsJson) {
                            Write-Output ($res | ConvertTo-Json -Depth 6)
                            return 0
                        }
                        if ($res.WasRunning) {
                            Write-Host 'Stopped claude-fix tray switcher.' -ForegroundColor Green
                        }
                        else {
                            Write-Host 'claude-fix tray switcher is not running.' -ForegroundColor Yellow
                        }
                        return 0
                    }
                    'status' {
                        $st = Get-ClaudeFixTrayStatus `
                            -InstallRoot $paths.InstallRoot `
                            -ProfilesRoot $paths.ProfilesRoot `
                            -RunRegistryPath $runRegPath

                        if ($opts.AsJson) {
                            Write-Output ($st | ConvertTo-Json -Depth 6)
                            return 0
                        }
                        Write-Host 'claude-fix Tray Switcher Status'
                        Write-Host ('  Running:          {0}' -f $st.Running)
                        if (@($st.ProcessIds).Count -gt 0) {
                            Write-Host ('  PID(s):           {0}' -f (@($st.ProcessIds) -join ', '))
                        }
                        Write-Host ('  Binary:           {0} (Exists={1})' -f $st.TrayExePath, $st.TrayBinaryExists)
                        Write-Host ('  Autostart:        {0}' -f $st.AutostartEnabled)
                        return 0
                    }
                    'autostart' {
                        if ($opts.Positional.Count -lt 2) {
                            Write-ClaudeFixCommandUsage -Command 'tray' -SubAction 'autostart'
                            return 2
                        }
                        $mode = $opts.Positional[1].Trim().ToLowerInvariant()
                        if ($mode -notin @('on', 'off')) {
                            Write-ClaudeFixCommandUsage -Command 'tray' -SubAction 'autostart'
                            return 2
                        }
                        $res = Set-ClaudeFixTrayAutostart `
                            -Enable:($mode -eq 'on') `
                            -InstallRoot $paths.InstallRoot `
                            -ProfilesRoot $paths.ProfilesRoot `
                            -RunRegistryPath $runRegPath `
                            -CSharpSourceRoot $script:CSharpSourceRoot

                        if ($opts.AsJson) {
                            Write-Output ($res | ConvertTo-Json -Depth 6)
                            return 0
                        }
                        if ($res.AutostartEnabled) {
                            Write-Host ('Enabled claude-fix tray autostart on Windows sign-in: {0}' -f $res.AutostartCommand) -ForegroundColor Green
                        }
                        else {
                            Write-Host 'Disabled claude-fix tray autostart.' -ForegroundColor Green
                        }
                        return 0
                    }
                    default {
                        Write-ClaudeFixCommandUsage -Command 'tray'
                        return 2
                    }
                }
            }
            catch {
                Write-ClaudeFixError -Message $_.Exception.Message
                return 1
            }
        }
        'sandbox' {
            if ($opts.Positional.Count -eq 0) {
                Write-ClaudeFixCommandUsage -Command 'sandbox'
                return 2
            }
            $sbAction = $opts.Positional[0].Trim().ToLowerInvariant()
            try {
                switch ($sbAction) {
                    'init' {
                        $initParams = @{
                            InstallRoot       = $paths.InstallRoot
                            ProfilesRoot      = $paths.ProfilesRoot
                            SkipClaudeInstall = [bool]$opts.SkipClaudeInstall
                            WithCli           = [bool]$opts.WithCli
                        }
                        if (-not [string]::IsNullOrWhiteSpace($opts.DistroName)) { $initParams['DistroName'] = $opts.DistroName }
                        if (-not [string]::IsNullOrWhiteSpace($opts.BaseDistro)) { $initParams['BaseDistro'] = $opts.BaseDistro }
                        if (-not [string]::IsNullOrWhiteSpace($opts.RootfsPath)) { $initParams['RootfsPath'] = $opts.RootfsPath }

                        $res = Initialize-ClaudeFixWslSandbox @initParams
                        if ($opts.AsJson) {
                            Write-Output ($res | ConvertTo-Json -Depth 6)
                            return 0
                        }
                        if ($res.PSObject.Properties['Reattached'] -and [bool]$res.Reattached) {
                            Write-Host ("Re-attached existing WSL2 sandbox distro '{0}' (user: {1})." -f $res.DistroName, $res.LinuxUser) -ForegroundColor Green
                        }
                        else {
                            Write-Host ("Initialized WSL2 sandbox distro '{0}' (user: {1})." -f $res.DistroName, $res.LinuxUser) -ForegroundColor Green
                        }
                        if ($null -ne $res.Isolation -and $res.Isolation.Success) {
                            foreach ($chk in @($res.Isolation.Checks)) {
                                $tag = if ($chk.Pass) { '[PASS]' } else { '[FAIL]' }
                                Write-Host ("  {0} {1}: {2}" -f $tag, $chk.Name, $chk.Value)
                            }
                        }
                        if ($null -ne $res.WslConfig -and $res.WslConfig.IsMirrored) {
                            Write-Warning 'Detected networkingMode=mirrored in %USERPROFILE%\.wslconfig. Remove it (or set networkingMode=nat) and run "wsl --shutdown" to block host port visibility.'
                        }
                        return 0
                    }
                    'list' {
                        $sbList = Get-ClaudeFixWslSandboxList `
                            -InstallRoot $paths.InstallRoot `
                            -ProfilesRoot $paths.ProfilesRoot
                        if ($opts.AsJson) {
                            Write-Output ($sbList | ConvertTo-Json -Depth 6)
                            return 0
                        }
                        Write-Host 'WSL2 Sandbox Distros (claude-fix-*):'
                        if (-not $sbList.WslReady -and @($sbList.Distros).Count -eq 0) {
                            Write-Host ('  (WSL2 not ready: {0})' -f $sbList.DistroListError) -ForegroundColor Yellow
                        }
                        elseif (-not [string]::IsNullOrWhiteSpace([string]$sbList.DistroListError) -and @($sbList.Distros).Count -eq 0) {
                            Write-Host ('  (unable to list WSL2 distros: {0})' -f $sbList.DistroListError) -ForegroundColor Yellow
                        }
                        elseif (@($sbList.Distros).Count -eq 0) {
                            Write-Host '  (none)'
                        }
                        else {
                            foreach ($d in @($sbList.Distros)) {
                                $runState = if ($d.Running) { 'running' } else { 'stopped' }
                                $cfgTag = if ($d.Configured) { ' [active]' } else { ' [unattached]' }
                                Write-Host ('  - {0} [{1}]{2}' -f $d.Name, $runState, $cfgTag)
                            }
                        }

                        Write-Host 'Sandboxed Profiles ([WSL2]):'
                        if (@($sbList.Profiles).Count -eq 0) {
                            Write-Host '  (none)'
                        }
                        else {
                            foreach ($p in @($sbList.Profiles)) {
                                $runState = if ($p.Running) { 'running' } else { 'stopped' }
                                Write-Host ('  - {0} ({1}) [{2}]' -f $p.Name, $p.Slug, $runState)
                                if (-not [string]::IsNullOrWhiteSpace([string]$p.WslUserDataDir)) {
                                    Write-Host ('      WSL Data: {0}' -f $p.WslUserDataDir)
                                }
                            }
                        }

                        Write-Host 'Shared Host Mounts:'
                        if (@($sbList.Mounts).Count -eq 0) {
                            Write-Host '  (none)'
                        }
                        else {
                            foreach ($m in @($sbList.Mounts)) {
                                $roTag = if ($m.readOnly) { ' [ro]' } else { ' [rw]' }
                                Write-Host ('  - {0} -> {1}{2}' -f $m.hostPath, $m.guestPath, $roTag)
                            }
                        }
                        return 0
                    }
                    'status' {
                        $st = Get-ClaudeFixWslSandboxStatus `
                            -InstallRoot $paths.InstallRoot `
                            -ProfilesRoot $paths.ProfilesRoot `
                            -ProbeIsolation:$opts.Probe
                        if ($opts.AsJson) {
                            Write-Output ($st | ConvertTo-Json -Depth 6)
                            return 0
                        }
                        Write-Host 'claude-fix WSL2 Sandbox Status'
                        Write-Host ('  Configured:     {0}' -f $st.Configured)
                        Write-Host ('  WSL2 Ready:     {0}' -f $st.WslReady)
                        if ($null -ne $st.Readiness) {
                            if ($st.WslReady) {
                                Write-Host ('  WSL Version:    {0} (WSLg {1})' -f $st.WslVersion, $st.WslgVersion)
                            }
                            else {
                                Write-Host ('  Readiness:      [{0}] {1}' -f $st.Readiness.State, $st.Readiness.Summary) -ForegroundColor Yellow
                                if (-not [string]::IsNullOrWhiteSpace([string]$st.Readiness.Remediation)) {
                                    Write-Host ('                  -> {0}' -f $st.Readiness.Remediation) -ForegroundColor Yellow
                                }
                            }
                        }
                        Write-Host ('  Distro:         {0} (Exists={1}, Running={2})' -f $st.DistroName, $st.DistroExists, $st.DistroRunning)
                        Write-Host ('  Networking:     {0}' -f $st.WslConfig.NetworkingMode)
                        $noticeText = if ($st.PSObject.Properties['CloseNoticeDismissed'] -and [bool]$st.CloseNoticeDismissed) {
                            'dismissed (run "claude-fix sandbox reset-notice" to show again)'
                        }
                        else {
                            'enabled (shown on WSLg profile launch)'
                        }
                        Write-Host ('  Launch Notice:  {0}' -f $noticeText)
                        if ($st.WslConfig.IsMirrored) {
                            Write-Warning 'networkingMode=mirrored exposes host Windows ports to WSL2. Switch to NAT in %USERPROFILE%\.wslconfig for strict isolation.'
                        }
                        Write-Host ('  Mounts:         {0}' -f @($st.Mounts).Count)
                        foreach ($m in @($st.Mounts)) {
                            $roTag = if ($m.readOnly) { ' [ro]' } else { ' [rw]' }
                            Write-Host ('    - {0} -> {1}{2}' -f $m.hostPath, $m.guestPath, $roTag)
                        }
                        if ($null -ne $st.Isolation -and $st.Isolation.Success) {
                            Write-Host '  Isolation Probes:'
                            foreach ($chk in @($st.Isolation.Checks)) {
                                $tag = if ($chk.Pass) { '[PASS]' } else { '[FAIL]' }
                                Write-Host ("    {0} {1}: {2}" -f $tag, $chk.Name, $chk.Value)
                            }
                        }
                        return 0
                    }
                    'install-wsl' {
                        $res = Install-ClaudeFixWslPrerequisite
                        if ($opts.AsJson) {
                            Write-Output ($res | ConvertTo-Json -Depth 6)
                            return $(if ($res.AlreadyReady -or $res.Succeeded) { 0 } else { 1 })
                        }
                        $color = if ($res.AlreadyReady -or $res.Succeeded) { 'Green' } else { 'Yellow' }
                        Write-Host $res.Message -ForegroundColor $color
                        return $(if ($res.AlreadyReady -or $res.Succeeded) { 0 } else { 1 })
                    }
                    'install-cli' {
                        $res = Install-ClaudeFixWslCli `
                            -InstallRoot $paths.InstallRoot `
                            -ProfilesRoot $paths.ProfilesRoot
                        if ($opts.AsJson) {
                            Write-Output ($res | ConvertTo-Json -Depth 6)
                            return 0
                        }
                        $verPart = if (-not [string]::IsNullOrWhiteSpace([string]$res.Version)) { (' (' + $res.Version + ')') } else { '' }
                        Write-Host ("Installed Linux Claude Code CLI inside '{0}'{1}: {2}" -f $res.DistroName, $verPart, $res.Path) -ForegroundColor Green
                        return 0
                    }
                    'update' {
                        $res = Update-ClaudeFixWslSandbox `
                            -InstallRoot $paths.InstallRoot `
                            -ProfilesRoot $paths.ProfilesRoot `
                            -CSharpSourceRoot $script:CSharpSourceRoot
                        if ($opts.AsJson) {
                            Write-Output ($res | ConvertTo-Json -Depth 6)
                            return 0
                        }
                        Write-Host ("Updated WSL2 sandbox '{0}' (Linux claude-desktop {1})." -f $res.DistroName, $res.ClaudeVersion) -ForegroundColor Green
                        if ($res.PSObject.Properties['LaunchersRebuilt'] -and [int]$res.LaunchersRebuilt -gt 0) {
                            Write-Host ("  Refreshed {0} WSL2 profile launcher(s)." -f $res.LaunchersRebuilt) -ForegroundColor Green
                        }
                        return 0
                    }
                    'mount' {
                        if ($opts.Positional.Count -lt 2) {
                            Write-ClaudeFixCommandUsage -Command 'sandbox' -SubAction 'mount'
                            return 2
                        }
                        $entry = Mount-ClaudeFixWslFolder `
                            -HostPath $opts.Positional[1] `
                            -MountName $opts.MountName `
                            -ReadOnly:$opts.ReadOnly `
                            -InstallRoot $paths.InstallRoot `
                            -ProfilesRoot $paths.ProfilesRoot
                        if ($opts.AsJson) {
                            Write-Output ($entry | ConvertTo-Json -Depth 6)
                            return 0
                        }
                        $modeStr = if ($entry.readOnly) { 'read-only' } else { 'read-write' }
                        Write-Host ("Mounted '{0}' -> '{1}' ({2})." -f $entry.hostPath, $entry.guestPath, $modeStr) -ForegroundColor Green
                        return 0
                    }
                    'unmount' {
                        if ($opts.Positional.Count -lt 2) {
                            Write-ClaudeFixCommandUsage -Command 'sandbox' -SubAction 'unmount'
                            return 2
                        }
                        $res = Dismount-ClaudeFixWslFolder `
                            -MountNameOrPath $opts.Positional[1] `
                            -InstallRoot $paths.InstallRoot `
                            -ProfilesRoot $paths.ProfilesRoot
                        if ($opts.AsJson) {
                            Write-Output ($res | ConvertTo-Json -Depth 6)
                            return 0
                        }
                        Write-Host ("Unmounted '{0}' from '{1}'." -f $res.GuestPath, $res.DistroName) -ForegroundColor Green
                        return 0
                    }
                    'reset-notice' {
                        $res = Set-ClaudeFixWslgCloseNotice -Dismissed $false -StatePath $paths.StatePath
                        if ($opts.AsJson) {
                            Write-Output ($res | ConvertTo-Json -Depth 6)
                            return 0
                        }
                        if ($res.Changed) {
                            Write-Host 'Reset WSLg launch notice. It will be shown again on the next WSL2 profile launch.' -ForegroundColor Green
                        }
                        else {
                            Write-Host 'WSLg launch notice is already enabled (not dismissed).' -ForegroundColor Green
                        }
                        return 0
                    }
                    'remove' {
                        $res = Remove-ClaudeFixWslSandbox `
                            -InstallRoot $paths.InstallRoot `
                            -ProfilesRoot $paths.ProfilesRoot `
                            -KeepCache:$opts.KeepCache
                        if ($opts.AsJson) {
                            Write-Output ($res | ConvertTo-Json -Depth 6)
                            return 0
                        }
                        Write-Host ("Removed WSL2 sandbox '{0}' (Unregistered={1})." -f $res.DistroName, $res.Unregistered) -ForegroundColor Green
                        return 0
                    }
                    default {
                        Write-ClaudeFixCommandUsage -Command 'sandbox'
                        return 2
                    }
                }
            }
            catch {
                Write-ClaudeFixError -Message $_.Exception.Message
                return 1
            }
        }
        'config-dir' {
            if ($opts.Positional.Count -lt 1 -or $opts.Positional.Count -gt 2) {
                Write-ClaudeFixCommandUsage -Command 'config-dir'
                return 2
            }

            $cfgDirArg = if ($opts.Positional.Count -eq 2) { $opts.Positional[1] } else { '' }

            try {
                $res = Set-ClaudeFixProfilePairing `
                    -NameOrSlug $opts.Positional[0] `
                    -ClaudeConfigDir $cfgDirArg `
                    -HostCli:$opts.HostCli `
                    -InstallRoot $paths.InstallRoot `
                    -ProfilesRoot $paths.ProfilesRoot `
                    -CliPath $opts.CliPath `
                    -CSharpSourceRoot $script:CSharpSourceRoot

                if ($res.Paired) {
                    if ($res.ShimMode -eq 'wsl2') {
                        Write-Host ("Paired profile '{0}' with WSL2 CLAUDE_CONFIG_DIR: {1}" -f $res.Profile.name, $res.Profile.wslClaudeConfigDir) -ForegroundColor Green
                        if ($null -ne $res.ShimResult -and $res.ShimResult.Created) {
                            Write-Host ("  CLI Shims:  {0}, {1}" -f $res.ShimResult.CmdShimPath, $res.ShimResult.PsShimPath)
                            Write-Host ("  WSL Proxy:  {0} (runs Linux 'claude' inside WSL2 sandbox)" -f $res.ShimResult.CliPath)
                        }
                    }
                    else {
                        Write-Host ("Paired profile '{0}' with CLAUDE_CONFIG_DIR: {1}" -f $res.Profile.name, $res.Profile.claudeConfigDir) -ForegroundColor Green
                        if ($null -ne $res.ShimResult -and $res.ShimResult.Created) {
                            Write-Host ("  CLI Shims: {0}, {1}" -f $res.ShimResult.CmdShimPath, $res.ShimResult.PsShimPath)
                            Write-Host ("  CLI Target:{0}" -f $res.ShimResult.CliPath)
                        }
                    }
                }
                else {
                    Write-Host ("Cleared CLAUDE_CONFIG_DIR pairing for profile '{0}'." -f $res.Profile.name) -ForegroundColor Green
                }
                return 0
            }
            catch {
                Write-ClaudeFixError -Message $_.Exception.Message
                return 1
            }
        }
        'clean' {
            $uninstallScript = Join-Path $PSScriptRoot 'uninstall.ps1'
            if (-not (Test-Path -LiteralPath $uninstallScript -PathType Leaf)) {
                Write-ClaudeFixError -Message ("Uninstaller script not found at '{0}'." -f $uninstallScript)
                return 1
            }
            try {
                & $uninstallScript `
                    -InstallRoot $paths.InstallRoot `
                    -ProfilesRoot $paths.ProfilesRoot `
                    -RegistrySoftwareRoot $RegistrySoftwareRoot `
                    -PurgeData:$opts.PurgeData `
                    -PurgeSandbox:$opts.PurgeSandbox `
                    -RemoveSpike:$opts.RemoveSpike `
                    -ForceRestore:$opts.ForceRestore `
                    -OpenDefaultApps:$opts.OpenDefaultApps
                return 0
            }
            catch {
                Write-ClaudeFixError -Message $_.Exception.Message
                return 1
            }
        }
        default {
            Write-Host ("Unknown command: '{0}'. Run 'claude-fix help' for usage." -f $SubCommand) -ForegroundColor Red
            return 2
        }
    }
}

if ($MyInvocation.InvocationName -ne '.') {
    $cliArgList = @()
    if ($null -ne $CliArgs) {
        $cliArgList = @($CliArgs)
    }
    $subCmd = if ($cliArgList.Count -gt 0) { $cliArgList[0] } else { 'help' }
    $subArgs = @()
    if ($cliArgList.Count -gt 1) {
        $subArgs = @($cliArgList[1..($cliArgList.Count - 1)])
    }
    $results = @(Invoke-ClaudeFixCli -SubCommand $subCmd -SubArgs $subArgs)
    $exitCode = 0
    if ($results.Count -gt 0) {
        if ($results.Count -gt 1) {
            $results[0..($results.Count - 2)] | Write-Output
        }
        $exitCode = [int]$results[-1]
    }
    exit $exitCode
}
