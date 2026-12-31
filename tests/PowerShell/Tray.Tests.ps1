# Copyright (c) 2026 Shazron Abdullah (shaztechio)
# SPDX-License-Identifier: MIT

BeforeAll {
    $script:RepoRoot = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..')).Path
    $script:CSharpRoot = Join-Path $script:RepoRoot 'src\CSharp'
    $script:TrayModule = Join-Path $script:RepoRoot 'src\PowerShell\Tray.psm1'
    $script:CliScript = Join-Path $script:RepoRoot 'claude-fix.ps1'

    Import-Module $script:TrayModule -Force
    . $script:CliScript
}

Describe 'Unified claude-fix Tray Switcher (Tray.psm1)' {
    BeforeEach {
        $script:TestGuid = [guid]::NewGuid().ToString('N')
        $script:WorkRoot = Join-Path $TestDrive ('tray-' + $script:TestGuid)
        $script:InstallRoot = Join-Path $script:WorkRoot 'install'
        $script:ProfilesRoot = Join-Path $script:WorkRoot 'profiles'
        $script:RegSoftwareRoot = 'HKCU:\Software\ClaudeFixTrayTests_' + $script:TestGuid
        $script:RunRegPath = Join-Path $script:RegSoftwareRoot 'Microsoft\Windows\CurrentVersion\Run'
        New-Item -ItemType Directory -Path $script:InstallRoot, $script:ProfilesRoot -Force | Out-Null
    }

    AfterEach {
        try {
            $null = Stop-ClaudeFixTray -InstallRoot $script:InstallRoot -ProfilesRoot $script:ProfilesRoot -ErrorAction SilentlyContinue
        }
        catch {
            Write-Verbose $_.Exception.Message
        }
        if (Test-Path -LiteralPath $script:RegSoftwareRoot) {
            Remove-Item -LiteralPath $script:RegSoftwareRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It 'Compiles claude-tray.exe with embedded icon and reports tray status accurately' {
        $before = Get-ClaudeFixTrayStatus `
            -InstallRoot $script:InstallRoot `
            -ProfilesRoot $script:ProfilesRoot `
            -RunRegistryPath $script:RunRegPath

        $before.Running | Should -BeFalse
        $before.TrayBinaryExists | Should -BeFalse
        $before.AutostartEnabled | Should -BeFalse

        $built = New-ClaudeFixTrayBinary `
            -InstallRoot $script:InstallRoot `
            -ProfilesRoot $script:ProfilesRoot `
            -CSharpSourceRoot $script:CSharpRoot

        $built.Compiled | Should -BeTrue
        Test-Path -LiteralPath $built.TrayExePath -PathType Leaf | Should -BeTrue
        Test-Path -LiteralPath $built.TrayIconPath -PathType Leaf | Should -BeTrue

        $after = Get-ClaudeFixTrayStatus `
            -InstallRoot $script:InstallRoot `
            -ProfilesRoot $script:ProfilesRoot `
            -RunRegistryPath $script:RunRegPath

        $after.TrayBinaryExists | Should -BeTrue
        $after.Running | Should -BeFalse
    }

    It 'Skips recompile when claude-tray.exe is up to date and auto-rebuilds when stale' {
        $first = New-ClaudeFixTrayBinary `
            -InstallRoot $script:InstallRoot `
            -ProfilesRoot $script:ProfilesRoot `
            -CSharpSourceRoot $script:CSharpRoot
        $first.Compiled | Should -BeTrue

        $second = New-ClaudeFixTrayBinary `
            -InstallRoot $script:InstallRoot `
            -ProfilesRoot $script:ProfilesRoot `
            -CSharpSourceRoot $script:CSharpRoot
        $second.Compiled | Should -BeFalse

        # Backdate binary to simulate a pre-upgrade executable older than C# sources
        (Get-Item -LiteralPath $first.TrayExePath).LastWriteTimeUtc = [DateTime]::UtcNow.AddDays(-5)

        $rebuilt = New-ClaudeFixTrayBinary `
            -InstallRoot $script:InstallRoot `
            -ProfilesRoot $script:ProfilesRoot `
            -CSharpSourceRoot $script:CSharpRoot
        $rebuilt.Compiled | Should -BeTrue
    }

    It 'Enables and disables tray autostart cleanly via isolated registry key and CLI' {
        $enableCode = Invoke-ClaudeFixCli `
            -SubCommand 'tray' `
            -SubArgs @('autostart', 'on', '--install-root', $script:InstallRoot, '--profiles-root', $script:ProfilesRoot) `
            -RegistrySoftwareRoot $script:RegSoftwareRoot
        $enableCode | Should -Be 0

        $stOn = Get-ClaudeFixTrayStatus `
            -InstallRoot $script:InstallRoot `
            -ProfilesRoot $script:ProfilesRoot `
            -RunRegistryPath $script:RunRegPath
        $stOn.AutostartEnabled | Should -BeTrue
        $stOn.AutostartCommand | Should -Match 'claude-tray\.exe'
        $stOn.TrayBinaryExists | Should -BeTrue

        $disableCode = Invoke-ClaudeFixCli `
            -SubCommand 'tray' `
            -SubArgs @('autostart', 'off', '--install-root', $script:InstallRoot, '--profiles-root', $script:ProfilesRoot) `
            -RegistrySoftwareRoot $script:RegSoftwareRoot
        $disableCode | Should -Be 0

        $stOff = Get-ClaudeFixTrayStatus `
            -InstallRoot $script:InstallRoot `
            -ProfilesRoot $script:ProfilesRoot `
            -RunRegistryPath $script:RunRegPath
        $stOff.AutostartEnabled | Should -BeFalse
    }

    It 'Starts and cleanly stops claude-tray.exe via --stop signal' {
        $startRes = Start-ClaudeFixTray `
            -InstallRoot $script:InstallRoot `
            -ProfilesRoot $script:ProfilesRoot `
            -CSharpSourceRoot $script:CSharpRoot

        $startRes.Started | Should -BeTrue
        Start-Sleep -Milliseconds 700

        $runningSt = Get-ClaudeFixTrayStatus `
            -InstallRoot $script:InstallRoot `
            -ProfilesRoot $script:ProfilesRoot `
            -RunRegistryPath $script:RunRegPath
        $runningSt.Running | Should -BeTrue
        @($runningSt.ProcessIds).Count | Should -Be 1

        $stopRes = Stop-ClaudeFixTray `
            -InstallRoot $script:InstallRoot `
            -ProfilesRoot $script:ProfilesRoot
        $stopRes.Stopped | Should -BeTrue

        $stoppedSt = Get-ClaudeFixTrayStatus `
            -InstallRoot $script:InstallRoot `
            -ProfilesRoot $script:ProfilesRoot `
            -RunRegistryPath $script:RunRegPath
        $stoppedSt.Running | Should -BeFalse
    }

    It 'Handles InstallRoot paths containing spaces cleanly and rejects non-HKCU RunRegistryPath (SEC-11)' {
        $spacedInstall = Join-Path $script:WorkRoot 'Install Root With Spaces'
        New-Item -ItemType Directory -Path $spacedInstall -Force | Out-Null

        { Set-ClaudeFixTrayAutostart -Enable $true -InstallRoot $spacedInstall -ProfilesRoot $script:ProfilesRoot -RunRegistryPath 'HKLM:\Software\Microsoft\Windows\CurrentVersion\Run' -CSharpSourceRoot $script:CSharpRoot } | Should -Throw "*HKCU:\*"

        try {
            $startRes = Start-ClaudeFixTray `
                -InstallRoot $spacedInstall `
                -ProfilesRoot $script:ProfilesRoot `
                -CSharpSourceRoot $script:CSharpRoot
            $startRes.Started | Should -BeTrue
            Start-Sleep -Milliseconds 700

            $st = Get-ClaudeFixTrayStatus -InstallRoot $spacedInstall -ProfilesRoot $script:ProfilesRoot -RunRegistryPath $script:RunRegPath
            $st.Running | Should -BeTrue

            $stopRes = Stop-ClaudeFixTray -InstallRoot $spacedInstall -ProfilesRoot $script:ProfilesRoot
            $stopRes.Stopped | Should -BeTrue

            $stAfter = Get-ClaudeFixTrayStatus -InstallRoot $spacedInstall -ProfilesRoot $script:ProfilesRoot -RunRegistryPath $script:RunRegPath
            $stAfter.Running | Should -BeFalse
        }
        finally {
            $null = Stop-ClaudeFixTray -InstallRoot $spacedInstall -ProfilesRoot $script:ProfilesRoot -ErrorAction SilentlyContinue
        }
    }
}
