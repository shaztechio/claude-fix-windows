# Copyright (c) 2026 Shazron Abdullah (shaztechio)
# SPDX-License-Identifier: MIT

BeforeAll {
    $script:ConfigModule = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\src\PowerShell\Config.psm1')).Path
    $script:DoctorModule = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\src\PowerShell\Doctor.psm1')).Path
    $script:CliScript = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\claude-fix.ps1')).Path
    Import-Module $script:ConfigModule -Force
    Import-Module $script:DoctorModule -Force
    . $script:CliScript
}

Describe 'Test-BinDirOnUserPath' {
    It 'Matches both unexpanded %USERPROFILE% entries and expanded paths' {
        $binDir = Join-Path $env:USERPROFILE '.claude-fix\bin'
        Test-BinDirOnUserPath -BinDir $binDir -UserPathValue 'C:\Tools;%USERPROFILE%\.claude-fix\bin;C:\Other' | Should -BeTrue
        Test-BinDirOnUserPath -BinDir $binDir -UserPathValue ('C:\Tools;' + $binDir + '\') | Should -BeTrue
        Test-BinDirOnUserPath -BinDir $binDir -UserPathValue 'C:\Tools;C:\Other' | Should -BeFalse
    }
}

Describe 'Get-ClaudeProtocolStatus and Invoke-ClaudeFixDoctor' {
    BeforeEach {
        $script:TestGuid = [guid]::NewGuid().ToString('N')
        $script:RegRootSubKey = 'Software\ClaudeFixPesterTest-' + $script:TestGuid
        $script:RegSoftwareRoot = 'HKCU:\' + $script:RegRootSubKey
        $script:WorkRoot = Join-Path $TestDrive ('doc-' + $script:TestGuid)
        $script:InstallRoot = Join-Path $script:WorkRoot '.claude-fix'
        $script:ProfilesRoot = Join-Path $script:WorkRoot 'Claude-Profiles'
        New-Item -ItemType Directory -Path $script:InstallRoot, $script:ProfilesRoot -Force | Out-Null
    }

    AfterEach {
        if (Test-Path -LiteralPath $script:RegSoftwareRoot) {
            Remove-Item -LiteralPath $script:RegSoftwareRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It 'Detects UserChoice conflict when router is registered but UserChoice points elsewhere' {
        $routerExe = Join-Path $script:InstallRoot 'claude-router.exe'
        $progIdCmdKey = Join-Path $script:RegSoftwareRoot 'Classes\ClaudeFix.Router\shell\open\command'
        $regAppKey = Join-Path $script:RegSoftwareRoot 'RegisteredApplications'
        $ucKey = Join-Path $script:RegSoftwareRoot 'Microsoft\Windows\Shell\Associations\UrlAssociations\claude\UserChoice'

        New-Item -Path $progIdCmdKey -Force | Out-Null
        Set-ItemProperty -LiteralPath $progIdCmdKey -Name '(Default)' -Value ('"{0}" "%1"' -f $routerExe)
        New-Item -Path $regAppKey -Force | Out-Null
        Set-ItemProperty -LiteralPath $regAppKey -Name 'ClaudeFix' -Value 'Software\ClaudeFix\Capabilities'
        New-Item -Path $ucKey -Force | Out-Null
        Set-ItemProperty -LiteralPath $ucKey -Name 'ProgId' -Value 'AppXOtherHandler'

        $proto = Get-ClaudeProtocolStatus -RegistrySoftwareRoot $script:RegSoftwareRoot -RouterExePath $routerExe
        $proto.ProgIdRegistered | Should -BeTrue
        $proto.UserChoiceLockedToOther | Should -BeTrue
        $proto.ActiveUserChoice | Should -Be 'AppXOtherHandler'

        $fakeDiscovery = [pscustomobject]@{
            Selected       = [pscustomobject]@{ Kind = 'MsixAlias'; Path = 'C:\WinApps\claude-desktop.exe'; Version = '19.56994.1.0' }
            ManualOverride = [pscustomobject]@{ RequestedPath = ''; Valid = $false; Error = $null }
        }
        $fakeCsc = [pscustomobject]@{ Found = $true; Path = 'C:\Windows\csc.exe'; Architecture = 'x64'; FileVersion = '4.8' }
        $fakeCli = [pscustomobject]@{ Found = $true; Path = 'C:\WinGet\claude.exe'; ShadowedByWindowsApps = $false; ShadowingPath = $null }

        $report = Invoke-ClaudeFixDoctor `
            -InstallRoot $script:InstallRoot `
            -ProfilesRoot $script:ProfilesRoot `
            -RegistrySoftwareRoot $script:RegSoftwareRoot `
            -DiscoveryInfo $fakeDiscovery `
            -CscInfo $fakeCsc `
            -ClaudeCodeInfo $fakeCli `
            -UserPathValue (Join-Path $script:InstallRoot 'bin') `
            -UserProfile $script:WorkRoot

        $report.Summary.Healthy | Should -BeTrue
        $report.Summary.Failed | Should -Be 0
        $protoCheck = $report.Checks | Where-Object { $_.Name -eq 'claude:// Protocol' }
        $protoCheck.Status | Should -Be 'Warn'
    }

    It 'Reports unhealthy when Claude Desktop or csc.exe is missing' {
        $fakeDiscovery = [pscustomobject]@{
            Selected       = $null
            ManualOverride = [pscustomobject]@{ RequestedPath = ''; Valid = $false; Error = $null }
        }
        $fakeCsc = [pscustomobject]@{ Found = $false; Path = 'C:\Windows\csc.exe'; Architecture = $null; FileVersion = $null }
        $fakeCli = [pscustomobject]@{ Found = $false; Path = $null; ShadowedByWindowsApps = $false; ShadowingPath = $null }

        $report = Invoke-ClaudeFixDoctor `
            -InstallRoot $script:InstallRoot `
            -ProfilesRoot $script:ProfilesRoot `
            -RegistrySoftwareRoot $script:RegSoftwareRoot `
            -DiscoveryInfo $fakeDiscovery `
            -CscInfo $fakeCsc `
            -ClaudeCodeInfo $fakeCli `
            -UserPathValue '' `
            -UserProfile $script:WorkRoot

        $report.Summary.Healthy | Should -BeFalse
        $report.Summary.Failed | Should -Be 2

        $text = Format-ClaudeFixDoctorReport -Report $report
        $text | Should -Match '\[FAIL\] Claude Desktop'
        $text | Should -Match '\[FAIL\] C# Compiler'
    }

    It 'Executes claude-fix.ps1 list, status, help, version, and planned-command stubs' {
        $paths = Get-ClaudeFixPath -InstallRoot $script:InstallRoot -ProfilesRoot $script:ProfilesRoot
        $cfg = Get-ClaudeFixConfig -ConfigPath $paths.ConfigPath -ProfilesRoot $paths.ProfilesRoot
        $null = Add-ClaudeFixProfile -Config $cfg -Name 'Work' -InstallRoot $script:InstallRoot
        Save-ClaudeFixConfig -Config $cfg -ConfigPath $paths.ConfigPath

        $helpCode = Invoke-ClaudeFixCli -SubCommand 'help' -RegistrySoftwareRoot $script:RegSoftwareRoot
        $helpCode | Should -Be 0

        $verCode = Invoke-ClaudeFixCli -SubCommand '--version' -RegistrySoftwareRoot $script:RegSoftwareRoot
        $verCode | Should -Be 0

        $listOutput = Invoke-ClaudeFixCli -SubCommand 'list' -SubArgs @('--json', '--install-root', $script:InstallRoot, '--profiles-root', $script:ProfilesRoot) -RegistrySoftwareRoot $script:RegSoftwareRoot
        $listExit = $listOutput[-1]
        $listExit | Should -Be 0
        $listJson = ($listOutput[0..($listOutput.Count - 2)] -join "`n") | ConvertFrom-Json
        @($listJson.profiles).Count | Should -Be 1
        $listJson.profiles[0].Slug | Should -Be 'work'

        $unknownCode = Invoke-ClaudeFixCli -SubCommand 'not-a-real-cmd' -RegistrySoftwareRoot $script:RegSoftwareRoot
        $unknownCode | Should -Be 2
    }

    It 'Executes claude-fix.ps1 directly with zero-argument commands under strict mode' {
        $pwshExe = (Get-Process -Id $PID).Path
        & $pwshExe -NoProfile -NonInteractive -File $script:CliScript list
        $LASTEXITCODE | Should -Be 0

        & $pwshExe -NoProfile -NonInteractive -File $script:CliScript status
        $LASTEXITCODE | Should -Be 0
    }

    It 'Warns when InstallRoot is outside USERPROFILE (SEC-13)' {
        $fakeHome = Join-Path $TestDrive ('doc-home-' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $fakeHome -Force | Out-Null

        $fakeDiscovery = [pscustomobject]@{
            Selected       = [pscustomobject]@{ Kind = 'MsixAlias'; Path = 'C:\WinApps\claude-desktop.exe'; Version = '19.56994.1.0' }
            ManualOverride = [pscustomobject]@{ RequestedPath = ''; Valid = $false; Error = $null }
        }
        $fakeCsc = [pscustomobject]@{ Found = $true; Path = 'C:\Windows\csc.exe'; Architecture = 'x64'; FileVersion = '4.8' }
        $fakeCli = [pscustomobject]@{ Found = $true; Path = 'C:\WinGet\claude.exe'; ShadowedByWindowsApps = $false; ShadowingPath = $null }

        $report = Invoke-ClaudeFixDoctor `
            -InstallRoot $script:InstallRoot `
            -ProfilesRoot $script:ProfilesRoot `
            -RegistrySoftwareRoot $script:RegSoftwareRoot `
            -DiscoveryInfo $fakeDiscovery `
            -CscInfo $fakeCsc `
            -ClaudeCodeInfo $fakeCli `
            -UserPathValue (Join-Path $script:InstallRoot 'bin') `
            -UserProfile $fakeHome

        $cfgCheck = $report.Checks | Where-Object { $_.Name -eq 'Configuration' }
        $cfgCheck.Status | Should -Be 'Warn'
        $cfgCheck.Message | Should -Match ([regex]::Escape($script:InstallRoot))
    }

    It 'Fails doctor Configuration check when config.json has duplicate profiles or overlapping userDataDir' {
        $paths = Get-ClaudeFixPath -InstallRoot $script:InstallRoot -ProfilesRoot $script:ProfilesRoot
        $sharedDir = Join-Path $script:ProfilesRoot 'shared'
        $badJson = ConvertTo-Json -Depth 6 -InputObject ([ordered]@{
                schemaVersion = 1
                claudeExePath = $null
                profilesRoot  = $script:ProfilesRoot
                profiles      = @(
                    [ordered]@{ name = 'Work'; slug = 'work'; userDataDir = $sharedDir },
                    [ordered]@{ name = 'WorkCopy'; slug = 'work-copy'; userDataDir = $sharedDir }
                )
            })
        Set-Content -LiteralPath $paths.ConfigPath -Value $badJson -Encoding UTF8

        $fakeDiscovery = [pscustomobject]@{
            Selected       = [pscustomobject]@{ Kind = 'MsixAlias'; Path = 'C:\WinApps\claude-desktop.exe'; Version = '19.56994.1.0' }
            ManualOverride = [pscustomobject]@{ RequestedPath = ''; Valid = $false; Error = $null }
        }
        $fakeCsc = [pscustomobject]@{ Found = $true; Path = 'C:\Windows\csc.exe'; Architecture = 'x64'; FileVersion = '4.8' }
        $fakeCli = [pscustomobject]@{ Found = $true; Path = 'C:\WinGet\claude.exe'; ShadowedByWindowsApps = $false; ShadowingPath = $null }

        $report = Invoke-ClaudeFixDoctor `
            -InstallRoot $script:InstallRoot `
            -ProfilesRoot $script:ProfilesRoot `
            -RegistrySoftwareRoot $script:RegSoftwareRoot `
            -DiscoveryInfo $fakeDiscovery `
            -CscInfo $fakeCsc `
            -ClaudeCodeInfo $fakeCli `
            -UserPathValue (Join-Path $script:InstallRoot 'bin') `
            -UserProfile $script:WorkRoot

        $report.Summary.Healthy | Should -BeFalse
        $cfgCheck = $report.Checks | Where-Object { $_.Name -eq 'Configuration' }
        $cfgCheck.Status | Should -Be 'Fail'
        $cfgCheck.Message | Should -Match 'Overlapping userDataDir'
    }
}
