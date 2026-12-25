# Copyright (c) 2026 Shazron Abdullah (shaztechio)
# SPDX-License-Identifier: MIT

BeforeAll {
    $script:RepoRoot = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..')).Path
    $script:CSharpRoot = Join-Path $script:RepoRoot 'src\CSharp'
    $script:CliScript = Join-Path $script:RepoRoot 'claude-fix.ps1'
    $script:UninstallScript = Join-Path $script:RepoRoot 'uninstall.ps1'

    Import-Module (Join-Path $script:RepoRoot 'src\PowerShell\Config.psm1') -Force
    Import-Module (Join-Path $script:RepoRoot 'src\PowerShell\Compiler.psm1') -Force
    Import-Module (Join-Path $script:RepoRoot 'src\PowerShell\Doctor.psm1') -Force
    Import-Module (Join-Path $script:RepoRoot 'src\PowerShell\Registry.psm1') -Force
    . $script:CliScript
}

Describe 'Registry backup, enable, disable, and uninstall.ps1 compatibility' {
    BeforeEach {
        $script:TestGuid = [guid]::NewGuid().ToString('N')
        $script:RegSubKey = 'Software\ClaudeFixPesterReg-' + $script:TestGuid
        $script:RegRoot = 'HKCU:\' + $script:RegSubKey
        $script:WorkRoot = Join-Path $TestDrive ('reg-' + $script:TestGuid)
        $script:InstallRoot = Join-Path $script:WorkRoot '.claude-fix'
        $script:ProfilesRoot = Join-Path $script:WorkRoot 'Claude-Profiles'
        New-Item -ItemType Directory -Path $script:InstallRoot, $script:ProfilesRoot -Force | Out-Null
    }

    AfterEach {
        if (Test-Path -LiteralPath $script:RegRoot) {
            Remove-Item -LiteralPath $script:RegRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It 'Snapshots pre-existing Classes\claude verbatim once and restores cleanly on disable' {
        $origCmdKey = Join-Path $script:RegRoot 'Classes\claude\shell\open\command'
        New-Item -Path $origCmdKey -Force | Out-Null
        Set-ItemProperty -LiteralPath (Join-Path $script:RegRoot 'Classes\claude') -Name '(Default)' -Value 'URL:Original Claude'
        Set-ItemProperty -LiteralPath (Join-Path $script:RegRoot 'Classes\claude') -Name 'URL Protocol' -Value ''
        Set-ItemProperty -LiteralPath $origCmdKey -Name '(Default)' -Value '"C:\Original\Claude.exe" "%1"'

        # Enable (skipping C# compile for fast registry test)
        $en = Enable-ClaudeFixOAuthRouter `
            -InstallRoot $script:InstallRoot `
            -ProfilesRoot $script:ProfilesRoot `
            -RegistrySoftwareRoot $script:RegRoot `
            -SkipCompile

        $en.Enabled | Should -BeTrue
        $en.BackupResult.Created | Should -BeTrue
        $en.ProtocolStatus.ProgIdRegistered | Should -BeTrue
        $en.ProtocolStatus.HkcuFallbackPointsToRouter | Should -BeTrue
        $en.ProtocolStatus.ProgIdCommand | Should -Match '-- "%1"$'
        $en.ProtocolStatus.ClassesClaudeCommand | Should -Match '-- "%1"$'

        # Second enable must NOT overwrite the existing backup snapshot
        $en2 = Enable-ClaudeFixOAuthRouter `
            -InstallRoot $script:InstallRoot `
            -ProfilesRoot $script:ProfilesRoot `
            -RegistrySoftwareRoot $script:RegRoot `
            -SkipCompile
        $en2.BackupResult.AlreadyExisted | Should -BeTrue

        # Disable restores original command and removes ProgID / Capabilities / RegisteredApplications
        $dis = Disable-ClaudeFixOAuthRouter `
            -InstallRoot $script:InstallRoot `
            -ProfilesRoot $script:ProfilesRoot `
            -RegistrySoftwareRoot $script:RegRoot

        $dis.Disabled | Should -BeTrue
        $dis.RestoreResult.SkippedCount | Should -Be 0
        (Get-ItemProperty -LiteralPath $origCmdKey).'(default)' | Should -Be '"C:\Original\Claude.exe" "%1"'
        Test-Path -LiteralPath (Join-Path $script:RegRoot 'Classes\ClaudeFix.Router') | Should -BeFalse
        Test-Path -LiteralPath (Join-Path $script:RegRoot 'ClaudeFix') | Should -BeFalse
        Test-Path -LiteralPath (Join-Path $script:InstallRoot 'registry-backup.json') | Should -BeFalse
    }

    It 'Removes Classes\claude cleanly on disable when it did not exist prior to enable' {
        $en = Enable-ClaudeFixOAuthRouter `
            -InstallRoot $script:InstallRoot `
            -ProfilesRoot $script:ProfilesRoot `
            -RegistrySoftwareRoot $script:RegRoot `
            -SkipCompile
        $en.ProtocolStatus.HkcuFallbackPointsToRouter | Should -BeTrue

        $dis = Disable-ClaudeFixOAuthRouter `
            -InstallRoot $script:InstallRoot `
            -ProfilesRoot $script:ProfilesRoot `
            -RegistrySoftwareRoot $script:RegRoot
        $dis.Disabled | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $script:RegRoot 'Classes\claude') | Should -BeFalse
        Test-Path -LiteralPath (Join-Path $script:RegRoot 'Classes\ClaudeFix.Router') | Should -BeFalse
    }

    It 'Preserves third-party Classes\claude handler unless -ForceRestore is passed' {
        $origCmdKey = Join-Path $script:RegRoot 'Classes\claude\shell\open\command'
        New-Item -Path $origCmdKey -Force | Out-Null
        Set-ItemProperty -LiteralPath $origCmdKey -Name '(Default)' -Value '"C:\Original\Claude.exe" "%1"'

        $null = Enable-ClaudeFixOAuthRouter `
            -InstallRoot $script:InstallRoot `
            -ProfilesRoot $script:ProfilesRoot `
            -RegistrySoftwareRoot $script:RegRoot `
            -SkipCompile

        # Third-party app overwrites Classes\claude\shell\open\command
        Set-ItemProperty -LiteralPath $origCmdKey -Name '(Default)' -Value '"C:\ThirdParty\Handler.exe" "%1"'

        $dis1 = Disable-ClaudeFixOAuthRouter `
            -InstallRoot $script:InstallRoot `
            -ProfilesRoot $script:ProfilesRoot `
            -RegistrySoftwareRoot $script:RegRoot
        $dis1.RestoreResult.SkippedCount | Should -BeGreaterThan 0
        (Get-ItemProperty -LiteralPath $origCmdKey).'(default)' | Should -Be '"C:\ThirdParty\Handler.exe" "%1"'
        # Backup preserved when restore skipped third-party handler
        Test-Path -LiteralPath (Join-Path $script:InstallRoot 'registry-backup.json') | Should -BeTrue

        # With -ForceRestore, original value is restored
        $dis2 = Disable-ClaudeFixOAuthRouter `
            -InstallRoot $script:InstallRoot `
            -ProfilesRoot $script:ProfilesRoot `
            -RegistrySoftwareRoot $script:RegRoot `
            -ForceRestore
        $dis2.RestoreResult.SkippedCount | Should -Be 0
        (Get-ItemProperty -LiteralPath $origCmdKey).'(default)' | Should -Be '"C:\Original\Claude.exe" "%1"'
    }

    It 'Writes registry-backup.json compatible with standalone uninstall.ps1' {
        $origCmdKey = Join-Path $script:RegRoot 'Classes\claude\shell\open\command'
        New-Item -Path $origCmdKey -Force | Out-Null
        Set-ItemProperty -LiteralPath $origCmdKey -Name '(Default)' -Value '"C:\PreExisting\Claude.exe" "%1"'

        $null = Enable-ClaudeFixOAuthRouter `
            -InstallRoot $script:InstallRoot `
            -ProfilesRoot $script:ProfilesRoot `
            -RegistrySoftwareRoot $script:RegRoot `
            -SkipCompile

        & $script:UninstallScript `
            -InstallRoot $script:InstallRoot `
            -ProfilesRoot $script:ProfilesRoot `
            -RegistrySoftwareRoot $script:RegRoot `
            -SkipShortcuts `
            -SkipUserPath

        (Get-ItemProperty -LiteralPath $origCmdKey).'(default)' | Should -Be '"C:\PreExisting\Claude.exe" "%1"'
        Test-Path -LiteralPath (Join-Path $script:RegRoot 'Classes\ClaudeFix.Router') | Should -BeFalse
    }

    It 'Compiles claude-router.exe, blocks unsafe URIs (SEC-W1), and auto-routes when 1 profile is running' {
        $onCode = Invoke-ClaudeFixCli `
            -SubCommand 'oauth-router' `
            -SubArgs @('on', '--install-root', $script:InstallRoot, '--profiles-root', $script:ProfilesRoot) `
            -RegistrySoftwareRoot $script:RegRoot
        $onCode | Should -Be 0

        $routerExe = Join-Path $script:InstallRoot 'claude-router.exe'
        Test-Path -LiteralPath $routerExe -PathType Leaf | Should -BeTrue

        # Reject unsafe / non-claude URIs and unexpected extra args (SEC-W1)
        $badProc = Start-Process -FilePath $routerExe -ArgumentList @('--install-root', $script:InstallRoot, '--silent', '--', 'https://evil.example/steal') -PassThru -Wait
        $badProc.ExitCode | Should -Be 2
        $badExtra = Start-Process -FilePath $routerExe -ArgumentList @('--install-root', $script:InstallRoot, '--silent', '--', 'claude://bad', '--gpu-launcher=calc') -PassThru -Wait
        $badExtra.ExitCode | Should -Be 2
        $badSpace = Start-Process -FilePath $routerExe -ArgumentList ('--install-root "{0}" --silent -- "claude://bad --gpu-launcher=calc"' -f $script:InstallRoot) -PassThru -Wait
        $badSpace.ExitCode | Should -Be 2

        # Compile mock Claude.exe
        $probeFile = Join-Path $script:WorkRoot 'router-probe.txt'
        $mockCs = Join-Path $script:WorkRoot 'MockClaude.cs'
        $mockExe = Join-Path $script:WorkRoot 'MockClaude.exe'
        @'
using System;
using System.IO;
class MockClaude {
    static int Main(string[] args) {
        string probe = Environment.GetEnvironmentVariable("CLAUDE_FIX_PROBE_FILE");
        if (!string.IsNullOrEmpty(probe)) {
            File.WriteAllLines(probe, new string[] {
                "ARGS=" + string.Join("|", args),
                "CLAUDE_CONFIG_DIR=" + (Environment.GetEnvironmentVariable("CLAUDE_CONFIG_DIR") ?? "")
            });
        }
        return 0;
    }
}
'@ | Set-Content -LiteralPath $mockCs -Encoding UTF8
        $null = Invoke-CscCompile -SourceFiles @($mockCs) -OutputPath $mockExe -Target exe

        # Configure 2 profiles: Work (locked/running) and Personal (stopped)
        $paths = Get-ClaudeFixPath -InstallRoot $script:InstallRoot -ProfilesRoot $script:ProfilesRoot
        $cfg = Get-ClaudeFixConfig -ConfigPath $paths.ConfigPath -ProfilesRoot $paths.ProfilesRoot
        $cfg.claudeExePath = $mockExe
        $workProf = Add-ClaudeFixProfile -Config $cfg -Name 'Work' -ClaudeConfigDir (Join-Path $script:WorkRoot 'cli-work') -InstallRoot $script:InstallRoot
        $persProf = Add-ClaudeFixProfile -Config $cfg -Name 'Personal' -InstallRoot $script:InstallRoot
        Save-ClaudeFixConfig -Config $cfg -ConfigPath $paths.ConfigPath

        New-Item -ItemType Directory -Path $workProf.userDataDir, $persProf.userDataDir -Force | Out-Null
        $workLock = Join-Path $workProf.userDataDir 'lockfile'
        Set-Content -LiteralPath $workLock -Value ''

        $fs = [System.IO.File]::Open($workLock, [System.IO.FileMode]::Open, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
        $env:CLAUDE_FIX_PROBE_FILE = $probeFile
        try {
            $routeProc = Start-Process -FilePath $routerExe -ArgumentList @('--install-root', $script:InstallRoot, '--silent', '--', 'claude://oauth/callback?code=ok123&state=s1') -PassThru -Wait
            $routeProc.ExitCode | Should -Be 0
        }
        finally {
            Remove-Item Env:CLAUDE_FIX_PROBE_FILE -ErrorAction SilentlyContinue
            $fs.Close()
        }

        Test-Path -LiteralPath $probeFile -PathType Leaf | Should -BeTrue
        $lines = Get-Content -LiteralPath $probeFile
        $lines[0] | Should -Be ('ARGS=--user-data-dir=' + $workProf.userDataDir + '|--|claude://oauth/callback?code=ok123&state=s1')
        $lines[1] | Should -Be ('CLAUDE_CONFIG_DIR=' + $workProf.claudeConfigDir)
        (Get-ClaudeFixState -StatePath $paths.StatePath).lastUsedProfile | Should -Be 'work'

        $offCode = Invoke-ClaudeFixCli `
            -SubCommand 'oauth-router' `
            -SubArgs @('off', '--install-root', $script:InstallRoot, '--profiles-root', $script:ProfilesRoot) `
            -RegistrySoftwareRoot $script:RegRoot
        $offCode | Should -Be 0
        Test-Path -LiteralPath $routerExe | Should -BeFalse
    }

    It 'Handles malformed backup value entries gracefully and respects third-party claude:// guard on values (SEC-16)' {
        $origCmdKey = Join-Path $script:RegRoot 'Classes\claude\shell\open\command'
        New-Item -Path $origCmdKey -Force | Out-Null
        Set-ItemProperty -LiteralPath $origCmdKey -Name '(Default)' -Value '"C:\ThirdParty\Handler.exe" "%1"'

        $backupPath = Join-Path $script:InstallRoot 'registry-backup.json'
        $badBackup = [ordered]@{
            schemaVersion = 1
            capturedAt    = (Get-Date).ToUniversalTime().ToString('o')
            keys          = @()
            values        = @(
                [ordered]@{
                    relativePath = 'Classes\claude\shell\open\command'
                    name         = ''
                    existed      = $true
                    kind         = 'String'
                    value        = '"C:\Original\Claude.exe" "%1"'
                },
                [ordered]@{
                    relativePath = 'RegisteredApplications'
                    name         = 'ClaudeFix'
                    existed      = $true
                    kind         = 'Binary'
                    value        = 'NOT-VALID-BASE64!!!'
                }
            )
        }
        ($badBackup | ConvertTo-Json -Depth 6) | Set-Content -LiteralPath $backupPath -Encoding UTF8

        $res = Restore-ClaudeFixRegistry `
            -BackupPath $backupPath `
            -RegistrySoftwareRoot $script:RegRoot `
            -RouterExePath (Join-Path $script:InstallRoot 'claude-router.exe') `
            -WarningAction SilentlyContinue

        $res.SkippedCount | Should -Be 2
        (Get-ItemProperty -LiteralPath $origCmdKey).'(default)' | Should -Be '"C:\ThirdParty\Handler.exe" "%1"'
    }
}
