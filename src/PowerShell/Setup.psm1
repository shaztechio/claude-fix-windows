# Copyright (c) 2026 Shazron Abdullah (shaztechio)
# SPDX-License-Identifier: MIT

<#
.SYNOPSIS
    Guided interactive first-run setup wizard for claude-fix-windows.
#>

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

foreach ($siblingModule in @('Config', 'Profiles', 'Registry', 'Shims')) {
    if (-not (Get-Module -Name $siblingModule)) {
        Import-Module (Join-Path $PSScriptRoot ($siblingModule + '.psm1')) -Global
    }
}

function ConvertFrom-ProfileNameInput {
    param(
        [AllowNull()]
        [AllowEmptyString()]
        [string]$InputText
    )
    if ([string]::IsNullOrWhiteSpace($InputText)) {
        return @()
    }

    $rawParts = if ($InputText.Contains(',')) {
        $InputText -split ','
    }
    else {
        $InputText -split '\s+'
    }

    $seen = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    $names = New-Object 'System.Collections.Generic.List[string]'
    foreach ($part in $rawParts) {
        $trimmed = $part.Trim()
        if ([string]::IsNullOrWhiteSpace($trimmed)) {
            continue
        }
        if ($seen.Add($trimmed)) {
            $names.Add($trimmed) | Out-Null
        }
    }
    return @($names.ToArray())
}

function Test-YesResponse {
    param(
        [AllowNull()]
        [AllowEmptyString()]
        [string]$Answer,

        [bool]$DefaultYes = $true
    )
    if ([string]::IsNullOrWhiteSpace($Answer)) {
        return $DefaultYes
    }
    $norm = $Answer.Trim().ToLowerInvariant()
    if ($norm -in @('y', 'yes')) { return $true }
    if ($norm -in @('n', 'no')) { return $false }
    return $DefaultYes
}

function Invoke-ClaudeFixSetup {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [string]$InstallRoot = (Join-Path $env:USERPROFILE '.claude-fix'),

        [string]$ProfilesRoot = (Join-Path $env:APPDATA 'Claude-Profiles'),

        [string]$RegistrySoftwareRoot = 'HKCU:\Software',

        [string]$StartMenuProgramsDir = ([System.Environment]::GetFolderPath('Programs')),

        [string]$DesktopDir = ([System.Environment]::GetFolderPath('Desktop')),

        [string]$CSharpSourceRoot = (Join-Path (Split-Path -Path $PSScriptRoot -Parent) 'CSharp'),

        [string]$UserProfile = $env:USERPROFILE,

        [string]$LocalAppData = $env:LOCALAPPDATA,

        [string]$AppData = $env:APPDATA,

        [switch]$NoDesktop,

        [switch]$SkipOAuthRouter,

        [switch]$SkipRouterCompile,

        [scriptblock]$PromptReader = { param($PromptText) Read-Host -Prompt $PromptText }
    )

    $paths = Get-ClaudeFixPath -InstallRoot $InstallRoot -ProfilesRoot $ProfilesRoot
    $config = Get-ClaudeFixConfig -ConfigPath $paths.ConfigPath -ProfilesRoot $paths.ProfilesRoot

    $importedProfile = $null
    $createdProfiles = New-Object 'System.Collections.Generic.List[string]'
    $routerEnabled = $false

    Write-Host ''
    Write-Host '=== Claude Fix Guided Setup ===' -ForegroundColor Cyan
    Write-Host 'Set up isolated Claude Desktop profiles in a few quick steps.'
    Write-Host ''

    # Step 1: Offer to import existing default Claude Desktop profile (when none exist yet)
    $existingDefault = Find-DefaultClaudeDataDir -LocalAppData $LocalAppData -AppData $AppData
    if ($existingDefault.Found -and @($config.profiles).Count -eq 0) {
        $importAns = & $PromptReader 'Import your existing Claude Desktop account into a profile? [Y/n]'
        if (Test-YesResponse -Answer $importAns -DefaultYes $true) {
            $importNameAns = & $PromptReader 'Name for your imported profile [Personal]'
            $importName = if ([string]::IsNullOrWhiteSpace($importNameAns)) { 'Personal' } else { $importNameAns.Trim() }

            $lockCheck = Test-ProfileLockfile -UserDataDir $existingDefault.Path
            $canImport = $true
            if ($lockCheck.IsRunning) {
                Write-Host 'Claude Desktop is currently running. Close it first so your profile copies cleanly.' -ForegroundColor Yellow
                $retryAns = & $PromptReader 'Close Claude Desktop and press Enter to import (or type "skip" to skip)'
                if ([string]::Equals(([string]$retryAns).Trim(), 'skip', [System.StringComparison]::OrdinalIgnoreCase)) {
                    $canImport = $false
                }
                else {
                    $lockCheck2 = Test-ProfileLockfile -UserDataDir $existingDefault.Path
                    if ($lockCheck2.IsRunning) {
                        Write-Warning 'Claude Desktop is still running; skipping default import for now. You can run "claude-fix import-default Personal" later.'
                        $canImport = $false
                    }
                }
            }

            if ($canImport -and $PSCmdlet.ShouldProcess($importName, 'Import default Claude Desktop profile')) {
                $impRes = Import-ClaudeFixDefaultProfile `
                    -Name $importName `
                    -SourceDataDir $existingDefault.Path `
                    -InstallRoot $paths.InstallRoot `
                    -ProfilesRoot $paths.ProfilesRoot `
                    -NoDesktop:$NoDesktop `
                    -StartMenuProgramsDir $StartMenuProgramsDir `
                    -DesktopDir $DesktopDir `
                    -CSharpSourceRoot $CSharpSourceRoot `
                    -UserProfile $UserProfile `
                    -WhatIf:$WhatIfPreference

                if ($impRes.Imported) {
                    $importedProfile = [string]$impRes.Profile.name
                    Write-Host ("  [ok] Imported '{0}' ({1} file(s) copied; original left untouched)." -f $impRes.Profile.name, $impRes.FilesCopied) -ForegroundColor Green
                }
            }
        }
    }

    # Step 2: Create new isolated profiles
    $defaultSuggestion = if ($null -ne $importedProfile) { 'Work' } else { 'Work, Personal' }
    $namesAns = & $PromptReader ("Profile names to create (comma-separated, or 'none') [{0}]" -f $defaultSuggestion)
    $namesToCreate = @()
    if ([string]::IsNullOrWhiteSpace($namesAns)) {
        $namesToCreate = ConvertFrom-ProfileNameInput -InputText $defaultSuggestion
    }
    elseif (-not [string]::Equals($namesAns.Trim(), 'none', [System.StringComparison]::OrdinalIgnoreCase)) {
        $namesToCreate = ConvertFrom-ProfileNameInput -InputText $namesAns
    }

    foreach ($profName in $namesToCreate) {
        $latestCfg = Get-ClaudeFixConfig -ConfigPath $paths.ConfigPath -ProfilesRoot $paths.ProfilesRoot
        $slugCandidate = ConvertTo-ProfileSlug -Name $profName
        if ($null -ne (Get-ClaudeFixProfile -Config $latestCfg -NameOrSlug $slugCandidate)) {
            Write-Host ("  [skip] Profile '{0}' already exists." -f $profName) -ForegroundColor Yellow
            continue
        }
        $candidateDataDir = Join-Path ([string]$latestCfg.profilesRoot) $slugCandidate
        $setupPathConflict = Find-ProfilePathConflict -Config $latestCfg -UserDataDir $candidateDataDir
        if ($null -ne $setupPathConflict) {
            Write-Host ("  [skip] {0}" -f $setupPathConflict.Message) -ForegroundColor Yellow
            continue
        }

        if ($PSCmdlet.ShouldProcess($profName, 'Create isolated Claude Desktop profile')) {
            $res = New-ClaudeFixManagedProfile `
                -Name $profName `
                -InstallRoot $paths.InstallRoot `
                -ProfilesRoot $paths.ProfilesRoot `
                -NoDesktop:$NoDesktop `
                -StartMenuProgramsDir $StartMenuProgramsDir `
                -DesktopDir $DesktopDir `
                -CSharpSourceRoot $CSharpSourceRoot `
                -UserProfile $UserProfile `
                -WhatIf:$WhatIfPreference

            if ($res.Created) {
                $createdProfiles.Add([string]$res.Profile.name) | Out-Null
                Write-Host ("  [ok] Created '{0}' (color {1})" -f $res.Profile.name, $res.Profile.color) -ForegroundColor Green
            }
        }
    }

    # Step 3: Enable claude:// OAuth & connector router
    if (-not $SkipOAuthRouter) {
        $routerAns = & $PromptReader 'Enable claude:// OAuth & connector link routing across profiles? [Y/n]'
        if (Test-YesResponse -Answer $routerAns -DefaultYes $true) {
            if ($PSCmdlet.ShouldProcess('claude-router.exe', 'Enable claude:// OAuth router')) {
                $routerRes = Enable-ClaudeFixOAuthRouter `
                    -InstallRoot $paths.InstallRoot `
                    -ProfilesRoot $paths.ProfilesRoot `
                    -RegistrySoftwareRoot $RegistrySoftwareRoot `
                    -CSharpSourceRoot $CSharpSourceRoot `
                    -SkipCompile:$SkipRouterCompile `
                    -WhatIf:$WhatIfPreference

                $routerEnabled = [bool]$routerRes.Enabled
                Write-Host ("  [ok] OAuth router enabled ({0})." -f $routerRes.ProtocolStatus.EffectiveStatus) -ForegroundColor Green

                if ($routerRes.NeedsDefaultAppsSelection) {
                    Write-Host ("  Windows Default Apps is currently set to '{0}' for claude:// links." -f $routerRes.ProtocolStatus.ActiveUserChoice) -ForegroundColor Yellow
                    $openAppsAns = & $PromptReader 'Open Windows Default Apps settings now so you can select "Claude Fix Router"? [Y/n]'
                    if (Test-YesResponse -Answer $openAppsAns -DefaultYes $true) {
                        if (-not $WhatIfPreference) {
                            Start-Process 'ms-settings:defaultapps'
                        }
                    }
                }
            }
        }
    }

    # Ensure %USERPROFILE%\.claude-fix\bin is on User PATH (e.g. when installed via WinGet without install.ps1)
    $null = Initialize-ClaudeFixUserPath -BinDir $paths.BinDir -WhatIf:$WhatIfPreference

    Write-Host ''
    Write-Host 'All set! Launch your profiles anytime from:' -ForegroundColor Green
    Write-Host '  Start Menu -> Claude Fix' -ForegroundColor White
    Write-Host ''
    Write-Host 'Useful commands:' -ForegroundColor Cyan
    Write-Host '  claude-fix list      List profiles and running status'
    Write-Host '  claude-fix doctor    Check environment health'
    Write-Host '  claude-fix clean     Uninstall and restore Windows settings'

    return [pscustomobject]@{
        ImportedProfile = $importedProfile
        CreatedProfiles = @($createdProfiles.ToArray())
        RouterEnabled   = $routerEnabled
    }
}

Export-ModuleMember -Function @(
    'ConvertFrom-ProfileNameInput',
    'Test-YesResponse',
    'Invoke-ClaudeFixSetup'
)
