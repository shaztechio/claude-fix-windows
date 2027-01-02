# Copyright (c) 2026 Shazron Abdullah (shaztechio)
# SPDX-License-Identifier: MIT

BeforeAll {
    $script:RepoRoot = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..')).Path
    $script:InstallScript = Join-Path $script:RepoRoot 'install.ps1'
    $script:WebInstallScript = Join-Path $script:RepoRoot 'install-web.ps1'
    . $script:InstallScript
    . $script:WebInstallScript
    Add-Type -AssemblyName System.IO.Compression
    Add-Type -AssemblyName System.IO.Compression.FileSystem
}

Describe 'Add-PathValueSegment and Add-ClaudeFixUserPath (SEC-04)' {
    BeforeEach {
        $script:TestGuid = [guid]::NewGuid().ToString('N')
        $script:TestEnvSubKey = 'Software\ClaudeFixPesterEnv-' + $script:TestGuid
        $script:TestEnvPsPath = 'HKCU:\' + $script:TestEnvSubKey
    }

    AfterEach {
        if (Test-Path -LiteralPath $script:TestEnvPsPath) {
            Remove-Item -LiteralPath $script:TestEnvPsPath -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It 'Deduplicates matching raw and expanded PATH segments and preserves existing tokens' {
        $binDir = Join-Path $env:USERPROFILE '.claude-fix\bin'
        $r1 = Add-PathValueSegment -PathValue 'C:\Tools;%LOCALAPPDATA%\Programs' -EntryToAdd '%USERPROFILE%\.claude-fix\bin'
        $r1.Changed | Should -BeTrue
        $r1.Value | Should -Be 'C:\Tools;%LOCALAPPDATA%\Programs;%USERPROFILE%\.claude-fix\bin'

        $r2 = Add-PathValueSegment -PathValue ('C:\Tools;' + $binDir) -EntryToAdd '%USERPROFILE%\.claude-fix\bin'
        $r2.Changed | Should -BeFalse
    }

    It 'Preserves REG_EXPAND_SZ and unexpanded %LOCALAPPDATA% tokens when updating PATH' {
        $key = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey($script:TestEnvSubKey)
        try {
            $key.SetValue('Path', 'C:\Tools;%LOCALAPPDATA%\Programs', [Microsoft.Win32.RegistryValueKind]::ExpandString)
        }
        finally {
            $key.Dispose()
        }

        $res = Add-ClaudeFixUserPath -BinDir (Join-Path $env:USERPROFILE '.claude-fix\bin') -EnvironmentSubKey $script:TestEnvSubKey
        $res.Changed | Should -BeTrue
        $res.ValueKind | Should -Be 'ExpandString'

        $check = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey($script:TestEnvSubKey, $false)
        try {
            $check.GetValueKind('Path') | Should -Be ([Microsoft.Win32.RegistryValueKind]::ExpandString)
            $rawVal = $check.GetValue('Path', '', [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
            $rawVal | Should -Be 'C:\Tools;%LOCALAPPDATA%\Programs;%USERPROFILE%\.claude-fix\bin'
        }
        finally {
            $check.Dispose()
        }
    }
}

Describe 'install.ps1 end-to-end' {
    BeforeEach {
        $script:WorkRoot = Join-Path $TestDrive ('inst-' + [guid]::NewGuid().ToString('N'))
        $script:InstallRoot = Join-Path $script:WorkRoot '.claude-fix'
        $script:ProfilesRoot = Join-Path $script:WorkRoot 'Claude-Profiles'
    }

    It 'Leaves disk untouched under -WhatIf' {
        & $script:InstallScript `
            -InstallRoot $script:InstallRoot `
            -ProfilesRoot $script:ProfilesRoot `
            -SourceRoot $script:RepoRoot `
            -SkipUserPath `
            -WhatIf

        Test-Path -LiteralPath $script:InstallRoot | Should -BeFalse
    }

    It 'Installs self-contained runtime and executable claude-fix shims into InstallRoot' {
        & $script:InstallScript `
            -InstallRoot $script:InstallRoot `
            -ProfilesRoot $script:ProfilesRoot `
            -SourceRoot $script:RepoRoot `
            -SkipUserPath

        Test-Path -LiteralPath (Join-Path $script:InstallRoot 'app\claude-fix.ps1') -PathType Leaf | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $script:InstallRoot 'app\uninstall.ps1') -PathType Leaf | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $script:InstallRoot 'app\src\PowerShell\Shims.psm1') -PathType Leaf | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $script:InstallRoot 'app\src\CSharp\Router\Program.cs') -PathType Leaf | Should -BeTrue

        $cmdShim = Join-Path $script:InstallRoot 'bin\claude-fix.cmd'
        $psShim = Join-Path $script:InstallRoot 'bin\claude-fix.ps1'
        Test-Path -LiteralPath $cmdShim -PathType Leaf | Should -BeTrue
        Test-Path -LiteralPath $psShim -PathType Leaf | Should -BeTrue

        # Execute the installed claude-fix.cmd shim end-to-end
        $verOut = & cmd.exe /c "`"$cmdShim`" --version"
        $LASTEXITCODE | Should -Be 0
        ($verOut -join "`n") | Should -Match 'claude-fix-windows 2\.1\.0'
    }

    It 'Rebuilds existing stale claude-tray.exe and claude-picker.exe on upgrade install' {
        $staleTray = Join-Path $script:InstallRoot 'claude-tray.exe'
        $stalePicker = Join-Path $script:InstallRoot 'claude-picker.exe'
        New-Item -ItemType Directory -Path $script:InstallRoot -Force | Out-Null
        Set-Content -LiteralPath $staleTray -Value 'stale-tray' -Encoding ASCII
        Set-Content -LiteralPath $stalePicker -Value 'stale-picker' -Encoding ASCII
        $oldStamp = [DateTime]::UtcNow.AddDays(-7)
        (Get-Item -LiteralPath $staleTray).LastWriteTimeUtc = $oldStamp
        (Get-Item -LiteralPath $stalePicker).LastWriteTimeUtc = $oldStamp

        & $script:InstallScript `
            -InstallRoot $script:InstallRoot `
            -ProfilesRoot $script:ProfilesRoot `
            -SourceRoot $script:RepoRoot `
            -SkipUserPath

        $trayItem = Get-Item -LiteralPath $staleTray
        $pickerItem = Get-Item -LiteralPath $stalePicker
        $trayItem.LastWriteTimeUtc | Should -BeGreaterThan $oldStamp
        $pickerItem.LastWriteTimeUtc | Should -BeGreaterThan $oldStamp
        $trayItem.Length | Should -BeGreaterThan 4096
        $pickerItem.Length | Should -BeGreaterThan 4096
    }
}

Describe 'install-web.ps1 input validation and safe archive extraction (SEC-10)' {
    It 'Validates repository slug and semantic version tag formats' {
        Test-ValidReleaseRepository -Repo 'shaztechio/claude-fix-windows' | Should -BeTrue
        Test-ValidReleaseRepository -Repo '../evil/repo' | Should -BeFalse
        Test-ValidReleaseRepository -Repo '../..' | Should -BeFalse
        Test-ValidReleaseRepository -Repo 'owner/..' | Should -BeFalse
        Test-ValidReleaseRepository -Repo './repo' | Should -BeFalse
        Test-ValidReleaseRepository -Repo 'owner/repo?foo=bar' | Should -BeFalse
        Test-ValidReleaseRepository -Repo 'owner/repo/extra' | Should -BeFalse

        Test-ValidReleaseTag -Tag 'v1.0.0' | Should -BeTrue
        Test-ValidReleaseTag -Tag 'v1.2.3-rc.1' | Should -BeTrue
        Test-ValidReleaseTag -Tag 'v1.0.0/../../evil' | Should -BeFalse
        Test-ValidReleaseTag -Tag 'v1.0.0?x=1' | Should -BeFalse
        Test-ValidReleaseTag -Tag "v1.0.0`nINJECT=1" | Should -BeFalse

        { Resolve-ReleaseTag -Repo 'bad/repo/path' -RequestedVersion 'v1.0.0' } | Should -Throw '*Invalid GitHub repository*'
        { Resolve-ReleaseTag -Repo 'shaztechio/claude-fix-windows' -RequestedVersion '../evil' } | Should -Throw '*Invalid release version*'
        Resolve-ReleaseTag -Repo 'shaztechio/claude-fix-windows' -RequestedVersion '1.2.3' | Should -Be 'v1.2.3'
    }

    It 'Rejects unsafe ZIP entries (Zip Slip and Windows reserved device names) in Expand-ReleaseArchiveSafely' {
        Test-SafeReleaseArchiveEntryPath -EntryFullName 'install.ps1' | Should -BeTrue
        Test-SafeReleaseArchiveEntryPath -EntryFullName 'src/PowerShell/Config.psm1' | Should -BeTrue
        Test-SafeReleaseArchiveEntryPath -EntryFullName '../escaped.ps1' | Should -BeFalse
        Test-SafeReleaseArchiveEntryPath -EntryFullName 'src/CON.ps1' | Should -BeFalse
        Test-SafeReleaseArchiveEntryPath -EntryFullName 'src/.. /evil.ps1' | Should -BeFalse
        Test-SafeReleaseArchiveEntryPath -EntryFullName 'C:\Temp\evil.ps1' | Should -BeFalse

        $root = Join-Path $TestDrive ('webzip-' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $root -Force | Out-Null
        $evilZip = Join-Path $root 'evil.zip'
        $extractDir = Join-Path $root 'extract'

        $zip = [System.IO.Compression.ZipFile]::Open($evilZip, [System.IO.Compression.ZipArchiveMode]::Create)
        try {
            $e = $zip.CreateEntry('../escaped.txt')
            $w = New-Object System.IO.StreamWriter($e.Open())
            try { $w.Write('bad') } finally { $w.Dispose() }
        }
        finally {
            $zip.Dispose()
        }

        { Expand-ReleaseArchiveSafely -ArchivePath $evilZip -DestinationDir $extractDir } | Should -Throw '*unsafe entry path*'
        Test-Path -LiteralPath (Join-Path $root 'escaped.txt') | Should -BeFalse
    }
}
