# Copyright (c) 2026 Shazron Abdullah (shaztechio)
# SPDX-License-Identifier: MIT

BeforeAll {
    $script:RepoRoot = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..')).Path
    $script:CSharpRoot = Join-Path $script:RepoRoot 'src\CSharp'
    $script:CliScript = Join-Path $script:RepoRoot 'claude-fix.ps1'

    Import-Module (Join-Path $script:RepoRoot 'src\PowerShell\Config.psm1') -Force
    Import-Module (Join-Path $script:RepoRoot 'src\PowerShell\Compiler.psm1') -Force
    Import-Module (Join-Path $script:RepoRoot 'src\PowerShell\Profiles.psm1') -Force
    . $script:CliScript
}

Describe 'Find-DefaultClaudeDataDir priority' {
    BeforeEach {
        $script:Root = Join-Path $TestDrive ('def-' + [guid]::NewGuid().ToString('N'))
        $script:LocalApp = Join-Path $script:Root 'Local'
        $script:RoamingApp = Join-Path $script:Root 'Roaming'
        New-Item -ItemType Directory -Path $script:LocalApp, $script:RoamingApp -Force | Out-Null
    }

    It 'Prefers Claude-Data over MSIX LocalCache and skips migrated LocalCache folders' {
        $legacyDir = Join-Path $script:RoamingApp 'Claude'
        New-Item -ItemType Directory -Path $legacyDir -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $legacyDir 'Preferences') -Value '{}'

        $migratedLocalCache = Join-Path $script:LocalApp 'Packages\Claude_abc\LocalCache\Roaming\Claude'
        New-Item -ItemType Directory -Path $migratedLocalCache -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $migratedLocalCache '.user-data-left.claude_abc') -Value ''

        # Migrated LocalCache (without real state files) must be ignored in favor of LegacyAppData
        $resLegacy = Find-DefaultClaudeDataDir -LocalAppData $script:LocalApp -AppData $script:RoamingApp
        $resLegacy.Found | Should -BeTrue
        $resLegacy.Kind | Should -Be 'LegacyAppData'
        $resLegacy.Path | Should -Be $legacyDir

        # Real LocalCache takes precedence over LegacyAppData
        Set-Content -LiteralPath (Join-Path $migratedLocalCache 'Local State') -Value '{}'
        $resCache = Find-DefaultClaudeDataDir -LocalAppData $script:LocalApp -AppData $script:RoamingApp
        $resCache.Kind | Should -Be 'MsixLocalCache'
        $resCache.Path | Should -Be $migratedLocalCache

        # Current MSIX Claude-Data takes top precedence
        $claudeData = Join-Path $script:LocalApp 'Claude-Data\claude_pzs8sxrjxfjjc'
        New-Item -ItemType Directory -Path $claudeData -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $claudeData 'Local State') -Value '{}'
        $resData = Find-DefaultClaudeDataDir -LocalAppData $script:LocalApp -AppData $script:RoamingApp
        $resData.Kind | Should -Be 'MsixClaudeData'
        $resData.Path | Should -Be $claudeData
    }
}

Describe 'Managed profile lifecycle (create, compiled WinExe launch, remove, import-default)' {
    BeforeEach {
        $script:WorkRoot = Join-Path $TestDrive ('prof-' + [guid]::NewGuid().ToString('N'))
        $script:InstallRoot = Join-Path $script:WorkRoot '.claude-fix'
        $script:ProfilesRoot = Join-Path $script:WorkRoot 'Claude-Profiles'
        $script:StartMenu = Join-Path $script:WorkRoot 'StartMenu'
        $script:Desktop = Join-Path $script:WorkRoot 'Desktop'
        New-Item -ItemType Directory -Path $script:InstallRoot, $script:ProfilesRoot, $script:StartMenu, $script:Desktop -Force | Out-Null
    }

    It 'Creates profile, compiles WinExe launcher, executes it against a mock Claude.exe, and removes cleanly' {
        $cliCfgDir = Join-Path $script:WorkRoot 'claude-code-work'
        $created = New-ClaudeFixManagedProfile `
            -Name 'Work' `
            -InstallRoot $script:InstallRoot `
            -ProfilesRoot $script:ProfilesRoot `
            -ClaudeConfigDir $cliCfgDir `
            -Color '#4A90D9' `
            -IsolateLocalAppData `
            -StartMenuProgramsDir $script:StartMenu `
            -DesktopDir $script:Desktop `
            -CSharpSourceRoot $script:CSharpRoot `
            -UserProfile $script:WorkRoot

        $created.Created | Should -BeTrue
        $prof = $created.Profile
        Test-Path -LiteralPath $prof.launcherExePath -PathType Leaf | Should -BeTrue
        Test-Path -LiteralPath $prof.iconPath -PathType Leaf | Should -BeTrue
        Test-Path -LiteralPath $prof.userDataDir -PathType Container | Should -BeTrue
        Test-Path -LiteralPath $prof.localAppDataDir -PathType Container | Should -BeTrue
        Test-Path -LiteralPath $created.Artifacts.Shortcuts.StartMenuShortcut -PathType Leaf | Should -BeTrue
        Test-Path -LiteralPath $created.Artifacts.Shortcuts.DesktopShortcut -PathType Leaf | Should -BeTrue

        # Compile a lightweight mock Claude.exe that records argv + env vars to a probe file
        $probeFile = Join-Path $script:WorkRoot 'probe.txt'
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
                "CLAUDE_CONFIG_DIR=" + (Environment.GetEnvironmentVariable("CLAUDE_CONFIG_DIR") ?? ""),
                "LOCALAPPDATA=" + (Environment.GetEnvironmentVariable("LOCALAPPDATA") ?? "")
            });
        }
        return 0;
    }
}
'@ | Set-Content -LiteralPath $mockCs -Encoding UTF8
        $null = Invoke-CscCompile -SourceFiles @($mockCs) -OutputPath $mockExe -Target exe

        # Point config.json at MockClaude.exe and run the compiled claude-work.exe WinExe
        $paths = Get-ClaudeFixPath -InstallRoot $script:InstallRoot -ProfilesRoot $script:ProfilesRoot
        $cfg = Get-ClaudeFixConfig -ConfigPath $paths.ConfigPath -ProfilesRoot $paths.ProfilesRoot
        $cfg.claudeExePath = $mockExe
        Save-ClaudeFixConfig -Config $cfg -ConfigPath $paths.ConfigPath

        $env:CLAUDE_FIX_PROBE_FILE = $probeFile
        try {
            $launchProc = Start-Process -FilePath $prof.launcherExePath -ArgumentList @('--no-reassert', '--silent', '--', 'claude://oauth/callback?code=abc&state=123') -PassThru -Wait
            $launchProc.ExitCode | Should -Be 0
        }
        finally {
            Remove-Item Env:CLAUDE_FIX_PROBE_FILE -ErrorAction SilentlyContinue
        }

        Test-Path -LiteralPath $probeFile -PathType Leaf | Should -BeTrue
        $probeLines = Get-Content -LiteralPath $probeFile
        $probeLines[0] | Should -Be ('ARGS=--user-data-dir=' + $prof.userDataDir + '|--|claude://oauth/callback?code=abc&state=123')
        $probeLines[1] | Should -Be ('CLAUDE_CONFIG_DIR=' + $cliCfgDir)
        $probeLines[2] | Should -Be ('LOCALAPPDATA=' + $prof.localAppDataDir)

        # Verify launcher updated state.json
        $state = Get-ClaudeFixState -StatePath $paths.StatePath
        $state.lastUsedProfile | Should -Be 'work'

        # Verify remove refuses --purge-data when lockfile is held
        $lockPath = Join-Path $prof.userDataDir 'lockfile'
        Set-Content -LiteralPath $lockPath -Value ''
        $fs = [System.IO.File]::Open($lockPath, [System.IO.FileMode]::Open, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
        try {
            { Remove-ClaudeFixManagedProfile -NameOrSlug 'Work' -InstallRoot $script:InstallRoot -ProfilesRoot $script:ProfilesRoot -PurgeData -StartMenuProgramsDir $script:StartMenu -DesktopDir $script:Desktop } | Should -Throw
        }
        finally {
            $fs.Close()
        }

        # Remove with --purge-data once unlocked
        $rem = Remove-ClaudeFixManagedProfile `
            -NameOrSlug 'Work' `
            -InstallRoot $script:InstallRoot `
            -ProfilesRoot $script:ProfilesRoot `
            -PurgeData `
            -StartMenuProgramsDir $script:StartMenu `
            -DesktopDir $script:Desktop

        $rem.Removed | Should -BeTrue
        $rem.PurgedData | Should -BeTrue
        Test-Path -LiteralPath $prof.launcherExePath | Should -BeFalse
        Test-Path -LiteralPath $prof.iconPath | Should -BeFalse
        Test-Path -LiteralPath $prof.userDataDir | Should -BeFalse
        (Get-ClaudeFixState -StatePath $paths.StatePath).lastUsedProfile | Should -BeNullOrEmpty
    }

    It 'Imports an existing default profile without modifying the source and skips lockfile' {
        $srcDir = Join-Path $script:WorkRoot 'DefaultClaudeData'
        New-Item -ItemType Directory -Path (Join-Path $srcDir 'Local Storage') -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $srcDir 'Preferences') -Value '{"theme":"dark"}'
        Set-Content -LiteralPath (Join-Path $srcDir 'Local Storage\session.txt') -Value 'data'
        Set-Content -LiteralPath (Join-Path $srcDir 'lockfile') -Value ''

        # Verify locked default profile refuses import
        $fs = [System.IO.File]::Open((Join-Path $srcDir 'lockfile'), [System.IO.FileMode]::Open, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
        try {
            { Import-ClaudeFixDefaultProfile -Name 'Personal' -SourceDataDir $srcDir -InstallRoot $script:InstallRoot -ProfilesRoot $script:ProfilesRoot -StartMenuProgramsDir $script:StartMenu -DesktopDir $script:Desktop -CSharpSourceRoot $script:CSharpRoot -UserProfile $script:WorkRoot } | Should -Throw
        }
        finally {
            $fs.Close()
        }

        $imp = Import-ClaudeFixDefaultProfile `
            -Name 'Personal' `
            -SourceDataDir $srcDir `
            -InstallRoot $script:InstallRoot `
            -ProfilesRoot $script:ProfilesRoot `
            -NoDesktop `
            -StartMenuProgramsDir $script:StartMenu `
            -DesktopDir $script:Desktop `
            -CSharpSourceRoot $script:CSharpRoot `
            -UserProfile $script:WorkRoot

        $imp.Imported | Should -BeTrue
        $imp.FilesCopied | Should -Be 2
        Test-Path -LiteralPath (Join-Path $imp.Profile.userDataDir 'Preferences') -PathType Leaf | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $imp.Profile.userDataDir 'Local Storage\session.txt') -PathType Leaf | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $imp.Profile.userDataDir 'lockfile') | Should -BeFalse
        Test-Path -LiteralPath (Join-Path $srcDir 'Preferences') -PathType Leaf | Should -BeTrue
        Test-Path -LiteralPath $imp.Profile.launcherExePath -PathType Leaf | Should -BeTrue
    }

    It 'Runs CLI create and remove end-to-end with isolated paths' {
        $createCode = Invoke-ClaudeFixCli -SubCommand 'create' -SubArgs @(
            'Alpha', 'Beta',
            '--no-desktop',
            '--install-root', $script:InstallRoot,
            '--profiles-root', $script:ProfilesRoot,
            '--start-menu-dir', $script:StartMenu,
            '--desktop-dir', $script:Desktop
        )
        $createCode | Should -Be 0

        $paths = Get-ClaudeFixPath -InstallRoot $script:InstallRoot -ProfilesRoot $script:ProfilesRoot
        $cfg = Get-ClaudeFixConfig -ConfigPath $paths.ConfigPath -ProfilesRoot $paths.ProfilesRoot
        @($cfg.profiles).Count | Should -Be 2

        # Remove Alpha without --purge-data: data dir preserved
        $alphaDir = (Get-ClaudeFixProfile -Config $cfg -NameOrSlug 'Alpha').userDataDir
        $remCode = Invoke-ClaudeFixCli -SubCommand 'remove' -SubArgs @(
            'Alpha',
            '--install-root', $script:InstallRoot,
            '--profiles-root', $script:ProfilesRoot,
            '--start-menu-dir', $script:StartMenu,
            '--desktop-dir', $script:Desktop
        )
        $remCode | Should -Be 0
        Test-Path -LiteralPath $alphaDir -PathType Container | Should -BeTrue
    }

    It 'Updates a profile icon via claude-fix icon (--color/--label, custom PNG, and --rebuild)' {
        $createCode = Invoke-ClaudeFixCli -SubCommand 'create' -SubArgs @(
            'Design',
            '--no-desktop',
            '--install-root', $script:InstallRoot,
            '--profiles-root', $script:ProfilesRoot,
            '--start-menu-dir', $script:StartMenu,
            '--desktop-dir', $script:Desktop
        )
        $createCode | Should -Be 0

        # Update color & label
        $colorCode = Invoke-ClaudeFixCli -SubCommand 'icon' -SubArgs @(
            'Design',
            '--color', '#2EA8A8',
            '--label', 'X',
            '--no-desktop',
            '--install-root', $script:InstallRoot,
            '--profiles-root', $script:ProfilesRoot,
            '--start-menu-dir', $script:StartMenu,
            '--desktop-dir', $script:Desktop
        )
        $colorCode | Should -Be 0

        $paths = Get-ClaudeFixPath -InstallRoot $script:InstallRoot -ProfilesRoot $script:ProfilesRoot
        $cfg = Get-ClaudeFixConfig -ConfigPath $paths.ConfigPath -ProfilesRoot $paths.ProfilesRoot
        $colorProfile = Get-ClaudeFixProfile -Config $cfg -NameOrSlug 'Design'
        $colorProfile.color | Should -Be '#2EA8A8'
        $colorIconPath = $colorProfile.iconPath
        $colorIconPath | Should -Match 'claude-design-[0-9a-f]{8}\.ico$'

        # Update from custom PNG image (must bust icon cache with a new hashed filename and remove old .ico)
        $pngPath = Join-Path $script:WorkRoot 'custom.png'
        Add-Type -AssemblyName System.Drawing
        $bmp = New-Object System.Drawing.Bitmap(32, 32)
        try {
            $g = [System.Drawing.Graphics]::FromImage($bmp)
            try { $g.Clear([System.Drawing.Color]::Coral) } finally { $g.Dispose() }
            $bmp.Save($pngPath, [System.Drawing.Imaging.ImageFormat]::Png)
        }
        finally {
            $bmp.Dispose()
        }

        $pngCode = Invoke-ClaudeFixCli -SubCommand 'icon' -SubArgs @(
            'Design', $pngPath,
            '--no-desktop',
            '--install-root', $script:InstallRoot,
            '--profiles-root', $script:ProfilesRoot,
            '--start-menu-dir', $script:StartMenu,
            '--desktop-dir', $script:Desktop
        )
        $pngCode | Should -Be 0

        $cfgAfterPng = Get-ClaudeFixConfig -ConfigPath $paths.ConfigPath -ProfilesRoot $paths.ProfilesRoot
        $pngIconPath = (Get-ClaudeFixProfile -Config $cfgAfterPng -NameOrSlug 'Design').iconPath
        $pngIconPath | Should -Not -Be $colorIconPath
        Test-Path -LiteralPath $pngIconPath -PathType Leaf | Should -BeTrue
        Test-Path -LiteralPath $colorIconPath | Should -BeFalse

        # Rebuild launcher keeping existing icon
        $rebuildCode = Invoke-ClaudeFixCli -SubCommand 'icon' -SubArgs @(
            'Design',
            '--rebuild',
            '--no-desktop',
            '--install-root', $script:InstallRoot,
            '--profiles-root', $script:ProfilesRoot,
            '--start-menu-dir', $script:StartMenu,
            '--desktop-dir', $script:Desktop
        )
        $rebuildCode | Should -Be 0
        Test-Path -LiteralPath (Join-Path $script:InstallRoot 'launchers\claude-design.exe') -PathType Leaf | Should -BeTrue

        # Apply --default icon (using an isolated default icon source PNG) and reject conflicting flags
        $defaultPng = Join-Path $script:WorkRoot 'claude-default.png'
        $bmp2 = New-Object System.Drawing.Bitmap(32, 32)
        try {
            $g2 = [System.Drawing.Graphics]::FromImage($bmp2)
            try { $g2.Clear([System.Drawing.Color]::DarkOrange) } finally { $g2.Dispose() }
            $bmp2.Save($defaultPng, [System.Drawing.Imaging.ImageFormat]::Png)
        }
        finally {
            $bmp2.Dispose()
        }

        $defRes = Set-ClaudeFixProfileIcon `
            -NameOrSlug 'Design' `
            -UseDefaultIcon `
            -DefaultIconSourcePath $defaultPng `
            -NoDesktop `
            -InstallRoot $script:InstallRoot `
            -ProfilesRoot $script:ProfilesRoot `
            -StartMenuProgramsDir $script:StartMenu `
            -DesktopDir $script:Desktop `
            -CSharpSourceRoot $script:CSharpRoot
        $defRes.Updated | Should -BeTrue
        $defRes.Profile.iconPath | Should -Not -Be $pngIconPath
        $defRes.Profile.iconPath | Should -Match 'claude-design-[0-9a-f]{8}\.ico$'
        Test-Path -LiteralPath $defRes.Profile.iconPath -PathType Leaf | Should -BeTrue
        Test-Path -LiteralPath $pngIconPath | Should -BeFalse

        { Set-ClaudeFixProfileIcon -NameOrSlug 'Design' -UseDefaultIcon -Color '#112233' -InstallRoot $script:InstallRoot -ProfilesRoot $script:ProfilesRoot -CSharpSourceRoot $script:CSharpRoot } | Should -Throw
    }

    It 'Protects special folders in Test-SafeProfilePurgePath, confines launcher/icon artifacts to launchers dir (SEC-12), and avoids sibling icon prefix collisions' {
        Test-SafeProfilePurgePath -Path ([System.Environment]::GetFolderPath('Desktop')) | Should -BeFalse
        Test-SafeProfilePurgePath -Path ([System.Environment]::GetFolderPath('MyDocuments')) | Should -BeFalse

        $work = New-ClaudeFixManagedProfile `
            -Name 'Work' `
            -InstallRoot $script:InstallRoot `
            -ProfilesRoot $script:ProfilesRoot `
            -NoDesktop `
            -StartMenuProgramsDir $script:StartMenu `
            -DesktopDir $script:Desktop `
            -CSharpSourceRoot $script:CSharpRoot `
            -UserProfile $script:WorkRoot

        $work2 = New-ClaudeFixManagedProfile `
            -Name 'Work 2' `
            -InstallRoot $script:InstallRoot `
            -ProfilesRoot $script:ProfilesRoot `
            -NoDesktop `
            -StartMenuProgramsDir $script:StartMenu `
            -DesktopDir $script:Desktop `
            -CSharpSourceRoot $script:CSharpRoot `
            -UserProfile $script:WorkRoot

        $work.Created | Should -BeTrue
        $work2Icon = $work2.Profile.iconPath
        Test-Path -LiteralPath $work2Icon -PathType Leaf | Should -BeTrue

        # Updating Work icon must NOT delete sibling Work 2 icon (prefix collision fix)
        $null = Set-ClaudeFixProfileIcon `
            -NameOrSlug 'Work' `
            -Color '#2EA8A8' `
            -NoDesktop `
            -InstallRoot $script:InstallRoot `
            -ProfilesRoot $script:ProfilesRoot `
            -StartMenuProgramsDir $script:StartMenu `
            -DesktopDir $script:Desktop `
            -CSharpSourceRoot $script:CSharpRoot
        Test-Path -LiteralPath $work2Icon -PathType Leaf | Should -BeTrue

        # Tamper config.json to point Work's launcherExePath and iconPath outside launchers\
        $outsideExe = Join-Path $script:WorkRoot 'outside-app.exe'
        $outsideIco = Join-Path $script:WorkRoot 'outside-doc.ico'
        Set-Content -LiteralPath $outsideExe -Value 'do-not-run-or-delete'
        Set-Content -LiteralPath $outsideIco -Value 'do-not-delete'

        $paths = Get-ClaudeFixPath -InstallRoot $script:InstallRoot -ProfilesRoot $script:ProfilesRoot
        $cfg = Get-ClaudeFixConfig -ConfigPath $paths.ConfigPath -ProfilesRoot $paths.ProfilesRoot
        $wp = Get-ClaudeFixProfile -Config $cfg -NameOrSlug 'work'
        $wp.launcherExePath = $outsideExe
        $wp.iconPath = $outsideIco
        Save-ClaudeFixConfig -Config $cfg -ConfigPath $paths.ConfigPath

        # Start-ClaudeFixProfile must refuse executing outside launchers\
        { Start-ClaudeFixProfile -NameOrSlug 'Work' -InstallRoot $script:InstallRoot -ProfilesRoot $script:ProfilesRoot } | Should -Throw '*SEC-12*'

        # Remove-ClaudeFixManagedProfile must NOT delete files outside launchers\ and must NOT delete Work 2's icon
        $null = Remove-ClaudeFixManagedProfile `
            -NameOrSlug 'Work' `
            -InstallRoot $script:InstallRoot `
            -ProfilesRoot $script:ProfilesRoot `
            -StartMenuProgramsDir $script:StartMenu `
            -DesktopDir $script:Desktop `
            -WarningAction SilentlyContinue

        Test-Path -LiteralPath $outsideExe -PathType Leaf | Should -BeTrue
        Test-Path -LiteralPath $outsideIco -PathType Leaf | Should -BeTrue
        Test-Path -LiteralPath $work2Icon -PathType Leaf | Should -BeTrue
    }

    It 'Renames a profile end-to-end (moves default data dir, updates LocalAppData, launcher, shortcuts, shims, state, and regenerates default badge)' {
        $cliCfgDir = Join-Path $script:WorkRoot 'claude-code-work'
        $mockCli = Join-Path $script:WorkRoot 'mock-claude-cli.cmd'
        Set-Content -LiteralPath $mockCli -Value '@echo off'

        $created = New-ClaudeFixManagedProfile `
            -Name 'Work' `
            -InstallRoot $script:InstallRoot `
            -ProfilesRoot $script:ProfilesRoot `
            -ClaudeConfigDir $cliCfgDir `
            -Color '#4A90D9' `
            -IsolateLocalAppData `
            -StartMenuProgramsDir $script:StartMenu `
            -DesktopDir $script:Desktop `
            -CSharpSourceRoot $script:CSharpRoot `
            -UserProfile $script:WorkRoot

        $oldProf = $created.Profile
        $oldIconHash = (Get-FileHash -LiteralPath $oldProf.iconPath -Algorithm SHA256).Hash
        $paths = Get-ClaudeFixPath -InstallRoot $script:InstallRoot -ProfilesRoot $script:ProfilesRoot
        $origCreatedAt = (Get-ClaudeFixProfile -Config (Get-ClaudeFixConfig -ConfigPath $paths.ConfigPath -ProfilesRoot $paths.ProfilesRoot) -NameOrSlug 'work').createdAt

        # Seed profile data, LocalAppData, CLI shims, state.json, and a sibling profile ("Work 2")
        Set-Content -LiteralPath (Join-Path $oldProf.userDataDir 'Preferences') -Value '{"account":"work"}'
        Set-Content -LiteralPath (Join-Path $oldProf.localAppDataDir 'marker.txt') -Value 'local'
        $null = New-ProfileCliShim -Slug 'work' -ClaudeConfigDir $cliCfgDir -BinDir $paths.BinDir -CliPath $mockCli
        $null = Update-ClaudeFixLastUsedProfile -Slug 'work' -StatePath $paths.StatePath

        $sibling = New-ClaudeFixManagedProfile `
            -Name 'Work 2' `
            -InstallRoot $script:InstallRoot `
            -ProfilesRoot $script:ProfilesRoot `
            -NoDesktop `
            -StartMenuProgramsDir $script:StartMenu `
            -DesktopDir $script:Desktop `
            -CSharpSourceRoot $script:CSharpRoot `
            -UserProfile $script:WorkRoot
        $siblingIcon = $sibling.Profile.iconPath

        # Refuse renaming while lockfile is held
        $lockPath = Join-Path $oldProf.userDataDir 'lockfile'
        Set-Content -LiteralPath $lockPath -Value ''
        $fs = [System.IO.File]::Open($lockPath, [System.IO.FileMode]::Open, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
        try {
            { Rename-ClaudeFixManagedProfile -NameOrSlug 'Work' -NewName 'Acme Corp' -InstallRoot $script:InstallRoot -ProfilesRoot $script:ProfilesRoot -StartMenuProgramsDir $script:StartMenu -DesktopDir $script:Desktop -CSharpSourceRoot $script:CSharpRoot -CliPath $mockCli } | Should -Throw '*running*'
        }
        finally {
            $fs.Close()
        }
        Remove-Item -LiteralPath $lockPath -Force

        # Perform rename
        $renamed = Rename-ClaudeFixManagedProfile `
            -NameOrSlug 'Work' `
            -NewName 'Acme Corp' `
            -InstallRoot $script:InstallRoot `
            -ProfilesRoot $script:ProfilesRoot `
            -StartMenuProgramsDir $script:StartMenu `
            -DesktopDir $script:Desktop `
            -CSharpSourceRoot $script:CSharpRoot `
            -CliPath $mockCli

        $renamed.Renamed | Should -BeTrue
        $renamed.OldName | Should -Be 'Work'
        $renamed.OldSlug | Should -Be 'work'
        $renamed.NewName | Should -Be 'Acme Corp'
        $renamed.NewSlug | Should -Be 'acme-corp'
        $renamed.DataDirMoved | Should -BeTrue
        $renamed.IconPreserved | Should -BeFalse
        $renamed.StateUpdated | Should -BeTrue
        $renamed.ShimsUpdated | Should -BeTrue

        $newProf = $renamed.Profile
        $newProf.createdAt | Should -Be $origCreatedAt
        $newProf.userDataDir | Should -Be (Join-Path $script:ProfilesRoot 'acme-corp')
        $newProf.localAppDataDir | Should -Be (Join-Path $script:ProfilesRoot 'acme-corp\LocalAppData')
        Test-Path -LiteralPath (Join-Path $newProf.userDataDir 'Preferences') -PathType Leaf | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $newProf.localAppDataDir 'marker.txt') -PathType Leaf | Should -BeTrue
        Test-Path -LiteralPath $oldProf.userDataDir | Should -BeFalse

        # Launcher, icon (regenerated badge), shortcuts, and sibling icon check
        Test-Path -LiteralPath $newProf.launcherExePath -PathType Leaf | Should -BeTrue
        Test-Path -LiteralPath $oldProf.launcherExePath | Should -BeFalse
        $newProf.iconPath | Should -Match 'claude-acme-corp-[0-9a-f]{8}\.ico$'
        Test-Path -LiteralPath $newProf.iconPath -PathType Leaf | Should -BeTrue
        Test-Path -LiteralPath $oldProf.iconPath | Should -BeFalse
        (Get-FileHash -LiteralPath $newProf.iconPath -Algorithm SHA256).Hash | Should -Not -Be $oldIconHash
        Test-Path -LiteralPath $siblingIcon -PathType Leaf | Should -BeTrue

        $newStartLnk = Join-Path $script:StartMenu 'Claude Fix\Claude (Acme Corp).lnk'
        $newDeskLnk = Join-Path $script:Desktop 'Claude (Acme Corp).lnk'
        Test-Path -LiteralPath $newStartLnk -PathType Leaf | Should -BeTrue
        Test-Path -LiteralPath $newDeskLnk -PathType Leaf | Should -BeTrue
        Test-Path -LiteralPath $created.Artifacts.Shortcuts.StartMenuShortcut | Should -BeFalse
        Test-Path -LiteralPath $created.Artifacts.Shortcuts.DesktopShortcut | Should -BeFalse
        Get-ShortcutAppUserModelId -ShortcutPath $newStartLnk | Should -Be 'ClaudeFix.Profile.acme-corp'

        # State and CLI shims updated
        (Get-ClaudeFixState -StatePath $paths.StatePath).lastUsedProfile | Should -Be 'acme-corp'
        Test-Path -LiteralPath (Join-Path $paths.BinDir 'claude-work.cmd') | Should -BeFalse
        Test-Path -LiteralPath (Join-Path $paths.BinDir 'claude-work.ps1') | Should -BeFalse
        Test-Path -LiteralPath (Join-Path $paths.BinDir 'claude-acme-corp.cmd') -PathType Leaf | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $paths.BinDir 'claude-acme-corp.ps1') -PathType Leaf | Should -BeTrue

        # Execute the newly compiled claude-acme-corp.exe against a mock Claude.exe
        $probeFile = Join-Path $script:WorkRoot 'rename-probe.txt'
        $mockCs = Join-Path $script:WorkRoot 'MockClaudeRename.cs'
        $mockExe = Join-Path $script:WorkRoot 'MockClaudeRename.exe'
        @'
using System;
using System.IO;
class MockClaudeRename {
    static int Main(string[] args) {
        string probe = Environment.GetEnvironmentVariable("CLAUDE_FIX_PROBE_FILE");
        if (!string.IsNullOrEmpty(probe)) {
            File.WriteAllLines(probe, new string[] {
                "ARGS=" + string.Join("|", args),
                "CLAUDE_CONFIG_DIR=" + (Environment.GetEnvironmentVariable("CLAUDE_CONFIG_DIR") ?? ""),
                "LOCALAPPDATA=" + (Environment.GetEnvironmentVariable("LOCALAPPDATA") ?? "")
            });
        }
        return 0;
    }
}
'@ | Set-Content -LiteralPath $mockCs -Encoding UTF8
        $null = Invoke-CscCompile -SourceFiles @($mockCs) -OutputPath $mockExe -Target exe

        $cfg = Get-ClaudeFixConfig -ConfigPath $paths.ConfigPath -ProfilesRoot $paths.ProfilesRoot
        $cfg.claudeExePath = $mockExe
        Save-ClaudeFixConfig -Config $cfg -ConfigPath $paths.ConfigPath

        $env:CLAUDE_FIX_PROBE_FILE = $probeFile
        try {
            $proc = Start-Process -FilePath $newProf.launcherExePath -ArgumentList @('--no-reassert', '--silent') -PassThru -Wait
            $proc.ExitCode | Should -Be 0
        }
        finally {
            Remove-Item Env:CLAUDE_FIX_PROBE_FILE -ErrorAction SilentlyContinue
        }

        $probeLines = Get-Content -LiteralPath $probeFile
        $probeLines[0] | Should -Be ('ARGS=--user-data-dir=' + $newProf.userDataDir)
        $probeLines[1] | Should -Be ('CLAUDE_CONFIG_DIR=' + $cliCfgDir)
        $probeLines[2] | Should -Be ('LOCALAPPDATA=' + $newProf.localAppDataDir)
    }

    It 'Preserves custom icons automatically, honors --keep-icon, --keep-data-dir, custom userDataDir, and supports case-only renames' {
        $pngPath = Join-Path $script:WorkRoot 'brand.png'
        Add-Type -AssemblyName System.Drawing
        $bmp = New-Object System.Drawing.Bitmap(32, 32)
        try {
            $g = [System.Drawing.Graphics]::FromImage($bmp)
            try { $g.Clear([System.Drawing.Color]::MediumSeaGreen) } finally { $g.Dispose() }
            $bmp.Save($pngPath, [System.Drawing.Imaging.ImageFormat]::Png)
        }
        finally {
            $bmp.Dispose()
        }

        # 1. Profile with custom PNG icon and --no-desktop
        $p1 = New-ClaudeFixManagedProfile `
            -Name 'brand' `
            -InstallRoot $script:InstallRoot `
            -ProfilesRoot $script:ProfilesRoot `
            -IconPath $pngPath `
            -NoDesktop `
            -StartMenuProgramsDir $script:StartMenu `
            -DesktopDir $script:Desktop `
            -CSharpSourceRoot $script:CSharpRoot `
            -UserProfile $script:WorkRoot

        $customHash = (Get-FileHash -LiteralPath $p1.Profile.iconPath -Algorithm SHA256).Hash

        # Case-only rename ("brand" -> "Brand") preserves slug, icon, and updates shortcut casing
        $caseRes = Rename-ClaudeFixManagedProfile `
            -NameOrSlug 'brand' `
            -NewName 'Brand' `
            -InstallRoot $script:InstallRoot `
            -ProfilesRoot $script:ProfilesRoot `
            -StartMenuProgramsDir $script:StartMenu `
            -DesktopDir $script:Desktop `
            -CSharpSourceRoot $script:CSharpRoot

        $caseRes.Renamed | Should -BeTrue
        $caseRes.NewName | Should -Be 'Brand'
        $caseRes.NewSlug | Should -Be 'brand'
        $caseRes.DataDirMoved | Should -BeFalse
        $caseRes.IconPreserved | Should -BeTrue
        (Get-FileHash -LiteralPath $caseRes.Profile.iconPath -Algorithm SHA256).Hash | Should -Be $customHash
        $actualLnkName = (Get-ChildItem -LiteralPath (Join-Path $script:StartMenu 'Claude Fix') -Filter 'Claude (*).lnk').Name
        $actualLnkName | Should -BeExactly 'Claude (Brand).lnk'
        Test-Path -LiteralPath (Join-Path $script:Desktop 'Claude (Brand).lnk') | Should -BeFalse

        # Rename to a different slug with --keep-data-dir still preserves custom icon and keeps old data dir
        $keepRes = Rename-ClaudeFixManagedProfile `
            -NameOrSlug 'Brand' `
            -NewName 'Partner' `
            -KeepDataDir `
            -InstallRoot $script:InstallRoot `
            -ProfilesRoot $script:ProfilesRoot `
            -StartMenuProgramsDir $script:StartMenu `
            -DesktopDir $script:Desktop `
            -CSharpSourceRoot $script:CSharpRoot

        $keepRes.DataDirMoved | Should -BeFalse
        $keepRes.Profile.userDataDir | Should -Be (Join-Path $script:ProfilesRoot 'brand')
        $keepRes.IconPreserved | Should -BeTrue
        (Get-FileHash -LiteralPath $keepRes.Profile.iconPath -Algorithm SHA256).Hash | Should -Be $customHash

        # 2. Profile with custom userDataDir is never moved, and --keep-icon preserves default badge
        $customDir = Join-Path $script:WorkRoot 'MyCustomData'
        $p2 = New-ClaudeFixManagedProfile `
            -Name 'Beta' `
            -InstallRoot $script:InstallRoot `
            -ProfilesRoot $script:ProfilesRoot `
            -UserDataDir $customDir `
            -NoDesktop `
            -StartMenuProgramsDir $script:StartMenu `
            -DesktopDir $script:Desktop `
            -CSharpSourceRoot $script:CSharpRoot `
            -UserProfile $script:WorkRoot

        $betaBadgeHash = (Get-FileHash -LiteralPath $p2.Profile.iconPath -Algorithm SHA256).Hash

        $keepBadgeRes = Rename-ClaudeFixManagedProfile `
            -NameOrSlug 'Beta' `
            -NewName 'Gamma' `
            -KeepIcon `
            -InstallRoot $script:InstallRoot `
            -ProfilesRoot $script:ProfilesRoot `
            -StartMenuProgramsDir $script:StartMenu `
            -DesktopDir $script:Desktop `
            -CSharpSourceRoot $script:CSharpRoot

        $keepBadgeRes.DataDirMoved | Should -BeFalse
        $keepBadgeRes.Profile.userDataDir | Should -Be $customDir
        $keepBadgeRes.IconPreserved | Should -BeTrue
        (Get-FileHash -LiteralPath $keepBadgeRes.Profile.iconPath -Algorithm SHA256).Hash | Should -Be $betaBadgeHash
    }

    It 'Validates rename errors and runs CLI rename with --json' {
        $null = Invoke-ClaudeFixCli -SubCommand 'create' -SubArgs @(
            'One', 'Two',
            '--no-desktop',
            '--install-root', $script:InstallRoot,
            '--profiles-root', $script:ProfilesRoot,
            '--start-menu-dir', $script:StartMenu,
            '--desktop-dir', $script:Desktop
        )

        # Missing arg returns exit code 2
        $badArgs = Invoke-ClaudeFixCli -SubCommand 'rename' -SubArgs @(
            'One',
            '--install-root', $script:InstallRoot,
            '--profiles-root', $script:ProfilesRoot
        )
        $badArgs | Should -Be 2

        # Collision with existing profile throws
        { Rename-ClaudeFixManagedProfile -NameOrSlug 'One' -NewName 'Two' -InstallRoot $script:InstallRoot -ProfilesRoot $script:ProfilesRoot -StartMenuProgramsDir $script:StartMenu -DesktopDir $script:Desktop -CSharpSourceRoot $script:CSharpRoot } | Should -Throw '*already exists*'

        # Invalid slug and reserved slug throw
        { Rename-ClaudeFixManagedProfile -NameOrSlug 'One' -NewName '!!!' -InstallRoot $script:InstallRoot -ProfilesRoot $script:ProfilesRoot -StartMenuProgramsDir $script:StartMenu -DesktopDir $script:Desktop -CSharpSourceRoot $script:CSharpRoot } | Should -Throw '*valid slug*'
        { Rename-ClaudeFixManagedProfile -NameOrSlug 'One' -NewName 'router' -InstallRoot $script:InstallRoot -ProfilesRoot $script:ProfilesRoot -StartMenuProgramsDir $script:StartMenu -DesktopDir $script:Desktop -CSharpSourceRoot $script:CSharpRoot } | Should -Throw '*valid slug*'

        # Same exact name throws
        { Rename-ClaudeFixManagedProfile -NameOrSlug 'One' -NewName 'One' -InstallRoot $script:InstallRoot -ProfilesRoot $script:ProfilesRoot -StartMenuProgramsDir $script:StartMenu -DesktopDir $script:Desktop -CSharpSourceRoot $script:CSharpRoot } | Should -Throw '*already has*'

        # Conflicting --keep-icon and --color throws
        { Rename-ClaudeFixManagedProfile -NameOrSlug 'One' -NewName 'Three' -KeepIcon -Color '#112233' -InstallRoot $script:InstallRoot -ProfilesRoot $script:ProfilesRoot -StartMenuProgramsDir $script:StartMenu -DesktopDir $script:Desktop -CSharpSourceRoot $script:CSharpRoot } | Should -Throw '*Cannot combine*'

        # Existing destination data folder blocks move unless --keep-data-dir
        $occupiedDir = Join-Path $script:ProfilesRoot 'occupied'
        New-Item -ItemType Directory -Path $occupiedDir -Force | Out-Null
        { Rename-ClaudeFixManagedProfile -NameOrSlug 'One' -NewName 'Occupied' -InstallRoot $script:InstallRoot -ProfilesRoot $script:ProfilesRoot -StartMenuProgramsDir $script:StartMenu -DesktopDir $script:Desktop -CSharpSourceRoot $script:CSharpRoot } | Should -Throw '*already exists*'

        # CLI rename with --json succeeds
        $cliOut = @(Invoke-ClaudeFixCli -SubCommand 'rename' -SubArgs @(
            'One', 'Primary',
            '--json',
            '--install-root', $script:InstallRoot,
            '--profiles-root', $script:ProfilesRoot,
            '--start-menu-dir', $script:StartMenu,
            '--desktop-dir', $script:Desktop
        ))
        $cliOut[-1] | Should -Be 0
        $parsed = ($cliOut[0..($cliOut.Count - 2)] -join "`n") | ConvertFrom-Json
        $parsed.Renamed | Should -BeTrue
        $parsed.OldName | Should -Be 'One'
        $parsed.NewName | Should -Be 'Primary'
        $parsed.NewSlug | Should -Be 'primary'
        $parsed.DataDirMoved | Should -BeTrue
    }

    It 'Enforces upfront batch create validation, cross-command userDataDir conflict guards, lockfile check on create, and non-empty target check on import-default' {
        $null = Invoke-ClaudeFixCli -SubCommand 'create' -SubArgs @(
            'Existing',
            '--no-desktop',
            '--install-root', $script:InstallRoot,
            '--profiles-root', $script:ProfilesRoot,
            '--start-menu-dir', $script:StartMenu,
            '--desktop-dir', $script:Desktop
        )

        # 1. Batch create with a conflict on the 2nd item must NOT create the 1st item
        $batchConflictCode = Invoke-ClaudeFixCli -SubCommand 'create' -SubArgs @(
            'FreshFirst', 'Existing',
            '--no-desktop',
            '--install-root', $script:InstallRoot,
            '--profiles-root', $script:ProfilesRoot,
            '--start-menu-dir', $script:StartMenu,
            '--desktop-dir', $script:Desktop
        )
        $batchConflictCode | Should -Be 1
        $paths = Get-ClaudeFixPath -InstallRoot $script:InstallRoot -ProfilesRoot $script:ProfilesRoot
        $cfg1 = Get-ClaudeFixConfig -ConfigPath $paths.ConfigPath -ProfilesRoot $paths.ProfilesRoot
        (Get-ClaudeFixProfile -Config $cfg1 -NameOrSlug 'FreshFirst') | Should -BeNullOrEmpty
        Test-Path -LiteralPath (Join-Path $script:ProfilesRoot 'freshfirst') | Should -BeFalse

        # 2. Batch create with intra-batch slug collision or reserved slug creates zero profiles
        $intraDupCode = Invoke-ClaudeFixCli -SubCommand 'create' -SubArgs @(
            'Dup One', 'dup-one!',
            '--no-desktop',
            '--install-root', $script:InstallRoot,
            '--profiles-root', $script:ProfilesRoot,
            '--start-menu-dir', $script:StartMenu,
            '--desktop-dir', $script:Desktop
        )
        $intraDupCode | Should -Be 1
        (Get-ClaudeFixProfile -Config (Get-ClaudeFixConfig -ConfigPath $paths.ConfigPath -ProfilesRoot $paths.ProfilesRoot) -NameOrSlug 'Dup One') | Should -BeNullOrEmpty

        $reservedBatchCode = Invoke-ClaudeFixCli -SubCommand 'create' -SubArgs @(
            'CleanName', 'router',
            '--no-desktop',
            '--install-root', $script:InstallRoot,
            '--profiles-root', $script:ProfilesRoot,
            '--start-menu-dir', $script:StartMenu,
            '--desktop-dir', $script:Desktop
        )
        $reservedBatchCode | Should -Be 1
        (Get-ClaudeFixProfile -Config (Get-ClaudeFixConfig -ConfigPath $paths.ConfigPath -ProfilesRoot $paths.ProfilesRoot) -NameOrSlug 'CleanName') | Should -BeNullOrEmpty

        # 3. rename --keep-data-dir followed by create with the old name must fail (userDataDir still owned by renamed profile)
        $null = Rename-ClaudeFixManagedProfile `
            -NameOrSlug 'Existing' `
            -NewName 'RenamedKeep' `
            -KeepDataDir `
            -NoDesktop `
            -InstallRoot $script:InstallRoot `
            -ProfilesRoot $script:ProfilesRoot `
            -StartMenuProgramsDir $script:StartMenu `
            -DesktopDir $script:Desktop `
            -CSharpSourceRoot $script:CSharpRoot

        { New-ClaudeFixManagedProfile `
                -Name 'Existing' `
                -NoDesktop `
                -InstallRoot $script:InstallRoot `
                -ProfilesRoot $script:ProfilesRoot `
                -StartMenuProgramsDir $script:StartMenu `
                -DesktopDir $script:Desktop `
                -CSharpSourceRoot $script:CSharpRoot `
                -UserProfile $script:WorkRoot } | Should -Throw '*conflicts with existing profile*'

        # 4. Missing --icon fails upfront without creating userDataDir
        { New-ClaudeFixManagedProfile `
                -Name 'MissingIconProf' `
                -IconPath (Join-Path $script:WorkRoot 'does-not-exist.png') `
                -NoDesktop `
                -InstallRoot $script:InstallRoot `
                -ProfilesRoot $script:ProfilesRoot `
                -StartMenuProgramsDir $script:StartMenu `
                -DesktopDir $script:Desktop `
                -CSharpSourceRoot $script:CSharpRoot `
                -UserProfile $script:WorkRoot } | Should -Throw '*Icon source file not found*'
        Test-Path -LiteralPath (Join-Path $script:ProfilesRoot 'missingiconprof') | Should -BeFalse

        # 5. Creating a profile pointing at a locked directory fails upfront
        $lockedDir = Join-Path $script:WorkRoot 'LockedExistingDir'
        New-Item -ItemType Directory -Path $lockedDir -Force | Out-Null
        $lockFile = Join-Path $lockedDir 'lockfile'
        Set-Content -LiteralPath $lockFile -Value ''
        $fs = [System.IO.File]::Open($lockFile, [System.IO.FileMode]::Open, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
        try {
            { New-ClaudeFixManagedProfile `
                    -Name 'LockedTarget' `
                    -UserDataDir $lockedDir `
                    -NoDesktop `
                    -InstallRoot $script:InstallRoot `
                    -ProfilesRoot $script:ProfilesRoot `
                    -StartMenuProgramsDir $script:StartMenu `
                    -DesktopDir $script:Desktop `
                    -CSharpSourceRoot $script:CSharpRoot `
                    -UserProfile $script:WorkRoot } | Should -Throw '*currently in use*'
        }
        finally {
            $fs.Close()
        }

        # 6. Import-ClaudeFixDefaultProfile refuses copying over a non-empty orphaned target directory
        $srcDefault = Join-Path $script:WorkRoot 'SrcDef'
        New-Item -ItemType Directory -Path $srcDefault -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $srcDefault 'Preferences') -Value '{}'
        $orphanDir = Join-Path $script:ProfilesRoot 'orphan'
        New-Item -ItemType Directory -Path $orphanDir -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $orphanDir 'stale.txt') -Value 'old-data'

        { Import-ClaudeFixDefaultProfile `
                -Name 'Orphan' `
                -SourceDataDir $srcDefault `
                -NoDesktop `
                -InstallRoot $script:InstallRoot `
                -ProfilesRoot $script:ProfilesRoot `
                -StartMenuProgramsDir $script:StartMenu `
                -DesktopDir $script:Desktop `
                -CSharpSourceRoot $script:CSharpRoot `
                -UserProfile $script:WorkRoot } | Should -Throw '*already exists and is not empty*'

        # 7. Rename refuses moving into a destination userDataDir already claimed by another profile in config.json (even if dir doesn't exist on disk)
        $null = New-ClaudeFixManagedProfile `
            -Name 'Mover' `
            -NoDesktop `
            -InstallRoot $script:InstallRoot `
            -ProfilesRoot $script:ProfilesRoot `
            -StartMenuProgramsDir $script:StartMenu `
            -DesktopDir $script:Desktop `
            -CSharpSourceRoot $script:CSharpRoot `
            -UserProfile $script:WorkRoot
        $cfgClaim = Get-ClaudeFixConfig -ConfigPath $paths.ConfigPath -ProfilesRoot $paths.ProfilesRoot
        $claimedPath = Join-Path $script:ProfilesRoot 'claimed-slug'
        $null = Add-ClaudeFixProfile -Config $cfgClaim -Name 'Claimer' -UserDataDir $claimedPath -InstallRoot $script:InstallRoot
        Save-ClaudeFixConfig -Config $cfgClaim -ConfigPath $paths.ConfigPath

        { Rename-ClaudeFixManagedProfile `
                -NameOrSlug 'Mover' `
                -NewName 'Claimed Slug' `
                -NoDesktop `
                -InstallRoot $script:InstallRoot `
                -ProfilesRoot $script:ProfilesRoot `
                -StartMenuProgramsDir $script:StartMenu `
                -DesktopDir $script:Desktop `
                -CSharpSourceRoot $script:CSharpRoot } | Should -Throw '*conflicts with existing profile*'
    }

    It 'Compiles claude-picker.exe, manages Claude Profile Picker shortcuts, and handles empty-profile launch' {
        # Reserved slug check
        Test-ValidProfileSlug -Slug 'picker' | Should -BeFalse

        # Running claude-fix launch with no profiles returns exit code 1 with clean error
        $emptyCode = Invoke-ClaudeFixCli -SubCommand 'launch' -SubArgs @(
            '--install-root', $script:InstallRoot,
            '--profiles-root', $script:ProfilesRoot
        ) 2>$null
        $emptyCode | Should -Be 1

        # Creating a profile compiles claude-picker.exe and creates Start Menu + Desktop picker shortcuts
        $created = New-ClaudeFixManagedProfile `
            -Name 'Work' `
            -InstallRoot $script:InstallRoot `
            -ProfilesRoot $script:ProfilesRoot `
            -StartMenuProgramsDir $script:StartMenu `
            -DesktopDir $script:Desktop `
            -CSharpSourceRoot $script:CSharpRoot `
            -UserProfile $script:WorkRoot

        $paths = Get-ClaudeFixPath -InstallRoot $script:InstallRoot -ProfilesRoot $script:ProfilesRoot
        Test-Path -LiteralPath $paths.PickerExePath -PathType Leaf | Should -BeTrue
        Test-Path -LiteralPath $paths.PickerIconPath -PathType Leaf | Should -BeTrue
        $created.Picker.Shortcuts.CreatedPaths.Count | Should -Be 2
        Test-Path -LiteralPath $created.Picker.Shortcuts.StartMenuShortcut -PathType Leaf | Should -BeTrue
        Test-Path -LiteralPath $created.Picker.Shortcuts.DesktopShortcut -PathType Leaf | Should -BeTrue

        # Removing the last profile also removes the picker shortcuts and prunes the Start Menu folder
        $rem = Remove-ClaudeFixManagedProfile `
            -NameOrSlug 'Work' `
            -InstallRoot $script:InstallRoot `
            -ProfilesRoot $script:ProfilesRoot `
            -StartMenuProgramsDir $script:StartMenu `
            -DesktopDir $script:Desktop
        $rem.Removed | Should -BeTrue
        Test-Path -LiteralPath $created.Picker.Shortcuts.StartMenuShortcut | Should -BeFalse
        Test-Path -LiteralPath $created.Picker.Shortcuts.DesktopShortcut | Should -BeFalse
        Test-Path -LiteralPath (Join-Path $script:StartMenu 'Claude Fix') | Should -BeFalse

        # Running claude-picker.exe directly with 0 configured profiles returns exit code 3 in --silent mode
        $proc = Start-Process -FilePath $paths.PickerExePath -ArgumentList @('--install-root', $script:InstallRoot, '--silent') -PassThru -Wait
        $proc.ExitCode | Should -Be 3
    }
}
