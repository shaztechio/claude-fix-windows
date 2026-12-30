# Copyright (c) 2026 Shazron Abdullah (shaztechio)
# SPDX-License-Identifier: MIT

BeforeAll {
    $script:RepoRoot = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..')).Path
    $script:CSharpRoot = Join-Path $script:RepoRoot 'src\CSharp'
    $script:WebInstallScript = Join-Path $script:RepoRoot 'install-web.ps1'

    Import-Module (Join-Path $script:RepoRoot 'src\PowerShell\Config.psm1') -Force
    Import-Module (Join-Path $script:RepoRoot 'src\PowerShell\Setup.psm1') -Force
    . $script:WebInstallScript
}

Describe 'Setup input parsing helpers' {
    It 'Parses comma-separated and space-separated profile lists with deduplication' {
        $comma = ConvertFrom-ProfileNameInput -InputText 'Work, Client Alpha, work,  Personal '
        $comma | Should -Be @('Work', 'Client Alpha', 'Personal')

        $spaces = ConvertFrom-ProfileNameInput -InputText 'Work Personal'
        $spaces | Should -Be @('Work', 'Personal')

        @(ConvertFrom-ProfileNameInput -InputText '   ').Count | Should -Be 0
    }

    It 'Interprets yes/no responses with defaults' {
        Test-YesResponse -Answer '' -DefaultYes $true | Should -BeTrue
        Test-YesResponse -Answer '' -DefaultYes $false | Should -BeFalse
        Test-YesResponse -Answer 'y' -DefaultYes $false | Should -BeTrue
        Test-YesResponse -Answer 'NO' -DefaultYes $true | Should -BeFalse
    }
}

Describe 'Invoke-ClaudeFixSetup guided wizard' {
    BeforeEach {
        $script:TestGuid = [guid]::NewGuid().ToString('N')
        $script:WorkRoot = Join-Path $TestDrive ('setup-' + $script:TestGuid)
        $script:InstallRoot = Join-Path $script:WorkRoot '.claude-fix'
        $script:ProfilesRoot = Join-Path $script:WorkRoot 'Claude-Profiles'
        $script:StartMenu = Join-Path $script:WorkRoot 'StartMenu'
        $script:Desktop = Join-Path $script:WorkRoot 'Desktop'
        $script:FakeLocalApp = Join-Path $script:WorkRoot 'LocalAppData'
        $script:FakeRoaming = Join-Path $script:WorkRoot 'AppData'
        $script:RegRoot = 'HKCU:\Software\ClaudeFixPesterSetup-' + $script:TestGuid
        New-Item -ItemType Directory -Path $script:InstallRoot, $script:ProfilesRoot, $script:StartMenu, $script:Desktop, $script:FakeLocalApp, $script:FakeRoaming -Force | Out-Null
    }

    AfterEach {
        if (Test-Path -LiteralPath $script:RegRoot) {
            Remove-Item -LiteralPath $script:RegRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It 'Imports default profile, creates new profiles, and enables OAuth router via guided prompts' {
        $defaultDir = Join-Path $script:FakeLocalApp 'Claude-Data\claude_test'
        New-Item -ItemType Directory -Path $defaultDir -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $defaultDir 'Local State') -Value '{}'

        $answers = New-Object 'System.Collections.Generic.Queue[string]'
        $answers.Enqueue('y')             # Import existing default?
        $answers.Enqueue('Personal')      # Name for imported profile
        $answers.Enqueue('Work, Client')  # Additional profiles to create
        $answers.Enqueue('y')             # Enable OAuth router?

        $res = Invoke-ClaudeFixSetup `
            -InstallRoot $script:InstallRoot `
            -ProfilesRoot $script:ProfilesRoot `
            -RegistrySoftwareRoot $script:RegRoot `
            -StartMenuProgramsDir $script:StartMenu `
            -DesktopDir $script:Desktop `
            -CSharpSourceRoot $script:CSharpRoot `
            -UserProfile $script:WorkRoot `
            -LocalAppData $script:FakeLocalApp `
            -AppData $script:FakeRoaming `
            -NoDesktop `
            -SkipRouterCompile `
            -PromptReader { param($PromptText) $null = $PromptText; return $answers.Dequeue() }

        $res.ImportedProfile | Should -Be 'Personal'
        $res.CreatedProfiles | Should -Be @('Work', 'Client')
        $res.RouterEnabled | Should -BeTrue

        $paths = Get-ClaudeFixPath -InstallRoot $script:InstallRoot -ProfilesRoot $script:ProfilesRoot
        $cfg = Get-ClaudeFixConfig -ConfigPath $paths.ConfigPath -ProfilesRoot $paths.ProfilesRoot
        @($cfg.profiles).Count | Should -Be 3
        Test-Path -LiteralPath (Join-Path $script:StartMenu 'Claude Fix\Claude (Personal).lnk') | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $script:StartMenu 'Claude Fix\Claude (Work).lnk') | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $script:StartMenu 'Claude Fix\Claude (Client).lnk') | Should -BeTrue
    }

    It 'Creates WSL2-sandboxed profiles and skips default native import when SandboxMode is wsl2' {
        $answers = New-Object 'System.Collections.Generic.Queue[string]'
        $answers.Enqueue('WorkWSL, PersonalWSL')
        $answers.Enqueue('y')

        $res = Invoke-ClaudeFixSetup `
            -InstallRoot $script:InstallRoot `
            -ProfilesRoot $script:ProfilesRoot `
            -RegistrySoftwareRoot $script:RegRoot `
            -StartMenuProgramsDir $script:StartMenu `
            -DesktopDir $script:Desktop `
            -CSharpSourceRoot $script:CSharpRoot `
            -UserProfile $script:WorkRoot `
            -LocalAppData $script:FakeLocalApp `
            -AppData $script:FakeRoaming `
            -SandboxMode 'wsl2' `
            -SkipSandboxCheck `
            -NoDesktop `
            -SkipRouterCompile `
            -PromptReader { param($PromptText) $null = $PromptText; return $answers.Dequeue() }

        $res.SandboxMode | Should -Be 'wsl2'
        $res.ImportedProfile | Should -BeNullOrEmpty
        $res.CreatedProfiles | Should -Be @('WorkWSL', 'PersonalWSL')
        $res.RouterEnabled | Should -BeTrue

        $paths = Get-ClaudeFixPath -InstallRoot $script:InstallRoot -ProfilesRoot $script:ProfilesRoot
        $cfg = Get-ClaudeFixConfig -ConfigPath $paths.ConfigPath -ProfilesRoot $paths.ProfilesRoot
        @($cfg.profiles).Count | Should -Be 2
        $cfg.profiles[0].sandboxMode | Should -Be 'wsl2'
        $cfg.profiles[1].sandboxMode | Should -Be 'wsl2'
    }

    It 'Offers guided WSL2 bootstrap when WSL2 is not installed and exits cleanly requesting reboot' {
        $missingWsl = Resolve-WslSandboxReadiness `
            -WslExeFound $true `
            -WslExecutable 'C:\Windows\System32\wsl.exe' `
            -WindowsBuild 26100 `
            -VersionCommandSuccess $false `
            -VersionStdErr "Windows Subsystem for Linux is not installed."

        $answers = New-Object 'System.Collections.Generic.Queue[string]'
        $answers.Enqueue('y')  # Launch elevated wsl --install --no-distribution?

        $installerState = [pscustomobject]@{ Called = $false }
        $res = Invoke-ClaudeFixSetup `
            -InstallRoot $script:InstallRoot `
            -ProfilesRoot $script:ProfilesRoot `
            -RegistrySoftwareRoot $script:RegRoot `
            -StartMenuProgramsDir $script:StartMenu `
            -DesktopDir $script:Desktop `
            -CSharpSourceRoot $script:CSharpRoot `
            -UserProfile $script:WorkRoot `
            -LocalAppData $script:FakeLocalApp `
            -AppData $script:FakeRoaming `
            -SandboxMode 'wsl2' `
            -WslReadinessInfo $missingWsl `
            -WslPrerequisiteInstaller {
                param($r)
                $null = $r
                $installerState.Called = $true
                return [pscustomobject]@{
                    Launched       = $true
                    Succeeded      = $true
                    Canceled       = $false
                    RequiresReboot = $true
                    Message        = 'WSL2 installation finished. Please reboot Windows.'
                }
            } `
            -NoDesktop `
            -SkipRouterCompile `
            -PromptReader { param($PromptText) $null = $PromptText; return $answers.Dequeue() }

        $installerState.Called | Should -BeTrue
        $res.SandboxBootstrapRan | Should -BeTrue
        $res.RebootRequired | Should -BeTrue
        @($res.CreatedProfiles).Count | Should -Be 0
    }

    It 'Falls back smoothly to native Windows multi-profile setup when WSL2 virtualization is unavailable' {
        $biosDisabled = Resolve-WslSandboxReadiness `
            -WslExeFound $true `
            -WindowsBuild 26100 `
            -VersionCommandSuccess $false `
            -VersionStdErr 'Error code: Wsl/Service/CreateInstance/CreateVm/HCS/HCS_E_HYPERV_NOT_INSTALLED'

        $answers = New-Object 'System.Collections.Generic.Queue[string]'
        $answers.Enqueue('y')      # Switch to standard Windows multi-profile setup?
        $answers.Enqueue('Work')   # Profile names to create
        $answers.Enqueue('n')      # Enable OAuth router?

        $res = Invoke-ClaudeFixSetup `
            -InstallRoot $script:InstallRoot `
            -ProfilesRoot $script:ProfilesRoot `
            -RegistrySoftwareRoot $script:RegRoot `
            -StartMenuProgramsDir $script:StartMenu `
            -DesktopDir $script:Desktop `
            -CSharpSourceRoot $script:CSharpRoot `
            -UserProfile $script:WorkRoot `
            -LocalAppData $script:FakeLocalApp `
            -AppData $script:FakeRoaming `
            -SandboxMode 'wsl2' `
            -WslReadinessInfo $biosDisabled `
            -NoDesktop `
            -SkipRouterCompile `
            -PromptReader { param($PromptText) $null = $PromptText; return $answers.Dequeue() }

        $res.FallbackToNative | Should -BeTrue
        $res.SandboxMode | Should -Be 'none'
        $res.CreatedProfiles | Should -Be @('Work')

        $paths = Get-ClaudeFixPath -InstallRoot $script:InstallRoot -ProfilesRoot $script:ProfilesRoot
        $cfg = Get-ClaudeFixConfig -ConfigPath $paths.ConfigPath -ProfilesRoot $paths.ProfilesRoot
        @($cfg.profiles).Count | Should -Be 1
        $cfg.profiles[0].sandboxMode | Should -Be 'none'
    }

    It 'Pauses cleanly when WSL2 is unavailable and user declines both bootstrap and native fallback' {
        $missingWsl = Resolve-WslSandboxReadiness -WslExeFound $false -WindowsBuild 26100

        $answers = New-Object 'System.Collections.Generic.Queue[string]'
        $answers.Enqueue('n')  # Launch elevated wsl --install --no-distribution?
        $answers.Enqueue('n')  # Switch to native setup?

        $res = Invoke-ClaudeFixSetup `
            -InstallRoot $script:InstallRoot `
            -ProfilesRoot $script:ProfilesRoot `
            -RegistrySoftwareRoot $script:RegRoot `
            -StartMenuProgramsDir $script:StartMenu `
            -DesktopDir $script:Desktop `
            -CSharpSourceRoot $script:CSharpRoot `
            -UserProfile $script:WorkRoot `
            -LocalAppData $script:FakeLocalApp `
            -AppData $script:FakeRoaming `
            -SandboxMode 'wsl2' `
            -WslReadinessInfo $missingWsl `
            -NoDesktop `
            -SkipRouterCompile `
            -PromptReader { param($PromptText) $null = $PromptText; return $answers.Dequeue() }

        $res.AbortedForWslPrerequisite | Should -BeTrue
        $res.FallbackToNative | Should -BeFalse
        @($res.CreatedProfiles).Count | Should -Be 0
    }
}

Describe 'install-web.ps1 SHA256 verification' {
    It 'Validates matching SHA256SUMS.txt entries and rejects tampered archives' {
        $dir = Join-Path $TestDrive ('web-' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $dir -Force | Out-Null

        $zipPath = Join-Path $dir 'claude-fix-windows-v1.0.0.zip'
        $sumsPath = Join-Path $dir 'SHA256SUMS.txt'
        Set-Content -LiteralPath $zipPath -Value 'release-zip-payload' -Encoding UTF8
        $realHash = (Get-FileHash -LiteralPath $zipPath -Algorithm SHA256).Hash.ToLowerInvariant()
        Set-Content -LiteralPath $sumsPath -Value ("{0}  claude-fix-windows-v1.0.0.zip`n" -f $realHash) -Encoding UTF8

        $good = Test-ReleaseArchiveChecksum -ArchivePath $zipPath -ChecksumsPath $sumsPath
        $good.Valid | Should -BeTrue
        $good.Actual | Should -Be $realHash

        # Tamper with archive -> Valid must be false
        Set-Content -LiteralPath $zipPath -Value 'tampered-payload' -Encoding UTF8
        $bad = Test-ReleaseArchiveChecksum -ArchivePath $zipPath -ChecksumsPath $sumsPath
        $bad.Valid | Should -BeFalse

        # Missing entry -> throws
        Set-Content -LiteralPath $sumsPath -Value ("{0}  other-file.zip`n" -f $realHash) -Encoding UTF8
        { Test-ReleaseArchiveChecksum -ArchivePath $zipPath -ChecksumsPath $sumsPath } | Should -Throw
    }
}
