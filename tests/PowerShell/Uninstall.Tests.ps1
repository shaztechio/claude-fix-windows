# Copyright (c) 2026 Shazron Abdullah (shaztechio)
# SPDX-License-Identifier: MIT

BeforeAll {
    $script:UninstallScript = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\uninstall.ps1')).Path
    . $script:UninstallScript

    function Write-TestShortcut {
        param(
            [Parameter(Mandatory = $true)]
            [string]$LinkPath,

            [Parameter(Mandatory = $true)]
            [string]$TargetPath
        )
        $shell = New-Object -ComObject WScript.Shell
        try {
            $lnk = $shell.CreateShortcut($LinkPath)
            $lnk.TargetPath = $TargetPath
            $lnk.Save()
            [System.Runtime.InteropServices.Marshal]::FinalReleaseComObject($lnk) | Out-Null
        }
        finally {
            [System.Runtime.InteropServices.Marshal]::FinalReleaseComObject($shell) | Out-Null
        }
    }

    function Write-TestRegValue {
        param(
            [Parameter(Mandatory = $true)]
            [string]$SubKeyPath,

            [AllowEmptyString()]
            [string]$Name = '',

            [Parameter(Mandatory = $true)]
            [object]$Value,

            [Microsoft.Win32.RegistryValueKind]$Kind = [Microsoft.Win32.RegistryValueKind]::String
        )
        $key = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey($SubKeyPath)
        try {
            $key.SetValue($Name, $Value, $Kind)
        }
        finally {
            $key.Dispose()
        }
    }

    function Get-TestRegValue {
        param(
            [Parameter(Mandatory = $true)]
            [string]$SubKeyPath,

            [AllowEmptyString()]
            [string]$Name = ''
        )
        $key = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey($SubKeyPath, $false)
        if ($null -eq $key) {
            return [pscustomobject]@{
                KeyExists   = $false
                ValueExists = $false
                Value       = $null
            }
        }
        try {
            $names = @($key.GetValueNames())
            $hasValue = ($names -contains $Name)
            $val = if ($hasValue) { $key.GetValue($Name) } else { $null }
            return [pscustomobject]@{
                KeyExists   = $true
                ValueExists = $hasValue
                Value       = $val
            }
        }
        finally {
            $key.Dispose()
        }
    }
}

Describe 'Get-FilteredPathValue' {
    It 'Removes matching entry regardless of case or trailing backslash' {
        $result = Get-FilteredPathValue `
            -PathValue 'C:\Windows\System32;c:\users\alice\.claude-fix\bin\;C:\Tools' `
            -EntryToRemove 'C:\Users\Alice\.claude-fix\bin'

        $result.Changed | Should -BeTrue
        $result.Value | Should -Be 'C:\Windows\System32;C:\Tools'
    }

    It 'Returns Changed = false when entry is not present' {
        $result = Get-FilteredPathValue `
            -PathValue 'C:\Windows\System32;C:\Tools' `
            -EntryToRemove 'C:\Users\Alice\.claude-fix\bin'

        $result.Changed | Should -BeFalse
        $result.Value | Should -Be 'C:\Windows\System32;C:\Tools'
    }

    It 'Handles empty and null PATH values cleanly' {
        $empty = Get-FilteredPathValue -PathValue '' -EntryToRemove 'C:\Users\Alice\.claude-fix\bin'
        $empty.Changed | Should -BeFalse
        $empty.Value | Should -Be ''

        $nullRes = Get-FilteredPathValue -PathValue $null -EntryToRemove 'C:\Users\Alice\.claude-fix\bin'
        $nullRes.Changed | Should -BeFalse
        $nullRes.Value | Should -Be ''
    }
}

Describe 'Unregister-ClaudeFixProtocol' {
    BeforeEach {
        $script:TestSubKey = 'Software\ClaudeFixPesterTest-{0}' -f ([guid]::NewGuid().ToString('N'))
        $script:TestRegRoot = 'HKCU:\{0}' -f $script:TestSubKey
    }

    AfterEach {
        if ($script:TestSubKey) {
            [Microsoft.Win32.Registry]::CurrentUser.DeleteSubKeyTree($script:TestSubKey, $false)
        }
    }

    It 'Restores overwritten Classes\claude keys and removes extra unbacked-up values from backup' {
        Write-TestRegValue -SubKeyPath "$($script:TestSubKey)\Classes\ClaudeFix.Router\shell\open\command" -Value '"C:\Users\Alice\.claude-fix\claude-router.exe" "%1"'
        Write-TestRegValue -SubKeyPath "$($script:TestSubKey)\ClaudeFix\Capabilities\URLAssociations" -Name 'claude' -Value 'ClaudeFix.Router'
        Write-TestRegValue -SubKeyPath "$($script:TestSubKey)\RegisteredApplications" -Name 'ClaudeFix' -Value 'Software\ClaudeFix\Capabilities'
        Write-TestRegValue -SubKeyPath "$($script:TestSubKey)\Classes\claude" -Value 'Modified Protocol'
        Write-TestRegValue -SubKeyPath "$($script:TestSubKey)\Classes\claude" -Name 'ExtraAddedByFix' -Value 'should-be-removed'
        Write-TestRegValue -SubKeyPath "$($script:TestSubKey)\Classes\claude\shell\open\command" -Value '"C:\Users\Alice\.claude-fix\claude-router.exe" "%1"'

        $backup = @{
            schemaVersion = 1
            capturedAt    = '2026-12-21T04:36:00Z'
            keys          = @(
                @{
                    relativePath = 'Classes\claude'
                    existed      = $true
                    values       = @(
                        @{ name = ''; kind = 'String'; value = 'URL:Claude Protocol' },
                        @{ name = 'URL Protocol'; kind = 'String'; value = '' }
                    )
                },
                @{
                    relativePath = 'Classes\claude\DefaultIcon'
                    existed      = $true
                    values       = @(
                        @{ name = ''; kind = 'String'; value = 'C:\Original\Claude.exe,0' }
                    )
                },
                @{
                    relativePath = 'Classes\claude\shell\open\command'
                    existed      = $true
                    values       = @(
                        @{ name = ''; kind = 'String'; value = '"C:\Original\Claude.exe" "%1"' }
                    )
                }
            )
            values        = @(
                @{
                    relativePath = 'RegisteredApplications'
                    name         = 'ClaudeFix'
                    existed      = $false
                    kind         = 'String'
                    value        = $null
                }
            )
        } | ConvertTo-Json -Depth 6 | ConvertFrom-Json

        $null = Unregister-ClaudeFixProtocol -SoftwareRoot $script:TestRegRoot -Backup $backup

        (Get-TestRegValue -SubKeyPath "$($script:TestSubKey)\Classes\ClaudeFix.Router").KeyExists | Should -BeFalse
        (Get-TestRegValue -SubKeyPath "$($script:TestSubKey)\ClaudeFix").KeyExists | Should -BeFalse
        (Get-TestRegValue -SubKeyPath "$($script:TestSubKey)\RegisteredApplications" -Name 'ClaudeFix').ValueExists | Should -BeFalse
        (Get-TestRegValue -SubKeyPath "$($script:TestSubKey)\Classes\claude" -Name '').Value | Should -Be 'URL:Claude Protocol'
        (Get-TestRegValue -SubKeyPath "$($script:TestSubKey)\Classes\claude" -Name 'URL Protocol').Value | Should -Be ''
        (Get-TestRegValue -SubKeyPath "$($script:TestSubKey)\Classes\claude" -Name 'ExtraAddedByFix').ValueExists | Should -BeFalse
        (Get-TestRegValue -SubKeyPath "$($script:TestSubKey)\Classes\claude\DefaultIcon" -Name '').Value | Should -Be 'C:\Original\Claude.exe,0'
        (Get-TestRegValue -SubKeyPath "$($script:TestSubKey)\Classes\claude\shell\open\command" -Name '').Value | Should -Be '"C:\Original\Claude.exe" "%1"'
    }

    It 'Removes Classes\claude when backup marks existed = false' {
        Write-TestRegValue -SubKeyPath "$($script:TestSubKey)\Classes\claude\shell\open\command" -Value '"C:\Users\Alice\.claude-fix\claude-router.exe" "%1"'

        $backup = @{
            schemaVersion = 1
            keys          = @(
                @{
                    relativePath = 'Classes\claude'
                    existed      = $false
                    values       = @()
                }
            )
            values        = @()
        } | ConvertTo-Json -Depth 5 | ConvertFrom-Json

        $null = Unregister-ClaudeFixProtocol -SoftwareRoot $script:TestRegRoot -Backup $backup

        (Get-TestRegValue -SubKeyPath "$($script:TestSubKey)\Classes\claude").KeyExists | Should -BeFalse
    }

    It 'Restores backed-up RegisteredApplications value when existed = true' {
        Write-TestRegValue -SubKeyPath "$($script:TestSubKey)\RegisteredApplications" -Name 'ClaudeFix' -Value 'Software\ClaudeFix\Capabilities'

        $backup = @{
            schemaVersion = 1
            keys          = @()
            values        = @(
                @{
                    relativePath = 'RegisteredApplications'
                    name         = 'ClaudeFix'
                    existed      = $true
                    kind         = 'String'
                    value        = 'Software\PreviousOwner\Capabilities'
                }
            )
        } | ConvertTo-Json -Depth 5 | ConvertFrom-Json

        $null = Unregister-ClaudeFixProtocol -SoftwareRoot $script:TestRegRoot -Backup $backup

        (Get-TestRegValue -SubKeyPath "$($script:TestSubKey)\RegisteredApplications" -Name 'ClaudeFix').Value | Should -Be 'Software\PreviousOwner\Capabilities'
    }

    It 'Does not clobber a third-party handler without -Force, and restores with -Force' {
        Write-TestRegValue -SubKeyPath "$($script:TestSubKey)\Classes\claude\shell\open\command" -Value '"C:\ThirdParty\App.exe" "%1"'

        $backup = @{
            schemaVersion = 1
            keys          = @(
                @{
                    relativePath = 'Classes\claude\shell\open\command'
                    existed      = $true
                    values       = @(
                        @{ name = ''; kind = 'String'; value = '"C:\Original\Claude.exe" "%1"' }
                    )
                }
            )
            values        = @()
        } | ConvertTo-Json -Depth 5 | ConvertFrom-Json

        $null = Unregister-ClaudeFixProtocol -SoftwareRoot $script:TestRegRoot -Backup $backup
        (Get-TestRegValue -SubKeyPath "$($script:TestSubKey)\Classes\claude\shell\open\command" -Name '').Value | Should -Be '"C:\ThirdParty\App.exe" "%1"'

        $null = Unregister-ClaudeFixProtocol -SoftwareRoot $script:TestRegRoot -Backup $backup -Force
        (Get-TestRegValue -SubKeyPath "$($script:TestSubKey)\Classes\claude\shell\open\command" -Name '').Value | Should -Be '"C:\Original\Claude.exe" "%1"'
    }

    It 'Falls back safely when no backup exists' {
        Write-TestRegValue -SubKeyPath "$($script:TestSubKey)\Classes\claude\shell\open\command" -Value '"C:\Users\Alice\.claude-fix\claude-router.exe" "%1"'
        $null = Unregister-ClaudeFixProtocol -SoftwareRoot $script:TestRegRoot -Backup $null
        (Get-TestRegValue -SubKeyPath "$($script:TestSubKey)\Classes\claude").KeyExists | Should -BeFalse

        Write-TestRegValue -SubKeyPath "$($script:TestSubKey)\Classes\claude\shell\open\command" -Value '"C:\OtherApp\Claude.exe" "%1"'
        $null = Unregister-ClaudeFixProtocol -SoftwareRoot $script:TestRegRoot -Backup $null
        (Get-TestRegValue -SubKeyPath "$($script:TestSubKey)\Classes\claude\shell\open\command" -Name '').Value | Should -Be '"C:\OtherApp\Claude.exe" "%1"'
    }
}

Describe 'uninstall.ps1 end-to-end' {
    BeforeEach {
        $script:TestSubKey = 'Software\ClaudeFixPesterE2E-{0}' -f ([guid]::NewGuid().ToString('N'))
        $script:TestRegRoot = 'HKCU:\{0}' -f $script:TestSubKey
        $script:BaseDir = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $script:InstallRoot = Join-Path $script:BaseDir 'install'
        $script:ProfilesRoot = Join-Path $script:BaseDir 'profiles'
        $script:CustomProfileDir = Join-Path $script:BaseDir 'custom-profile'
        $script:SpikeRoot = Join-Path $script:BaseDir 'spike'
        $script:DesktopDir = Join-Path $script:BaseDir 'desktop'
        $script:StartMenuDir = Join-Path $script:BaseDir 'programs\Claude Fix'

        New-Item -ItemType Directory -Path (Join-Path $script:InstallRoot 'launchers') -Force | Out-Null
        New-Item -ItemType Directory -Path (Join-Path $script:ProfilesRoot 'Work') -Force | Out-Null
        New-Item -ItemType Directory -Path $script:CustomProfileDir -Force | Out-Null
        New-Item -ItemType Directory -Path $script:SpikeRoot -Force | Out-Null
        New-Item -ItemType Directory -Path $script:DesktopDir -Force | Out-Null
        New-Item -ItemType Directory -Path $script:StartMenuDir -Force | Out-Null

        $script:WorkLauncher = Join-Path $script:InstallRoot 'launchers\Work.exe'
        Set-Content -LiteralPath $script:WorkLauncher -Value 'stub' -Encoding ASCII
        $script:UnrelatedExe = Join-Path $script:BaseDir 'other.exe'
        Set-Content -LiteralPath $script:UnrelatedExe -Value 'other' -Encoding ASCII

        @{
            profiles = @(
                @{
                    name        = 'Custom'
                    userDataDir = $script:CustomProfileDir
                }
            )
        } | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath (Join-Path $script:InstallRoot 'config.json') -Encoding UTF8

        @{
            schemaVersion = 1
            keys          = @(
                @{
                    relativePath = 'Classes\claude\shell\open\command'
                    existed      = $true
                    values       = @(
                        @{ name = ''; kind = 'String'; value = '"C:\Original\Claude.exe" "%1"' }
                    )
                }
            )
            values        = @()
        } | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath (Join-Path $script:InstallRoot 'registry-backup.json') -Encoding UTF8

        $script:WorkShortcut = Join-Path $script:StartMenuDir 'Claude Work.lnk'
        $script:DesktopWorkShortcut = Join-Path $script:DesktopDir 'Claude Work.lnk'
        $script:OtherShortcut = Join-Path $script:DesktopDir 'Other App.lnk'
        Write-TestShortcut -LinkPath $script:WorkShortcut -TargetPath $script:WorkLauncher
        Write-TestShortcut -LinkPath $script:DesktopWorkShortcut -TargetPath $script:WorkLauncher
        Write-TestShortcut -LinkPath $script:OtherShortcut -TargetPath $script:UnrelatedExe

        Write-TestRegValue -SubKeyPath "$($script:TestSubKey)\Classes\ClaudeFix.Router\shell\open\command" -Value '"C:\Users\Alice\.claude-fix\claude-router.exe" "%1"'
        Write-TestRegValue -SubKeyPath "$($script:TestSubKey)\Classes\claude\shell\open\command" -Value '"C:\Users\Alice\.claude-fix\claude-router.exe" "%1"'
    }

    AfterEach {
        if ($script:TestSubKey) {
            [Microsoft.Win32.Registry]::CurrentUser.DeleteSubKeyTree($script:TestSubKey, $false)
        }
    }

    It 'Leaves everything untouched under -WhatIf' {
        & $script:UninstallScript `
            -InstallRoot $script:InstallRoot `
            -ProfilesRoot $script:ProfilesRoot `
            -SpikeRoot $script:SpikeRoot `
            -RegistrySoftwareRoot $script:TestRegRoot `
            -ShortcutSearchDirs @($script:StartMenuDir, $script:DesktopDir) `
            -SkipUserPath `
            -PurgeData `
            -RemoveSpike `
            -WhatIf

        Test-Path -LiteralPath $script:InstallRoot | Should -BeTrue
        Test-Path -LiteralPath $script:ProfilesRoot | Should -BeTrue
        Test-Path -LiteralPath $script:CustomProfileDir | Should -BeTrue
        Test-Path -LiteralPath $script:SpikeRoot | Should -BeTrue
        Test-Path -LiteralPath $script:WorkShortcut | Should -BeTrue
        Test-Path -LiteralPath $script:OtherShortcut | Should -BeTrue
        (Get-TestRegValue -SubKeyPath "$($script:TestSubKey)\Classes\ClaudeFix.Router").KeyExists | Should -BeTrue
        (Get-TestRegValue -SubKeyPath "$($script:TestSubKey)\Classes\claude\shell\open\command" -Name '').Value | Should -Be '"C:\Users\Alice\.claude-fix\claude-router.exe" "%1"'
    }

    It 'Restores registry, removes install & matching shortcuts, and preserves profiles & unrelated shortcuts by default' {
        & $script:UninstallScript `
            -InstallRoot $script:InstallRoot `
            -ProfilesRoot $script:ProfilesRoot `
            -SpikeRoot $script:SpikeRoot `
            -RegistrySoftwareRoot $script:TestRegRoot `
            -ShortcutSearchDirs @($script:StartMenuDir, $script:DesktopDir) `
            -SkipUserPath

        Test-Path -LiteralPath $script:InstallRoot | Should -BeFalse
        Test-Path -LiteralPath $script:WorkShortcut | Should -BeFalse
        Test-Path -LiteralPath $script:DesktopWorkShortcut | Should -BeFalse
        Test-Path -LiteralPath $script:StartMenuDir | Should -BeFalse
        Test-Path -LiteralPath $script:OtherShortcut | Should -BeTrue
        Test-Path -LiteralPath $script:ProfilesRoot | Should -BeTrue
        Test-Path -LiteralPath $script:CustomProfileDir | Should -BeTrue
        Test-Path -LiteralPath $script:SpikeRoot | Should -BeTrue
        (Get-TestRegValue -SubKeyPath "$($script:TestSubKey)\Classes\ClaudeFix.Router").KeyExists | Should -BeFalse
        (Get-TestRegValue -SubKeyPath "$($script:TestSubKey)\Classes\claude\shell\open\command" -Name '').Value | Should -Be '"C:\Original\Claude.exe" "%1"'
    }

    It 'Removes profile data (including custom config.json dir) with -PurgeData and spike dir with -RemoveSpike' {
        & $script:UninstallScript `
            -InstallRoot $script:InstallRoot `
            -ProfilesRoot $script:ProfilesRoot `
            -SpikeRoot $script:SpikeRoot `
            -RegistrySoftwareRoot $script:TestRegRoot `
            -ShortcutSearchDirs @($script:StartMenuDir, $script:DesktopDir) `
            -SkipUserPath `
            -PurgeData `
            -RemoveSpike

        Test-Path -LiteralPath $script:InstallRoot | Should -BeFalse
        Test-Path -LiteralPath $script:ProfilesRoot | Should -BeFalse
        Test-Path -LiteralPath $script:CustomProfileDir | Should -BeFalse
        Test-Path -LiteralPath $script:SpikeRoot | Should -BeFalse
        Test-Path -LiteralPath $script:OtherShortcut | Should -BeTrue
    }
}
