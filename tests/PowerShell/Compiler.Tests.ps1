# Copyright (c) 2026 Shazron Abdullah (shaztechio)
# SPDX-License-Identifier: MIT

BeforeAll {
    $script:CompilerModule = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\src\PowerShell\Compiler.psm1')).Path
    Import-Module $script:CompilerModule -Force
}

Describe 'Find-CscExecutable and Invoke-CscCompile' {
    It 'Locates inbox .NET Framework 4.x csc.exe on Windows' {
        $csc = Find-CscExecutable
        $csc.Found | Should -BeTrue
        $csc.Path | Should -Match 'v4\.0\.30319\\csc\.exe$'
        Test-Path -LiteralPath $csc.Path -PathType Leaf | Should -BeTrue
    }

    It 'Compiles a C# console fixture using inbox csc.exe and runs it cleanly' {
        $workDir = Join-Path $TestDrive ('csc-' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $workDir -Force | Out-Null

        $srcPath = Join-Path $workDir 'Hello.cs'
        $outExe = Join-Path $workDir 'out\hello.exe'
        @'
using System;
namespace ClaudeFixCompilerTest {
    public static class Program {
        public static int Main(string[] args) {
            Console.WriteLine("OK:" + args.Length);
            return 0;
        }
    }
}
'@ | Set-Content -LiteralPath $srcPath -Encoding UTF8

        $res = Invoke-CscCompile -SourceFiles @($srcPath) -OutputPath $outExe -Target exe -Optimize
        $res.Success | Should -BeTrue
        $res.ExitCode | Should -Be 0
        Test-Path -LiteralPath $outExe -PathType Leaf | Should -BeTrue

        $runOut = & $outExe 'alpha' 'beta'
        $LASTEXITCODE | Should -Be 0
        $runOut | Should -Be 'OK:2'
    }

    It 'Reports compile failures via -NoThrow and throws by default' {
        $workDir = Join-Path $TestDrive ('csc-bad-' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $workDir -Force | Out-Null

        $badSrc = Join-Path $workDir 'Broken.cs'
        $outExe = Join-Path $workDir 'broken.exe'
        'this is not valid C#;' | Set-Content -LiteralPath $badSrc -Encoding UTF8

        $noThrowRes = Invoke-CscCompile -SourceFiles @($badSrc) -OutputPath $outExe -Target exe -NoThrow
        $noThrowRes.Success | Should -BeFalse
        $noThrowRes.ExitCode | Should -Not -Be 0

        { Invoke-CscCompile -SourceFiles @($badSrc) -OutputPath $outExe -Target exe } | Should -Throw
    }

    It 'Replaces an in-use executable cleanly by retiring the locked image to .old' {
        $workDir = Join-Path $TestDrive ('csc-inuse-' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $workDir -Force | Out-Null

        $src1 = Join-Path $workDir 'Waiter1.cs'
        $src2 = Join-Path $workDir 'Waiter2.cs'
        $outExe = Join-Path $workDir 'runner.exe'
        @'
using System.Threading;
namespace ClaudeFixInUseTest {
    public static class Program {
        public static int Main() { Thread.Sleep(15000); return 0; }
    }
}
'@ | Set-Content -LiteralPath $src1 -Encoding UTF8
        @'
using System;
namespace ClaudeFixInUseTest {
    public static class Program {
        public static int Main() { Console.WriteLine("V2"); return 0; }
    }
}
'@ | Set-Content -LiteralPath $src2 -Encoding UTF8

        $r1 = Invoke-CscCompile -SourceFiles @($src1) -OutputPath $outExe -Target exe
        $r1.Success | Should -BeTrue

        $proc = Start-Process -FilePath $outExe -PassThru -WindowStyle Hidden
        try {
            Start-Sleep -Milliseconds 300
            $r2 = Invoke-CscCompile -SourceFiles @($src2) -OutputPath $outExe -Target exe
            $r2.Success | Should -BeTrue
            (& $outExe) | Should -Be 'V2'
        }
        finally {
            try {
                if (-not $proc.HasExited) {
                    $proc.Kill()
                    $proc.WaitForExit(3000) | Out-Null
                }
            }
            catch {
                Write-Verbose ("Cleanup ignore: {0}" -f $_.Exception.Message)
            }
            $proc.Dispose()
        }
    }

    It 'Detects missing, up-to-date, and stale binaries in Test-CompiledBinaryUpToDate' {
        $workDir = Join-Path $TestDrive ('csc-uptodate-' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $workDir -Force | Out-Null

        $srcPath = Join-Path $workDir 'Check.cs'
        $outExe = Join-Path $workDir 'check.exe'
        @'
namespace ClaudeFixUpToDateTest {
    public static class Program {
        public static int Main() { return 0; }
    }
}
'@ | Set-Content -LiteralPath $srcPath -Encoding UTF8

        Test-CompiledBinaryUpToDate -BinaryPath $outExe -SourceFiles @($srcPath) | Should -BeFalse

        $res = Invoke-CscCompile -SourceFiles @($srcPath) -OutputPath $outExe -Target exe
        $res.Success | Should -BeTrue
        Test-CompiledBinaryUpToDate -BinaryPath $outExe -SourceFiles @($srcPath) | Should -BeTrue

        # Backdate binary older than source file -> stale
        (Get-Item -LiteralPath $outExe).LastWriteTimeUtc = [DateTime]::UtcNow.AddDays(-2)
        Test-CompiledBinaryUpToDate -BinaryPath $outExe -SourceFiles @($srcPath) | Should -BeFalse
    }
}
