# Copyright (c) 2026 Shazron Abdullah (shaztechio)
# SPDX-License-Identifier: MIT

BeforeAll {
    $script:ShortcutsModule = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\src\PowerShell\Shortcuts.psm1')).Path
    Import-Module $script:ShortcutsModule -Force
}

Describe 'Shortcuts management' {
    BeforeEach {
        $script:WorkRoot = Join-Path $TestDrive ('lnk-' + [guid]::NewGuid().ToString('N'))
        $script:StartMenu = Join-Path $script:WorkRoot 'Programs'
        $script:Desktop = Join-Path $script:WorkRoot 'Desktop'
        $script:LauncherExe = Join-Path $script:WorkRoot 'launchers\claude-work.exe'
        $script:IconFile = Join-Path $script:WorkRoot 'launchers\claude-work.ico'
        New-Item -ItemType Directory -Path $script:StartMenu, $script:Desktop, (Split-Path $script:LauncherExe -Parent) -Force | Out-Null
        Set-Content -LiteralPath $script:LauncherExe -Value ''
        Set-Content -LiteralPath $script:IconFile -Value ''
    }

    It 'Sanitizes invalid filename characters in shortcut display names' {
        Get-SafeShortcutDisplayName -ProfileName 'Client: A/B*?' | Should -Be 'Client- A-B--'
        Get-SafeShortcutDisplayName -ProfileName '   ' | Should -Be 'Profile'
    }

    It 'Creates and removes Start Menu and Desktop shortcuts and prunes empty folder' {
        $prof = [pscustomobject]@{
            name            = 'Work'
            slug            = 'work'
            launcherExePath = $script:LauncherExe
            iconPath        = $script:IconFile
        }

        $created = New-ProfileShortcutSet -ProfileObject $prof -StartMenuProgramsDir $script:StartMenu -DesktopDir $script:Desktop
        $created.CreatedPaths.Count | Should -Be 2
        Test-Path -LiteralPath $created.StartMenuShortcut -PathType Leaf | Should -BeTrue
        Test-Path -LiteralPath $created.DesktopShortcut -PathType Leaf | Should -BeTrue

        $shell = New-Object -ComObject WScript.Shell
        try {
            $lnk = $shell.CreateShortcut($created.StartMenuShortcut)
            $lnk.TargetPath | Should -Be $script:LauncherExe
            $lnk.IconLocation | Should -Be ($script:IconFile + ',0')
            $null = [System.Runtime.InteropServices.Marshal]::FinalReleaseComObject($lnk)
        }
        finally {
            $null = [System.Runtime.InteropServices.Marshal]::FinalReleaseComObject($shell)
        }

        Get-ShortcutAppUserModelId -ShortcutPath $created.StartMenuShortcut | Should -Be 'ClaudeFix.Profile.work'
        Get-ShortcutAppUserModelId -ShortcutPath $created.DesktopShortcut | Should -Be 'ClaudeFix.Profile.work'

        $removed = Remove-ProfileShortcutSet -ProfileObject $prof -StartMenuProgramsDir $script:StartMenu -DesktopDir $script:Desktop
        $removed.RemovedPaths.Count | Should -Be 2
        Test-Path -LiteralPath $created.StartMenuShortcut | Should -BeFalse
        Test-Path -LiteralPath $created.DesktopShortcut | Should -BeFalse
        Test-Path -LiteralPath (Join-Path $script:StartMenu 'Claude Fix') | Should -BeFalse
    }

    It 'Skips Desktop shortcut when -NoDesktop is specified' {
        $prof = [pscustomobject]@{
            name            = 'Personal'
            slug            = 'personal'
            launcherExePath = $script:LauncherExe
            iconPath        = $script:IconFile
        }

        $created = New-ProfileShortcutSet -ProfileObject $prof -StartMenuProgramsDir $script:StartMenu -DesktopDir $script:Desktop -NoDesktop
        $created.CreatedPaths.Count | Should -Be 1
        $created.DesktopShortcut | Should -BeNullOrEmpty
        Test-Path -LiteralPath $created.StartMenuShortcut -PathType Leaf | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $script:Desktop 'Claude (Personal).lnk') | Should -BeFalse
    }

    It 'Creates and removes Claude Profile Picker Start Menu and Desktop shortcuts' {
        $pickerExe = Join-Path $script:WorkRoot 'claude-picker.exe'
        $pickerIco = Join-Path $script:WorkRoot 'claude-picker.ico'
        Set-Content -LiteralPath $pickerExe -Value ''
        Set-Content -LiteralPath $pickerIco -Value ''

        $created = New-PickerShortcutSet `
            -PickerExePath $pickerExe `
            -IconPath $pickerIco `
            -StartMenuProgramsDir $script:StartMenu `
            -DesktopDir $script:Desktop

        $created.CreatedPaths.Count | Should -Be 2
        Test-Path -LiteralPath $created.StartMenuShortcut -PathType Leaf | Should -BeTrue
        Test-Path -LiteralPath $created.DesktopShortcut -PathType Leaf | Should -BeTrue
        (Split-Path -Path $created.StartMenuShortcut -Leaf) | Should -Be 'Claude Profile Picker.lnk'
        (Split-Path -Path $created.DesktopShortcut -Leaf) | Should -Be 'Claude Profile Picker.lnk'
        Get-ShortcutAppUserModelId -ShortcutPath $created.StartMenuShortcut | Should -Be 'ClaudeFix.Picker'
        Get-ShortcutAppUserModelId -ShortcutPath $created.DesktopShortcut | Should -Be 'ClaudeFix.Picker'

        $removed = Remove-PickerShortcutSet -StartMenuProgramsDir $script:StartMenu -DesktopDir $script:Desktop
        $removed.RemovedPaths.Count | Should -Be 2
        Test-Path -LiteralPath $created.StartMenuShortcut | Should -BeFalse
        Test-Path -LiteralPath $created.DesktopShortcut | Should -BeFalse
        Test-Path -LiteralPath (Join-Path $script:StartMenu 'Claude Fix') | Should -BeFalse
    }
}
