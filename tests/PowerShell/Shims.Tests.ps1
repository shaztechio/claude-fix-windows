# Copyright (c) 2026 Shazron Abdullah (shaztechio)
# SPDX-License-Identifier: MIT

BeforeAll {
    $script:RepoRoot = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..')).Path
    $script:CliScript = Join-Path $script:RepoRoot 'claude-fix.ps1'

    Import-Module (Join-Path $script:RepoRoot 'src\PowerShell\Config.psm1') -Force
    Import-Module (Join-Path $script:RepoRoot 'src\PowerShell\Compiler.psm1') -Force
    Import-Module (Join-Path $script:RepoRoot 'src\PowerShell\Shims.psm1') -Force
    . $script:CliScript
}

Describe 'Shims security guards (SEC-W3)' {
    It 'Rejects invalid profile slugs and unsafe/relative paths' {
        $binDir = Join-Path $TestDrive ('shim-sec-' + [guid]::NewGuid().ToString('N'))

        { New-ProfileCliShim -Slug 'Work' -ClaudeConfigDir 'C:\Cfg' -BinDir $binDir -CliPath 'C:\Cli\claude.exe' } | Should -Throw
        { New-ProfileCliShim -Slug 'a&calc' -ClaudeConfigDir 'C:\Cfg' -BinDir $binDir -CliPath 'C:\Cli\claude.exe' } | Should -Throw
        { New-ProfileCliShim -Slug 'work' -ClaudeConfigDir 'relative\cfg' -BinDir $binDir -CliPath 'C:\Cli\claude.exe' } | Should -Throw
        { New-ProfileCliShim -Slug 'work' -ClaudeConfigDir 'C:\Cfg" & calc' -BinDir $binDir -CliPath 'C:\Cli\claude.exe' } | Should -Throw
        { New-ProfileCliShim -Slug 'work' -ClaudeConfigDir ("C:\Cfg`ncalc") -BinDir $binDir -CliPath 'C:\Cli\claude.exe' } | Should -Throw
        { New-ProfileCliShim -Slug 'work' -ClaudeConfigDir 'C:\Cfg' -BinDir $binDir -CliPath 'claude.exe' } | Should -Throw
        { New-ProfileCliShim -Slug 'work' -ClaudeConfigDir 'C:\' -BinDir $binDir -CliPath 'C:\Cli\claude.exe' } | Should -Throw
        { New-ProfileCliShim -Slug 'work' -ClaudeConfigDir 'C:\Cfg' -BinDir $binDir -CliPath 'C:\Cli%TEMP%\claude.cmd' } | Should -Throw
        { New-ProfileCliShim -Slug 'work' -ClaudeConfigDir 'C:\Cfg' -BinDir $binDir -CliPath 'C:\Cli^bad\claude.cmd' } | Should -Throw
        { New-ProfileCliShim -Slug 'fix' -ClaudeConfigDir 'C:\Cfg' -BinDir $binDir -CliPath 'C:\Cli\claude.exe' } | Should -Throw
        { New-ProfileCliShim -Slug 'router' -ClaudeConfigDir 'C:\Cfg' -BinDir $binDir -CliPath 'C:\Cli\claude.exe' } | Should -Throw
    }

    It 'Uses full System32 powershell.exe path and DisableDelayedExpansion in main shim and setup.cmd (SEC-09)' {
        $binDir = Join-Path $TestDrive ('shim-main-' + [guid]::NewGuid().ToString('N'))
        $mainRes = New-ClaudeFixMainShim -EntryPointScriptPath $script:CliScript -BinDir $binDir
        $mainCmd = Get-Content -LiteralPath $mainRes.CmdShimPath -Raw
        $mainCmd | Should -Match 'setlocal DisableDelayedExpansion'
        $mainCmd | Should -Match '%SystemRoot%\\System32\\WindowsPowerShell\\v1\.0\\powershell\.exe'

        $setupCmd = Get-Content -LiteralPath (Join-Path $script:RepoRoot 'setup.cmd') -Raw
        $setupCmd | Should -Match 'setlocal DisableDelayedExpansion'
        $setupCmd | Should -Match '%SystemRoot%\\System32\\WindowsPowerShell\\v1\.0\\powershell\.exe'
    }
}

Describe 'New-ProfileCliShim, Set-ClaudeFixProfilePairing, and live shim execution' {
    BeforeEach {
        $script:WorkRoot = Join-Path $TestDrive ('shims-' + [guid]::NewGuid().ToString('N'))
        $script:InstallRoot = Join-Path $script:WorkRoot '.claude-fix'
        $script:ProfilesRoot = Join-Path $script:WorkRoot 'Claude-Profiles'
        $script:BinDir = Join-Path $script:InstallRoot 'bin'
        New-Item -ItemType Directory -Path $script:InstallRoot, $script:ProfilesRoot, $script:BinDir -Force | Out-Null

        # Compile a tiny mock Claude Code CLI executable that prints CLAUDE_CONFIG_DIR + args and exits 0
        $mockCs = Join-Path $script:WorkRoot 'MockClaudeCli.cs'
        $script:MockCliExe = Join-Path $script:WorkRoot 'MockClaudeCli.exe'
        @'
using System;
class MockClaudeCli {
    static int Main(string[] args) {
        Console.WriteLine("CFG=" + (Environment.GetEnvironmentVariable("CLAUDE_CONFIG_DIR") ?? ""));
        Console.WriteLine("ARGS=" + string.Join("|", args));
        return args.Length == 1 && args[0] == "--fail" ? 7 : 0;
    }
}
'@ | Set-Content -LiteralPath $mockCs -Encoding UTF8
        $null = Invoke-CscCompile -SourceFiles @($mockCs) -OutputPath $script:MockCliExe -Target exe
    }

    It 'Generates .cmd and .ps1 shims that set CLAUDE_CONFIG_DIR, pass args, preserve caller env, and propagate exit codes' {
        $cfgDir = Join-Path $script:WorkRoot "O'Brien & Co %TEAM% !PATH! Work"
        New-Item -ItemType Directory -Path $cfgDir -Force | Out-Null

        $res = New-ProfileCliShim `
            -Slug 'work' `
            -ClaudeConfigDir $cfgDir `
            -BinDir $script:BinDir `
            -CliPath $script:MockCliExe

        $res.Created | Should -BeTrue
        Test-Path -LiteralPath $res.CmdShimPath -PathType Leaf | Should -BeTrue
        Test-Path -LiteralPath $res.PsShimPath -PathType Leaf | Should -BeTrue

        # Execute .cmd shim via cmd.exe WITH DelayedExpansion enabled (/V:ON) to verify SEC-09
        $cmdOut = & cmd.exe /V:ON /c "`"$($res.CmdShimPath)`" alpha beta"
        $LASTEXITCODE | Should -Be 0
        $cmdOut[0] | Should -Be ('CFG=' + $cfgDir)
        $cmdOut[1] | Should -Be 'ARGS=alpha|beta'

        # Verify non-zero exit code propagation from .cmd shim
        $null = & cmd.exe /c "`"$($res.CmdShimPath)`" --fail"
        $LASTEXITCODE | Should -Be 7

        # Execute .ps1 shim in a child powershell/pwsh process and verify CLAUDE_CONFIG_DIR stays scoped
        $prevVal = $env:CLAUDE_CONFIG_DIR
        $env:CLAUDE_CONFIG_DIR = 'C:\OriginalCallerConfig'
        try {
            $psOut = & $res.PsShimPath 'gamma' 'delta'
            $LASTEXITCODE | Should -Be 0
            $psOut[0] | Should -Be ('CFG=' + $cfgDir)
            $psOut[1] | Should -Be 'ARGS=gamma|delta'
            $env:CLAUDE_CONFIG_DIR | Should -Be 'C:\OriginalCallerConfig'
        }
        finally {
            if ($null -eq $prevVal) { Remove-Item Env:CLAUDE_CONFIG_DIR -ErrorAction SilentlyContinue } else { $env:CLAUDE_CONFIG_DIR = $prevVal }
        }
    }

    It 'Pairs and unpairs a profile via claude-fix config-dir CLI' {
        $paths = Get-ClaudeFixPath -InstallRoot $script:InstallRoot -ProfilesRoot $script:ProfilesRoot
        $cfg = Get-ClaudeFixConfig -ConfigPath $paths.ConfigPath -ProfilesRoot $paths.ProfilesRoot
        $null = Add-ClaudeFixProfile -Config $cfg -Name 'Work' -InstallRoot $script:InstallRoot
        Save-ClaudeFixConfig -Config $cfg -ConfigPath $paths.ConfigPath

        $pairDir = Join-Path $script:WorkRoot 'paired-work'
        $pairExit = Invoke-ClaudeFixCli -SubCommand 'config-dir' -SubArgs @(
            'Work', $pairDir,
            '--cli-path', $script:MockCliExe,
            '--install-root', $script:InstallRoot,
            '--profiles-root', $script:ProfilesRoot
        )
        $pairExit | Should -Be 0

        $reloaded = Get-ClaudeFixConfig -ConfigPath $paths.ConfigPath -ProfilesRoot $paths.ProfilesRoot
        (Get-ClaudeFixProfile -Config $reloaded -NameOrSlug 'work').claudeConfigDir | Should -Be $pairDir
        Test-Path -LiteralPath (Join-Path $script:BinDir 'claude-work.cmd') -PathType Leaf | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $script:BinDir 'claude-work.ps1') -PathType Leaf | Should -BeTrue

        # Unpair using 'default'
        $unpairExit = Invoke-ClaudeFixCli -SubCommand 'config-dir' -SubArgs @(
            'Work', 'default',
            '--install-root', $script:InstallRoot,
            '--profiles-root', $script:ProfilesRoot
        )
        $unpairExit | Should -Be 0

        $reloaded2 = Get-ClaudeFixConfig -ConfigPath $paths.ConfigPath -ProfilesRoot $paths.ProfilesRoot
        (Get-ClaudeFixProfile -Config $reloaded2 -NameOrSlug 'work').claudeConfigDir | Should -BeNullOrEmpty
        Test-Path -LiteralPath (Join-Path $script:BinDir 'claude-work.cmd') | Should -BeFalse
        Test-Path -LiteralPath (Join-Path $script:BinDir 'claude-work.ps1') | Should -BeFalse
    }
}
