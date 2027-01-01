# Copyright (c) 2026 Shazron Abdullah (shaztechio)
# SPDX-License-Identifier: MIT

<#
.SYNOPSIS
    Pester tests for CLI help, per-command --help, usage output, and option-catalog parity.
#>

BeforeAll {
    $script:RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
    $script:CliScript = Join-Path $script:RepoRoot 'claude-fix.ps1'
    . $script:CliScript

    function script:Invoke-CliSubprocess {
        param(
            [string[]]$Arguments = @()
        )
        $pwshExe = (Get-Process -Id $PID).Path
        $argParts = New-Object 'System.Collections.Generic.List[string]'
        $argParts.Add('-NoProfile') | Out-Null
        $argParts.Add('-NonInteractive') | Out-Null
        $argParts.Add('-ExecutionPolicy') | Out-Null
        $argParts.Add('Bypass') | Out-Null
        $argParts.Add('-File') | Out-Null
        $argParts.Add((ConvertTo-Win32CommandLineArgument -Argument $script:CliScript -AlwaysQuote)) | Out-Null
        foreach ($a in @($Arguments)) {
            $argParts.Add((ConvertTo-Win32CommandLineArgument -Argument $a)) | Out-Null
        }

        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = $pwshExe
        $psi.Arguments = ($argParts.ToArray() -join ' ')
        $psi.UseShellExecute = $false
        $psi.CreateNoWindow = $true
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $true

        $proc = [System.Diagnostics.Process]::Start($psi)
        try {
            $stdout = $proc.StandardOutput.ReadToEnd()
            $stderr = $proc.StandardError.ReadToEnd()
            $exited = $proc.WaitForExit(20000)
            return [pscustomobject]@{
                Exited   = $exited
                ExitCode = $proc.ExitCode
                StdOut   = $stdout
                StdErr   = $stderr
            }
        }
        finally {
            $proc.Dispose()
        }
    }
}

Describe 'CLI Help, Usage Output, and Option Parity' {
    BeforeEach {
        $script:WorkRoot = Join-Path $TestDrive ('cli-help-' + [guid]::NewGuid().ToString('N'))
        $script:InstallRoot = Join-Path $script:WorkRoot 'install'
        $script:ProfilesRoot = Join-Path $script:WorkRoot 'profiles'
        $script:StartMenu = Join-Path $script:WorkRoot 'start-menu'
        $script:Desktop = Join-Path $script:WorkRoot 'desktop'
        $script:RegSoftwareRoot = 'HKCU:\Software\ClaudeFixHelpTests_' + [guid]::NewGuid().ToString('N')
        New-Item -ItemType Directory -Path $script:InstallRoot, $script:ProfilesRoot, $script:StartMenu, $script:Desktop -Force | Out-Null
    }

    It 'Renders categorized top-level help and full help --all cleanly' {
        $summary = Get-ClaudeFixUsageText
        $summary | Should -Match 'Setup & Profiles:'
        $summary | Should -Match 'Icons & System Tray:'
        $summary | Should -Match 'Backups:'
        $summary | Should -Match 'Claude Code CLI & OAuth Routing:'
        $summary | Should -Match 'WSL2 Sandbox, Diagnostics & Uninstall:'
        $summary | Should -Match 'oauth-router'
        $summary | Should -Match 'claude-fix <command> --help'
        $summary | Should -Match 'claude-fix help --all'

        $full = Get-ClaudeFixUsageText -All
        $full | Should -Match '--sandbox \[wsl2\|none\]'
        $full | Should -Match '--purge-sandbox'
        $full | Should -Match '--distro-name <Name>'
        $full | Should -Match '--keep-in-taskbar'
        $full | Should -Match '--cli-path <Path>'

        foreach ($cmd in @('help', '--help', '-h', '-?', '/?')) {
            $code = Invoke-ClaudeFixCli -SubCommand $cmd -RegistrySoftwareRoot $script:RegSoftwareRoot
            $code | Should -Be 0
        }

        (Invoke-ClaudeFixCli -SubCommand 'help' -SubArgs @('--all') -RegistrySoftwareRoot $script:RegSoftwareRoot) | Should -Be 0
        (Invoke-ClaudeFixCli -SubCommand '--help' -SubArgs @('--all') -RegistrySoftwareRoot $script:RegSoftwareRoot) | Should -Be 0
    }

    It 'Supports per-command --help, -h, /?, and help command lookup without side effects' {
        $catalog = Get-ClaudeFixHelpCatalog
        foreach ($cat in @($catalog.Categories)) {
            foreach ($cmd in @($cat.Commands)) {
                $name = [string]$cmd.Name
                $helpText = Get-ClaudeFixCommandHelpText -Command $name
                $helpText | Should -Match ('claude-fix ' + [regex]::Escape($name))
                $helpText | Should -Match 'Usage:'
                $helpText | Should -Match 'Examples:'

                (Invoke-ClaudeFixCli -SubCommand $name -SubArgs @('--help') -RegistrySoftwareRoot $script:RegSoftwareRoot) | Should -Be 0
                (Invoke-ClaudeFixCli -SubCommand $name -SubArgs @('-h') -RegistrySoftwareRoot $script:RegSoftwareRoot) | Should -Be 0
                (Invoke-ClaudeFixCli -SubCommand $name -SubArgs @('/?') -RegistrySoftwareRoot $script:RegSoftwareRoot) | Should -Be 0
                (Invoke-ClaudeFixCli -SubCommand 'help' -SubArgs @($name) -RegistrySoftwareRoot $script:RegSoftwareRoot) | Should -Be 0
            }
        }

        # Alias open -> launch
        $openHelp = Get-ClaudeFixCommandHelpText -Command 'open'
        $openHelp | Should -Match 'claude-fix launch'
        (Invoke-ClaudeFixCli -SubCommand 'open' -SubArgs @('--help') -RegistrySoftwareRoot $script:RegSoftwareRoot) | Should -Be 0
        (Invoke-ClaudeFixCli -SubCommand 'help' -SubArgs @('open') -RegistrySoftwareRoot $script:RegSoftwareRoot) | Should -Be 0

        # Incomplete value flag before --help still renders help (exit 0)
        (Invoke-ClaudeFixCli -SubCommand 'create' -SubArgs @('--color', '--help') -RegistrySoftwareRoot $script:RegSoftwareRoot) | Should -Be 0

        # claude-fix create -h MUST NOT create a profile named '-h' (slug 'h')
        $createHelpCode = Invoke-ClaudeFixCli -SubCommand 'create' -SubArgs @(
            '-h',
            '--install-root', $script:InstallRoot,
            '--profiles-root', $script:ProfilesRoot,
            '--start-menu-dir', $script:StartMenu,
            '--desktop-dir', $script:Desktop
        ) -RegistrySoftwareRoot $script:RegSoftwareRoot
        $createHelpCode | Should -Be 0

        $paths = Get-ClaudeFixPath -InstallRoot $script:InstallRoot -ProfilesRoot $script:ProfilesRoot
        $cfg = Get-ClaudeFixConfig -ConfigPath $paths.ConfigPath -ProfilesRoot $paths.ProfilesRoot
        @($cfg.profiles).Count | Should -Be 0
    }

    It 'Supports subcommand help and rejects unknown help topics with exit code 2' {
        $mountHelp = Get-ClaudeFixCommandHelpText -Command 'sandbox' -SubAction 'mount'
        $mountHelp | Should -Match 'claude-fix sandbox mount'
        $mountHelp | Should -Match '--mount-name <Name>'
        $mountHelp | Should -Match '--read-only'
        $mountHelp | Should -Not -Match '--distro-name'

        $initHelp = Get-ClaudeFixCommandHelpText -Command 'sandbox' -SubAction 'init'
        $initHelp | Should -Match '--distro-name <Name>'
        $initHelp | Should -Match '--base-distro <Name>'
        $initHelp | Should -Match '--skip-claude-install'
        $initHelp | Should -Not -Match '--read-only'

        $autostartHelp = Get-ClaudeFixCommandHelpText -Command 'tray' -SubAction 'autostart'
        $autostartHelp | Should -Match 'claude-fix tray autostart <on\|off>'

        $oauthOnHelp = Get-ClaudeFixCommandHelpText -Command 'oauth-router' -SubAction 'on'
        $oauthOnHelp | Should -Match '--open-default-apps'
        $oauthOnHelp | Should -Not -Match '--force-restore'

        (Invoke-ClaudeFixCli -SubCommand 'sandbox' -SubArgs @('init', '--help') -RegistrySoftwareRoot $script:RegSoftwareRoot) | Should -Be 0
        (Invoke-ClaudeFixCli -SubCommand 'sandbox' -SubArgs @('mount', '--help') -RegistrySoftwareRoot $script:RegSoftwareRoot) | Should -Be 0
        (Invoke-ClaudeFixCli -SubCommand 'help' -SubArgs @('sandbox', 'status') -RegistrySoftwareRoot $script:RegSoftwareRoot) | Should -Be 0
        (Invoke-ClaudeFixCli -SubCommand 'tray' -SubArgs @('autostart', '-h') -RegistrySoftwareRoot $script:RegSoftwareRoot) | Should -Be 0
        (Invoke-ClaudeFixCli -SubCommand 'help' -SubArgs @('oauth-router', 'on') -RegistrySoftwareRoot $script:RegSoftwareRoot) | Should -Be 0

        (Invoke-ClaudeFixCli -SubCommand 'help' -SubArgs @('bogus') -RegistrySoftwareRoot $script:RegSoftwareRoot) | Should -Be 2
        (Invoke-ClaudeFixCli -SubCommand 'help' -SubArgs @('sandbox', 'bogus') -RegistrySoftwareRoot $script:RegSoftwareRoot) | Should -Be 2
        (Invoke-ClaudeFixCli -SubCommand 'bogus' -SubArgs @('--help') -RegistrySoftwareRoot $script:RegSoftwareRoot) | Should -Be 2
        (Invoke-ClaudeFixCli -SubCommand 'help' -SubArgs @('--not-a-flag') -RegistrySoftwareRoot $script:RegSoftwareRoot) | Should -Be 2
    }

    It 'Shows full up-to-date options (including --sandbox) when required arguments are missing' {
        $createRes = Invoke-CliSubprocess -Arguments @('create')
        $createRes.Exited | Should -BeTrue
        $createRes.ExitCode | Should -Be 2
        $createRes.StdOut | Should -Match '--sandbox \[wsl2\|none\]'
        $createRes.StdOut | Should -Match '--icon <Path>'
        $createRes.StdOut | Should -Match '--label <Char>'
        $createRes.StdOut | Should -Match '--user-data-dir <Path>'
        $createRes.StdOut | Should -Match 'claude-fix create --help'

        $sandboxRes = Invoke-CliSubprocess -Arguments @('sandbox')
        $sandboxRes.Exited | Should -BeTrue
        $sandboxRes.ExitCode | Should -Be 2
        $sandboxRes.StdOut | Should -Match 'Subcommands:'
        $sandboxRes.StdOut | Should -Match '--distro-name <Name>'
        $sandboxRes.StdOut | Should -Match '--probe'
        $sandboxRes.StdOut | Should -Match '--read-only'

        $mountRes = Invoke-CliSubprocess -Arguments @('sandbox', 'mount')
        $mountRes.Exited | Should -BeTrue
        $mountRes.ExitCode | Should -Be 2
        $mountRes.StdOut | Should -Match 'claude-fix sandbox mount <HostFolderPath>'
        $mountRes.StdOut | Should -Match '--mount-name <Name>'
        $mountRes.StdOut | Should -Match '--read-only'

        $importDefRes = Invoke-CliSubprocess -Arguments @('import-default')
        $importDefRes.Exited | Should -BeTrue
        $importDefRes.ExitCode | Should -Be 2
        $importDefRes.StdOut | Should -Match '--icon <Path>'
        $importDefRes.StdOut | Should -Match '--label <Char>'
        $importDefRes.StdOut | Should -Match '--source-dir <Path>'

        $trayAutoRes = Invoke-CliSubprocess -Arguments @('tray', 'autostart')
        $trayAutoRes.Exited | Should -BeTrue
        $trayAutoRes.ExitCode | Should -Be 2
        $trayAutoRes.StdOut | Should -Match 'claude-fix tray autostart <on\|off>'
    }

    It 'Rejects unknown single-dash options and respects -- end-of-options delimiter' {
        { ConvertFrom-CliArgumentList -RawArgs @('-x') } | Should -Throw "*Unknown option: '-x'*"
        { ConvertFrom-CliArgumentList -RawArgs @('-foo') } | Should -Throw "*Unknown option: '-foo'*"

        $helpOpts = ConvertFrom-CliArgumentList -RawArgs @('--help')
        $helpOpts.ShowHelp | Should -BeTrue

        $delimOpts = ConvertFrom-CliArgumentList -RawArgs @('--', '-h', '--sandbox')
        $delimOpts.ShowHelp | Should -BeFalse
        $delimOpts.SandboxMode | Should -Be ''
        $delimOpts.Positional | Should -Be @('-h', '--sandbox')

        $findAfterDelim = Find-ClaudeFixHelpTarget -RawArgs @('--', '-h')
        $findAfterDelim.Requested | Should -BeFalse
    }

    It 'Documents every long option parsed by ConvertFrom-CliArgumentList in Get-ClaudeFixHelpCatalog' {
        $tokens = $null
        $parseErrors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($script:CliScript, [ref]$tokens, [ref]$parseErrors)
        $parseErrors.Count | Should -Be 0

        $parserFn = $ast.FindAll({
                param($node)
                $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and
                $node.Name -eq 'ConvertFrom-CliArgumentList'
            }, $true) | Select-Object -First 1
        $parserFn | Should -Not -BeNullOrEmpty

        $parsedFlags = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
        foreach ($m in [regex]::Matches($parserFn.Extent.Text, '--[a-z][a-z0-9-]+')) {
            $null = $parsedFlags.Add($m.Value)
        }
        $parsedFlags.Count | Should -BeGreaterThan 20

        $catalog = Get-ClaudeFixHelpCatalog
        $documentedFlags = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
        foreach ($gOpt in @($catalog.GlobalOptions)) {
            foreach ($f in @($gOpt.Flags)) {
                $null = $documentedFlags.Add([string]$f)
            }
        }
        foreach ($cat in @($catalog.Categories)) {
            foreach ($cmd in @($cat.Commands)) {
                foreach ($opt in @($cmd.Options)) {
                    foreach ($f in @($opt.Flags)) {
                        $null = $documentedFlags.Add([string]$f)
                    }
                }
            }
        }

        $missing = @($parsedFlags | Where-Object { -not $documentedFlags.Contains($_) } | Sort-Object)
        ($missing -join ', ') | Should -Be ''
    }
}
