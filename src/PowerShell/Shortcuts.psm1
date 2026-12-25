# Copyright (c) 2026 Shazron Abdullah (shaztechio)
# SPDX-License-Identifier: MIT

<#
.SYNOPSIS
    Start Menu and Desktop .lnk shortcut management via native WScript.Shell COM.
#>

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Get-SafeShortcutDisplayName {
    param(
        [Parameter(Mandatory = $true)]
        [string]$ProfileName
    )
    $invalidChars = [System.IO.Path]::GetInvalidFileNameChars()
    $sb = New-Object System.Text.StringBuilder
    foreach ($ch in $ProfileName.Trim().ToCharArray()) {
        if ($invalidChars -contains $ch) {
            $null = $sb.Append('-')
        }
        else {
            $null = $sb.Append($ch)
        }
    }
    $clean = $sb.ToString().Trim(' ', '.')
    if ([string]::IsNullOrWhiteSpace($clean)) {
        return 'Profile'
    }
    return $clean
}

function Get-ClaudeFixShortcutPath {
    param(
        [Parameter(Mandatory = $true)]
        [string]$ProfileName,

        [string]$StartMenuProgramsDir = ([System.Environment]::GetFolderPath('Programs')),

        [string]$DesktopDir = ([System.Environment]::GetFolderPath('Desktop'))
    )
    $safeName = Get-SafeShortcutDisplayName -ProfileName $ProfileName
    $fileName = 'Claude ({0}).lnk' -f $safeName
    $startMenuFolder = Join-Path $StartMenuProgramsDir 'Claude Fix'

    return [pscustomobject]@{
        DisplayName       = $safeName
        FileName          = $fileName
        StartMenuFolder   = $startMenuFolder
        StartMenuShortcut = (Join-Path $startMenuFolder $fileName)
        DesktopShortcut   = (Join-Path $DesktopDir $fileName)
    }
}

function New-ClaudeFixShortcut {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)]
        [string]$ShortcutPath,

        [Parameter(Mandatory = $true)]
        [string]$TargetPath,

        [string]$Arguments = '',

        [string]$IconPath = '',

        [string]$Description = '',

        [string]$WorkingDirectory = ''
    )
    $fullShortcutPath = [System.IO.Path]::GetFullPath($ShortcutPath)
    $fullTargetPath = [System.IO.Path]::GetFullPath($TargetPath)

    if (-not $PSCmdlet.ShouldProcess($fullShortcutPath, ('Create shortcut targeting {0}' -f $fullTargetPath))) {
        return $false
    }

    $parentDir = Split-Path -Path $fullShortcutPath -Parent
    if (-not [string]::IsNullOrWhiteSpace($parentDir) -and -not (Test-Path -LiteralPath $parentDir)) {
        New-Item -ItemType Directory -Path $parentDir -Force | Out-Null
    }

    $shell = New-Object -ComObject WScript.Shell
    $shortcut = $null
    try {
        $shortcut = $shell.CreateShortcut($fullShortcutPath)
        $shortcut.TargetPath = $fullTargetPath
        if (-not [string]::IsNullOrEmpty($Arguments)) {
            $shortcut.Arguments = $Arguments
        }
        if (-not [string]::IsNullOrWhiteSpace($WorkingDirectory)) {
            $shortcut.WorkingDirectory = [System.IO.Path]::GetFullPath($WorkingDirectory)
        }
        else {
            $shortcut.WorkingDirectory = Split-Path -Path $fullTargetPath -Parent
        }
        if (-not [string]::IsNullOrWhiteSpace($IconPath)) {
            $shortcut.IconLocation = ([System.IO.Path]::GetFullPath($IconPath)) + ',0'
        }
        if (-not [string]::IsNullOrWhiteSpace($Description)) {
            $shortcut.Description = $Description
        }
        $shortcut.Save()
        return $true
    }
    finally {
        if ($null -ne $shortcut) {
            $null = [System.Runtime.InteropServices.Marshal]::FinalReleaseComObject($shortcut)
        }
        if ($null -ne $shell) {
            $null = [System.Runtime.InteropServices.Marshal]::FinalReleaseComObject($shell)
        }
    }
}

function New-ProfileShortcutSet {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)]
        [object]$ProfileObject,

        [string]$StartMenuProgramsDir = ([System.Environment]::GetFolderPath('Programs')),

        [string]$DesktopDir = ([System.Environment]::GetFolderPath('Desktop')),

        [switch]$NoDesktop
    )
    $paths = Get-ClaudeFixShortcutPath `
        -ProfileName ([string]$ProfileObject.name) `
        -StartMenuProgramsDir $StartMenuProgramsDir `
        -DesktopDir $DesktopDir

    $targetExe = [string]$ProfileObject.launcherExePath
    $iconPath = if ($ProfileObject.PSObject.Properties['iconPath'] -and -not [string]::IsNullOrWhiteSpace([string]$ProfileObject.iconPath)) {
        [string]$ProfileObject.iconPath
    }
    else {
        ''
    }
    $desc = 'Launch Claude Desktop ({0} profile)' -f $ProfileObject.name

    $created = New-Object 'System.Collections.Generic.List[string]'
    if ($PSCmdlet.ShouldProcess($paths.StartMenuShortcut, 'Create Start Menu shortcut')) {
        $ok = New-ClaudeFixShortcut `
            -ShortcutPath $paths.StartMenuShortcut `
            -TargetPath $targetExe `
            -IconPath $iconPath `
            -Description $desc
        if ($ok) {
            $created.Add($paths.StartMenuShortcut) | Out-Null
        }
    }

    if (-not $NoDesktop) {
        if ($PSCmdlet.ShouldProcess($paths.DesktopShortcut, 'Create Desktop shortcut')) {
            $ok = New-ClaudeFixShortcut `
                -ShortcutPath $paths.DesktopShortcut `
                -TargetPath $targetExe `
                -IconPath $iconPath `
                -Description $desc
            if ($ok) {
                $created.Add($paths.DesktopShortcut) | Out-Null
            }
        }
    }

    return [pscustomobject]@{
        StartMenuShortcut = $paths.StartMenuShortcut
        DesktopShortcut   = if (-not $NoDesktop) { $paths.DesktopShortcut } else { $null }
        CreatedPaths      = @($created.ToArray())
    }
}

function Remove-ProfileShortcutSet {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)]
        [object]$ProfileObject,

        [string]$StartMenuProgramsDir = ([System.Environment]::GetFolderPath('Programs')),

        [string]$DesktopDir = ([System.Environment]::GetFolderPath('Desktop'))
    )
    $paths = Get-ClaudeFixShortcutPath `
        -ProfileName ([string]$ProfileObject.name) `
        -StartMenuProgramsDir $StartMenuProgramsDir `
        -DesktopDir $DesktopDir

    $removed = New-Object 'System.Collections.Generic.List[string]'
    foreach ($lnkPath in @($paths.StartMenuShortcut, $paths.DesktopShortcut)) {
        if (Test-Path -LiteralPath $lnkPath -PathType Leaf) {
            if ($PSCmdlet.ShouldProcess($lnkPath, 'Remove profile shortcut')) {
                Remove-Item -LiteralPath $lnkPath -Force
                $removed.Add($lnkPath) | Out-Null
            }
        }
    }

    if (Test-Path -LiteralPath $paths.StartMenuFolder -PathType Container) {
        $remaining = @(Get-ChildItem -LiteralPath $paths.StartMenuFolder -Force -ErrorAction SilentlyContinue)
        if ($remaining.Count -eq 0) {
            if ($PSCmdlet.ShouldProcess($paths.StartMenuFolder, 'Remove empty Claude Fix Start Menu folder')) {
                Remove-Item -LiteralPath $paths.StartMenuFolder -Force
            }
        }
    }

    return [pscustomobject]@{
        RemovedPaths = @($removed.ToArray())
    }
}

Export-ModuleMember -Function @(
    'Get-SafeShortcutDisplayName',
    'Get-ClaudeFixShortcutPath',
    'New-ClaudeFixShortcut',
    'New-ProfileShortcutSet',
    'Remove-ProfileShortcutSet'
)
