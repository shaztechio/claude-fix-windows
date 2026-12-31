# Copyright (c) 2026 Shazron Abdullah (shaztechio)
# SPDX-License-Identifier: MIT

<#
.SYNOPSIS
    Unified claude-fix system tray switcher (claude-tray.exe) build, lifecycle, and autostart management.
#>

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

foreach ($siblingModule in @('Config', 'Compiler', 'IconGenerator')) {
    if (-not (Get-Module -Name $siblingModule)) {
        Import-Module (Join-Path $PSScriptRoot ($siblingModule + '.psm1')) -Global
    }
}

$script:TrayAutostartValueName = 'ClaudeFixTray'
$script:DefaultRunRegistryPath = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'

function Get-RunningTrayProcess {
    param(
        [Parameter(Mandatory = $true)]
        [string]$TrayExePath
    )
    $normTarget = Format-NormalizedPath -Path $TrayExePath
    $matchedProcs = New-Object 'System.Collections.Generic.List[object]'
    foreach ($proc in @(Get-Process -Name 'claude-tray' -ErrorAction SilentlyContinue)) {
        try {
            $procPath = Format-NormalizedPath -Path ([string]$proc.Path)
            if ([string]::Equals($procPath, $normTarget, [System.StringComparison]::OrdinalIgnoreCase)) {
                $matchedProcs.Add($proc) | Out-Null
            }
        }
        catch {
            Write-Verbose ("Could not inspect process {0}: {1}" -f $proc.Id, $_.Exception.Message)
        }
    }
    return @($matchedProcs.ToArray())
}

function Get-ClaudeFixTrayStatus {
    param(
        [string]$InstallRoot = (Join-Path $env:USERPROFILE '.claude-fix'),

        [string]$ProfilesRoot = (Join-Path $env:APPDATA 'Claude-Profiles'),

        [string]$RunRegistryPath = $script:DefaultRunRegistryPath
    )
    $paths = Get-ClaudeFixPath -InstallRoot $InstallRoot -ProfilesRoot $ProfilesRoot
    $runningProcs = @(Get-RunningTrayProcess -TrayExePath $paths.TrayExePath)
    $pids = @($runningProcs | ForEach-Object { [int]$_.Id })

    $autostartCmd = $null
    if (-not [string]::IsNullOrWhiteSpace($RunRegistryPath) -and (Test-Path -LiteralPath $RunRegistryPath)) {
        try {
            $props = Get-ItemProperty -LiteralPath $RunRegistryPath -Name $script:TrayAutostartValueName -ErrorAction SilentlyContinue
            if ($null -ne $props -and $props.PSObject.Properties[$script:TrayAutostartValueName]) {
                $val = [string]$props.($script:TrayAutostartValueName)
                if (-not [string]::IsNullOrWhiteSpace($val)) {
                    $autostartCmd = $val
                }
            }
        }
        catch {
            Write-Verbose ("Could not read Run registry key '{0}': {1}" -f $RunRegistryPath, $_.Exception.Message)
        }
    }

    return [pscustomobject]@{
        Running          = ($pids.Count -gt 0)
        ProcessIds       = $pids
        TrayExePath      = $paths.TrayExePath
        TrayBinaryExists = (Test-Path -LiteralPath $paths.TrayExePath -PathType Leaf)
        TrayIconPath     = $paths.TrayIconPath
        AutostartEnabled = (-not [string]::IsNullOrWhiteSpace($autostartCmd))
        AutostartCommand = $autostartCmd
    }
}

function New-ClaudeFixTrayBinary {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [string]$InstallRoot = (Join-Path $env:USERPROFILE '.claude-fix'),

        [string]$ProfilesRoot = (Join-Path $env:APPDATA 'Claude-Profiles'),

        [string]$CSharpSourceRoot = (Join-Path (Split-Path -Path $PSScriptRoot -Parent) 'CSharp'),

        [switch]$Force
    )
    $paths = Get-ClaudeFixPath -InstallRoot $InstallRoot -ProfilesRoot $ProfilesRoot
    $sharedDir = Join-Path $CSharpSourceRoot 'Shared'
    $trayProgram = Join-Path $CSharpSourceRoot 'Tray\Program.cs'
    $sharedSources = @(Get-ChildItem -LiteralPath $sharedDir -Filter '*.cs' -File | Sort-Object Name | Select-Object -ExpandProperty FullName)
    $sourceFiles = @($sharedSources) + @($trayProgram)

    if (-not $Force -and (Test-CompiledBinaryUpToDate -BinaryPath $paths.TrayExePath -SourceFiles $sourceFiles)) {
        return [pscustomobject]@{
            TrayExePath  = $paths.TrayExePath
            TrayIconPath = $paths.TrayIconPath
            Compiled     = $false
            WasRunning   = $false
        }
    }

    if (-not $PSCmdlet.ShouldProcess($paths.TrayExePath, 'Compile claude-tray.exe WinExe switcher')) {
        return [pscustomobject]@{
            TrayExePath  = $paths.TrayExePath
            TrayIconPath = $paths.TrayIconPath
            Compiled     = $false
            WasRunning   = $false
        }
    }

    if (-not (Test-Path -LiteralPath $paths.InstallRoot)) {
        New-Item -ItemType Directory -Path $paths.InstallRoot -Force | Out-Null
    }

    if ($Force -or -not (Test-Path -LiteralPath $paths.TrayIconPath -PathType Leaf)) {
        $null = New-ProfileIcon `
            -OutputPath $paths.TrayIconPath `
            -Label 'C' `
            -Color '#334155'
    }

    # Stop any running instance targeting this binary so csc.exe can overwrite it cleanly.
    $running = @(Get-RunningTrayProcess -TrayExePath $paths.TrayExePath)
    $wasRunning = ($running.Count -gt 0)
    if ($wasRunning) {
        $null = Stop-ClaudeFixTray -InstallRoot $paths.InstallRoot -ProfilesRoot $paths.ProfilesRoot
    }

    $compileRes = Invoke-CscCompile `
        -SourceFiles $sourceFiles `
        -OutputPath $paths.TrayExePath `
        -Target 'winexe' `
        -References @('System.Runtime.Serialization.dll', 'System.Xml.dll', 'System.Windows.Forms.dll', 'System.Drawing.dll') `
        -Win32Icon $paths.TrayIconPath `
        -Optimize

    return [pscustomobject]@{
        TrayExePath  = $paths.TrayExePath
        TrayIconPath = $paths.TrayIconPath
        Compiled     = $true
        WasRunning   = $wasRunning
        Compile      = $compileRes
    }
}

function Stop-ClaudeFixTray {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [string]$InstallRoot = (Join-Path $env:USERPROFILE '.claude-fix'),

        [string]$ProfilesRoot = (Join-Path $env:APPDATA 'Claude-Profiles')
    )
    $paths = Get-ClaudeFixPath -InstallRoot $InstallRoot -ProfilesRoot $ProfilesRoot
    $running = @(Get-RunningTrayProcess -TrayExePath $paths.TrayExePath)
    if ($running.Count -eq 0) {
        return [pscustomobject]@{
            Stopped     = $false
            WasRunning  = $false
            TrayExePath = $paths.TrayExePath
        }
    }

    if (-not $PSCmdlet.ShouldProcess($paths.TrayExePath, 'Stop running claude-tray.exe')) {
        return [pscustomobject]@{
            Stopped     = $false
            WasRunning  = $true
            TrayExePath = $paths.TrayExePath
        }
    }

    if (Test-Path -LiteralPath $paths.TrayExePath -PathType Leaf) {
        try {
            $stopArgs = '--install-root {0} --stop' -f (ConvertTo-Win32CommandLineArgument -Argument $paths.InstallRoot -AlwaysQuote)
            $stopProc = Start-Process -FilePath $paths.TrayExePath -ArgumentList $stopArgs -PassThru -WindowStyle Hidden
            if ($null -ne $stopProc) {
                $null = $stopProc.WaitForExit(3000)
            }
        }
        catch {
            Write-Verbose ("Graceful tray stop signal failed: {0}" -f $_.Exception.Message)
        }
    }

    $deadline = [DateTime]::UtcNow.AddSeconds(3)
    while ([DateTime]::UtcNow -lt $deadline) {
        $remaining = @(Get-RunningTrayProcess -TrayExePath $paths.TrayExePath)
        if ($remaining.Count -eq 0) {
            break
        }
        Start-Sleep -Milliseconds 150
    }

    foreach ($proc in @(Get-RunningTrayProcess -TrayExePath $paths.TrayExePath)) {
        try {
            Stop-Process -Id $proc.Id -Force -ErrorAction SilentlyContinue
        }
        catch {
            Write-Verbose ("Could not terminate claude-tray.exe PID {0}: {1}" -f $proc.Id, $_.Exception.Message)
        }
    }

    return [pscustomobject]@{
        Stopped     = $true
        WasRunning  = $true
        TrayExePath = $paths.TrayExePath
    }
}

function Start-ClaudeFixTray {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [string]$InstallRoot = (Join-Path $env:USERPROFILE '.claude-fix'),

        [string]$ProfilesRoot = (Join-Path $env:APPDATA 'Claude-Profiles'),

        [string]$CSharpSourceRoot = (Join-Path (Split-Path -Path $PSScriptRoot -Parent) 'CSharp'),

        [switch]$Rebuild,

        [switch]$KeepInTaskbar,

        [switch]$NoKeepInTaskbar
    )
    $paths = Get-ClaudeFixPath -InstallRoot $InstallRoot -ProfilesRoot $ProfilesRoot
    if ($KeepInTaskbar -and $NoKeepInTaskbar) {
        throw 'Cannot specify both --keep-in-taskbar and --no-keep-in-taskbar.'
    }

    if (-not $PSCmdlet.ShouldProcess($paths.TrayExePath, 'Start claude-fix tray switcher')) {
        return [pscustomobject]@{
            Started     = $false
            Compiled    = $false
            TrayExePath = $paths.TrayExePath
        }
    }

    $buildRes = New-ClaudeFixTrayBinary `
        -InstallRoot $paths.InstallRoot `
        -ProfilesRoot $paths.ProfilesRoot `
        -CSharpSourceRoot $CSharpSourceRoot `
        -Force:$Rebuild

    # If the user explicitly changed keep-in-taskbar on an already-running tray, restart cleanly so it applies.
    $alreadyRunning = @(Get-RunningTrayProcess -TrayExePath $paths.TrayExePath)
    if ($alreadyRunning.Count -gt 0 -and ($KeepInTaskbar -or $NoKeepInTaskbar)) {
        $null = Stop-ClaudeFixTray -InstallRoot $paths.InstallRoot -ProfilesRoot $paths.ProfilesRoot
        $alreadyRunning = @()
    }

    if ($alreadyRunning.Count -gt 0) {
        return [pscustomobject]@{
            Started        = $false
            AlreadyRunning = $true
            Compiled       = [bool]$buildRes.Compiled
            TrayExePath    = $paths.TrayExePath
        }
    }

    $argParts = New-Object 'System.Collections.Generic.List[string]'
    $argParts.Add('--install-root') | Out-Null
    $argParts.Add((ConvertTo-Win32CommandLineArgument -Argument $paths.InstallRoot -AlwaysQuote)) | Out-Null
    if ($KeepInTaskbar) {
        $argParts.Add('--keep-in-taskbar') | Out-Null
    }
    elseif ($NoKeepInTaskbar) {
        $argParts.Add('--no-keep-in-taskbar') | Out-Null
    }

    $null = Start-Process -FilePath $paths.TrayExePath -ArgumentList ($argParts -join ' ')

    return [pscustomobject]@{
        Started        = $true
        AlreadyRunning = $false
        Compiled       = [bool]$buildRes.Compiled
        TrayExePath    = $paths.TrayExePath
    }
}

function Set-ClaudeFixTrayAutostart {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)]
        [bool]$Enable,

        [string]$InstallRoot = (Join-Path $env:USERPROFILE '.claude-fix'),

        [string]$ProfilesRoot = (Join-Path $env:APPDATA 'Claude-Profiles'),

        [string]$RunRegistryPath = $script:DefaultRunRegistryPath,

        [string]$CSharpSourceRoot = (Join-Path (Split-Path -Path $PSScriptRoot -Parent) 'CSharp')
    )
    if ($RunRegistryPath -notmatch '^HKCU:\\.+') {
        throw ("RunRegistryPath must start with 'HKCU:\'. Got: '{0}'" -f $RunRegistryPath)
    }

    $paths = Get-ClaudeFixPath -InstallRoot $InstallRoot -ProfilesRoot $ProfilesRoot
    if ($Enable) {
        $command = '{0} --install-root {1}' -f (ConvertTo-Win32CommandLineArgument -Argument $paths.TrayExePath -AlwaysQuote), (ConvertTo-Win32CommandLineArgument -Argument $paths.InstallRoot -AlwaysQuote)
        if (-not $PSCmdlet.ShouldProcess($RunRegistryPath, ("Enable autostart value '{0}' = {1}" -f $script:TrayAutostartValueName, $command))) {
            return [pscustomobject]@{
                AutostartEnabled = $false
                AutostartCommand = $command
                Changed          = $false
            }
        }

        if (-not (Test-Path -LiteralPath $paths.TrayExePath -PathType Leaf)) {
            $null = New-ClaudeFixTrayBinary `
                -InstallRoot $paths.InstallRoot `
                -ProfilesRoot $paths.ProfilesRoot `
                -CSharpSourceRoot $CSharpSourceRoot
        }

        if (-not (Test-Path -LiteralPath $RunRegistryPath)) {
            New-Item -Path $RunRegistryPath -Force | Out-Null
        }
        Set-ItemProperty -LiteralPath $RunRegistryPath -Name $script:TrayAutostartValueName -Value $command -Type String
        return [pscustomobject]@{
            AutostartEnabled = $true
            AutostartCommand = $command
            Changed          = $true
        }
    }
    else {
        if (-not (Test-Path -LiteralPath $RunRegistryPath)) {
            return [pscustomobject]@{
                AutostartEnabled = $false
                AutostartCommand = $null
                Changed          = $false
            }
        }
        $existing = Get-ItemProperty -LiteralPath $RunRegistryPath -Name $script:TrayAutostartValueName -ErrorAction SilentlyContinue
        if ($null -eq $existing) {
            return [pscustomobject]@{
                AutostartEnabled = $false
                AutostartCommand = $null
                Changed          = $false
            }
        }
        if (-not $PSCmdlet.ShouldProcess($RunRegistryPath, ("Remove autostart value '{0}'" -f $script:TrayAutostartValueName))) {
            return [pscustomobject]@{
                AutostartEnabled = $true
                AutostartCommand = [string]$existing.($script:TrayAutostartValueName)
                Changed          = $false
            }
        }
        Remove-ItemProperty -LiteralPath $RunRegistryPath -Name $script:TrayAutostartValueName -ErrorAction SilentlyContinue
        return [pscustomobject]@{
            AutostartEnabled = $false
            AutostartCommand = $null
            Changed          = $true
        }
    }
}

Export-ModuleMember -Function @(
    'Get-ClaudeFixTrayStatus',
    'New-ClaudeFixTrayBinary',
    'Start-ClaudeFixTray',
    'Stop-ClaudeFixTray',
    'Set-ClaudeFixTrayAutostart'
)
