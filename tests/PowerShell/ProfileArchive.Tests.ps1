# Copyright (c) 2026 Shazron Abdullah (shaztechio)
# SPDX-License-Identifier: MIT

BeforeAll {
    $script:RepoRoot = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..')).Path
    $script:CSharpRoot = Join-Path $script:RepoRoot 'src\CSharp'
    $script:CliScript = Join-Path $script:RepoRoot 'claude-fix.ps1'

    Import-Module (Join-Path $script:RepoRoot 'src\PowerShell\Config.psm1') -Force
    Import-Module (Join-Path $script:RepoRoot 'src\PowerShell\Profiles.psm1') -Force
    Import-Module (Join-Path $script:RepoRoot 'src\PowerShell\ProfileArchive.psm1') -Force
    . $script:CliScript

    Add-Type -AssemblyName System.IO.Compression
    Add-Type -AssemblyName System.IO.Compression.FileSystem
}

Describe 'Archive path and target safety checks' {
    It 'Validates ZIP entry paths against traversal and rooted paths' {
        Test-ArchiveSafeEntryPath -EntryFullName 'claude-fix-export.json' | Should -BeTrue
        Test-ArchiveSafeEntryPath -EntryFullName 'user-data/Local Storage/leveldb/000003.log' | Should -BeTrue
        Test-ArchiveSafeEntryPath -EntryFullName 'user-data/Preferences' | Should -BeTrue

        Test-ArchiveSafeEntryPath -EntryFullName '../evil.txt' | Should -BeFalse
        Test-ArchiveSafeEntryPath -EntryFullName 'user-data/../../evil.txt' | Should -BeFalse
        Test-ArchiveSafeEntryPath -EntryFullName '/etc/passwd' | Should -BeFalse
        Test-ArchiveSafeEntryPath -EntryFullName '\Windows\System32\evil.dll' | Should -BeFalse
        Test-ArchiveSafeEntryPath -EntryFullName 'C:\Temp\evil.txt' | Should -BeFalse
        Test-ArchiveSafeEntryPath -EntryFullName 'user-data/./Preferences' | Should -BeFalse
        Test-ArchiveSafeEntryPath -EntryFullName '' | Should -BeFalse
        Test-ArchiveSafeEntryPath -EntryFullName 'user-data/CON' | Should -BeFalse
        Test-ArchiveSafeEntryPath -EntryFullName 'user-data/nul.txt' | Should -BeFalse
        Test-ArchiveSafeEntryPath -EntryFullName 'user-data/.. /evil.txt' | Should -BeFalse
        Test-ArchiveSafeEntryPath -EntryFullName 'user-data/trailing-dot.' | Should -BeFalse
        Test-ArchiveSafeEntryPath -EntryFullName 'user-data/trailing-space ' | Should -BeFalse
        Test-ArchiveSafeEntryPath -EntryFullName "user-data/bad`nname" | Should -BeFalse
    }

    It 'Protects system and parent directories in Test-SafeDefaultTargetDir while allowing Claude data folders' {
        Test-SafeDefaultTargetDir -Path 'C:\' | Should -BeFalse
        Test-SafeDefaultTargetDir -Path $env:USERPROFILE | Should -BeFalse
        Test-SafeDefaultTargetDir -Path $env:APPDATA | Should -BeFalse
        Test-SafeDefaultTargetDir -Path $env:LOCALAPPDATA | Should -BeFalse
        Test-SafeDefaultTargetDir -Path (Join-Path $env:LOCALAPPDATA 'Claude-Data') | Should -BeFalse
        Test-SafeDefaultTargetDir -Path ([System.Environment]::GetFolderPath('Desktop')) | Should -BeFalse
        Test-SafeDefaultTargetDir -Path ([System.Environment]::GetFolderPath('MyDocuments')) | Should -BeFalse
        Test-SafeDefaultTargetDir -Path 'relative\path' | Should -BeFalse

        Test-SafeDefaultTargetDir -Path (Join-Path $env:APPDATA 'Claude') | Should -BeTrue
        Test-SafeDefaultTargetDir -Path (Join-Path $env:LOCALAPPDATA 'Claude-Data\claude_pzs8sxrjxfjjc') | Should -BeTrue
    }

    It 'Rejects a malicious Zip Slip archive before extracting anything' {
        $root = Join-Path $TestDrive ('zipslip-' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $root -Force | Out-Null
        $evilZip = Join-Path $root 'evil.zip'
        $targetDir = Join-Path $root 'target\default'
        New-Item -ItemType Directory -Path $targetDir -Force | Out-Null

        $zip = [System.IO.Compression.ZipFile]::Open($evilZip, [System.IO.Compression.ZipArchiveMode]::Create)
        try {
            $entry = $zip.CreateEntry('../escaped.txt')
            $writer = New-Object System.IO.StreamWriter($entry.Open())
            try { $writer.Write('pwned') } finally { $writer.Dispose() }
        }
        finally {
            $zip.Dispose()
        }

        { Get-ClaudeFixArchiveInfo -ArchivePath $evilZip } | Should -Throw '*unsafe entry path*'
        { Import-ClaudeFixArchiveToDefault -ArchivePath $evilZip -TargetDataDir $targetDir -Replace } | Should -Throw '*unsafe entry path*'
        Test-Path -LiteralPath (Join-Path $root 'target\escaped.txt') | Should -BeFalse
    }

    It 'Enforces extraction byte and entry count bounds in Expand-ZipPrefixToDirectory (SEC-15)' {
        $root = Join-Path $TestDrive ('zipbound-' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $root -Force | Out-Null
        $bigZip = Join-Path $root 'bounded.zip'
        $outDir = Join-Path $root 'out'

        $zip = [System.IO.Compression.ZipFile]::Open($bigZip, [System.IO.Compression.ZipArchiveMode]::Create)
        try {
            $e1 = $zip.CreateEntry('user-data/blob.bin')
            $s1 = $e1.Open()
            try {
                $payload = New-Object byte[] 2048
                $s1.Write($payload, 0, $payload.Length)
            }
            finally { $s1.Dispose() }
        }
        finally {
            $zip.Dispose()
        }

        $readZip = [System.IO.Compression.ZipFile]::OpenRead($bigZip)
        try {
            { Expand-ZipPrefixToDirectory -ZipArchive $readZip -EntryPrefix 'user-data/' -DestinationDir $outDir -MaxTotalBytes 512 } | Should -Throw '*SEC-15*'
            { Expand-ZipPrefixToDirectory -ZipArchive $readZip -EntryPrefix 'user-data/' -DestinationDir $outDir -MaxEntries 0 } | Should -Throw '*SEC-15*'
        }
        finally {
            $readZip.Dispose()
        }
    }
}

Describe 'Managed profile ZIP export and import' {
    BeforeEach {
        $script:WorkRoot = Join-Path $TestDrive ('arch-' + [guid]::NewGuid().ToString('N'))
        $script:InstallRoot = Join-Path $script:WorkRoot '.claude-fix'
        $script:ProfilesRoot = Join-Path $script:WorkRoot 'Claude-Profiles'
        $script:StartMenu = Join-Path $script:WorkRoot 'StartMenu'
        $script:Desktop = Join-Path $script:WorkRoot 'Desktop'
        $script:OutDir = Join-Path $script:WorkRoot 'exports'
        New-Item -ItemType Directory -Path $script:InstallRoot, $script:ProfilesRoot, $script:StartMenu, $script:Desktop, $script:OutDir -Force | Out-Null
    }

    It 'Exports managed profile excluding caches by default, supports --include-cache and --include-claude-config, and round-trips on import' {
        $cliCfgDir = Join-Path $script:WorkRoot 'cli-work'
        $created = New-ClaudeFixManagedProfile `
            -Name 'Work' `
            -InstallRoot $script:InstallRoot `
            -ProfilesRoot $script:ProfilesRoot `
            -ClaudeConfigDir $cliCfgDir `
            -Color '#4A90D9' `
            -IsolateLocalAppData `
            -NoDesktop `
            -StartMenuProgramsDir $script:StartMenu `
            -DesktopDir $script:Desktop `
            -CSharpSourceRoot $script:CSharpRoot `
            -UserProfile $script:WorkRoot

        $prof = $created.Profile
        # Populate profile state, nested cache directories, lockfile, LocalAppData, and Claude Code config
        New-Item -ItemType Directory -Path `
            (Join-Path $prof.userDataDir 'Local Storage'), `
            (Join-Path $prof.userDataDir 'Cache'), `
            (Join-Path $prof.userDataDir 'Code Cache\js'), `
            (Join-Path $prof.userDataDir 'GPUCache'), `
            (Join-Path $prof.userDataDir 'Service Worker\CacheStorage'), `
            (Join-Path $prof.userDataDir 'logs'), `
            (Join-Path $prof.userDataDir 'vm_bundles\claudevm.bundle'), `
            (Join-Path $prof.userDataDir 'claude-code\2.1.358'), `
            (Join-Path $prof.userDataDir 'claude-code-vm\2.1.358'), `
            (Join-Path $prof.userDataDir 'claude-code-sessions') -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $prof.userDataDir 'Local State') -Value '{"os_crypt":{}}'
        Set-Content -LiteralPath (Join-Path $prof.userDataDir 'Preferences') -Value '{"theme":"dark"}'
        Set-Content -LiteralPath (Join-Path $prof.userDataDir 'claude_desktop_config.json') -Value '{"mcpServers":{}}'
        Set-Content -LiteralPath (Join-Path $prof.userDataDir 'Local Storage\state.dat') -Value 'session-bytes'
        Set-Content -LiteralPath (Join-Path $prof.userDataDir 'Cache\data_0') -Value 'cache-blob'
        Set-Content -LiteralPath (Join-Path $prof.userDataDir 'Code Cache\js\chunk.bin') -Value 'js-cache'
        Set-Content -LiteralPath (Join-Path $prof.userDataDir 'GPUCache\shader.bin') -Value 'gpu-cache'
        Set-Content -LiteralPath (Join-Path $prof.userDataDir 'Service Worker\CacheStorage\sw.bin') -Value 'sw-cache'
        Set-Content -LiteralPath (Join-Path $prof.userDataDir 'logs\main.log') -Value 'log-line'
        Set-Content -LiteralPath (Join-Path $prof.userDataDir 'vm_bundles\claudevm.bundle\rootfs.vhdx') -Value 'vm-disk'
        Set-Content -LiteralPath (Join-Path $prof.userDataDir 'claude-code\2.1.358\claude.exe') -Value 'cli-bin'
        Set-Content -LiteralPath (Join-Path $prof.userDataDir 'claude-code-vm\2.1.358\claude') -Value 'vm-cli-bin'
        Set-Content -LiteralPath (Join-Path $prof.userDataDir 'claude-code-sessions\session.jsonl') -Value '{"msg":"hi"}'
        Set-Content -LiteralPath (Join-Path $prof.userDataDir 'lockfile') -Value ''
        Set-Content -LiteralPath (Join-Path $prof.localAppDataDir 'isolated.txt') -Value 'local-data'
        Set-Content -LiteralPath (Join-Path $cliCfgDir 'settings.json') -Value '{"model":"opus"}'

        # Export must refuse while lockfile is held
        $zipDefaultPath = Join-Path $script:OutDir 'work-clean.zip'
        $fs = [System.IO.File]::Open((Join-Path $prof.userDataDir 'lockfile'), [System.IO.FileMode]::Open, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
        try {
            { Export-ClaudeFixProfile -NameOrSlug 'Work' -OutputPath $zipDefaultPath -InstallRoot $script:InstallRoot -ProfilesRoot $script:ProfilesRoot } | Should -Throw '*currently running*'
        }
        finally {
            $fs.Close()
        }

        # Export excluding caches (default)
        $exp = Export-ClaudeFixProfile `
            -NameOrSlug 'Work' `
            -OutputPath $zipDefaultPath `
            -InstallRoot $script:InstallRoot `
            -ProfilesRoot $script:ProfilesRoot

        $exp.Exported | Should -BeTrue
        $exp.CacheExcluded | Should -BeTrue
        $exp.IncludedLocalAppData | Should -BeTrue
        $exp.IncludedIcon | Should -BeTrue
        $exp.IncludedClaudeConfig | Should -BeFalse
        Test-Path -LiteralPath $zipDefaultPath -PathType Leaf | Should -BeTrue

        # Inspect zip entries: caches, lockfile, and duplicate user-data/LocalAppData must be absent
        $entryNames = @()
        $z = [System.IO.Compression.ZipFile]::OpenRead($zipDefaultPath)
        try {
            $entryNames = @($z.Entries | ForEach-Object { $_.FullName })
        }
        finally {
            $z.Dispose()
        }
        $entryNames | Should -Contain 'claude-fix-export.json'
        $entryNames | Should -Contain 'icon.ico'
        $entryNames | Should -Contain 'user-data/Preferences'
        $entryNames | Should -Contain 'user-data/claude_desktop_config.json'
        $entryNames | Should -Contain 'user-data/claude-code-sessions/session.jsonl'
        $entryNames | Should -Contain 'local-appdata/isolated.txt'
        $entryNames | Should -Not -Contain 'user-data/lockfile'
        $entryNames | Should -Not -Contain 'user-data/Cache/data_0'
        $entryNames | Should -Not -Contain 'user-data/Code Cache/js/chunk.bin'
        $entryNames | Should -Not -Contain 'user-data/GPUCache/shader.bin'
        $entryNames | Should -Not -Contain 'user-data/Service Worker/CacheStorage/sw.bin'
        $entryNames | Should -Not -Contain 'user-data/logs/main.log'
        $entryNames | Should -Not -Contain 'user-data/vm_bundles/claudevm.bundle/rootfs.vhdx'
        $entryNames | Should -Not -Contain 'user-data/claude-code/2.1.358/claude.exe'
        $entryNames | Should -Not -Contain 'user-data/claude-code-vm/2.1.358/claude'
        $entryNames | Should -Not -Contain 'user-data/LocalAppData/isolated.txt'

        # Existing zip must not be overwritten without -Force
        { Export-ClaudeFixProfile -NameOrSlug 'Work' -OutputPath $zipDefaultPath -InstallRoot $script:InstallRoot -ProfilesRoot $script:ProfilesRoot } | Should -Throw '*already exists*'

        # Export with -IncludeCache, -IncludeClaudeConfig, and -Force
        $zipFullPath = Join-Path $script:OutDir 'work-full.zip'
        $expFull = Export-ClaudeFixProfile `
            -NameOrSlug 'Work' `
            -OutputPath $zipFullPath `
            -IncludeCache `
            -IncludeClaudeConfig `
            -InstallRoot $script:InstallRoot `
            -ProfilesRoot $script:ProfilesRoot

        $expFull.CacheExcluded | Should -BeFalse
        $expFull.IncludedClaudeConfig | Should -BeTrue

        $fullEntries = @()
        $z2 = [System.IO.Compression.ZipFile]::OpenRead($zipFullPath)
        try {
            $fullEntries = @($z2.Entries | ForEach-Object { $_.FullName })
        }
        finally {
            $z2.Dispose()
        }
        $fullEntries | Should -Contain 'user-data/Cache/data_0'
        $fullEntries | Should -Contain 'user-data/logs/main.log'
        $fullEntries | Should -Contain 'user-data/vm_bundles/claudevm.bundle/rootfs.vhdx'
        $fullEntries | Should -Contain 'user-data/claude-code/2.1.358/claude.exe'
        $fullEntries | Should -Contain 'user-data/claude-code-vm/2.1.358/claude'
        $fullEntries | Should -Contain 'claude-config/settings.json'
        $fullEntries | Should -Not -Contain 'user-data/lockfile'

        # Importing with same name without -Replace must fail
        { Import-ClaudeFixProfile -ArchivePath $zipFullPath -InstallRoot $script:InstallRoot -ProfilesRoot $script:ProfilesRoot -NoDesktop -StartMenuProgramsDir $script:StartMenu -DesktopDir $script:Desktop -CSharpSourceRoot $script:CSharpRoot -UserProfile $script:WorkRoot } | Should -Throw '*already exists*'

        # Import under a new name with Claude Code config restoration
        $restoredCliDir = Join-Path $script:WorkRoot 'cli-work-copy'
        $impCopy = Import-ClaudeFixProfile `
            -ArchivePath $zipFullPath `
            -Name 'WorkCopy' `
            -ClaudeConfigDir $restoredCliDir `
            -NoDesktop `
            -InstallRoot $script:InstallRoot `
            -ProfilesRoot $script:ProfilesRoot `
            -StartMenuProgramsDir $script:StartMenu `
            -DesktopDir $script:Desktop `
            -CSharpSourceRoot $script:CSharpRoot `
            -UserProfile $script:WorkRoot

        $impCopy.Imported | Should -BeTrue
        $impCopy.Replaced | Should -BeFalse
        $impCopy.Profile.color | Should -Be '#4A90D9'
        $impCopy.Profile.isolateLocalAppData | Should -BeTrue
        $impCopy.ClaudeConfigRestored | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $impCopy.Profile.userDataDir 'Preferences') -PathType Leaf | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $impCopy.Profile.userDataDir 'Local Storage\state.dat') -PathType Leaf | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $impCopy.Profile.localAppDataDir 'isolated.txt') -PathType Leaf | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $restoredCliDir 'settings.json') -PathType Leaf | Should -BeTrue
        Test-Path -LiteralPath $impCopy.Profile.launcherExePath -PathType Leaf | Should -BeTrue

        # --backup without --replace must fail
        { Import-ClaudeFixProfile -ArchivePath $zipDefaultPath -Backup -InstallRoot $script:InstallRoot -ProfilesRoot $script:ProfilesRoot -NoDesktop -StartMenuProgramsDir $script:StartMenu -DesktopDir $script:Desktop -CSharpSourceRoot $script:CSharpRoot -UserProfile $script:WorkRoot } | Should -Throw '*--replace*'

        # Replace existing profile with -Backup exports pre-replace contents first, removes stale files, and restores archive contents
        $staleFile = Join-Path $prof.userDataDir 'stale-before-replace.txt'
        Set-Content -LiteralPath $staleFile -Value 'old'
        $managedBackupZip = Join-Path $script:OutDir 'work-pre-replace.zip'
        $impReplace = Import-ClaudeFixProfile `
            -ArchivePath $zipDefaultPath `
            -Replace `
            -Backup `
            -BackupPath $managedBackupZip `
            -NoDesktop `
            -InstallRoot $script:InstallRoot `
            -ProfilesRoot $script:ProfilesRoot `
            -StartMenuProgramsDir $script:StartMenu `
            -DesktopDir $script:Desktop `
            -CSharpSourceRoot $script:CSharpRoot `
            -UserProfile $script:WorkRoot

        $impReplace.Imported | Should -BeTrue
        $impReplace.Replaced | Should -BeTrue
        $impReplace.Profile.name | Should -Be 'Work'
        $impReplace.BackupPath | Should -Be $managedBackupZip
        Test-Path -LiteralPath $managedBackupZip -PathType Leaf | Should -BeTrue
        $bakEntries = @()
        $zb = [System.IO.Compression.ZipFile]::OpenRead($managedBackupZip)
        try { $bakEntries = @($zb.Entries | ForEach-Object { $_.FullName }) } finally { $zb.Dispose() }
        $bakEntries | Should -Contain 'user-data/stale-before-replace.txt'
        Test-Path -LiteralPath $staleFile | Should -BeFalse
        Test-Path -LiteralPath (Join-Path $prof.userDataDir 'Preferences') -PathType Leaf | Should -BeTrue
    }

    It 'Imports a raw non-claude-fix ZIP archive with a single top-level wrapper directory' {
        $rawZip = Join-Path $script:OutDir 'raw-claude.zip'
        $zip = [System.IO.Compression.ZipFile]::Open($rawZip, [System.IO.Compression.ZipArchiveMode]::Create)
        try {
            foreach ($pair in @(
                    @('Claude/Preferences', '{"raw":true}'),
                    @('Claude/Local State', '{}'),
                    @('Claude/lockfile', 'ignored')
                )) {
                $e = $zip.CreateEntry($pair[0])
                $w = New-Object System.IO.StreamWriter($e.Open())
                try { $w.Write($pair[1]) } finally { $w.Dispose() }
            }
        }
        finally {
            $zip.Dispose()
        }

        $info = Get-ClaudeFixArchiveInfo -ArchivePath $rawZip
        $info.IsStructured | Should -BeFalse
        $info.Format | Should -Be 'raw-zip'
        $info.RawStripPrefix | Should -Be 'Claude/'

        # Name is required for raw zips
        { Import-ClaudeFixProfile -ArchivePath $rawZip -InstallRoot $script:InstallRoot -ProfilesRoot $script:ProfilesRoot -NoDesktop -StartMenuProgramsDir $script:StartMenu -DesktopDir $script:Desktop -CSharpSourceRoot $script:CSharpRoot -UserProfile $script:WorkRoot } | Should -Throw '*Profile name is required*'

        $imp = Import-ClaudeFixProfile `
            -ArchivePath $rawZip `
            -Name 'ImportedRaw' `
            -NoDesktop `
            -InstallRoot $script:InstallRoot `
            -ProfilesRoot $script:ProfilesRoot `
            -StartMenuProgramsDir $script:StartMenu `
            -DesktopDir $script:Desktop `
            -CSharpSourceRoot $script:CSharpRoot `
            -UserProfile $script:WorkRoot

        $imp.Imported | Should -BeTrue
        $imp.ArchiveFormat | Should -Be 'raw-zip'
        Test-Path -LiteralPath (Join-Path $imp.Profile.userDataDir 'Preferences') -PathType Leaf | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $imp.Profile.userDataDir 'Local State') -PathType Leaf | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $imp.Profile.userDataDir 'lockfile') | Should -BeFalse
    }
}

Describe 'Default Claude Desktop profile export and restore (--default)' {
    BeforeEach {
        $script:WorkRoot = Join-Path $TestDrive ('defarch-' + [guid]::NewGuid().ToString('N'))
        $script:InstallRoot = Join-Path $script:WorkRoot '.claude-fix'
        $script:ProfilesRoot = Join-Path $script:WorkRoot 'Claude-Profiles'
        $script:StartMenu = Join-Path $script:WorkRoot 'StartMenu'
        $script:Desktop = Join-Path $script:WorkRoot 'Desktop'
        $script:LocalApp = Join-Path $script:WorkRoot 'LocalAppData'
        $script:RoamingApp = Join-Path $script:WorkRoot 'AppData'
        $script:DefaultData = Join-Path $script:LocalApp 'Claude-Data\claude_pzs8sxrjxfjjc'
        New-Item -ItemType Directory -Path $script:InstallRoot, $script:ProfilesRoot, $script:StartMenu, $script:Desktop, $script:DefaultData, (Join-Path $script:DefaultData 'Cache') -Force | Out-Null

        Set-Content -LiteralPath (Join-Path $script:DefaultData 'Local State') -Value '{"default":true}'
        Set-Content -LiteralPath (Join-Path $script:DefaultData 'Preferences') -Value '{"account":"main"}'
        Set-Content -LiteralPath (Join-Path $script:DefaultData 'Cache\cached.bin') -Value 'skip-me'
        Set-Content -LiteralPath (Join-Path $script:DefaultData 'lockfile') -Value ''
    }

    It 'Exports auto-discovered default profile, imports it as a managed profile, and restores back to default with --replace' {
        $zipPath = Join-Path $script:WorkRoot 'default-backup.zip'
        $exp = Export-ClaudeFixProfile `
            -DefaultProfile `
            -OutputPath $zipPath `
            -LocalAppData $script:LocalApp `
            -AppData $script:RoamingApp

        $exp.Exported | Should -BeTrue
        $exp.SourceType | Should -Be 'default'
        $exp.SourceKind | Should -Be 'MsixClaudeData'
        $exp.FilesIncluded | Should -Be 2

        # Default export requires explicit Name when importing as a managed profile
        { Import-ClaudeFixProfile -ArchivePath $zipPath -InstallRoot $script:InstallRoot -ProfilesRoot $script:ProfilesRoot -NoDesktop -StartMenuProgramsDir $script:StartMenu -DesktopDir $script:Desktop -CSharpSourceRoot $script:CSharpRoot -UserProfile $script:WorkRoot } | Should -Throw '*Profile name is required*'

        # Import default backup as a managed profile
        $impManaged = Import-ClaudeFixProfile `
            -ArchivePath $zipPath `
            -Name 'Personal' `
            -NoDesktop `
            -InstallRoot $script:InstallRoot `
            -ProfilesRoot $script:ProfilesRoot `
            -StartMenuProgramsDir $script:StartMenu `
            -DesktopDir $script:Desktop `
            -CSharpSourceRoot $script:CSharpRoot `
            -UserProfile $script:WorkRoot

        $impManaged.Imported | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $impManaged.Profile.userDataDir 'Preferences') -PathType Leaf | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $impManaged.Profile.userDataDir 'Cache\cached.bin') | Should -BeFalse

        # Modify default profile (simulate drift) and test restoring back to default
        Set-Content -LiteralPath (Join-Path $script:DefaultData 'Preferences') -Value '{"account":"changed"}'
        Set-Content -LiteralPath (Join-Path $script:DefaultData 'extra-drift.txt') -Value 'drift'

        # Must refuse without -Replace because default directory is non-empty
        { Import-ClaudeFixArchiveToDefault -ArchivePath $zipPath -LocalAppData $script:LocalApp -AppData $script:RoamingApp } | Should -Throw '*already contains data*'

        # Must refuse while locked
        $fs = [System.IO.File]::Open((Join-Path $script:DefaultData 'lockfile'), [System.IO.FileMode]::Open, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
        try {
            { Import-ClaudeFixArchiveToDefault -ArchivePath $zipPath -Replace -LocalAppData $script:LocalApp -AppData $script:RoamingApp } | Should -Throw '*currently running*'
        }
        finally {
            $fs.Close()
        }

        # Restore with -Replace and -Backup (saves current drifted default profile to backup zip first)
        $defaultBackupZip = Join-Path $script:WorkRoot 'default-pre-replace.zip'
        $restored = Import-ClaudeFixArchiveToDefault `
            -ArchivePath $zipPath `
            -Replace `
            -Backup `
            -BackupPath $defaultBackupZip `
            -LocalAppData $script:LocalApp `
            -AppData $script:RoamingApp

        $restored.Imported | Should -BeTrue
        $restored.Replaced | Should -BeTrue
        $restored.TargetKind | Should -Be 'MsixClaudeData'
        $restored.BackupPath | Should -Be $defaultBackupZip
        Test-Path -LiteralPath $defaultBackupZip -PathType Leaf | Should -BeTrue
        $defBakEntries = @()
        $zdb = [System.IO.Compression.ZipFile]::OpenRead($defaultBackupZip)
        try { $defBakEntries = @($zdb.Entries | ForEach-Object { $_.FullName }) } finally { $zdb.Dispose() }
        $defBakEntries | Should -Contain 'user-data/extra-drift.txt'
        (Get-Content -LiteralPath (Join-Path $script:DefaultData 'Preferences') -Raw).Trim() | Should -Be '{"account":"main"}'
        Test-Path -LiteralPath (Join-Path $script:DefaultData 'extra-drift.txt') | Should -BeFalse
    }

    It 'Runs CLI export and import commands end-to-end including --default and error handling' {
        $zipPath = Join-Path $script:WorkRoot 'cli-default.zip'
        $expOut = @(Invoke-ClaudeFixCli -SubCommand 'export' -SubArgs @(
                '--default', $zipPath,
                '--source-dir', $script:DefaultData,
                '--json',
                '--install-root', $script:InstallRoot,
                '--profiles-root', $script:ProfilesRoot
            ))
        [int]$expOut[-1] | Should -Be 0
        $expJson = ($expOut[0..($expOut.Count - 2)] -join "`n") | ConvertFrom-Json
        $expJson.Exported | Should -BeTrue
        Test-Path -LiteralPath $zipPath -PathType Leaf | Should -BeTrue

        # Import via CLI into a managed profile
        $impCode = Invoke-ClaudeFixCli -SubCommand 'import' -SubArgs @(
            $zipPath, 'FromZip',
            '--no-desktop',
            '--install-root', $script:InstallRoot,
            '--profiles-root', $script:ProfilesRoot,
            '--start-menu-dir', $script:StartMenu,
            '--desktop-dir', $script:Desktop
        )
        $impCode | Should -Be 0

        # Conflicting managed flags with --default must exit 2
        $badCode = Invoke-ClaudeFixCli -SubCommand 'import' -SubArgs @(
            $zipPath,
            '--default',
            '--color', '#112233',
            '--target-dir', $script:DefaultData
        )
        $badCode | Should -Be 2

        # --backup without --replace must exit 2
        $noReplaceCode = Invoke-ClaudeFixCli -SubCommand 'import' -SubArgs @(
            $zipPath,
            '--default',
            '--backup',
            '--target-dir', $script:DefaultData
        )
        $noReplaceCode | Should -Be 2

        # Restore via CLI into explicit --target-dir with --default --replace --backup=<path>
        $restoreTarget = Join-Path $script:WorkRoot 'RestoredDefault\Claude'
        New-Item -ItemType Directory -Path $restoreTarget -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $restoreTarget 'old.txt') -Value 'old'
        $cliBackupZip = Join-Path $script:WorkRoot 'cli-pre-replace-backup.zip'

        $resCode = Invoke-ClaudeFixCli -SubCommand 'import' -SubArgs @(
            $zipPath,
            '--default',
            '--target-dir', $restoreTarget,
            '--replace',
            ('--backup=' + $cliBackupZip)
        )
        $resCode | Should -Be 0
        Test-Path -LiteralPath $cliBackupZip -PathType Leaf | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $restoreTarget 'Preferences') -PathType Leaf | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $restoreTarget 'old.txt') | Should -BeFalse
    }

    It 'Remaps >240-char long-path entries into _long-paths/ for Windows Explorer compatibility and restores them losslessly on import' {
        $srcDir = Join-Path $script:WorkRoot 'LongPathSrc\Claude'
        $dstDir = Join-Path $script:WorkRoot 'LongPathDst\Claude'
        New-Item -ItemType Directory -Path $srcDir, $dstDir -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $srcDir 'Preferences') -Value '{"ok":true}'

        $deepRel = 'local-agent-mode-sessions\' + ('segment-a-' + ('x' * 70)) + '\' + ('segment-b-' + ('y' * 70)) + '\' + ('segment-c-' + ('z' * 110)) + '\session.jsonl'
        $deepFull = $srcDir + '\' + $deepRel
        $deepParent = $deepFull.Substring(0, $deepFull.LastIndexOf('\'))
        $null = [System.IO.Directory]::CreateDirectory('\\?\' + $deepParent)
        $fs = [System.IO.File]::Open(('\\?\' + $deepFull), [System.IO.FileMode]::Create, [System.IO.FileAccess]::Write, [System.IO.FileShare]::None)
        try {
            $payload = [System.Text.Encoding]::UTF8.GetBytes('{"deep":"restored-losslessly"}')
            $fs.Write($payload, 0, $payload.Length)
        }
        finally {
            $fs.Dispose()
        }

        $zipPath = Join-Path $script:WorkRoot 'long-path-export.zip'
        $exp = Export-ClaudeFixProfile -DefaultProfile -SourceDataDir $srcDir -OutputPath $zipPath
        $exp.Exported | Should -BeTrue
        $exp.LongPathEntriesCount | Should -Be 1

        # Every entry inside the ZIP must stay <= 240 chars so Windows Explorer zipfldr opens it cleanly
        $z = [System.IO.Compression.ZipFile]::OpenRead($zipPath)
        try {
            foreach ($e in $z.Entries) {
                $e.FullName.Length | Should -BeLessOrEqual 240
            }
            @($z.Entries | Where-Object { $_.FullName -like '_long-paths/*.dat' }).Count | Should -Be 1
        }
        finally {
            $z.Dispose()
        }

        $imp = Import-ClaudeFixArchiveToDefault -ArchivePath $zipPath -TargetDataDir $dstDir -Replace
        $imp.Imported | Should -BeTrue
        $imp.FilesExtracted | Should -Be 2

        $restoredFull = $dstDir + '\' + $deepRel
        [System.IO.File]::Exists('\\?\' + $restoredFull) | Should -BeTrue
        [System.IO.File]::ReadAllText(('\\?\' + $restoredFull), [System.Text.Encoding]::UTF8) | Should -Be '{"deep":"restored-losslessly"}'

        # Clean up extended-length temp dirs cleanly
        [System.IO.Directory]::Delete(('\\?\' + $srcDir), $true)
        [System.IO.Directory]::Delete(('\\?\' + $dstDir), $true)
    }

    It 'Rejects malicious path traversal inside manifest longPathEntries' {
        $evilZip = Join-Path $script:WorkRoot 'evil-longpath.zip'
        $dstDir = Join-Path $script:WorkRoot 'EvilLongDst\Claude'
        New-Item -ItemType Directory -Path $dstDir -Force | Out-Null

        $z = [System.IO.Compression.ZipFile]::Open($evilZip, [System.IO.Compression.ZipArchiveMode]::Create)
        try {
            $dat = $z.CreateEntry('_long-paths/0001-deadbeef.dat')
            $w1 = New-Object System.IO.StreamWriter($dat.Open())
            try { $w1.Write('pwned') } finally { $w1.Dispose() }

            $manifestObj = [ordered]@{
                format          = 'claude-fix-profile-archive'
                schemaVersion   = 1
                sourceType      = 'default'
                longPathEntries = @(
                    [ordered]@{
                        archiveEntry = '_long-paths/0001-deadbeef.dat'
                        prefix       = 'user-data'
                        relativePath = '../escaped-long.txt'
                    }
                )
            }
            $m = $z.CreateEntry('claude-fix-export.json')
            $w2 = New-Object System.IO.StreamWriter($m.Open())
            try { $w2.Write((ConvertTo-Json -InputObject $manifestObj -Depth 6)) } finally { $w2.Dispose() }
        }
        finally {
            $z.Dispose()
        }

        { Import-ClaudeFixArchiveToDefault -ArchivePath $evilZip -TargetDataDir $dstDir -Replace } | Should -Throw '*unsafe long-path relativePath*'
        Test-Path -LiteralPath (Join-Path $script:WorkRoot 'EvilLongDst\escaped-long.txt') | Should -BeFalse
    }

    It 'Rejects archive import into a non-empty orphaned directory, conflicting userDataDir, or missing custom icon' {
        $srcZip = Join-Path $script:WorkRoot 'safe-check.zip'
        $z = [System.IO.Compression.ZipFile]::Open($srcZip, [System.IO.Compression.ZipArchiveMode]::Create)
        try {
            $e = $z.CreateEntry('Preferences')
            $w = New-Object System.IO.StreamWriter($e.Open())
            try { $w.Write('{"ok":true}') } finally { $w.Dispose() }
        }
        finally {
            $z.Dispose()
        }

        # Non-empty orphaned directory on disk
        $orphanDir = Join-Path $script:ProfilesRoot 'occupied-import'
        New-Item -ItemType Directory -Path $orphanDir -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $orphanDir 'old.txt') -Value 'stale'
        { Import-ClaudeFixProfile `
                -ArchivePath $srcZip `
                -Name 'Occupied Import' `
                -NoDesktop `
                -InstallRoot $script:InstallRoot `
                -ProfilesRoot $script:ProfilesRoot `
                -StartMenuProgramsDir $script:StartMenu `
                -DesktopDir $script:Desktop `
                -CSharpSourceRoot $script:CSharpRoot `
                -UserProfile $script:WorkRoot } | Should -Throw '*already exists and is not empty*'

        # Missing custom icon fails upfront
        { Import-ClaudeFixProfile `
                -ArchivePath $srcZip `
                -Name 'CleanImport' `
                -IconPath (Join-Path $script:WorkRoot 'missing.ico') `
                -NoDesktop `
                -InstallRoot $script:InstallRoot `
                -ProfilesRoot $script:ProfilesRoot `
                -StartMenuProgramsDir $script:StartMenu `
                -DesktopDir $script:Desktop `
                -CSharpSourceRoot $script:CSharpRoot `
                -UserProfile $script:WorkRoot } | Should -Throw '*Icon source file not found*'

        # Existing profile owns the target userDataDir (e.g. after rename --keep-data-dir)
        $paths = Get-ClaudeFixPath -InstallRoot $script:InstallRoot -ProfilesRoot $script:ProfilesRoot
        $cfg = Get-ClaudeFixConfig -ConfigPath $paths.ConfigPath -ProfilesRoot $paths.ProfilesRoot
        $null = Add-ClaudeFixProfile -Config $cfg -Name 'AliasOwner' -UserDataDir (Join-Path $script:ProfilesRoot 'taken-slug') -InstallRoot $script:InstallRoot
        Save-ClaudeFixConfig -Config $cfg -ConfigPath $paths.ConfigPath

        { Import-ClaudeFixProfile `
                -ArchivePath $srcZip `
                -Name 'Taken Slug' `
                -NoDesktop `
                -InstallRoot $script:InstallRoot `
                -ProfilesRoot $script:ProfilesRoot `
                -StartMenuProgramsDir $script:StartMenu `
                -DesktopDir $script:Desktop `
                -CSharpSourceRoot $script:CSharpRoot `
                -UserProfile $script:WorkRoot } | Should -Throw '*conflicts with existing profile*'
    }
}
