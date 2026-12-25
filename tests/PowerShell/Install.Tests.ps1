# Copyright (c) 2026 Shazron Abdullah (shaztechio)
# SPDX-License-Identifier: MIT

BeforeAll {
    $script:RepoRoot = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..')).Path
    $script:InstallScript = Join-Path $script:RepoRoot 'install.ps1'
    . $script:InstallScript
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
        ($verOut -join "`n") | Should -Match 'claude-fix-windows 1\.0\.0'
    }
}
