# Copyright (c) 2026 Shazron Abdullah (shaztechio)
# SPDX-License-Identifier: MIT

<#
.SYNOPSIS
    Zero-dependency per-user installer for claude-fix-windows.

.DESCRIPTION
    Installs claude-fix-windows into %USERPROFILE%\.claude-fix (self-contained copy under
    \app plus CLI shims in \bin), adds %USERPROFILE%\.claude-fix\bin to the User PATH
    while preserving REG_EXPAND_SZ and unexpanded environment variables, and optionally
    compiles and registers the claude:// OAuth router.

.PARAMETER InstallRoot
    Target installation directory. Defaults to %USERPROFILE%\.claude-fix.

.PARAMETER ProfilesRoot
    Default root directory for isolated profile data. Defaults to %APPDATA%\Claude-Profiles.

.PARAMETER SourceRoot
    Repository or release root directory containing claude-fix.ps1 and src\. Defaults to $PSScriptRoot.

.PARAMETER RegistrySoftwareRoot
    HKCU registry software root (used when -EnableOAuthRouter is specified). Defaults to HKCU:\Software.

.PARAMETER EnvironmentRegistrySubKey
    HKCU subkey containing the User PATH value. Defaults to Environment (overridable for isolated tests).

.PARAMETER SkipUserPath
    Skip adding <InstallRoot>\bin to the current user's PATH environment variable.

.PARAMETER EnableOAuthRouter
    Also compile and register claude-router.exe as the claude:// OAuth router.

.PARAMETER OpenDefaultApps
    When used with -EnableOAuthRouter, open ms-settings:defaultapps if UserChoice points elsewhere.

.PARAMETER Interactive
    After installing, run the guided setup wizard to import/create profiles and enable OAuth routing.

.EXAMPLE
    .\install.ps1

.EXAMPLE
    .\install.ps1 -Interactive

.EXAMPLE
    .\install.ps1 -WhatIf
#>
[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [string]$InstallRoot = (Join-Path $env:USERPROFILE '.claude-fix'),

    [string]$ProfilesRoot = (Join-Path $env:APPDATA 'Claude-Profiles'),

    [string]$SourceRoot = '',

    [string]$RegistrySoftwareRoot = 'HKCU:\Software',

    [string]$EnvironmentRegistrySubKey = 'Environment',

    [switch]$SkipUserPath,

    [switch]$EnableOAuthRouter,

    [switch]$OpenDefaultApps,

    [switch]$Interactive
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Format-InstallerPath {
    param(
        [AllowNull()]
        [AllowEmptyString()]
        [string]$Path
    )
    if ([string]::IsNullOrWhiteSpace($Path)) {
        return ''
    }
    $trimmed = $Path.Trim()
    if ($trimmed -match '^[A-Za-z]:[\\/]$') {
        return ($trimmed.Substring(0, 2) + '\')
    }
    return $trimmed.Replace('/', '\').TrimEnd('\')
}

function Add-PathValueSegment {
    param(
        [AllowNull()]
        [AllowEmptyString()]
        [string]$PathValue,

        [Parameter(Mandatory = $true)]
        [string]$EntryToAdd
    )
    $entryRawNorm = Format-InstallerPath -Path $EntryToAdd
    $entryExpNorm = Format-InstallerPath -Path ([System.Environment]::ExpandEnvironmentVariables($EntryToAdd))

    $segments = New-Object 'System.Collections.Generic.List[string]'
    $alreadyPresent = $false

    if (-not [string]::IsNullOrEmpty($PathValue)) {
        foreach ($seg in ($PathValue -split ';')) {
            if ([string]::IsNullOrWhiteSpace($seg)) {
                continue
            }
            $segRawNorm = Format-InstallerPath -Path $seg
            $segExpNorm = Format-InstallerPath -Path ([System.Environment]::ExpandEnvironmentVariables($seg))
            if (
                [string]::Equals($segRawNorm, $entryRawNorm, [System.StringComparison]::OrdinalIgnoreCase) -or
                [string]::Equals($segRawNorm, $entryExpNorm, [System.StringComparison]::OrdinalIgnoreCase) -or
                [string]::Equals($segExpNorm, $entryExpNorm, [System.StringComparison]::OrdinalIgnoreCase)
            ) {
                $alreadyPresent = $true
            }
            $segments.Add($seg) | Out-Null
        }
    }

    if ($alreadyPresent) {
        return [pscustomobject]@{
            Changed = $false
            Value   = ($segments -join ';')
        }
    }

    $segments.Add($EntryToAdd) | Out-Null
    return [pscustomobject]@{
        Changed = $true
        Value   = ($segments -join ';')
    }
}

function Send-EnvironmentChangeBroadcast {
    try {
        if (-not ('ClaudeFixInstaller.NativeMethods' -as [type])) {
            Add-Type -Namespace 'ClaudeFixInstaller' -Name 'NativeMethods' -MemberDefinition @'
[System.Runtime.InteropServices.DllImport("user32.dll", SetLastError = true, CharSet = System.Runtime.InteropServices.CharSet.Auto)]
public static extern System.IntPtr SendMessageTimeout(
    System.IntPtr hWnd,
    uint Msg,
    System.UIntPtr wParam,
    string lParam,
    uint fuFlags,
    uint uTimeout,
    out System.UIntPtr lpdwResult);
'@
        }
        $result = [System.UIntPtr]::Zero
        $null = [ClaudeFixInstaller.NativeMethods]::SendMessageTimeout(
            [System.IntPtr]0xFFFF,
            0x001A, # WM_SETTINGCHANGE
            [System.UIntPtr]::Zero,
            'Environment',
            0x0002, # SMTO_ABORTIFHUNG
            5000,
            [ref]$result
        )
    }
    catch {
        Write-Verbose ("Could not broadcast WM_SETTINGCHANGE: {0}" -f $_.Exception.Message)
    }
}

function Add-ClaudeFixUserPath {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)]
        [string]$BinDir,

        [string]$EnvironmentSubKey = 'Environment'
    )
    $defaultBinDir = Format-InstallerPath -Path (Join-Path $env:USERPROFILE '.claude-fix\bin')
    $normBin = Format-InstallerPath -Path $BinDir
    $entryToken = if ([string]::Equals($normBin, $defaultBinDir, [System.StringComparison]::OrdinalIgnoreCase)) {
        '%USERPROFILE%\.claude-fix\bin'
    }
    else {
        $normBin
    }

    $envKey = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey($EnvironmentSubKey)
    try {
        $currentVal = $envKey.GetValue('Path', $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
        $kind = [Microsoft.Win32.RegistryValueKind]::ExpandString
        if ($null -ne $currentVal) {
            $kind = $envKey.GetValueKind('Path')
            if ($kind -eq [Microsoft.Win32.RegistryValueKind]::String -and $entryToken -like '*%*') {
                $kind = [Microsoft.Win32.RegistryValueKind]::ExpandString
            }
        }

        $updated = Add-PathValueSegment -PathValue ([string]$currentVal) -EntryToAdd $entryToken
        if (-not $updated.Changed) {
            return [pscustomobject]@{
                Changed   = $false
                Entry     = $entryToken
                ValueKind = $kind.ToString()
            }
        }

        if (-not $PSCmdlet.ShouldProcess(('HKCU:\{0} [Path]' -f $EnvironmentSubKey), ('Add {0} to User PATH' -f $entryToken))) {
            return [pscustomobject]@{
                Changed   = $false
                Entry     = $entryToken
                ValueKind = $kind.ToString()
            }
        }

        $envKey.SetValue('Path', $updated.Value, $kind)
        if ([string]::Equals($EnvironmentSubKey, 'Environment', [System.StringComparison]::OrdinalIgnoreCase)) {
            Send-EnvironmentChangeBroadcast
        }

        return [pscustomobject]@{
            Changed   = $true
            Entry     = $entryToken
            ValueKind = $kind.ToString()
        }
    }
    finally {
        $envKey.Dispose()
    }
}

function Copy-SourceTreeToInstallApp {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)]
        [string]$SourceRootDir,

        [Parameter(Mandatory = $true)]
        [string]$AppDir
    )
    $requiredItems = @(
        'claude-fix.ps1',
        'uninstall.ps1',
        'src\PowerShell',
        'src\CSharp'
    )
    foreach ($rel in $requiredItems) {
        $srcPath = Join-Path $SourceRootDir $rel
        if (-not (Test-Path -LiteralPath $srcPath)) {
            throw ("Required source item missing at '{0}'." -f $srcPath)
        }
    }

    if (-not $PSCmdlet.ShouldProcess($AppDir, ('Install claude-fix-windows runtime files from {0}' -f $SourceRootDir))) {
        return $false
    }

    New-Item -ItemType Directory -Path $AppDir -Force | Out-Null

    foreach ($fileRel in @('claude-fix.ps1', 'uninstall.ps1')) {
        Copy-Item -LiteralPath (Join-Path $SourceRootDir $fileRel) -Destination (Join-Path $AppDir $fileRel) -Force
    }

    foreach ($dirRel in @('src\PowerShell', 'src\CSharp')) {
        $srcSub = Join-Path $SourceRootDir $dirRel
        $dstSub = Join-Path $AppDir $dirRel
        if (Test-Path -LiteralPath $dstSub) {
            Remove-Item -LiteralPath $dstSub -Recurse -Force
        }
        $dstParent = Split-Path -Path $dstSub -Parent
        if (-not (Test-Path -LiteralPath $dstParent)) {
            New-Item -ItemType Directory -Path $dstParent -Force | Out-Null
        }
        Copy-Item -LiteralPath $srcSub -Destination $dstSub -Recurse -Force
    }

    return $true
}

function Invoke-ClaudeFixInstall {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [string]$TargetInstallRoot = (Join-Path $env:USERPROFILE '.claude-fix'),

        [string]$TargetProfilesRoot = (Join-Path $env:APPDATA 'Claude-Profiles'),

        [string]$SourceRootDir = $PSScriptRoot,

        [string]$TargetRegistrySoftwareRoot = 'HKCU:\Software',

        [string]$TargetEnvironmentSubKey = 'Environment',

        [switch]$NoUserPath,

        [switch]$WithOAuthRouter,

        [switch]$LaunchDefaultApps,

        [switch]$RunInteractiveSetup
    )
    if ([string]::IsNullOrWhiteSpace($SourceRootDir)) {
        $SourceRootDir = if (-not [string]::IsNullOrWhiteSpace($PSScriptRoot)) { $PSScriptRoot } else { (Get-Location).Path }
    }
    $normInstall = Format-InstallerPath -Path ([System.IO.Path]::GetFullPath($TargetInstallRoot))
    $normProfiles = Format-InstallerPath -Path ([System.IO.Path]::GetFullPath($TargetProfilesRoot))
    $normSource = Format-InstallerPath -Path ([System.IO.Path]::GetFullPath($SourceRootDir))

    $appDir = Join-Path $normInstall 'app'
    $binDir = Join-Path $normInstall 'bin'
    $entryScript = Join-Path $appDir 'claude-fix.ps1'

    Write-Host '=== claude-fix-windows Installer ===' -ForegroundColor Cyan

    # Harden InstallRoot ACLs when installing outside %USERPROFILE% before copying runtime files (SEC-13).
    $sourceModuleBase = Join-Path $normSource 'src\PowerShell'
    if (Test-Path -LiteralPath (Join-Path $sourceModuleBase 'Config.psm1') -PathType Leaf) {
        Import-Module (Join-Path $sourceModuleBase 'Config.psm1') -Force
        $null = New-ProtectedDirectory -Path $normInstall -WhatIf:$WhatIfPreference
    }

    $copied = Copy-SourceTreeToInstallApp -SourceRootDir $normSource -AppDir $appDir

    $moduleBase = if ($copied) { Join-Path $appDir 'src\PowerShell' } else { $sourceModuleBase }
    Import-Module (Join-Path $moduleBase 'Config.psm1') -Force
    Import-Module (Join-Path $moduleBase 'Shims.psm1') -Force

    if ($PSCmdlet.ShouldProcess($normInstall, 'Initialize claude-fix directories')) {
        New-Item -ItemType Directory -Path $binDir, (Join-Path $normInstall 'launchers') -Force | Out-Null
    }

    $shimRes = New-ClaudeFixMainShim -EntryPointScriptPath $entryScript -BinDir $binDir -WhatIf:$WhatIfPreference

    $pathRes = $null
    $sessionPathUpdated = $false
    if (-not $NoUserPath) {
        $pathRes = Add-ClaudeFixUserPath -BinDir $binDir -EnvironmentSubKey $TargetEnvironmentSubKey -WhatIf:$WhatIfPreference
        if (-not $WhatIfPreference -and [string]::Equals($TargetEnvironmentSubKey, 'Environment', [System.StringComparison]::OrdinalIgnoreCase)) {
            $sessionCheck = Add-PathValueSegment -PathValue $env:PATH -EntryToAdd $binDir
            if ($sessionCheck.Changed) {
                $env:PATH = $sessionCheck.Value
                $sessionPathUpdated = $true
            }
        }
    }

    $routerRes = $null
    if ($WithOAuthRouter) {
        Import-Module (Join-Path $moduleBase 'Registry.psm1') -Force
        $csharpSrc = if ($copied) { Join-Path $appDir 'src\CSharp' } else { Join-Path $normSource 'src\CSharp' }
        $routerRes = Enable-ClaudeFixOAuthRouter `
            -InstallRoot $normInstall `
            -ProfilesRoot $normProfiles `
            -RegistrySoftwareRoot $TargetRegistrySoftwareRoot `
            -CSharpSourceRoot $csharpSrc `
            -OpenDefaultApps:$LaunchDefaultApps `
            -WhatIf:$WhatIfPreference
    }

    Write-Host ('[install] Runtime directory: {0}' -f $appDir) -ForegroundColor Green
    Write-Host ('[shims]   CLI shims:         {0}, {1}' -f $shimRes.CmdShimPath, $shimRes.PsShimPath) -ForegroundColor Green
    if ($null -ne $pathRes) {
        if ($pathRes.Changed) {
            Write-Host ('[path]    Added to User PATH ({0}): {1}' -f $pathRes.ValueKind, $pathRes.Entry) -ForegroundColor Green
        }
        else {
            Write-Host ('[path]    Already on User PATH: {0}' -f $pathRes.Entry)
        }
    }
    else {
        Write-Host '[path]    Skipped (-SkipUserPath).'
    }
    if ($null -ne $routerRes) {
        Write-Host ('[router]  OAuth router enabled ({0}).' -f $routerRes.ProtocolStatus.EffectiveStatus) -ForegroundColor Green
    }

    $setupRes = $null
    if ($RunInteractiveSetup) {
        if ($PSCmdlet.ShouldProcess('claude-fix setup', 'Run guided interactive setup wizard')) {
            Import-Module (Join-Path $moduleBase 'Setup.psm1') -Force
            $csharpSrc = if ($copied) { Join-Path $appDir 'src\CSharp' } else { Join-Path $normSource 'src\CSharp' }
            $setupRes = Invoke-ClaudeFixSetup `
                -InstallRoot $normInstall `
                -ProfilesRoot $normProfiles `
                -RegistrySoftwareRoot $TargetRegistrySoftwareRoot `
                -CSharpSourceRoot $csharpSrc `
                -SkipOAuthRouter:$WithOAuthRouter `
                -WhatIf:$WhatIfPreference
        }
    }
    else {
        Write-Host ''
        if ($sessionPathUpdated) {
            Write-Host 'Ready! "claude-fix" is available in this terminal now:' -ForegroundColor Cyan
        }
        else {
            Write-Host 'Next steps:' -ForegroundColor Cyan
        }
        Write-Host '  claude-fix setup              Guided setup (recommended)'
        Write-Host '  claude-fix create Work Personal'
        Write-Host '  claude-fix oauth-router on'
    }

    return [pscustomobject]@{
        InstallRoot        = $normInstall
        AppDir             = $appDir
        BinDir             = $binDir
        EntryScript        = $entryScript
        Copied             = $copied
        MainShims          = $shimRes
        UserPath           = $pathRes
        SessionPathUpdated = $sessionPathUpdated
        OAuthRouter        = $routerRes
        SetupResult        = $setupRes
    }
}

if ($MyInvocation.InvocationName -ne '.') {
    $resolvedSourceRoot = if (-not [string]::IsNullOrWhiteSpace($SourceRoot)) { $SourceRoot } else { $PSScriptRoot }
    $null = Invoke-ClaudeFixInstall `
        -TargetInstallRoot $InstallRoot `
        -TargetProfilesRoot $ProfilesRoot `
        -SourceRootDir $resolvedSourceRoot `
        -TargetRegistrySoftwareRoot $RegistrySoftwareRoot `
        -TargetEnvironmentSubKey $EnvironmentRegistrySubKey `
        -NoUserPath:$SkipUserPath `
        -WithOAuthRouter:$EnableOAuthRouter `
        -LaunchDefaultApps:$OpenDefaultApps `
        -RunInteractiveSetup:$Interactive `
        -WhatIf:$WhatIfPreference
}
