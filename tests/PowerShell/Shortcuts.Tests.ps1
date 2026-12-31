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

    It 'Updates matching pinned TaskBar and ImplicitAppShortcuts icons without touching unrelated pinned shortcuts' {
        $userPinned = Join-Path $script:WorkRoot 'User Pinned'
        $taskBarDir = Join-Path $userPinned 'TaskBar'
        $implicitDir = Join-Path $userPinned 'ImplicitAppShortcuts\abc123'
        New-Item -ItemType Directory -Path $taskBarDir, $implicitDir -Force | Out-Null

        $otherExe = Join-Path $script:WorkRoot 'other.exe'
        $otherIco = Join-Path $script:WorkRoot 'other.ico'
        Set-Content -LiteralPath $otherExe -Value ''
        Set-Content -LiteralPath $otherIco -Value ''

        $pinnedTaskbar = Join-Path $taskBarDir 'Claude (Work).lnk'
        $pinnedImplicit = Join-Path $implicitDir 'Claude (Work).lnk'
        $pinnedOther = Join-Path $taskBarDir 'Other.lnk'

        $null = New-ClaudeFixShortcut -ShortcutPath $pinnedTaskbar -TargetPath $script:LauncherExe -IconPath $script:IconFile -AppUserModelId 'ClaudeFix.Profile.work'
        $null = New-ClaudeFixShortcut -ShortcutPath $pinnedImplicit -TargetPath $script:LauncherExe -IconPath $script:IconFile -AppUserModelId 'ClaudeFix.Profile.work'
        $null = New-ClaudeFixShortcut -ShortcutPath $pinnedOther -TargetPath $otherExe -IconPath $otherIco -AppUserModelId 'Other.App'

        # Simulate content-hashed icon rotation (new .ico created, old .ico removed)
        $newIcon = Join-Path $script:WorkRoot 'launchers\claude-work-deadbeef.ico'
        Set-Content -LiteralPath $newIcon -Value ''
        Remove-Item -LiteralPath $script:IconFile -Force

        $prof = [pscustomobject]@{
            name            = 'Work'
            slug            = 'work'
            launcherExePath = $script:LauncherExe
            iconPath        = $newIcon
        }

        $res = New-ProfileShortcutSet `
            -ProfileObject $prof `
            -StartMenuProgramsDir $script:StartMenu `
            -DesktopDir $script:Desktop `
            -UserPinnedDir $userPinned

        @($res.UpdatedPinnedPaths).Count | Should -Be 2

        $shell = New-Object -ComObject WScript.Shell
        try {
            $scTb = $shell.CreateShortcut($pinnedTaskbar)
            $scTb.IconLocation | Should -Be ($newIcon + ',0')
            $null = [System.Runtime.InteropServices.Marshal]::FinalReleaseComObject($scTb)

            $scImp = $shell.CreateShortcut($pinnedImplicit)
            $scImp.IconLocation | Should -Be ($newIcon + ',0')
            $null = [System.Runtime.InteropServices.Marshal]::FinalReleaseComObject($scImp)

            $scOther = $shell.CreateShortcut($pinnedOther)
            $scOther.IconLocation | Should -Be ($otherIco + ',0')
            $null = [System.Runtime.InteropServices.Marshal]::FinalReleaseComObject($scOther)
        }
        finally {
            $null = [System.Runtime.InteropServices.Marshal]::FinalReleaseComObject($shell)
        }

        Get-ShortcutAppUserModelId -ShortcutPath $pinnedTaskbar | Should -Be 'ClaudeFix.Profile.work'
        Get-ShortcutAppUserModelId -ShortcutPath $pinnedImplicit | Should -Be 'ClaudeFix.Profile.work'
        Get-ShortcutAppUserModelId -ShortcutPath $pinnedOther | Should -Be 'Other.App'
    }
}
