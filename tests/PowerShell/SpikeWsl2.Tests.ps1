# Copyright (c) 2026 Shazron Abdullah (shaztechio)
# SPDX-License-Identifier: MIT

#Requires -Version 5.1

Describe 'Phase 0 WSL2 Sandbox Spike (scripts/spike-wsl2.ps1)' {
    BeforeAll {
        $script:RepoRoot = Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent
        $script:SpikeScript = Join-Path $script:RepoRoot 'scripts\spike-wsl2.ps1'
        . $script:SpikeScript
    }

    Context 'Distro name validation and safety guard' {
        It 'accepts valid claude-fix-* spike distro names' {
            Test-ValidWslDistroName -Name 'claude-fix-wsl-spike' -RequireClaudeFixPrefix | Should -BeTrue
            Test-ValidWslDistroName -Name 'claude-fix-sandbox' -RequireClaudeFixPrefix | Should -BeTrue
        }

        It 'rejects user distros without claude-fix- prefix when prefix is required' {
            Test-ValidWslDistroName -Name 'Ubuntu' -RequireClaudeFixPrefix | Should -BeFalse
            Test-ValidWslDistroName -Name 'Ubuntu-24.04' -RequireClaudeFixPrefix | Should -BeFalse
            Test-ValidWslDistroName -Name 'Debian' -RequireClaudeFixPrefix | Should -BeFalse
        }

        It 'rejects shell metacharacters, spaces, and uppercase names' {
            Test-ValidWslDistroName -Name 'claude-fix-bad;rm' -RequireClaudeFixPrefix | Should -BeFalse
            Test-ValidWslDistroName -Name 'claude-fix bad' -RequireClaudeFixPrefix | Should -BeFalse
            Test-ValidWslDistroName -Name 'Claude-Fix-Spike' -RequireClaudeFixPrefix | Should -BeFalse
        }
    }

    Context 'Hardened /etc/wsl.conf generation' {
        It 'enforces automount=false, interop=false, appendWindowsPath=false, systemd=true, and default user' {
            $conf = Get-HardenedWslConfContent -LinuxUser 'claude'
            $conf | Should -Match '\[boot\]\nsystemd=true'
            $conf | Should -Match '\[automount\]\nenabled=false'
            $conf | Should -Match '\[interop\]\nenabled=false\nappendWindowsPath=false'
            $conf | Should -Match '\[user\]\ndefault=claude'
            ($conf.IndexOf("`r") -lt 0) | Should -BeTrue
        }

        It 'rejects unsafe Linux usernames' {
            { Get-HardenedWslConfContent -LinuxUser 'root;id' } | Should -Throw
        }

        It 'generates launcher wrapper with per-profile XDG dirs, Wayland flag, and basic password store' {
            $scriptText = Get-WslSpikeLauncherScriptContent
            $scriptText | Should -Match 'XDG_CONFIG_HOME='
            $scriptText | Should -Match 'XDG_CACHE_HOME='
            $scriptText | Should -Match 'XDG_DATA_HOME='
            $scriptText | Should -Match '--password-store=basic'
            $scriptText | Should -Match '--ozone-platform=wayland'
            ($scriptText.IndexOf("`r") -lt 0) | Should -BeTrue
        }

        It 'generates xdg-open clipboard bridge restricted to HTTP(S) URLs' {
            $xdgText = Get-WslXdgOpenBridgeScriptContent
            $xdgText | Should -Match '\^https\?://'
            $xdgText | Should -Match 'wl-copy'
            $xdgText | Should -Match 'zenity'
            ($xdgText.IndexOf("`r") -lt 0) | Should -BeTrue
        }
    }

    Context 'Global .wslconfig privacy inspection' {
        It 'reports safe NAT defaults when .wslconfig does not exist' {
            $missingPath = Join-Path $TestDrive 'missing.wslconfig'
            $res = Get-WslConfigPrivacyStatus -WslConfigPath $missingPath
            $res.Exists | Should -BeFalse
            $res.IsMirrored | Should -BeFalse
            $res.NetworkingMode | Should -Be 'nat (default)'
        }

        It 'detects networkingMode=mirrored and nestedVirtualization=true' {
            $cfgPath = Join-Path $TestDrive 'mirrored.wslconfig'
            @(
                '# Comment',
                '[wsl2]',
                'networkingMode = mirrored # exposes host ports',
                'nestedVirtualization = true'
            ) | Set-Content -LiteralPath $cfgPath -Encoding UTF8

            $res = Get-WslConfigPrivacyStatus -WslConfigPath $cfgPath
            $res.Exists | Should -BeTrue
            $res.IsMirrored | Should -BeTrue
            $res.NetworkingMode | Should -Be 'mirrored'
            $res.NestedVirtualization | Should -Be 'true'
        }
    }

    Context 'WSL output normalization and launch argument building' {
        It 'strips UTF-16LE NUL bytes and BOM from wsl.exe output' {
            $raw = ([string][char]0xFEFF) + "U" + ([char]0) + "b" + ([char]0) + "u" + ([char]0) + "n" + ([char]0) + "t" + ([char]0) + "u`r`n"
            ConvertTo-WslNormalizedText -RawText $raw | Should -Be "Ubuntu`n"
        }

        It 'builds safe direct-argv launch arguments without a shell using --exec' {
            $argsNoUri = Format-WslLaunchArgumentList -TargetDistroName 'claude-fix-wsl-spike' -ProfileSlug 'profile-a'
            $argsNoUri | Should -Be '-d claude-fix-wsl-spike -u claude --exec /usr/local/bin/claude-fix-spike-launch profile-a'

            $argsWithUri = Format-WslLaunchArgumentList -TargetDistroName 'claude-fix-wsl-spike' -ProfileSlug 'profile-a' -ClaudeUri 'claude://oauth/callback?code=abc&state=123'
            $argsWithUri | Should -Be '-d claude-fix-wsl-spike -u claude --exec /usr/local/bin/claude-fix-spike-launch profile-a -- "claude://oauth/callback?code=abc&state=123"'
        }

        It 'rejects non-claude URIs, whitespace/control chars, and invalid slugs' {
            { Format-WslLaunchArgumentList -TargetDistroName 'claude-fix-wsl-spike' -ProfileSlug 'profile-a' -ClaudeUri 'https://evil.example' } | Should -Throw
            { Format-WslLaunchArgumentList -TargetDistroName 'claude-fix-wsl-spike' -ProfileSlug 'profile-a' -ClaudeUri 'claude://bad uri' } | Should -Throw
            { Format-WslLaunchArgumentList -TargetDistroName 'claude-fix-wsl-spike' -ProfileSlug 'bad;slug' } | Should -Throw
            { Format-WslLaunchArgumentList -TargetDistroName 'Ubuntu' -ProfileSlug 'profile-a' } | Should -Throw
        }
    }

    Context 'WSL provisioning arguments and report redaction' {
        It 'builds native wsl --install arguments for Ubuntu-24.04 by default' {
            $argsDefault = Get-WslProvisionArgumentList -TargetDistroName 'claude-fix-wsl-spike' -InstallDir 'C:\Temp\distro'
            ($argsDefault -join ' ') | Should -Be '--install Ubuntu-24.04 --name claude-fix-wsl-spike --location C:\Temp\distro --no-launch --version 2'
        }

        It 'uses --from-file for local .wsl packages and --import for .tar.gz archives' {
            $argsWsl = Get-WslProvisionArgumentList -TargetDistroName 'claude-fix-wsl-spike' -InstallDir 'C:\Temp\distro' -LocalImagePath 'C:\Images\ubuntu.wsl'
            ($argsWsl -join ' ') | Should -Be '--install --from-file C:\Images\ubuntu.wsl --name claude-fix-wsl-spike --location C:\Temp\distro --no-launch --version 2'

            $argsTar = Get-WslProvisionArgumentList -TargetDistroName 'claude-fix-wsl-spike' -InstallDir 'C:\Temp\distro' -LocalImagePath 'C:\Images\ubuntu.tar.gz'
            ($argsTar -join ' ') | Should -Be '--import claude-fix-wsl-spike C:\Temp\distro C:\Images\ubuntu.tar.gz --version 2'
        }

        It 'rejects unsafe BaseDistro or non-claude-fix target distro names' {
            { Get-WslProvisionArgumentList -TargetDistroName 'Ubuntu-24.04' -InstallDir 'C:\Temp\distro' } | Should -Throw
            { Get-WslProvisionArgumentList -TargetDistroName 'claude-fix-wsl-spike' -InstallDir 'C:\Temp\distro' -BaseDistroName 'Ubuntu;bad' } | Should -Throw
        }

        It 'resolves .wsl URL and SHA256 from Microsoft DistributionInfo.json' {
            $shaAmd = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa'
            $shaArm = 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb'
            $manifest = (@{
                ModernDistributions = @{
                    Ubuntu = @(
                        @{
                            Name     = 'Ubuntu-24.04'
                            Amd64Url = @{ Url = 'https://releases.ubuntu.com/24.04/ubuntu-24.04.2-wsl-amd64.wsl'; Sha256 = $shaAmd }
                            Arm64Url = @{ Url = 'https://cdimages.ubuntu.com/releases/24.04/release/ubuntu-24.04.2-wsl-arm64.wsl'; Sha256 = $shaArm }
                        }
                    )
                }
            } | ConvertTo-Json -Depth 6 | ConvertFrom-Json)

            $amd = Resolve-WslImageFromDistributionInfo -ManifestObject $manifest -BaseDistroName 'Ubuntu-24.04' -Architecture 'AMD64'
            $amd.FileName | Should -Be 'ubuntu-24.04.2-wsl-amd64.wsl'
            $amd.Sha256 | Should -Be $shaAmd

            $arm = Resolve-WslImageFromDistributionInfo -ManifestObject $manifest -BaseDistroName 'Ubuntu-24.04' -Architecture 'ARM64'
            $arm.FileName | Should -Be 'ubuntu-24.04.2-wsl-arm64.wsl'
            $arm.Sha256 | Should -Be $shaArm
        }

        It 'resolves .wsl image from Canonical SHA256SUMS fallback lines' {
            $sha = '1234567890abcdef1234567890abcdef1234567890abcdef1234567890abcdef'
            $lines = @(
                '0000000000000000000000000000000000000000000000000000000000000000 *ubuntu-24.04.2-desktop-amd64.iso',
                ($sha + ' *ubuntu-24.04.2-wsl-amd64.wsl')
            )
            $res = Resolve-UbuntuImageFromReleaseSum -Sha256Lines $lines -BaseUrl 'https://releases.ubuntu.com/24.04' -Architecture 'AMD64'
            $res.FileName | Should -Be 'ubuntu-24.04.2-wsl-amd64.wsl'
            $res.Url | Should -Be 'https://releases.ubuntu.com/24.04/ubuntu-24.04.2-wsl-amd64.wsl'
            $res.Sha256 | Should -Be $sha
        }

        It 'redacts USERPROFILE and username from saved report lines' {
            $line = 'File: C:\Users\alice\AppData\Local\Temp\claude-fix-wsl-spike\report.md'
            $redacted = Format-RedactedReportLine -Line $line -UserProfile 'C:\Users\alice' -UserName 'alice'
            $redacted | Should -Be 'File: %USERPROFILE%\AppData\Local\Temp\claude-fix-wsl-spike\report.md'
        }

        It 'blocks protected directories in Test-SafeDeletionPath' {
            Test-SafeDeletionPath -Path 'C:\' | Should -BeFalse
            Test-SafeDeletionPath -Path $env:USERPROFILE | Should -BeFalse
            Test-SafeDeletionPath -Path $env:TEMP | Should -BeFalse
            Test-SafeDeletionPath -Path (Join-Path $env:TEMP 'claude-fix-wsl-spike') | Should -BeTrue
        }
    }
}
