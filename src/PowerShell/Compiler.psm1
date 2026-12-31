# Copyright (c) 2026 Shazron Abdullah (shaztechio)
# SPDX-License-Identifier: MIT

<#
.SYNOPSIS
    Zero-dependency inbox .NET Framework 4.x csc.exe discovery and compilation wrapper.
    Compatible with both Windows PowerShell 5.1 and PowerShell 7+ (avoids Add-Type -OutputAssembly).
#>

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Find-CscExecutable {
    param(
        [string]$Windir = $env:WINDIR
    )
    $candidates = @(
        [pscustomobject]@{
            Architecture = 'x64'
            Path         = (Join-Path $Windir 'Microsoft.NET\Framework64\v4.0.30319\csc.exe')
        },
        [pscustomobject]@{
            Architecture = 'x86'
            Path         = (Join-Path $Windir 'Microsoft.NET\Framework\v4.0.30319\csc.exe')
        }
    )

    foreach ($cand in $candidates) {
        if (Test-Path -LiteralPath $cand.Path -PathType Leaf) {
            $fileVersion = $null
            try {
                $fileVersion = (Get-Item -LiteralPath $cand.Path -ErrorAction Stop).VersionInfo.FileVersion
            }
            catch {
                Write-Verbose ("Could not read FileVersion from '{0}': {1}" -f $cand.Path, $_.Exception.Message)
            }
            return [pscustomobject]@{
                Found        = $true
                Path         = $cand.Path
                Architecture = $cand.Architecture
                FileVersion  = $fileVersion
            }
        }
    }

    return [pscustomobject]@{
        Found        = $false
        Path         = $candidates[0].Path
        Architecture = $null
        FileVersion  = $null
    }
}

function Invoke-CscCompile {
    param(
        [Parameter(Mandatory = $true)]
        [string[]]$SourceFiles,

        [Parameter(Mandatory = $true)]
        [string]$OutputPath,

        [ValidateSet('winexe', 'exe', 'library')]
        [string]$Target = 'winexe',

        [string[]]$References = @(),

        [string]$Win32Icon = '',

        [switch]$Optimize,

        [string]$CscPath = '',

        [switch]$NoThrow
    )
    if ($SourceFiles.Count -eq 0) {
        throw 'At least one C# source file must be specified.'
    }

    $resolvedSources = New-Object 'System.Collections.Generic.List[string]'
    foreach ($src in $SourceFiles) {
        if ([string]::IsNullOrWhiteSpace($src) -or -not (Test-Path -LiteralPath $src -PathType Leaf)) {
            throw ("C# source file not found: '{0}'" -f $src)
        }
        $resolvedSources.Add(([System.IO.Path]::GetFullPath($src))) | Out-Null
    }

    $resolvedCsc = $CscPath
    if ([string]::IsNullOrWhiteSpace($resolvedCsc)) {
        $cscInfo = Find-CscExecutable
        if (-not $cscInfo.Found) {
            throw ("Inbox .NET Framework 4.x csc.exe was not found (checked '{0}')." -f $cscInfo.Path)
        }
        $resolvedCsc = $cscInfo.Path
    }
    elseif (-not (Test-Path -LiteralPath $resolvedCsc -PathType Leaf)) {
        throw ("Specified csc.exe path does not exist: '{0}'" -f $resolvedCsc)
    }

    $fullOutputPath = [System.IO.Path]::GetFullPath($OutputPath)
    $outParent = Split-Path -Path $fullOutputPath -Parent
    $outLeaf = Split-Path -Path $fullOutputPath -Leaf
    if (-not [string]::IsNullOrWhiteSpace($outParent) -and -not (Test-Path -LiteralPath $outParent)) {
        New-Item -ItemType Directory -Path $outParent -Force | Out-Null
    }

    # Best-effort cleanup of any unlocked .old binaries left over from replacing an in-use launcher.
    if (-not [string]::IsNullOrWhiteSpace($outParent) -and (Test-Path -LiteralPath $outParent -PathType Container)) {
        foreach ($staleOld in @(Get-ChildItem -LiteralPath $outParent -Filter ($outLeaf + '.*.old') -File -ErrorAction SilentlyContinue)) {
            Remove-Item -LiteralPath $staleOld.FullName -Force -ErrorAction SilentlyContinue
        }
    }

    $stagingOutputPath = $fullOutputPath + '.' + ([guid]::NewGuid().ToString('N').Substring(0, 8)) + '.tmp'

    $cscArgs = New-Object 'System.Collections.Generic.List[string]'
    $cscArgs.Add('/nologo') | Out-Null
    $cscArgs.Add('/utf8output') | Out-Null
    $cscArgs.Add('/target:' + $Target) | Out-Null
    $cscArgs.Add('/out:' + $stagingOutputPath) | Out-Null

    if ($Optimize) {
        $cscArgs.Add('/optimize+') | Out-Null
    }

    foreach ($ref in @($References)) {
        if (-not [string]::IsNullOrWhiteSpace($ref)) {
            $cscArgs.Add('/r:' + $ref.Trim()) | Out-Null
        }
    }

    if (-not [string]::IsNullOrWhiteSpace($Win32Icon)) {
        if (-not (Test-Path -LiteralPath $Win32Icon -PathType Leaf)) {
            throw ("Win32 icon file not found: '{0}'" -f $Win32Icon)
        }
        $cscArgs.Add('/win32icon:' + ([System.IO.Path]::GetFullPath($Win32Icon))) | Out-Null
    }

    foreach ($src in $resolvedSources) {
        $cscArgs.Add($src) | Out-Null
    }

    $rawOutput = @()
    $exitCode = 1
    try {
        $rawOutput = @(& $resolvedCsc @cscArgs 2>&1 | ForEach-Object { $_.ToString() })
        $exitCode = $LASTEXITCODE

        if ($exitCode -eq 0 -and (Test-Path -LiteralPath $stagingOutputPath -PathType Leaf)) {
            if (Test-Path -LiteralPath $fullOutputPath -PathType Leaf) {
                try {
                    [System.IO.File]::Delete($fullOutputPath)
                    [System.IO.File]::Move($stagingOutputPath, $fullOutputPath)
                }
                catch {
                    # On Windows, a running WinExe (such as a WSL2 URL-bridge launcher) cannot be
                    # overwritten in place, but NTFS allows renaming it aside before placing the new binary.
                    $retiredPath = $fullOutputPath + '.' + ([guid]::NewGuid().ToString('N').Substring(0, 8)) + '.old'
                    [System.IO.File]::Move($fullOutputPath, $retiredPath)
                    [System.IO.File]::Move($stagingOutputPath, $fullOutputPath)
                }
            }
            else {
                [System.IO.File]::Move($stagingOutputPath, $fullOutputPath)
            }
        }
    }
    finally {
        if (Test-Path -LiteralPath $stagingOutputPath -PathType Leaf) {
            Remove-Item -LiteralPath $stagingOutputPath -Force -ErrorAction SilentlyContinue
        }
    }

    $outputText = ($rawOutput -join [System.Environment]::NewLine).Trim()

    $result = [pscustomobject]@{
        Success    = ($exitCode -eq 0 -and (Test-Path -LiteralPath $fullOutputPath -PathType Leaf))
        ExitCode   = $exitCode
        CscPath    = $resolvedCsc
        OutputPath = $fullOutputPath
        Output     = $outputText
        Arguments  = @($cscArgs.ToArray())
    }

    if (-not $result.Success -and -not $NoThrow) {
        $detail = if (-not [string]::IsNullOrWhiteSpace($outputText)) { $outputText } else { 'No compiler output.' }
        throw ("csc.exe compilation failed with exit code {0}: {1}" -f $exitCode, $detail)
    }

    return $result
}

function Test-CompiledBinaryUpToDate {
    param(
        [Parameter(Mandatory = $true)]
        [AllowNull()]
        [AllowEmptyString()]
        [string]$BinaryPath,

        [Parameter(Mandatory = $true)]
        [string[]]$SourceFiles
    )
    if ([string]::IsNullOrWhiteSpace($BinaryPath) -or -not (Test-Path -LiteralPath $BinaryPath -PathType Leaf)) {
        return $false
    }
    if ($null -eq $SourceFiles -or $SourceFiles.Count -eq 0) {
        return $false
    }

    $binItem = Get-Item -LiteralPath $BinaryPath -ErrorAction SilentlyContinue
    if ($null -eq $binItem) {
        return $false
    }
    $binTime = $binItem.LastWriteTimeUtc

    foreach ($src in $SourceFiles) {
        if ([string]::IsNullOrWhiteSpace($src) -or -not (Test-Path -LiteralPath $src -PathType Leaf)) {
            return $false
        }
        $srcItem = Get-Item -LiteralPath $src -ErrorAction SilentlyContinue
        if ($null -eq $srcItem -or $srcItem.LastWriteTimeUtc -gt $binTime) {
            return $false
        }
    }

    return $true
}

Export-ModuleMember -Function @(
    'Find-CscExecutable',
    'Invoke-CscCompile',
    'Test-CompiledBinaryUpToDate'
)
