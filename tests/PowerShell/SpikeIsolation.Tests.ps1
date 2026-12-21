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
