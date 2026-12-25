# Copyright (c) 2026 Shazron Abdullah (shaztechio)
# SPDX-License-Identifier: MIT

BeforeAll {
    $script:DiscoveryModule = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\src\PowerShell\ClaudeDiscovery.psm1')).Path
    Import-Module $script:DiscoveryModule -Force
}

Describe 'Get-ClaudeDesktopInstallation discovery priority' {
    BeforeEach {
        $script:Root = Join-Path $TestDrive ('disc-' + [guid]::NewGuid().ToString('N'))
        $script:WinApps = Join-Path $script:Root 'WindowsApps'
        $script:LegacyRoot = Join-Path $script:Root 'AnthropicClaude'
        $script:MsixV1 = Join-Path $script:Root 'MsixV1'
        $script:MsixV2 = Join-Path $script:Root 'MsixV2'
        New-Item -ItemType Directory -Path $script:WinApps, $script:LegacyRoot, (Join-Path $script:MsixV1 'app'), (Join-Path $script:MsixV2 'app') -Force | Out-Null
    }

    It 'Prefers ManualOverride over Alias, MsixDirect, and Legacy when valid' {
        $overrideExe = Join-Path $script:Root 'custom\Claude.exe'
        New-Item -ItemType Directory -Path (Split-Path $overrideExe -Parent) -Force | Out-Null
        Set-Content -LiteralPath $overrideExe -Value ''
        Set-Content -LiteralPath (Join-Path $script:WinApps 'claude-desktop.exe') -Value ''

        $res = Get-ClaudeDesktopInstallation `
            -ManualOverridePath $overrideExe `
            -WindowsAppsDir $script:WinApps `
            -LegacyRoot $script:LegacyRoot `
            -SkipAppxLookup

        $res.Selected.Kind | Should -Be 'ManualOverride'
        $res.Selected.Path | Should -Be $overrideExe
        $res.ManualOverride.Valid | Should -BeTrue
    }

    It 'Reads AppxManifest.xml alias and prefers claude-desktop.exe over Claude.exe' {
        $manifest = @'
<?xml version="1.0" encoding="utf-8"?>
<Package xmlns="http://schemas.microsoft.com/appx/manifest/foundation/windows10"
         xmlns:uap3="http://schemas.microsoft.com/appx/manifest/uap/windows10/3"
         xmlns:uap5="http://schemas.microsoft.com/appx/manifest/uap/windows10/5">
  <Applications>
    <Application Id="Claude" Executable="app\Claude.exe">
      <Extensions>
        <uap3:Extension Category="windows.protocol">
          <uap3:Protocol Name="claude" Parameters="-- &quot;%1&quot;" />
        </uap3:Extension>
        <uap5:Extension Category="windows.appExecutionAlias" Executable="app\Claude.exe">
          <uap5:AppExecutionAlias>
            <uap5:ExecutionAlias Alias="claude-desktop.exe" />
          </uap5:AppExecutionAlias>
        </uap5:Extension>
      </Extensions>
    </Application>
  </Applications>
</Package>
'@
        Set-Content -LiteralPath (Join-Path $script:MsixV2 'AppxManifest.xml') -Value $manifest -Encoding UTF8
        Set-Content -LiteralPath (Join-Path $script:MsixV2 'app\Claude.exe') -Value ''
        Set-Content -LiteralPath (Join-Path $script:WinApps 'claude-desktop.exe') -Value ''
        Set-Content -LiteralPath (Join-Path $script:WinApps 'Claude.exe') -Value ''

        $fakePkgs = @(
            [pscustomobject]@{ Name = 'Claude'; Version = '19.56994.1.0'; PackageFamilyName = 'Claude_pzs8sxrjxfjjc'; InstallLocation = $script:MsixV2 }
        )

        $res = Get-ClaudeDesktopInstallation `
            -WindowsAppsDir $script:WinApps `
            -LegacyRoot $script:LegacyRoot `
            -AppxPackages $fakePkgs

        $res.Selected.Kind | Should -Be 'MsixAlias'
        $res.Selected.Path | Should -Be (Join-Path $script:WinApps 'claude-desktop.exe')
        $res.Selected.ProtocolParams | Should -Be '-- "%1"'
        $res.Selected.Version | Should -Be '19.56994.1.0'
    }

    It 'Falls back to highest-version MsixDirect when no alias exists' {
        Set-Content -LiteralPath (Join-Path $script:MsixV1 'app\Claude.exe') -Value ''
        Set-Content -LiteralPath (Join-Path $script:MsixV2 'app\Claude.exe') -Value ''

        $fakePkgs = @(
            [pscustomobject]@{ Name = 'Claude'; Version = '3.1623.0.0'; PackageFamilyName = 'Claude_old'; InstallLocation = $script:MsixV1 },
            [pscustomobject]@{ Name = 'Claude'; Version = '19.56994.1.0'; PackageFamilyName = 'Claude_new'; InstallLocation = $script:MsixV2 }
        )

        $res = Get-ClaudeDesktopInstallation `
            -WindowsAppsDir $script:WinApps `
            -LegacyRoot $script:LegacyRoot `
            -AppxPackages $fakePkgs

        $res.Selected.Kind | Should -Be 'MsixDirect'
        $res.Selected.Path | Should -Be (Join-Path $script:MsixV2 'app\Claude.exe')
        $res.Selected.Version | Should -Be '19.56994.1.0'
    }

    It 'Falls back to highest-version Legacy install when no MSIX or alias exists' {
        $leg1 = Join-Path $script:LegacyRoot 'app-0.9.1'
        $leg2 = Join-Path $script:LegacyRoot 'app-0.10.2'
        New-Item -ItemType Directory -Path $leg1, $leg2 -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $leg1 'Claude.exe') -Value ''
        Set-Content -LiteralPath (Join-Path $leg2 'Claude.exe') -Value ''

        $res = Get-ClaudeDesktopInstallation `
            -WindowsAppsDir $script:WinApps `
            -LegacyRoot $script:LegacyRoot `
            -SkipAppxLookup

        $res.Selected.Kind | Should -Be 'Legacy'
        $res.Selected.Path | Should -Be (Join-Path $leg2 'Claude.exe')
        $res.Selected.Version | Should -Be '0.10.2'
    }
}

Describe 'Resolve-ClaudeCodeCli and Test-IsClaudeDesktopExecutablePath' {
    It 'Detects WindowsApps alias shadowing and resolves real Claude Code CLI' {
        $winApps = 'C:\Users\Test\AppData\Local\Microsoft\WindowsApps'
        $wingetCli = 'C:\Users\Test\AppData\Local\Microsoft\WinGet\Packages\Anthropic.ClaudeCode\claude.exe'

        $shadowed = Resolve-ClaudeCodeCli -CommandSources @((Join-Path $winApps 'Claude.exe'), $wingetCli) -WindowsAppsDir $winApps
        $shadowed.Found | Should -BeTrue
        $shadowed.Path | Should -Be $wingetCli
        $shadowed.ShadowedByWindowsApps | Should -BeTrue
        $shadowed.ShadowingPath | Should -Be (Join-Path $winApps 'Claude.exe')

        $clean = Resolve-ClaudeCodeCli -CommandSources @($wingetCli) -WindowsAppsDir $winApps
        $clean.Found | Should -BeTrue
        $clean.Path | Should -Be $wingetCli
        $clean.ShadowedByWindowsApps | Should -BeFalse
    }

    It 'Excludes bundled claude-code and WinGet Claude Code binaries from Desktop process checks' {
        Test-IsClaudeDesktopExecutablePath -ExecutablePath 'C:\Program Files\WindowsApps\Claude_19.56994.1.0_x64__pzs8sxrjxfjjc\app\claude.exe' | Should -BeTrue
        Test-IsClaudeDesktopExecutablePath -ExecutablePath 'C:\Users\Test\AppData\Local\Claude-Data\claude_pzs8sxrjxfjjc\claude-code\2.1.355\abc\claude.exe' | Should -BeFalse
        Test-IsClaudeDesktopExecutablePath -ExecutablePath 'C:\Users\Test\AppData\Local\Microsoft\WinGet\Packages\Anthropic.ClaudeCode_Microsoft.Winget.Source_8wekyb3d8bbwe\claude.exe' | Should -BeFalse
    }
}

Describe 'Test-ProfileLockfile' {
    It 'Reports missing, unlocked, and exclusively locked lockfiles accurately' {
        $dir = Join-Path $TestDrive ('lock-' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $dir -Force | Out-Null

        $missing = Test-ProfileLockfile -UserDataDir $dir
        $missing.Exists | Should -BeFalse
        $missing.IsRunning | Should -BeFalse

        $lockPath = Join-Path $dir 'lockfile'
        Set-Content -LiteralPath $lockPath -Value ''

        $unlocked = Test-ProfileLockfile -UserDataDir $dir
        $unlocked.Exists | Should -BeTrue
        $unlocked.IsRunning | Should -BeFalse

        $fs = [System.IO.File]::Open($lockPath, [System.IO.FileMode]::Open, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
        try {
            $locked = Test-ProfileLockfile -UserDataDir $dir
            $locked.Exists | Should -BeTrue
            $locked.IsRunning | Should -BeTrue
        }
        finally {
            $fs.Close()
        }
    }
}

Describe 'Find-DefaultClaudeIconSource' {
    BeforeEach {
        $script:IconRoot = Join-Path $TestDrive ('icon-disc-' + [guid]::NewGuid().ToString('N'))
        $script:IconWinApps = Join-Path $script:IconRoot 'WindowsApps'
        $script:IconLegacy = Join-Path $script:IconRoot 'AnthropicClaude'
        $script:IconMsix = Join-Path $script:IconRoot 'MsixPkg'
        New-Item -ItemType Directory -Path $script:IconWinApps, $script:IconLegacy, (Join-Path $script:IconMsix 'app'), (Join-Path $script:IconMsix 'assets') -Force | Out-Null
    }

    It 'Prefers 256px unplated MSIX PNG asset when present' {
        $unplated = Join-Path $script:IconMsix 'assets\Square44x44Logo.targetsize-256_altform-unplated.png'
        $plated = Join-Path $script:IconMsix 'assets\Square44x44Logo.targetsize-256.png'
        Set-Content -LiteralPath $unplated -Value 'png'
        Set-Content -LiteralPath $plated -Value 'png'
        Set-Content -LiteralPath (Join-Path $script:IconMsix 'app\Claude.exe') -Value ''

        $fakePkgs = @(
            [pscustomobject]@{ Name = 'Claude'; Version = '20.3155.1.0'; PackageFamilyName = 'Claude_pzs8sxrjxfjjc'; InstallLocation = $script:IconMsix }
        )

        $res = Find-DefaultClaudeIconSource `
            -WindowsAppsDir $script:IconWinApps `
            -LegacyRoot $script:IconLegacy `
            -AppxPackages $fakePkgs

        $res.Found | Should -BeTrue
        $res.Kind | Should -Be 'MsixAsset'
        $res.Path | Should -Be $unplated
    }

    It 'Falls back to real executable resource when MSIX assets are absent' {
        $legDir = Join-Path $script:IconLegacy 'app-1.2.3'
        New-Item -ItemType Directory -Path $legDir -Force | Out-Null
        $legExe = Join-Path $legDir 'Claude.exe'
        Set-Content -LiteralPath $legExe -Value ''

        $res = Find-DefaultClaudeIconSource `
            -WindowsAppsDir $script:IconWinApps `
            -LegacyRoot $script:IconLegacy `
            -SkipAppxLookup

        $res.Found | Should -BeTrue
        $res.Kind | Should -Be 'ExecutableResource'
        $res.Path | Should -Be $legExe
    }

    It 'Returns Found=false when no Claude Desktop installation exists' {
        $res = Find-DefaultClaudeIconSource `
            -WindowsAppsDir $script:IconWinApps `
            -LegacyRoot $script:IconLegacy `
            -SkipAppxLookup

        $res.Found | Should -BeFalse
        $res.Path | Should -BeNullOrEmpty
    }
}
