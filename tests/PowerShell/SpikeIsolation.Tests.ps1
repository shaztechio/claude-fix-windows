# Copyright (c) 2026 Shazron Abdullah (shaztechio)
# SPDX-License-Identifier: MIT

BeforeAll {
    $script:SpikeScript = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\scripts\spike-isolation.ps1')).Path
    . $script:SpikeScript

    if (-not ('ClaudeFixTest.Win32Argv' -as [type])) {
        Add-Type -Namespace 'ClaudeFixTest' -Name 'Win32Argv' -MemberDefinition @'
[System.Runtime.InteropServices.DllImport("shell32.dll", SetLastError = true, CharSet = System.Runtime.InteropServices.CharSet.Unicode)]
private static extern System.IntPtr CommandLineToArgvW(string lpCmdLine, out int pNumArgs);

[System.Runtime.InteropServices.DllImport("kernel32.dll")]
private static extern System.IntPtr LocalFree(System.IntPtr hMem);

public static string[] Parse(string commandLine)
{
    int count;
    System.IntPtr ptr = CommandLineToArgvW(commandLine, out count);
    if (ptr == System.IntPtr.Zero)
    {
        throw new System.ComponentModel.Win32Exception(System.Runtime.InteropServices.Marshal.GetLastWin32Error());
    }
    try
    {
        string[] result = new string[count];
        for (int i = 0; i < count; i++)
        {
            System.IntPtr itemPtr = System.Runtime.InteropServices.Marshal.ReadIntPtr(ptr, i * System.IntPtr.Size);
            result[i] = System.Runtime.InteropServices.Marshal.PtrToStringUni(itemPtr);
        }
        return result;
    }
    finally
    {
        LocalFree(ptr);
    }
}
'@
    }
}

Describe 'ConvertTo-Win32CommandLineArgument (SEC-03)' {
    It 'Round-trips tricky paths, trailing backslashes, quotes, and flag-injection strings via Win32 CommandLineToArgvW' {
        $cases = @(
            'C:\Temp\claude-fix-spike\ProfileA',
            'C:\Temp\Spike With Spaces\ProfileA\',
            'C:\Temp\Spike[1]\Trailing\\',
            'C:\Weird\"Quoted"\Path\',
            'claude://oauth/callback?code=abc&state=123',
            'claude://evil" --gpu-launcher="cmd.exe /c calc.exe'
        )

        foreach ($raw in $cases) {
            $quotedDir = ConvertTo-Win32CommandLineArgument -Argument $raw -AlwaysQuote
            $quotedExtra = ConvertTo-Win32CommandLineArgument -Argument $raw -AlwaysQuote
            $cmdLine = '"C:\App\Claude.exe" --user-data-dir={0} {1}' -f $quotedDir, $quotedExtra
            $parsed = [ClaudeFixTest.Win32Argv]::Parse($cmdLine)

            $parsed.Count | Should -Be 3
            $parsed[0] | Should -Be 'C:\App\Claude.exe'
            $parsed[1] | Should -Be ('--user-data-dir=' + $raw)
            $parsed[2] | Should -Be $raw
        }
    }

    It 'Rejects control characters (NUL, CR, LF)' {
        { ConvertTo-Win32CommandLineArgument -Argument ("claude://test`n--flag") -AlwaysQuote } | Should -Throw
        { ConvertTo-Win32CommandLineArgument -Argument ("claude://test`r--flag") -AlwaysQuote } | Should -Throw
        { ConvertTo-Win32CommandLineArgument -Argument ("claude://test" + [char]0 + "x") -AlwaysQuote } | Should -Throw
    }
}

Describe 'Format-RedactedReportLine (SEC-08)' {
    It 'Redacts local USERPROFILE paths (case-insensitive, backslash and forward-slash) and standalone Users\username segments' {
        $line1 = '- **Command:** `"C:\Users\AliceSmith\.claude-fix\claude-router.exe" "%1"`'
        $red1 = Format-RedactedReportLine -Line $line1 -UserProfile 'C:\Users\alicesmith' -UserName 'AliceSmith'
        $red1 | Should -Be '- **Command:** `"%USERPROFILE%\.claude-fix\claude-router.exe" "%1"`'

        $line2 = 'Path C:/Users/AliceSmith/AppData/Local and D:\Users\AliceSmith\Other'
        $red2 = Format-RedactedReportLine -Line $line2 -UserProfile 'C:\Users\AliceSmith' -UserName 'AliceSmith'
        $red2 | Should -Be 'Path %USERPROFILE%/AppData/Local and D:\Users\<redacted-user>\Other'
    }
}

Describe 'Get-ClaudeAliasDiscovery and Resolve-SpikeTarget' {
    It 'Prefers claude-desktop.exe when both claude-desktop.exe and Claude.exe exist' {
        $appsDir = Join-Path $TestDrive 'WinAppsBoth'
        New-Item -ItemType Directory -Path $appsDir -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $appsDir 'claude-desktop.exe') -Value ''
        Set-Content -LiteralPath (Join-Path $appsDir 'Claude.exe') -Value ''

        $result = Get-ClaudeAliasDiscovery -WindowsAppsDir $appsDir
        $result.Selected.Exists | Should -BeTrue
        $result.Selected.Name | Should -Be 'claude-desktop.exe'
        $result.Selected.Path | Should -Be (Join-Path $appsDir 'claude-desktop.exe')
    }

    It 'Falls back to Claude.exe when claude-desktop.exe is absent' {
        $appsDir = Join-Path $TestDrive 'WinAppsLegacyAlias'
        New-Item -ItemType Directory -Path $appsDir -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $appsDir 'Claude.exe') -Value ''

        $result = Get-ClaudeAliasDiscovery -WindowsAppsDir $appsDir
        $result.Selected.Exists | Should -BeTrue
        $result.Selected.Name | Should -Be 'Claude.exe'
        $result.Selected.Path | Should -Be (Join-Path $appsDir 'Claude.exe')
    }

    It 'Returns Exists = false when no alias binary exists' {
        $appsDir = Join-Path $TestDrive 'WinAppsEmpty'
        New-Item -ItemType Directory -Path $appsDir -Force | Out-Null

        $result = Get-ClaudeAliasDiscovery -WindowsAppsDir $appsDir
        $result.Selected.Exists | Should -BeFalse
        $result.Checked.Count | Should -Be 2
    }

    It 'Selects claude-desktop.exe alias for Auto and Alias targets' {
        $aliasPath = Join-Path $TestDrive 'claude-desktop.exe'
        $discovery = [pscustomobject]@{
            Alias  = [pscustomobject]@{ Exists = $true; Path = $aliasPath }
            Msix   = @([pscustomobject]@{ ExePath = 'C:\Program Files\WindowsApps\Claude\app\Claude.exe'; ExeExists = $true })
            Legacy = @()
        }

        $autoTarget = Resolve-SpikeTarget -RequestedTarget 'Auto' -Discovery $discovery
        $autoTarget.Kind | Should -Be 'Alias'
        $autoTarget.Path | Should -Be $aliasPath

        $aliasTarget = Resolve-SpikeTarget -RequestedTarget 'Alias' -Discovery $discovery
        $aliasTarget.Kind | Should -Be 'Alias'
        $aliasTarget.Path | Should -Be $aliasPath
    }
}

Describe 'Start-ClaudeSpikeProcess argument formatting' {
    It 'Inserts -- delimiter before claude:// deep-link URIs (SEC-W1)' {
        $res = Start-ClaudeSpikeProcess `
            -ExecutablePath 'C:\WindowsApps\claude-desktop.exe' `
            -UserDataDir 'C:\Temp\ProfileA' `
            -ExtraArgument 'claude://claude-fix-spike-test' `
            -WhatIf

        $res.Success | Should -BeFalse
        $res.Arguments | Should -Be '--user-data-dir="C:\Temp\ProfileA" -- "claude://claude-fix-spike-test"'
    }
}

Describe 'Test-IsClaudeDesktopExecutablePath' {
    It 'Distinguishes Claude Desktop binaries from Claude Code CLI binaries' {
        Test-IsClaudeDesktopExecutablePath -ExecutablePath 'C:\Program Files\WindowsApps\Claude_19.56994.1.0_x64__pzs8sxrjxfjjc\app\claude.exe' | Should -BeTrue
        Test-IsClaudeDesktopExecutablePath -ExecutablePath 'C:\Users\Test\AppData\Local\Microsoft\WindowsApps\claude-desktop.exe' | Should -BeTrue
        Test-IsClaudeDesktopExecutablePath -ExecutablePath 'C:\Users\Test\AppData\Local\AnthropicClaude\app-1.0.0\Claude.exe' | Should -BeTrue
        Test-IsClaudeDesktopExecutablePath -ExecutablePath 'C:\Users\Test\AppData\Local\Claude-Data\claude_pzs8sxrjxfjjc\claude-code\2.1.355\abc\claude.exe' | Should -BeFalse
        Test-IsClaudeDesktopExecutablePath -ExecutablePath 'C:\Users\Test\AppData\Local\Microsoft\WinGet\Packages\Anthropic.ClaudeCode_Microsoft.Winget.Source_8wekyb3d8bbwe\claude.exe' | Should -BeFalse
    }
}
