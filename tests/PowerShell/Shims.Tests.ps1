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

    It 'Pairs WSL2 profiles with WSL2-native shims by default and supports --host opt-out' {
        $paths = Get-ClaudeFixPath -InstallRoot $script:InstallRoot -ProfilesRoot $script:ProfilesRoot
        $cfg = Get-ClaudeFixConfig -ConfigPath $paths.ConfigPath -ProfilesRoot $paths.ProfilesRoot
        $null = Add-ClaudeFixProfile -Config $cfg -Name 'WorkWsl' -SandboxMode 'wsl2' -InstallRoot $script:InstallRoot
        Save-ClaudeFixConfig -Config $cfg -ConfigPath $paths.ConfigPath

        # Auto-pair WSL2 profile (1 positional arg) -> compiles claude-wsl-cli.exe and creates WSL2 shims
        $wslExit = Invoke-ClaudeFixCli -SubCommand 'config-dir' -SubArgs @(
            'WorkWsl',
            '--install-root', $script:InstallRoot,
            '--profiles-root', $script:ProfilesRoot
        )
        $wslExit | Should -Be 0

        $reloaded = Get-ClaudeFixConfig -ConfigPath $paths.ConfigPath -ProfilesRoot $paths.ProfilesRoot
        $pWsl = Get-ClaudeFixProfile -Config $reloaded -NameOrSlug 'workwsl'
        $pWsl.claudeShimMode | Should -Be 'wsl2'
        $pWsl.wslClaudeConfigDir | Should -Be '/home/claude/.claude-profiles/workwsl/claude-config'
        $pWsl.claudeConfigDir | Should -BeNullOrEmpty
        Test-Path -LiteralPath $paths.WslCliExePath -PathType Leaf | Should -BeTrue
        $cmdText = Get-Content -LiteralPath (Join-Path $script:BinDir 'claude-workwsl.cmd') -Raw
        $cmdText | Should -Match 'claude-wsl-cli\.exe'
        $cmdText | Should -Match '--profile workwsl'

        # Explicit --host opt-out switches to host CLI shim
        $hostDir = Join-Path $script:WorkRoot 'host-opt-out'
        $hostExit = Invoke-ClaudeFixCli -SubCommand 'config-dir' -SubArgs @(
            'WorkWsl', $hostDir, '--host',
            '--cli-path', $script:MockCliExe,
            '--install-root', $script:InstallRoot,
            '--profiles-root', $script:ProfilesRoot
        )
        $hostExit | Should -Be 0

        $reloadedHost = Get-ClaudeFixConfig -ConfigPath $paths.ConfigPath -ProfilesRoot $paths.ProfilesRoot
        $pHost = Get-ClaudeFixProfile -Config $reloadedHost -NameOrSlug 'workwsl'
        $pHost.claudeShimMode | Should -Be 'host'
        $pHost.claudeConfigDir | Should -Be $hostDir
        $pHost.wslClaudeConfigDir | Should -BeNullOrEmpty

        # Unpair clears both fields and removes shims
        $clearExit = Invoke-ClaudeFixCli -SubCommand 'config-dir' -SubArgs @(
            'WorkWsl', 'default',
            '--install-root', $script:InstallRoot,
            '--profiles-root', $script:ProfilesRoot
        )
        $clearExit | Should -Be 0
        Test-Path -LiteralPath (Join-Path $script:BinDir 'claude-workwsl.cmd') | Should -BeFalse
    }
}

Describe 'WinGet CLI wrapper (claude-fix.exe), User PATH initialization, and WinGet manifest generator' {
    BeforeEach {
        $script:WgGuid = [guid]::NewGuid().ToString('N')
        $script:WgWork = Join-Path $TestDrive ('winget-' + $script:WgGuid)
        $script:WgEnvSubKey = 'Software\ClaudeFixPesterWgEnv-' + $script:WgGuid
        $script:WgEnvPsPath = 'HKCU:\' + $script:WgEnvSubKey
        New-Item -ItemType Directory -Path $script:WgWork -Force | Out-Null
    }

    AfterEach {
        if (Test-Path -LiteralPath $script:WgEnvPsPath) {
            Remove-Item -LiteralPath $script:WgEnvPsPath -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It 'Initializes User PATH cleanly in an isolated HKCU subkey and skips non-default dirs on real Environment' {
        $nonDefaultBin = Join-Path $script:WgWork 'bin'
        $skipRes = Initialize-ClaudeFixUserPath -BinDir $nonDefaultBin
        $skipRes.Skipped | Should -BeTrue
        $skipRes.Changed | Should -BeFalse

        $key = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey($script:WgEnvSubKey)
        try {
            $key.SetValue('Path', 'C:\Tools;%LOCALAPPDATA%\Programs', [Microsoft.Win32.RegistryValueKind]::ExpandString)
        }
        finally {
            $key.Dispose()
        }

        $defaultBin = Join-Path $env:USERPROFILE '.claude-fix\bin'
        $res1 = Initialize-ClaudeFixUserPath -BinDir $defaultBin -EnvironmentSubKey $script:WgEnvSubKey
        $res1.Skipped | Should -BeFalse
        $res1.Changed | Should -BeTrue
        $res1.ValueKind | Should -Be 'ExpandString'

        # Idempotent second call does not duplicate
        $res2 = Initialize-ClaudeFixUserPath -BinDir $defaultBin -EnvironmentSubKey $script:WgEnvSubKey
        $res2.Changed | Should -BeFalse

        $check = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey($script:WgEnvSubKey, $false)
        try {
            $check.GetValueKind('Path') | Should -Be ([Microsoft.Win32.RegistryValueKind]::ExpandString)
            $rawVal = $check.GetValue('Path', '', [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
            $rawVal | Should -Be 'C:\Tools;%LOCALAPPDATA%\Programs;%USERPROFILE%\.claude-fix\bin'
        }
        finally {
            $check.Dispose()
        }
    }

    It 'Compiles claude-fix.exe CLI wrapper, forwards arguments, and propagates exit codes' {
        $stageDir = Join-Path $script:WgWork 'pkg'
        New-Item -ItemType Directory -Path $stageDir -Force | Out-Null
        Copy-Item -LiteralPath (Join-Path $script:RepoRoot 'claude-fix.ps1') -Destination (Join-Path $stageDir 'claude-fix.ps1') -Force
        Copy-Item -LiteralPath (Join-Path $script:RepoRoot 'src') -Destination (Join-Path $stageDir 'src') -Recurse -Force

        $sharedCs = @(Get-ChildItem -LiteralPath (Join-Path $script:RepoRoot 'src\CSharp\Shared') -Filter '*.cs' -File | Select-Object -ExpandProperty FullName)
        $cliCs = Join-Path $script:RepoRoot 'src\CSharp\Cli\Program.cs'
        $cliExe = Join-Path $stageDir 'claude-fix.exe'

        $null = Invoke-CscCompile `
            -SourceFiles (@($sharedCs) + @($cliCs)) `
            -OutputPath $cliExe `
            -Target 'exe' `
            -References @('System.Runtime.Serialization.dll', 'System.Xml.dll') `
            -Optimize

        Test-Path -LiteralPath $cliExe -PathType Leaf | Should -BeTrue

        $verOut = & $cliExe --version
        $LASTEXITCODE | Should -Be 0
        ($verOut -join "`n") | Should -Match 'claude-fix-windows 2\.1\.0'

        $null = & $cliExe not-a-real-cmd
        $LASTEXITCODE | Should -Be 2
    }

    It 'Generates valid 3-file WinGet 1.28.0 manifests via scripts/New-WingetManifest.ps1' {
        $manifestScript = Join-Path $script:RepoRoot 'scripts\New-WingetManifest.ps1'
        . $manifestScript

        $fakeSha = 'a' * 64
        $outDir = Join-Path $script:WgWork 'winget-out'
        $res = New-ClaudeFixWingetManifest `
            -Version 'v1.0.1' `
            -InstallerSha256 $fakeSha `
            -OutputDir $outDir `
            -ReleaseDate '2026-12-26'

        $res.Created | Should -BeTrue
        $res.PackageVersion | Should -Be '1.0.1'
        @($res.Files).Count | Should -Be 3

        $versionYaml = Get-Content -LiteralPath (Join-Path $res.ManifestDir 'shaztechio.ClaudeFix.yaml') -Raw
        $versionYaml | Should -Match 'winget-manifest\.version\.1\.28\.0\.schema\.json'
        $versionYaml | Should -Match 'ManifestVersion: 1\.28\.0'

        $installerYaml = Get-Content -LiteralPath (Join-Path $res.ManifestDir 'shaztechio.ClaudeFix.installer.yaml') -Raw
        $installerYaml | Should -Match 'winget-manifest\.installer\.1\.28\.0\.schema\.json'
        $installerYaml | Should -Match 'ManifestVersion: 1\.28\.0'
        $installerYaml | Should -Match 'InstallerType: zip'
        $installerYaml | Should -Match 'NestedInstallerType: portable'
        $installerYaml | Should -Match 'RelativeFilePath: claude-fix\.exe'
        $installerYaml | Should -Match 'PortableCommandAlias: claude-fix'
        $installerYaml | Should -Match 'ArchiveBinariesDependOnPath: true'
        $installerYaml | Should -Match 'Architecture: neutral'
        $installerYaml | Should -Match ('InstallerSha256: ' + ('A' * 64))

        $localeYaml = Get-Content -LiteralPath (Join-Path $res.ManifestDir 'shaztechio.ClaudeFix.locale.en-US.yaml') -Raw
        $localeYaml | Should -Match 'winget-manifest\.defaultLocale\.1\.28\.0\.schema\.json'
        $localeYaml | Should -Match 'ManifestVersion: 1\.28\.0'

        { New-ClaudeFixWingetManifest -Version 'bad-ver' -InstallerSha256 $fakeSha -OutputDir $outDir } | Should -Throw '*Invalid semantic version*'
        { New-ClaudeFixWingetManifest -Version '1.0.1' -InstallerSha256 'short' -OutputDir $outDir } | Should -Throw '*Invalid SHA256*'
    }
}
