# Copyright (c) 2026 Shazron Abdullah (shaztechio)
# SPDX-License-Identifier: MIT

#Requires -Version 5.1

BeforeAll {
    $script:RepoRoot = Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent
    $script:ConfigModule = Join-Path $script:RepoRoot 'src\PowerShell\Config.psm1'
    $script:SandboxModule = Join-Path $script:RepoRoot 'src\PowerShell\SandboxWsl.psm1'
    $script:DoctorModule = Join-Path $script:RepoRoot 'src\PowerShell\Doctor.psm1'
    $script:CliScript = Join-Path $script:RepoRoot 'claude-fix.ps1'

    Import-Module $script:ConfigModule -Force
    Import-Module $script:SandboxModule -Force
    Import-Module $script:DoctorModule -Force
    . $script:CliScript
}

Describe 'SandboxWsl.psm1 core validators and script builders' {
    It 'enforces claude-fix-* prefix for sandbox distro names' {
        Test-ValidSandboxDistroName -Name 'claude-fix-sandbox' | Should -BeTrue
        Test-ValidSandboxDistroName -Name 'claude-fix-work_1' | Should -BeTrue
        Test-ValidSandboxDistroName -Name 'Ubuntu-24.04' | Should -BeFalse
        Test-ValidSandboxDistroName -Name 'Debian' | Should -BeFalse
        Test-ValidSandboxDistroName -Name 'claude-fix-bad;id' | Should -BeFalse
    }

    It 'reserves sandbox as a profile slug in Config.psm1' {
        Test-ValidProfileSlug -Slug 'sandbox' | Should -BeFalse
        Test-ValidSandboxMode -Mode 'none' | Should -BeTrue
        Test-ValidSandboxMode -Mode 'wsl2' | Should -BeTrue
        Test-ValidSandboxMode -Mode 'docker' | Should -BeFalse
    }

    It 'generates hardened LF-only /etc/wsl.conf' {
        $conf = Get-WslSandboxConfContent -LinuxUser 'claude'
        $conf | Should -Match '\[boot\]\nsystemd=true'
        $conf | Should -Match '\[automount\]\nenabled=false'
        $conf | Should -Match '\[interop\]\nenabled=false\nappendWindowsPath=false'
        $conf | Should -Match '\[user\]\ndefault=claude'
        ($conf.IndexOf("`r") -lt 0) | Should -BeTrue
    }

    It 'generates production launcher, status probe, and HTTP(S)-only xdg-open scripts' {
        $launcher = Get-WslSandboxLauncherScriptContent
        $launcher | Should -Match '\$profiles_root/\$slug'
        $launcher | Should -Match 'XDG_CONFIG_HOME='
        $launcher | Should -Match 'gnome-keyring-daemon'
        $launcher | Should -Match '--password-store=gnome-libsecret'
        $launcher | Should -Match '--ozone-platform=wayland'
        $launcher | Should -Match '--url-bridge'
        $launcher | Should -Match 'CLAUDE_FIX_URL_FIFO='
        ($launcher.IndexOf("`r") -lt 0) | Should -BeTrue

        $status = Get-WslSandboxStatusScriptContent
        $status | Should -Match 'SingletonLock'
        $status | Should -Match 'pgrep -f'
        ($status.IndexOf("`r") -lt 0) | Should -BeTrue

        $xdg = Get-WslSandboxXdgOpenScriptContent
        $xdg | Should -Match '\^https\?://'
        $xdg | Should -Match '__CLAUDE_FIX_OPEN_URL__:'
        $xdg | Should -Match 'wl-copy'
        $xdg | Should -Match 'zenity'
        ($xdg.IndexOf("`r") -lt 0) | Should -BeTrue
    }

    It 'resolves .wsl image + SHA256 from Microsoft DistributionInfo.json and Canonical fallback' {
        $sha = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa'
        $manifest = (@{
            ModernDistributions = @{
                Ubuntu = @(
                    @{
                        Name     = 'Ubuntu-24.04'
                        Amd64Url = @{ Url = 'https://releases.ubuntu.com/24.04.5/ubuntu-24.04.5-wsl-amd64.wsl'; Sha256 = $sha }
                    }
                )
            }
        } | ConvertTo-Json -Depth 6 | ConvertFrom-Json)

        $res = Resolve-WslImageFromManifest -ManifestObject $manifest -BaseDistroName 'Ubuntu-24.04' -Architecture 'AMD64'
        $res.FileName | Should -Be 'ubuntu-24.04.5-wsl-amd64.wsl'
        $res.Sha256 | Should -Be $sha

        $fallback = Resolve-UbuntuWslImageFromSum -Sha256Lines @("$sha *ubuntu-24.04.5-wsl-amd64.wsl") -BaseUrl 'https://releases.ubuntu.com/24.04' -Architecture 'AMD64'
        $fallback.Url | Should -Be 'https://releases.ubuntu.com/24.04/ubuntu-24.04.5-wsl-amd64.wsl'
    }

    It 'builds offline --from-file for .wsl and --import for .tar.gz' {
        $a1 = (Get-WslSandboxProvisionArgumentList -DistroName 'claude-fix-sandbox' -InstallDir 'C:\sb\distro' -LocalImagePath 'C:\sb\ubuntu.wsl') -join ' '
        $a1 | Should -Be '--install --from-file C:\sb\ubuntu.wsl --name claude-fix-sandbox --location C:\sb\distro --no-launch --version 2'

        $a2 = (Get-WslSandboxProvisionArgumentList -DistroName 'claude-fix-sandbox' -InstallDir 'C:\sb\distro' -LocalImagePath 'C:\sb\ubuntu.tar.gz') -join ' '
        $a2 | Should -Be '--import claude-fix-sandbox C:\sb\distro C:\sb\ubuntu.tar.gz --version 2'
    }

    It 'sanitizes mount names and rejects protected host paths for sandbox mount' {
        ConvertTo-WslSandboxMountName -NameOrPath 'C:\Projects\My App (2026)' | Should -Be 'my-app-2026'
        Test-SafeSandboxMountHostPath -HostPath 'C:\' | Should -BeFalse
        Test-SafeSandboxMountHostPath -HostPath $env:USERPROFILE | Should -BeFalse
        Test-SafeSandboxMountHostPath -HostPath $env:APPDATA | Should -BeFalse
        Test-SafeSandboxMountHostPath -HostPath $env:WINDIR | Should -BeFalse
        Test-SafeSandboxMountHostPath -HostPath 'C:\Projects\my-app' | Should -BeTrue
    }
}

Describe 'Config.psm1 sandbox schema and Doctor.psm1 privacy/sandbox checks' {
    BeforeEach {
        $script:Guid = [guid]::NewGuid().ToString('N')
        $script:WorkRoot = Join-Path $TestDrive ('sb-' + $script:Guid)
        $script:InstallRoot = Join-Path $script:WorkRoot '.claude-fix'
        $script:ProfilesRoot = Join-Path $script:WorkRoot 'Claude-Profiles'
        $script:RegSoftwareRoot = 'HKCU:\Software\ClaudeFixSandboxTest-' + $script:Guid
        New-Item -ItemType Directory -Path $script:InstallRoot, $script:ProfilesRoot -Force | Out-Null
    }

    AfterEach {
        if (Test-Path -LiteralPath $script:RegSoftwareRoot) {
            Remove-Item -LiteralPath $script:RegSoftwareRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It 'round-trips sandbox config and wsl2 profile fields in config.json without breaking native profiles' {
        $paths = Get-ClaudeFixPath -InstallRoot $script:InstallRoot -ProfilesRoot $script:ProfilesRoot
        $cfg = Get-ClaudeFixConfig -ConfigPath $paths.ConfigPath -ProfilesRoot $paths.ProfilesRoot
        $cfg.sandbox = [pscustomobject]@{
            wslDistroName    = 'claude-fix-sandbox'
            wslUser          = 'claude'
            baseDistro       = 'Ubuntu-24.04'
            oauthBrowserMode = 'host'
            mounts           = @(
                [pscustomobject]@{
                    name      = 'my-app'
                    hostPath  = 'C:\Projects\my-app'
                    guestPath = '/home/claude/workspace/my-app'
                    readOnly  = $true
                }
            )
        }
        $nativeProf = Add-ClaudeFixProfile -Config $cfg -Name 'NativeOne' -InstallRoot $script:InstallRoot
        $wslProf = Add-ClaudeFixProfile -Config $cfg -Name 'SandboxedWork' -SandboxMode 'wsl2' -InstallRoot $script:InstallRoot
        Save-ClaudeFixConfig -Config $cfg -ConfigPath $paths.ConfigPath

        $reloaded = Get-ClaudeFixConfig -ConfigPath $paths.ConfigPath -ProfilesRoot $paths.ProfilesRoot
        $reloaded.sandbox.wslDistroName | Should -Be 'claude-fix-sandbox'
        @($reloaded.sandbox.mounts).Count | Should -Be 1
        $reloaded.sandbox.mounts[0].readOnly | Should -BeTrue

        $pNative = Get-ClaudeFixProfile -Config $reloaded -NameOrSlug $nativeProf.slug
        $pNative.sandboxMode | Should -Be 'none'
        $pNative.wslUserDataDir | Should -BeNullOrEmpty

        $pWsl = Get-ClaudeFixProfile -Config $reloaded -NameOrSlug $wslProf.slug
        $pWsl.sandboxMode | Should -Be 'wsl2'
        $pWsl.wslUserDataDir | Should -Be '/home/claude/.claude-profiles/sandboxedwork'
    }

    It 'warns in doctor when umber-finch.bin is detected or .wslconfig uses mirrored networking' {
        $fakeDiscovery = [pscustomobject]@{
            Selected       = [pscustomobject]@{ Kind = 'MsixAlias'; Path = 'C:\WinApps\claude-desktop.exe'; Version = '20.3155.1' }
            ManualOverride = [pscustomobject]@{ RequestedPath = ''; Valid = $false; Error = $null }
        }
        $fakeCsc = [pscustomobject]@{ Found = $true; Path = 'C:\Windows\csc.exe'; Architecture = 'x64'; FileVersion = '4.8' }
        $fakeCli = [pscustomobject]@{ Found = $true; Path = 'C:\WinGet\claude.exe'; ShadowedByWindowsApps = $false; ShadowingPath = $null }
        $fakeAudit = [pscustomobject]@{ Packages = @(); UmberFinchFound = $true; AffectedPaths = @('C:\Program Files\WindowsApps\Claude\app\resources\umber-finch.bin') }
        $fakeSandbox = [pscustomobject]@{
            Configured    = $true
            WslAvailable  = $true
            DistroName    = 'claude-fix-sandbox'
            DistroExists  = $true
            DistroRunning = $false
            WslConfig     = [pscustomobject]@{ NetworkingMode = 'mirrored'; IsMirrored = $true }
        }

        $report = Invoke-ClaudeFixDoctor `
            -InstallRoot $script:InstallRoot `
            -ProfilesRoot $script:ProfilesRoot `
            -RegistrySoftwareRoot $script:RegSoftwareRoot `
            -DiscoveryInfo $fakeDiscovery `
            -CscInfo $fakeCsc `
            -ClaudeCodeInfo $fakeCli `
            -HostAuditInfo $fakeAudit `
            -WslSandboxInfo $fakeSandbox `
            -UserPathValue (Join-Path $script:InstallRoot 'bin') `
            -UserProfile $script:WorkRoot

        $privacyChk = $report.Checks | Where-Object { $_.Name -eq 'Host Privacy Audit' }
        $privacyChk.Status | Should -Be 'Warn'
        $privacyChk.Message | Should -Match 'umber-finch\.bin'

        $sbChk = $report.Checks | Where-Object { $_.Name -eq 'WSL2 Sandbox' }
        $sbChk.Status | Should -Be 'Warn'
        $sbChk.Message | Should -Match 'networkingMode=mirrored'
    }

    It 'parses sandbox CLI flags cleanly and rejects missing action with exit code 2' {
        $opts = ConvertFrom-CliArgumentList -RawArgs @('init', '--distro-name', 'claude-fix-sandbox', '--base-distro', 'Ubuntu-24.04', '--skip-claude-install', '--probe', '--read-only', '--json')
        $opts.DistroName | Should -Be 'claude-fix-sandbox'
        $opts.BaseDistro | Should -Be 'Ubuntu-24.04'
        $opts.SkipClaudeInstall | Should -BeTrue
        $opts.Probe | Should -BeTrue
        $opts.ReadOnly | Should -BeTrue
        $opts.AsJson | Should -BeTrue

        $code = Invoke-ClaudeFixCli -SubCommand 'sandbox' -SubArgs @() -RegistrySoftwareRoot $script:RegSoftwareRoot
        $code | Should -Be 2

        $cleanOpts = ConvertFrom-CliArgumentList -RawArgs @('--purge-sandbox', '--purge-data')
        $cleanOpts.PurgeSandbox | Should -BeTrue
        $cleanOpts.PurgeData | Should -BeTrue
    }

    It 'preserves InstallRoot\sandbox during uninstall unless -PurgeSandbox is passed and validates distro name' {
        $uninstallScript = Join-Path $script:RepoRoot 'uninstall.ps1'
        . $uninstallScript

        $sandboxDir = Join-Path $script:InstallRoot 'sandbox'
        $distroDir = Join-Path $sandboxDir 'distro'
        $launchersDir = Join-Path $script:InstallRoot 'launchers'
        New-Item -ItemType Directory -Path $distroDir, $launchersDir -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $distroDir 'ext4.vhdx.marker') -Value 'keep-me'
        Set-Content -LiteralPath (Join-Path $launchersDir 'claude-work.exe') -Value 'remove-me'

        $cfgPath = Join-Path $script:InstallRoot 'config.json'
        @{
            schemaVersion = 1
            sandbox       = @{ wslDistroName = 'claude-fix-sandbox' }
            profiles      = @()
        } | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $cfgPath -Encoding UTF8
        Get-ConfiguredSandboxDistroName -ConfigPath $cfgPath | Should -Be 'claude-fix-sandbox'

        $badCfgPath = Join-Path $script:WorkRoot 'bad-config.json'
        @{
            schemaVersion = 1
            sandbox       = @{ wslDistroName = 'Ubuntu-24.04' }
        } | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $badCfgPath -Encoding UTF8
        Get-ConfiguredSandboxDistroName -ConfigPath $badCfgPath | Should -BeNullOrEmpty

        Invoke-ClaudeFixUninstall `
            -InstallRoot $script:InstallRoot `
            -ProfilesRoot $script:ProfilesRoot `
            -SpikeRoot (Join-Path $script:WorkRoot 'spike') `
            -RegistrySoftwareRoot $script:RegSoftwareRoot `
            -SkipRegistry `
            -SkipShortcuts `
            -SkipUserPath `
            -Force

        Test-Path -LiteralPath (Join-Path $distroDir 'ext4.vhdx.marker') | Should -BeTrue
        Test-Path -LiteralPath $launchersDir | Should -BeFalse
        Test-Path -LiteralPath $cfgPath | Should -BeFalse
    }
}
