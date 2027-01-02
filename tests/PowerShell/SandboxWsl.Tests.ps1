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
        $launcher | Should -Match 'WaylandWindowDecorations'
        $launcher | Should -Match 'gtk-3\.0'
        $launcher | Should -Match 'gtk-4\.0'
        $launcher | Should -Match 'gtk-decoration-layout=:minimize,maximize'
        $launcher | Should -Match 'sed -i'
        $launcher | Should -Match '--url-bridge'
        $launcher | Should -Match 'CLAUDE_FIX_URL_FIFO='
        ($launcher.IndexOf("`r") -lt 0) | Should -BeTrue

        $gschema = Get-WslSandboxGschemaOverrideContent
        $gschema | Should -Match '\[org\.gnome\.desktop\.wm\.preferences\]'
        $gschema | Should -Match "button-layout=':minimize,maximize'"
        $gschema | Should -Not -Match ':minimize,maximize,close'
        ($gschema.IndexOf("`r") -lt 0) | Should -BeTrue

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

        $launcher | Should -Match '--config-dir'
        $launcher | Should -Match 'export CLAUDE_CONFIG_DIR='

        $cliWrap = Get-WslSandboxCliScriptContent
        $cliWrap | Should -Match 'export XDG_CONFIG_HOME='
        $cliWrap | Should -Match 'export XDG_CACHE_HOME='
        $cliWrap | Should -Match 'export XDG_DATA_HOME='
        $cliWrap | Should -Match 'export CLAUDE_CONFIG_DIR='
        $cliWrap | Should -Match '--url-fifo'
        $cliWrap | Should -Match 'export CLAUDE_FIX_URL_FIFO='
        $cliWrap | Should -Match 'export BROWSER="/usr/local/bin/xdg-open"'
        $cliWrap | Should -Match 'claude-fix sandbox install-cli'
        $cliWrap | Should -Match 'exec claude "\$@"'
        ($cliWrap.IndexOf("`r") -lt 0) | Should -BeTrue

        $relayWrap = Get-WslSandboxUrlRelayScriptContent
        $relayWrap | Should -Match 'mkfifo -m 600'
        $relayWrap | Should -Match '__CLAUDE_FIX_RELAY_READY__'
        $relayWrap | Should -Match 'cleanup_relay'
        ($relayWrap.IndexOf("`r") -lt 0) | Should -BeTrue

        Test-ValidWslLinuxHomePath -LinuxPath '/home/claude/.claude-profiles/work/claude-config' -LinuxUser 'claude' | Should -BeTrue
        Test-ValidWslLinuxHomePath -LinuxPath '/etc/passwd' -LinuxUser 'claude' | Should -BeFalse
        Test-ValidWslLinuxHomePath -LinuxPath '/home/claude/../root' -LinuxUser 'claude' | Should -BeFalse
        Test-ValidWslLinuxHomePath -LinuxPath '/home/claude/.cfg;id' -LinuxUser 'claude' | Should -BeFalse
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
        Test-SafeSandboxMountHostPath -HostPath 'C:\Projects\bad;opt' | Should -BeFalse
        Test-SafeSandboxMountHostPath -HostPath 'C:\Projects\my-app' | Should -BeTrue
    }

    It 'treats fresh WSL2 zero-distro and idle-VM notices as empty lists without failing' {
        $noDistros = ConvertFrom-WslDistroListResult -CommandResult ([pscustomobject]@{
            Success  = $false
            ExitCode = -1
            StdOut   = 'Windows Subsystem for Linux has no installed distributions.'
            StdErr   = ''
        })
        $noDistros.Success | Should -BeTrue
        @($noDistros.Distros).Count | Should -Be 0

        $noRunning = ConvertFrom-WslDistroListResult -CommandResult ([pscustomobject]@{
            Success  = $false
            ExitCode = -1
            StdOut   = ''
            StdErr   = 'There are no running distributions.'
        })
        $noRunning.Success | Should -BeTrue
        @($noRunning.Distros).Count | Should -Be 0

        $realErr = ConvertFrom-WslDistroListResult -CommandResult ([pscustomobject]@{
            Success  = $false
            ExitCode = -1
            StdOut   = ''
            StdErr   = 'Error code: Wsl/E_ACCESSDENIED'
        })
        $realErr.Success | Should -BeFalse
        $realErr.Error | Should -Match 'E_ACCESSDENIED'

        $populated = ConvertFrom-WslDistroListResult -CommandResult ([pscustomobject]@{
            Success  = $true
            ExitCode = 0
            StdOut   = "Ubuntu-24.04`nclaude-fix-sandbox`n"
            StdErr   = ''
        })
        $populated.Success | Should -BeTrue
        $populated.Distros | Should -Be @('Ubuntu-24.04', 'claude-fix-sandbox')
    }

    It 'parses English and localized wsl --version output and checks --from-file version floor' {
        $modern = ConvertFrom-WslVersionOutput -RawOutput @"
WSL version: 3.0.5.0
Kernel version: 6.18.58.1-1
WSLg version: 1.0.79
Windows version: 10.0.26300.10253
"@
        $modern.WslVersion | Should -Be '3.0.5.0'
        $modern.WslgVersion | Should -Be '1.0.79'
        $modern.HasWslg | Should -BeTrue
        $modern.SupportsFromFile | Should -BeTrue

        $localized = ConvertFrom-WslVersionOutput -RawOutput @"
WSL-Version: 2.3.26.0
Kernelversion: 5.15.167.4-1
WSLg-Version: 1.0.65
"@
        $localized.WslVersion | Should -Be '2.3.26.0'
        $localized.WslgVersion | Should -Be '1.0.65'
        $localized.HasWslg | Should -BeTrue
        $localized.SupportsFromFile | Should -BeFalse
    }

    It 'classifies WSL2 readiness across missing stub, BIOS virtualization, old WSL, old Windows, and ready states' {
        $ready = Resolve-WslSandboxReadiness `
            -WslExeFound $true `
            -WslExecutable 'C:\Windows\System32\wsl.exe' `
            -WindowsBuild 26100 `
            -VersionCommandSuccess $true `
            -VersionStdOut "WSL version: 2.4.10.0`nWSLg version: 1.0.65" `
            -HypervisorPresent $true `
            -VirtualizationFirmwareEnabled $false
        $ready.Ready | Should -BeTrue
        $ready.State | Should -Be 'Ready'

        $oldWin = Resolve-WslSandboxReadiness -WslExeFound $true -WindowsBuild 19041 -VersionCommandSuccess $true -VersionStdOut "WSL version: 2.4.10.0`nWSLg version: 1.0.65"
        $oldWin.Ready | Should -BeFalse
        $oldWin.State | Should -Be 'WindowsVersionUnsupported'
        $oldWin.CanBootstrap | Should -BeFalse

        $stub = Resolve-WslSandboxReadiness `
            -WslExeFound $true `
            -WslExecutable 'C:\Windows\System32\wsl.exe' `
            -WindowsBuild 22631 `
            -VersionCommandSuccess $false `
            -VersionStdErr "Windows Subsystem for Linux is not installed. You can install by running 'wsl.exe --install'."
        $stub.Ready | Should -BeFalse
        $stub.State | Should -Be 'WslNotInstalled'
        $stub.CanBootstrap | Should -BeTrue
        $stub.BootstrapAction | Should -Be 'install'
        $stub.RequiresReboot | Should -BeTrue

        $biosOff = Resolve-WslSandboxReadiness `
            -WslExeFound $true `
            -WindowsBuild 22631 `
            -VersionCommandSuccess $true `
            -VersionStdOut "WSL version: 2.4.10.0`nWSLg version: 1.0.65" `
            -HypervisorPresent $false `
            -VirtualizationFirmwareEnabled $false
        $biosOff.Ready | Should -BeFalse
        $biosOff.State | Should -Be 'VirtualizationDisabled'
        $biosOff.CanBootstrap | Should -BeFalse

        $hcsErr = Resolve-WslSandboxReadiness `
            -WslExeFound $true `
            -WindowsBuild 22631 `
            -VersionCommandSuccess $false `
            -VersionStdErr 'Error code: Wsl/Service/CreateInstance/CreateVm/HCS/HCS_E_HYPERV_NOT_INSTALLED'
        $hcsErr.State | Should -Be 'VirtualizationDisabled'

        $oldWsl = Resolve-WslSandboxReadiness `
            -WslExeFound $true `
            -WindowsBuild 22631 `
            -VersionCommandSuccess $true `
            -VersionStdOut "WSL version: 2.3.26.0`nWSLg version: 1.0.65"
        $oldWsl.Ready | Should -BeFalse
        $oldWsl.State | Should -Be 'UpdateRequired'
        $oldWsl.BootstrapAction | Should -Be 'update'

        $oldWslLegacyTar = Resolve-WslSandboxReadiness `
            -WslExeFound $true `
            -WindowsBuild 22631 `
            -VersionCommandSuccess $true `
            -VersionStdOut "WSL version: 2.3.26.0`nWSLg version: 1.0.65" `
            -AllowLegacyImport $true
        $oldWslLegacyTar.Ready | Should -BeTrue

        $noWslg = Resolve-WslSandboxReadiness `
            -WslExeFound $true `
            -WindowsBuild 22631 `
            -VersionCommandSuccess $true `
            -VersionStdOut "WSL version: 2.4.10.0`nKernel version: 5.15.167.4"
        $noWslg.Ready | Should -BeFalse
        $noWslg.State | Should -Be 'UpdateRequired'
    }

    It 'handles Install-ClaudeFixWslPrerequisite for ready, install, update, blocked virtualization, and UAC cancel' {
        $readyInfo = Resolve-WslSandboxReadiness -WslExeFound $true -WindowsBuild 26100 -VersionCommandSuccess $true -VersionStdOut "WSL version: 2.4.10.0`nWSLg version: 1.0.65"
        $rReady = Install-ClaudeFixWslPrerequisite -ReadinessInfo $readyInfo
        $rReady.AlreadyReady | Should -BeTrue
        $rReady.Launched | Should -BeFalse

        $captured = [pscustomobject]@{ Exe = ''; Args = @() }
        $missingInfo = Resolve-WslSandboxReadiness -WslExeFound $false -WindowsBuild 26100
        $rInstall = Install-ClaudeFixWslPrerequisite -ReadinessInfo $missingInfo -ElevatedRunner {
            param($exe, $argList)
            $captured.Exe = $exe
            $captured.Args = $argList
            return 0
        }
        $rInstall.Launched | Should -BeTrue
        $rInstall.Succeeded | Should -BeTrue
        $rInstall.RequiresReboot | Should -BeTrue
        $captured.Exe | Should -Not -BeNullOrEmpty
        ($captured.Args -join ' ') | Should -Be '--install --no-distribution'

        $updateInfo = Resolve-WslSandboxReadiness -WslExeFound $true -WslExecutable 'C:\Windows\System32\wsl.exe' -WindowsBuild 26100 -VersionCommandSuccess $true -VersionStdOut "WSL version: 2.3.26.0`nWSLg version: 1.0.65"
        $rUpdate = Install-ClaudeFixWslPrerequisite -ReadinessInfo $updateInfo -ElevatedRunner {
            param($exe, $argList)
            $captured.Exe = $exe
            $captured.Args = $argList
            return 0
        }
        $rUpdate.Succeeded | Should -BeTrue
        $rUpdate.RequiresReboot | Should -BeFalse
        ($captured.Args -join ' ') | Should -Be '--update'

        $biosInfo = Resolve-WslSandboxReadiness -WslExeFound $true -WindowsBuild 26100 -VersionCommandSuccess $false -VersionStdErr '0x80370102'
        $rBios = Install-ClaudeFixWslPrerequisite -ReadinessInfo $biosInfo
        $rBios.Launched | Should -BeFalse
        $rBios.Succeeded | Should -BeFalse
        $rBios.Message | Should -Match 'BIOS/UEFI'

        $rCancel = Install-ClaudeFixWslPrerequisite -ReadinessInfo $missingInfo -ElevatedRunner {
            param($exe, $argList)
            $null = $exe; $null = $argList
            throw (New-Object System.ComponentModel.Win32Exception(1223))
        }
        $rCancel.Canceled | Should -BeTrue
        $rCancel.Succeeded | Should -BeFalse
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

    It 'reports detailed WSL2 readiness warning in doctor and fails fast in sandbox init when WSL2 is missing' {
        $notInstalled = Resolve-WslSandboxReadiness `
            -WslExeFound $true `
            -WslExecutable 'C:\Windows\System32\wsl.exe' `
            -WindowsBuild 26100 `
            -VersionCommandSuccess $false `
            -VersionStdErr "Windows Subsystem for Linux is not installed."

        { Initialize-ClaudeFixWslSandbox -InstallRoot $script:InstallRoot -ProfilesRoot $script:ProfilesRoot -ReadinessInfo $notInstalled } | Should -Throw '*install-wsl*'

        $fakeDiscovery = [pscustomobject]@{
            Selected       = [pscustomobject]@{ Kind = 'MsixAlias'; Path = 'C:\WinApps\claude-desktop.exe'; Version = '20.3155.2' }
            ManualOverride = [pscustomobject]@{ RequestedPath = ''; Valid = $false; Error = $null }
        }
        $fakeCsc = [pscustomobject]@{ Found = $true; Path = 'C:\Windows\csc.exe'; Architecture = 'x64'; FileVersion = '4.8' }
        $fakeCli = [pscustomobject]@{ Found = $true; Path = 'C:\WinGet\claude.exe'; ShadowedByWindowsApps = $false; ShadowingPath = $null }
        $fakeAudit = [pscustomobject]@{ Packages = @(); UmberFinchFound = $false; AffectedPaths = @() }
        $fakeSandbox = [pscustomobject]@{
            Configured    = $true
            WslAvailable  = $true
            WslReady      = $false
            Readiness     = $notInstalled
            DistroName    = 'claude-fix-sandbox'
            DistroExists  = $false
            DistroRunning = $false
            WslConfig     = [pscustomobject]@{ NetworkingMode = 'nat (default)'; IsMirrored = $false }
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

        $sbChk = $report.Checks | Where-Object { $_.Name -eq 'WSL2 Sandbox' }
        $sbChk.Status | Should -Be 'Warn'
        $sbChk.Message | Should -Match 'stub'
        $sbChk.Remediation | Should -Match 'install-wsl'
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

    It 'defaults bare --sandbox to wsl2, supports explicit modes, and validates setup arguments' {
        $omitted = ConvertFrom-CliArgumentList -RawArgs @('Work')
        $omitted.SandboxMode | Should -Be ''
        $omitted.Positional | Should -Be @('Work')

        $bareLong = ConvertFrom-CliArgumentList -RawArgs @('--sandbox')
        $bareLong.SandboxMode | Should -Be 'wsl2'
        @($bareLong.Positional).Count | Should -Be 0

        $bareShort = ConvertFrom-CliArgumentList -RawArgs @('-Sandbox')
        $bareShort.SandboxMode | Should -Be 'wsl2'
        @($bareShort.Positional).Count | Should -Be 0

        $beforeFlag = ConvertFrom-CliArgumentList -RawArgs @('--sandbox', '--no-desktop')
        $beforeFlag.SandboxMode | Should -Be 'wsl2'
        $beforeFlag.NoDesktop | Should -BeTrue
        @($beforeFlag.Positional).Count | Should -Be 0

        $beforePositional = ConvertFrom-CliArgumentList -RawArgs @('--sandbox', 'Work', 'Personal')
        $beforePositional.SandboxMode | Should -Be 'wsl2'
        $beforePositional.Positional | Should -Be @('Work', 'Personal')

        $afterPositional = ConvertFrom-CliArgumentList -RawArgs @('Work', '--sandbox')
        $afterPositional.SandboxMode | Should -Be 'wsl2'
        $afterPositional.Positional | Should -Be @('Work')

        $explicitWsl = ConvertFrom-CliArgumentList -RawArgs @('--sandbox', 'wsl2', 'Work')
        $explicitWsl.SandboxMode | Should -Be 'wsl2'
        $explicitWsl.Positional | Should -Be @('Work')

        $explicitWslUpper = ConvertFrom-CliArgumentList -RawArgs @('--sandbox', 'WSL2')
        $explicitWslUpper.SandboxMode | Should -Be 'wsl2'
        @($explicitWslUpper.Positional).Count | Should -Be 0

        $explicitNone = ConvertFrom-CliArgumentList -RawArgs @('Work', '--sandbox', 'none')
        $explicitNone.SandboxMode | Should -Be 'none'
        $explicitNone.Positional | Should -Be @('Work')

        $equalsWsl = ConvertFrom-CliArgumentList -RawArgs @('--sandbox=wsl2', 'Work')
        $equalsWsl.SandboxMode | Should -Be 'wsl2'
        $equalsWsl.Positional | Should -Be @('Work')

        $equalsNone = ConvertFrom-CliArgumentList -RawArgs @('--sandbox=none')
        $equalsNone.SandboxMode | Should -Be 'none'

        { ConvertFrom-CliArgumentList -RawArgs @('--sandbox=docker') } | Should -Throw '*Invalid --sandbox value*'
        { ConvertFrom-CliArgumentList -RawArgs @('--sandbox=') } | Should -Throw '*Invalid --sandbox value*'
        { ConvertFrom-CliArgumentList -RawArgs @('--sandbox', '') } | Should -Throw '*Invalid --sandbox value*'

        $badSetupModeCode = Invoke-ClaudeFixCli -SubCommand 'setup' -SubArgs @('--sandbox', 'docker') -RegistrySoftwareRoot $script:RegSoftwareRoot
        $badSetupModeCode | Should -Be 2

        $badSetupArgCode = Invoke-ClaudeFixCli -SubCommand 'setup' -SubArgs @('unexpected') -RegistrySoftwareRoot $script:RegSoftwareRoot
        $badSetupArgCode | Should -Be 2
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

    It 'lists claude-fix-* distros, sandboxed profiles, and mounts without exposing unrelated WSL distros' {
        $cfg = Get-ClaudeFixConfig -ConfigPath (Join-Path $script:InstallRoot 'config.json') -ProfilesRoot $script:ProfilesRoot
        $cfg.sandbox = [pscustomobject]@{
            wslDistroName    = 'claude-fix-sandbox'
            wslUser          = 'claude'
            baseDistro       = 'Ubuntu-24.04'
            oauthBrowserMode = 'host'
            mounts           = @(
                [pscustomobject]@{ name = 'my-app'; hostPath = 'C:\Projects\my-app'; guestPath = '/home/claude/workspace/my-app'; readOnly = $true }
            )
        }
        $cfg.profiles = @(
            [pscustomobject]@{ name = 'Work'; slug = 'work'; sandboxMode = 'wsl2'; wslUserDataDir = '/home/claude/.claude-profiles/work'; launcherExePath = 'C:\x\claude-work.exe' },
            [pscustomobject]@{ name = 'Native'; slug = 'native'; sandboxMode = 'none'; userDataDir = 'C:\p\native'; launcherExePath = 'C:\x\claude-native.exe' }
        )
        Save-ClaudeFixConfig -Config $cfg -ConfigPath (Join-Path $script:InstallRoot 'config.json')

        $ready = Resolve-WslSandboxReadiness `
            -WslExeFound $true `
            -WslExecutable 'C:\Windows\System32\wsl.exe' `
            -WindowsBuild 26100 `
            -VersionCommandSuccess $true `
            -VersionStdOut "WSL version: 2.5.1.0`nWSLg version: 1.0.65"

        $sbList = Get-ClaudeFixWslSandboxList `
            -InstallRoot $script:InstallRoot `
            -ProfilesRoot $script:ProfilesRoot `
            -ReadinessInfo $ready `
            -InstalledDistros @('Ubuntu-24.04', 'claude-fix-sandbox', 'claude-fix-alt') `
            -RunningDistros @('claude-fix-sandbox') `
            -ProfileRunningMap @{ work = $true }

        $sbList.Configured | Should -BeTrue
        $sbList.ConfiguredDistro | Should -Be 'claude-fix-sandbox'
        @($sbList.Distros).Count | Should -Be 2
        ($sbList.Distros | Where-Object { $_.Name -eq 'Ubuntu-24.04' }) | Should -BeNullOrEmpty

        $primary = $sbList.Distros | Where-Object { $_.Name -eq 'claude-fix-sandbox' }
        $primary.Running | Should -BeTrue
        $primary.Configured | Should -BeTrue

        $alt = $sbList.Distros | Where-Object { $_.Name -eq 'claude-fix-alt' }
        $alt.Running | Should -BeFalse
        $alt.Configured | Should -BeFalse

        @($sbList.Profiles).Count | Should -Be 1
        $sbList.Profiles[0].Slug | Should -Be 'work'
        $sbList.Profiles[0].Running | Should -BeTrue
        @($sbList.Mounts).Count | Should -Be 1
        $sbList.Mounts[0].name | Should -Be 'my-app'
    }

    It 're-attaches an existing unconfigured sandbox distro on init and fails cleanly if already configured' {
        $ready = Resolve-WslSandboxReadiness `
            -WslExeFound $true `
            -WslExecutable 'C:\Windows\System32\wsl.exe' `
            -WindowsBuild 26100 `
            -VersionCommandSuccess $true `
            -VersionStdOut "WSL version: 2.5.1.0`nWSLg version: 1.0.65"

        Mock -ModuleName SandboxWsl -CommandName Get-WslSandboxDistroList -MockWith {
            [pscustomobject]@{ Success = $true; Distros = @('claude-fix-sandbox'); Error = '' }
        }
        Mock -ModuleName SandboxWsl -CommandName Write-WslSandboxFile -MockWith { }
        Mock -ModuleName SandboxWsl -CommandName Invoke-WslSandboxCommand -MockWith {
            param($Arguments, $StandardInput, $TimeoutMs)
            $null = $StandardInput; $null = $TimeoutMs
            $argArr = @($Arguments)
            if (($argArr -contains '-d') -and ([Array]::IndexOf($argArr, '--exec') -lt 0)) {
                throw 'Distro command must use --exec instead of -- login shell mode.'
            }
            foreach ($argItem in $argArr) {
                $null = ConvertTo-Win32CommandLineArgument -Argument $argItem
            }
            [pscustomobject]@{ Success = $true; ExitCode = 0; StdOut = ''; StdErr = '' }
        }
        Mock -ModuleName SandboxWsl -CommandName Invoke-WslSandboxIsolationProbe -MockWith {
            [pscustomobject]@{ Success = $true; AllPass = $true; Error = ''; Checks = @(); ClaudeVersion = '1.0.0' }
        }

        # 1. Config has no sandbox entry -> re-attaches existing distro without failing
        $reattachRes = Initialize-ClaudeFixWslSandbox `
            -InstallRoot $script:InstallRoot `
            -ProfilesRoot $script:ProfilesRoot `
            -ReadinessInfo $ready

        $reattachRes.Reattached | Should -BeTrue
        $reattachRes.DistroName | Should -Be 'claude-fix-sandbox'
        Assert-MockCalled -ModuleName SandboxWsl -CommandName Write-WslSandboxFile -Times 6 -Exactly

        $savedCfg = Get-ClaudeFixConfig -ConfigPath (Join-Path $script:InstallRoot 'config.json') -ProfilesRoot $script:ProfilesRoot
        $savedCfg.sandbox.wslDistroName | Should -Be 'claude-fix-sandbox'

        # 2. Now that it is already configured, init must refuse cleanly
        {
            Initialize-ClaudeFixWslSandbox `
                -InstallRoot $script:InstallRoot `
                -ProfilesRoot $script:ProfilesRoot `
                -ReadinessInfo $ready
        } | Should -Throw '*already exists and is configured*'
    }

    It 'prints clean CLI stderr errors without PowerShell Write-Error stack frames' {
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = (Get-Process -Id $PID).Path
        $psi.Arguments = ('-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "{0}" sandbox --not-a-real-flag' -f $script:CliScript)
        $psi.UseShellExecute = $false
        $psi.CreateNoWindow = $true
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $true

        $proc = [System.Diagnostics.Process]::Start($psi)
        try {
            $stdout = $proc.StandardOutput.ReadToEnd()
            $stderr = $proc.StandardError.ReadToEnd()
            $proc.WaitForExit(15000) | Should -BeTrue
            $proc.ExitCode | Should -Be 2
            $stdout.Trim() | Should -BeNullOrEmpty
            $stderr | Should -Match "Error: Unknown option: '--not-a-real-flag'"
            $stderr | Should -Not -Match 'Write-Error:'
            $stderr | Should -Not -Match 'Invoke-ClaudeFixCli'
        }
        finally {
            $proc.Dispose()
        }
    }

    It 'routes sandbox list --json through Invoke-ClaudeFixCli cleanly' {
        Mock -CommandName Get-ClaudeFixWslSandboxList -MockWith {
            [pscustomobject]@{
                Configured        = $true
                WslReady          = $true
                ConfiguredDistro  = 'claude-fix-sandbox'
                DefaultDistroName = 'claude-fix-sandbox'
                Distros           = @(
                    [pscustomobject]@{ Name = 'claude-fix-sandbox'; Running = $false; Configured = $true }
                )
                Profiles          = @()
                Mounts            = @()
                DistroListError   = ''
                Readiness         = $null
            }
        }

        $cliOut = @(Invoke-ClaudeFixCli -SubCommand 'sandbox' -SubArgs @('list', '--json', '--install-root', $script:InstallRoot, '--profiles-root', $script:ProfilesRoot) -RegistrySoftwareRoot $script:RegSoftwareRoot)
        $cliOut[-1] | Should -Be 0
        $parsed = ($cliOut[0..($cliOut.Count - 2)] -join "`n") | ConvertFrom-Json
        $parsed.Configured | Should -BeTrue
        $parsed.ConfiguredDistro | Should -Be 'claude-fix-sandbox'
        @($parsed.Distros).Count | Should -Be 1
        $parsed.Distros[0].Name | Should -Be 'claude-fix-sandbox'
    }

    It 'refreshes wrappers and compiles GSettings button-layout override during Update-ClaudeFixWslSandbox' {
        $script:CapturedUpdateStdins = New-Object 'System.Collections.Generic.List[string]'
        Mock -ModuleName SandboxWsl -CommandName Get-ClaudeFixWslSandboxStatus -MockWith {
            [pscustomobject]@{
                DistroName   = 'claude-fix-sandbox'
                LinuxUser    = 'claude'
                DistroExists = $true
            }
        }
        Mock -ModuleName SandboxWsl -CommandName Write-WslSandboxFile -MockWith { }
        Mock -ModuleName SandboxWsl -CommandName Invoke-WslSandboxCommand -MockWith {
            param($Arguments, $StandardInput, $TimeoutMs)
            $null = $TimeoutMs
            $argArr = @($Arguments)
            if (($argArr -contains '-d') -and ([Array]::IndexOf($argArr, '--exec') -lt 0)) {
                throw 'Distro command must use --exec instead of -- login shell mode.'
            }
            foreach ($argItem in $argArr) {
                $null = ConvertTo-Win32CommandLineArgument -Argument $argItem
            }
            $script:CapturedUpdateStdins.Add([string]$StandardInput) | Out-Null
            return [pscustomobject]@{
                Success  = $true
                ExitCode = 0
                StdOut   = "1.2.3`n"
                StdErr   = ''
            }
        }

        $res = Update-ClaudeFixWslSandbox -InstallRoot $script:InstallRoot -ProfilesRoot $script:ProfilesRoot
        $res.DistroName | Should -Be 'claude-fix-sandbox'
        $res.ClaudeVersion | Should -Be '1.2.3'
        Assert-MockCalled -ModuleName SandboxWsl -CommandName Write-WslSandboxFile -Times 5 -Exactly
        $script:CapturedUpdateStdins.Count | Should -Be 2
        $script:CapturedUpdateStdins[0] | Should -Match 'gsettings-desktop-schemas'
        $script:CapturedUpdateStdins[0] | Should -Match '99-claude-fix\.gschema\.override'
        $script:CapturedUpdateStdins[0] | Should -Match 'glib-compile-schemas'
        $script:CapturedUpdateStdins[1] | Should -Match 'claude update'
    }

    It 'resets dismissed WSLg launch notice via sandbox reset-notice CLI command' {
        $statePath = Join-Path $script:InstallRoot 'state.json'
        $null = Update-ClaudeFixLastUsedProfile -Slug 'work' -StatePath $statePath
        $null = Set-ClaudeFixWslgCloseNotice -Dismissed $true -StatePath $statePath
        (Get-ClaudeFixState -StatePath $statePath).dismissedWslgCloseNotice | Should -BeTrue

        $cliOut = @(Invoke-ClaudeFixCli -SubCommand 'sandbox' -SubArgs @('reset-notice', '--json', '--install-root', $script:InstallRoot, '--profiles-root', $script:ProfilesRoot) -RegistrySoftwareRoot $script:RegSoftwareRoot)
        $cliOut[-1] | Should -Be 0
        $parsed = ($cliOut[0..($cliOut.Count - 2)] -join "`n") | ConvertFrom-Json
        $parsed.DismissedWslgCloseNotice | Should -BeFalse
        $parsed.PreviousDismissed | Should -BeTrue
        $parsed.Changed | Should -BeTrue

        $reloaded = Get-ClaudeFixState -StatePath $statePath
        $reloaded.dismissedWslgCloseNotice | Should -BeFalse
        $reloaded.lastUsedProfile | Should -Be 'work'
    }

    It 'validates sandbox identity and guest mount paths against config.json tampering (SEC-18)' {
        $paths = Get-ClaudeFixPath -InstallRoot $script:InstallRoot -ProfilesRoot $script:ProfilesRoot

        # 1. Tampered sandbox.wslDistroName / sandbox.wslUser normalize back to safe defaults.
        @{
            schemaVersion = 1
            profilesRoot  = $paths.ProfilesRoot
            sandbox       = @{
                wslDistroName = 'Ubuntu-24.04'
                wslUser       = '../root'
                baseDistro    = 'Ubuntu-24.04'
                mounts        = @()
            }
            profiles      = @()
        } | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $paths.ConfigPath -Encoding UTF8

        $loaded = Get-ClaudeFixConfig -ConfigPath $paths.ConfigPath -ProfilesRoot $paths.ProfilesRoot 3>$null
        $loaded.sandbox.wslDistroName | Should -Be 'claude-fix-sandbox'
        $loaded.sandbox.wslUser | Should -Be 'claude'

        # 1b. Privileged 'root' wslUser also normalizes back to 'claude' and is rejected by Test-ValidSandboxLinuxUser.
        Test-ValidSandboxLinuxUser -UserName 'root' | Should -BeFalse
        Test-ValidSandboxLinuxUser -UserName 'ROOT' | Should -BeFalse
        @{
            schemaVersion = 1
            profilesRoot  = $paths.ProfilesRoot
            sandbox       = @{
                wslDistroName = 'claude-fix-sandbox'
                wslUser       = 'root'
                baseDistro    = 'Ubuntu-24.04'
                mounts        = @()
            }
            profiles      = @()
        } | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $paths.ConfigPath -Encoding UTF8
        $loadedRoot = Get-ClaudeFixConfig -ConfigPath $paths.ConfigPath -ProfilesRoot $paths.ProfilesRoot 3>$null
        $loadedRoot.sandbox.wslUser | Should -Be 'claude'

        # 1c. Mounting a parent directory that contains InstallRoot/ProfilesRoot is rejected, and '..' in Write-WslSandboxFile is rejected.
        Test-SafeSandboxMountHostPath -HostPath $script:WorkRoot -InstallRoot $script:InstallRoot -ProfilesRoot $script:ProfilesRoot | Should -BeFalse
        { Write-WslSandboxFile -DistroName 'claude-fix-sandbox' -LinuxPath '/usr/local/bin/../../etc/evil' -Content 'x' } | Should -Throw '*Unsafe Linux target path*'

        # 2. Execution-boundary guards in Invoke-WslSandboxIsolationProbe reject invalid distro/user.
        { Invoke-WslSandboxIsolationProbe -DistroName 'Ubuntu-24.04' -LinuxUser 'claude' } | Should -Throw '*non-claude-fix distro*'
        { Invoke-WslSandboxIsolationProbe -DistroName 'claude-fix-sandbox' -LinuxUser '../root' } | Should -Throw '*Invalid sandbox Linux username*'

        # 3. Mount-ClaudeFixWslFolder rejects non-claude-fix distro or invalid Linux user without invoking wsl.exe.
        $safeHostDir = Join-Path $script:WorkRoot 'mount-src'
        New-Item -ItemType Directory -Path $safeHostDir -Force | Out-Null
        Mock -ModuleName SandboxWsl -CommandName Invoke-WslSandboxCommand -MockWith {
            throw 'Invoke-WslSandboxCommand should not be called for invalid sandbox identity.'
        }

        Mock -ModuleName SandboxWsl -CommandName Get-ClaudeFixWslSandboxStatus -MockWith {
            [pscustomobject]@{
                DistroExists = $true
                DistroName   = 'Ubuntu-24.04'
                LinuxUser    = 'claude'
            }
        }
        { Mount-ClaudeFixWslFolder -HostPath $safeHostDir -InstallRoot $script:InstallRoot -ProfilesRoot $script:ProfilesRoot } | Should -Throw '*non-claude-fix distro*'

        Mock -ModuleName SandboxWsl -CommandName Get-ClaudeFixWslSandboxStatus -MockWith {
            [pscustomobject]@{
                DistroExists = $true
                DistroName   = 'claude-fix-sandbox'
                LinuxUser    = '../root'
            }
        }
        { Mount-ClaudeFixWslFolder -HostPath $safeHostDir -InstallRoot $script:InstallRoot -ProfilesRoot $script:ProfilesRoot } | Should -Throw '*Invalid sandbox Linux username*'

        # 4. Dismount-ClaudeFixWslFolder refuses tampered guestPath outside /home/<user>/workspace/<name>.
        foreach ($badGuestPath in @('/etc', '/home/claude/workspace/../etc')) {
            @{
                schemaVersion = 1
                profilesRoot  = $paths.ProfilesRoot
                sandbox       = @{
                    wslDistroName = 'claude-fix-sandbox'
                    wslUser       = 'claude'
                    baseDistro    = 'Ubuntu-24.04'
                    mounts        = @(
                        @{
                            name      = 'evil'
                            hostPath  = $safeHostDir
                            guestPath = $badGuestPath
                            readOnly  = $false
                        }
                    )
                }
                profiles      = @()
            } | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $paths.ConfigPath -Encoding UTF8

            Mock -ModuleName SandboxWsl -CommandName Get-ClaudeFixWslSandboxStatus -MockWith {
                [pscustomobject]@{
                    DistroExists = $true
                    DistroName   = 'claude-fix-sandbox'
                    LinuxUser    = 'claude'
                }
            }
            { Dismount-ClaudeFixWslFolder -MountNameOrPath 'evil' -InstallRoot $script:InstallRoot -ProfilesRoot $script:ProfilesRoot } | Should -Throw '*unmanaged sandbox guest path*'
        }

        Assert-MockCalled -ModuleName SandboxWsl -CommandName Invoke-WslSandboxCommand -Times 0 -Exactly
    }

    It 'blocks mounting InstallRoot/ProfilesRoot subtrees and guards guest mount scripts against symlinks' {
        $installSub = Join-Path $script:InstallRoot 'app'
        $profilesSub = Join-Path $script:ProfilesRoot 'work'
        New-Item -ItemType Directory -Path $installSub, $profilesSub -Force | Out-Null

        Test-SafeSandboxMountHostPath -HostPath $script:InstallRoot -InstallRoot $script:InstallRoot -ProfilesRoot $script:ProfilesRoot | Should -BeFalse
        Test-SafeSandboxMountHostPath -HostPath $installSub -InstallRoot $script:InstallRoot -ProfilesRoot $script:ProfilesRoot | Should -BeFalse
        Test-SafeSandboxMountHostPath -HostPath $script:ProfilesRoot -InstallRoot $script:InstallRoot -ProfilesRoot $script:ProfilesRoot | Should -BeFalse
        Test-SafeSandboxMountHostPath -HostPath $profilesSub -InstallRoot $script:InstallRoot -ProfilesRoot $script:ProfilesRoot | Should -BeFalse

        $safeHostDir = Join-Path $script:WorkRoot 'mount-src-safe'
        New-Item -ItemType Directory -Path $safeHostDir -Force | Out-Null
        $script:CapturedMountArgs = @()
        $script:CapturedMountStdin = ''

        Mock -ModuleName SandboxWsl -CommandName Get-ClaudeFixWslSandboxStatus -MockWith {
            [pscustomobject]@{
                DistroExists = $true
                DistroName   = 'claude-fix-sandbox'
                LinuxUser    = 'claude'
            }
        }
        Mock -ModuleName SandboxWsl -CommandName Invoke-WslSandboxCommand -MockWith {
            param($Arguments, $StandardInput, $TimeoutMs)
            $null = $TimeoutMs
            $argArr = @($Arguments)
            if (($argArr -contains '-d') -and ([Array]::IndexOf($argArr, '--exec') -lt 0)) {
                throw 'Distro command must use --exec instead of -- login shell mode.'
            }
            foreach ($argItem in $argArr) {
                $null = ConvertTo-Win32CommandLineArgument -Argument $argItem
            }
            $script:CapturedMountArgs = $argArr
            $script:CapturedMountStdin = [string]$StandardInput
            return [pscustomobject]@{ Success = $true; ExitCode = 0; StdOut = ''; StdErr = '' }
        }

        $entry = Mount-ClaudeFixWslFolder -HostPath $safeHostDir -MountName 'safe-proj' -InstallRoot $script:InstallRoot -ProfilesRoot $script:ProfilesRoot
        $entry.guestPath | Should -Be '/home/claude/workspace/safe-proj'
        ($script:CapturedMountArgs -join ' ') | Should -Be ("-d claude-fix-sandbox -u root --exec /bin/bash -s -- {0} claude safe-proj 0" -f (Format-NormalizedPath -Path $safeHostDir))
        $script:CapturedMountStdin | Should -Match 'Refusing symlinked'
        $script:CapturedMountStdin | Should -Match 'realpath --'
        $script:CapturedMountStdin | Should -Match 'chown -h'
        $script:CapturedMountStdin | Should -Match 'id -u'
        $script:CapturedMountStdin | Should -Match 'mount -t drvfs'

        $spaceHostDir = Join-Path $script:WorkRoot 'My Project $1'
        New-Item -ItemType Directory -Path $spaceHostDir -Force | Out-Null
        $spaceEntry = Mount-ClaudeFixWslFolder -HostPath $spaceHostDir -MountName 'space-proj' -InstallRoot $script:InstallRoot -ProfilesRoot $script:ProfilesRoot
        $spaceEntry.guestPath | Should -Be '/home/claude/workspace/space-proj'
        $script:CapturedMountArgs[8] | Should -Be (Format-NormalizedPath -Path $spaceHostDir)

        $unmountRes = Dismount-ClaudeFixWslFolder -MountNameOrPath 'safe-proj' -InstallRoot $script:InstallRoot -ProfilesRoot $script:ProfilesRoot
        $unmountRes.GuestPath | Should -Be '/home/claude/workspace/safe-proj'
        ($script:CapturedMountArgs -join ' ') | Should -Be '-d claude-fix-sandbox -u root --exec /bin/bash -s -- /home/claude/workspace/safe-proj'
        $script:CapturedMountStdin | Should -Match 'Refusing symlink in sandbox unmount path'
        $script:CapturedMountStdin | Should -Match 'realpath --'
        $script:CapturedMountStdin | Should -Match 'umount "\$gp"'
    }

    It 'Enforces distro and linuxUser execution-boundary guards in Update-ClaudeFixWslSandbox and Get-WslSandboxClaudeCliStatus' {
        Mock -ModuleName SandboxWsl -CommandName Get-ClaudeFixWslSandboxStatus -MockWith {
            return [pscustomobject]@{
                DistroExists  = $true
                DistroRunning = $true
                DistroName    = 'Ubuntu-24.04'
                LinuxUser     = 'root'
            }
        }
        Mock -ModuleName SandboxWsl -CommandName Invoke-WslSandboxCommand -MockWith {
            throw 'Invoke-WslSandboxCommand must not be invoked for invalid distro or root user.'
        }

        $cliStatus = Get-WslSandboxClaudeCliStatus -InstallRoot $script:InstallRoot -ProfilesRoot $script:ProfilesRoot
        $cliStatus.Checked | Should -BeFalse
        $cliStatus.Installed | Should -BeFalse

        { Update-ClaudeFixWslSandbox -InstallRoot $script:InstallRoot -ProfilesRoot $script:ProfilesRoot } | Should -Throw '*non-claude-fix distro*'
    }
}
