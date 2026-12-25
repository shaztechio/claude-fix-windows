# Copyright (c) 2026 Shazron Abdullah (shaztechio)
# SPDX-License-Identifier: MIT

<#
.SYNOPSIS
    Configuration, state, slug validation, and directory ACL helpers for claude-fix-windows.
#>

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$script:CurrentSchemaVersion = 1
$script:DefaultColorPalette = @(
    '#D97757',
    '#4A90D9',
    '#50A868',
    '#9B6BDF',
    '#E0A526',
    '#D9536F',
    '#2EA8A8',
    '#E67E22'
)

function Format-NormalizedPath {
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

function Get-ClaudeFixPath {
    param(
        [string]$InstallRoot = (Join-Path $env:USERPROFILE '.claude-fix'),

        [string]$ProfilesRoot = (Join-Path $env:APPDATA 'Claude-Profiles')
    )
    $normInstall = Format-NormalizedPath -Path $InstallRoot
    $normProfiles = Format-NormalizedPath -Path $ProfilesRoot
    return [pscustomobject]@{
        InstallRoot        = $normInstall
        BinDir             = (Join-Path $normInstall 'bin')
        LaunchersDir       = (Join-Path $normInstall 'launchers')
        ConfigPath         = (Join-Path $normInstall 'config.json')
        StatePath          = (Join-Path $normInstall 'state.json')
        RegistryBackupPath = (Join-Path $normInstall 'registry-backup.json')
        RouterExePath      = (Join-Path $normInstall 'claude-router.exe')
        TrayExePath        = (Join-Path $normInstall 'claude-tray.exe')
        TrayIconPath       = (Join-Path $normInstall 'claude-tray.ico')
        ProfilesRoot       = $normProfiles
    }
}

function Test-ValidProfileSlug {
    param(
        [AllowNull()]
        [AllowEmptyString()]
        [string]$Slug
    )
    if ([string]::IsNullOrWhiteSpace($Slug)) {
        return $false
    }
    return ($Slug -cmatch '^[a-z0-9][a-z0-9-]{0,62}$')
}

function ConvertTo-ProfileSlug {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Name
    )
    $trimmed = $Name.Trim().ToLowerInvariant()
    $slug = [regex]::Replace($trimmed, '[^a-z0-9]+', '-').Trim('-')
    if ($slug.Length -gt 63) {
        $slug = $slug.Substring(0, 63).TrimEnd('-')
    }
    if (-not (Test-ValidProfileSlug -Slug $slug)) {
        throw ("Profile name '{0}' does not produce a valid slug (must match ^[a-z0-9][a-z0-9-]{{0,62}}$)." -f $Name)
    }
    return $slug
}

function Test-ValidHexColor {
    param(
        [AllowNull()]
        [AllowEmptyString()]
        [string]$Color
    )
    if ([string]::IsNullOrWhiteSpace($Color)) {
        return $false
    }
    return ($Color -match '^#[0-9A-Fa-f]{6}$')
}

function Get-DefaultProfileColor {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Slug
    )
    $hash = 0
    foreach ($ch in $Slug.ToCharArray()) {
        $hash = (($hash * 31) + [int]$ch) % 2147483647
    }
    $index = [Math]::Abs($hash) % $script:DefaultColorPalette.Count
    return $script:DefaultColorPalette[$index]
}

function Test-PathInsideUserProfile {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path,

        [string]$UserProfile = $env:USERPROFILE
    )
    if ([string]::IsNullOrWhiteSpace($UserProfile)) {
        return $false
    }
    try {
        $normTarget = Format-NormalizedPath -Path ([System.IO.Path]::GetFullPath($Path))
        $normHome = Format-NormalizedPath -Path ([System.IO.Path]::GetFullPath($UserProfile))
    }
    catch {
        Write-Verbose ("Could not resolve path '{0}': {1}" -f $Path, $_.Exception.Message)
        return $false
    }
    if ([string]::Equals($normTarget, $normHome, [System.StringComparison]::OrdinalIgnoreCase)) {
        return $true
    }
    return $normTarget.StartsWith(($normHome + '\'), [System.StringComparison]::OrdinalIgnoreCase)
}

function New-ProtectedDirectory {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path,

        [string]$UserProfile = $env:USERPROFILE,

        [switch]$ForceAcl
    )
    $fullPath = Format-NormalizedPath -Path ([System.IO.Path]::GetFullPath($Path))
    $created = $false
    $outsideUserProfile = -not (Test-PathInsideUserProfile -Path $fullPath -UserProfile $UserProfile)
    $aclRestricted = $false
    $aclWarning = $null

    if (-not $PSCmdlet.ShouldProcess($fullPath, 'Create directory and apply protection')) {
        return [pscustomobject]@{
            Path               = $fullPath
            Created            = $false
            OutsideUserProfile = $outsideUserProfile
            AclRestricted      = $false
            Warning            = $null
        }
    }

    if (-not (Test-Path -LiteralPath $fullPath)) {
        New-Item -ItemType Directory -Path $fullPath -Force | Out-Null
        $created = $true
    }

    if ($outsideUserProfile -or $ForceAcl) {
        try {
            $acl = Get-Acl -LiteralPath $fullPath
            $acl.SetAccessRuleProtection($true, $false)

            foreach ($existing in @($acl.Access)) {
                $null = $acl.RemoveAccessRule($existing)
            }

            $inheritFlags = [System.Security.AccessControl.InheritanceFlags]::ContainerInherit -bor [System.Security.AccessControl.InheritanceFlags]::ObjectInherit
            $propFlags = [System.Security.AccessControl.PropagationFlags]::None
            $fullControl = [System.Security.AccessControl.FileSystemRights]::FullControl
            $allow = [System.Security.AccessControl.AccessControlType]::Allow

            $currentUserSid = [System.Security.Principal.WindowsIdentity]::GetCurrent().User
            $systemSid = New-Object System.Security.Principal.SecurityIdentifier([System.Security.Principal.WellKnownSidType]::LocalSystemSid, $null)
            $adminsSid = New-Object System.Security.Principal.SecurityIdentifier([System.Security.Principal.WellKnownSidType]::BuiltinAdministratorsSid, $null)

            foreach ($sid in @($currentUserSid, $systemSid, $adminsSid)) {
                $rule = New-Object System.Security.AccessControl.FileSystemAccessRule($sid, $fullControl, $inheritFlags, $propFlags, $allow)
                $acl.AddAccessRule($rule)
            }

            Set-Acl -LiteralPath $fullPath -AclObject $acl
            $aclRestricted = $true
        }
        catch {
            $aclWarning = ("Directory '{0}' is outside %USERPROFILE% and NTFS ACL hardening failed: {1}" -f $fullPath, $_.Exception.Message)
            Write-Warning $aclWarning
        }
    }

    return [pscustomobject]@{
        Path               = $fullPath
        Created            = $created
        OutsideUserProfile = $outsideUserProfile
        AclRestricted      = $aclRestricted
        Warning            = $aclWarning
    }
}

function Write-Utf8FileAtomic {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path,

        [Parameter(Mandatory = $true)]
        [string]$Content
    )
    $fullPath = [System.IO.Path]::GetFullPath($Path)
    $parent = Split-Path -Path $fullPath -Parent
    if (-not [string]::IsNullOrWhiteSpace($parent) -and -not (Test-Path -LiteralPath $parent)) {
        New-Item -ItemType Directory -Path $parent -Force | Out-Null
    }
    $tmpPath = '{0}.{1}.tmp' -f $fullPath, ([guid]::NewGuid().ToString('N'))
    $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
    try {
        [System.IO.File]::WriteAllText($tmpPath, $Content, $utf8NoBom)
        if (Test-Path -LiteralPath $fullPath) {
            [System.IO.File]::Replace($tmpPath, $fullPath, [NullString]::Value)
        }
        else {
            [System.IO.File]::Move($tmpPath, $fullPath)
        }
    }
    finally {
        if (Test-Path -LiteralPath $tmpPath) {
            Remove-Item -LiteralPath $tmpPath -Force -ErrorAction SilentlyContinue
        }
    }
}

function ConvertTo-NormalizedProfileObject {
    param(
        [Parameter(Mandatory = $true)]
        [object]$ProfileObject
    )
    $name = if ($ProfileObject.PSObject.Properties['name']) { [string]$ProfileObject.name } else { '' }
    $slug = if ($ProfileObject.PSObject.Properties['slug'] -and -not [string]::IsNullOrWhiteSpace([string]$ProfileObject.slug)) {
        [string]$ProfileObject.slug
    }
    else {
        ConvertTo-ProfileSlug -Name $name
    }
    if (-not (Test-ValidProfileSlug -Slug $slug)) {
        throw ("Invalid profile slug '{0}' in configuration." -f $slug)
    }

    $userDataDir = if ($ProfileObject.PSObject.Properties['userDataDir']) { [string]$ProfileObject.userDataDir } else { '' }
    $localAppDataDir = if ($ProfileObject.PSObject.Properties['localAppDataDir'] -and -not [string]::IsNullOrWhiteSpace([string]$ProfileObject.localAppDataDir)) {
        [string]$ProfileObject.localAppDataDir
    }
    else {
        $null
    }
    $isolateLocal = if ($ProfileObject.PSObject.Properties['isolateLocalAppData']) { [bool]$ProfileObject.isolateLocalAppData } else { $false }
    $claudeConfigDir = if ($ProfileObject.PSObject.Properties['claudeConfigDir'] -and -not [string]::IsNullOrWhiteSpace([string]$ProfileObject.claudeConfigDir)) {
        [string]$ProfileObject.claudeConfigDir
    }
    else {
        $null
    }
    $color = if ($ProfileObject.PSObject.Properties['color'] -and (Test-ValidHexColor -Color ([string]$ProfileObject.color))) {
        ([string]$ProfileObject.color).ToUpperInvariant()
    }
    else {
        Get-DefaultProfileColor -Slug $slug
    }
    $launcherExePath = if ($ProfileObject.PSObject.Properties['launcherExePath'] -and -not [string]::IsNullOrWhiteSpace([string]$ProfileObject.launcherExePath)) {
        [string]$ProfileObject.launcherExePath
    }
    else {
        $null
    }
    $iconPath = if ($ProfileObject.PSObject.Properties['iconPath'] -and -not [string]::IsNullOrWhiteSpace([string]$ProfileObject.iconPath)) {
        [string]$ProfileObject.iconPath
    }
    else {
        $null
    }
    $createdAt = if ($ProfileObject.PSObject.Properties['createdAt'] -and -not [string]::IsNullOrWhiteSpace([string]$ProfileObject.createdAt)) {
        [string]$ProfileObject.createdAt
    }
    else {
        (Get-Date).ToUniversalTime().ToString('o')
    }

    return [pscustomobject]@{
        name                = $name
        slug                = $slug
        userDataDir         = $userDataDir
        localAppDataDir     = $localAppDataDir
        isolateLocalAppData = $isolateLocal
        claudeConfigDir     = $claudeConfigDir
        color               = $color
        launcherExePath     = $launcherExePath
        iconPath            = $iconPath
        createdAt           = $createdAt
    }
}

function Get-DefaultClaudeFixConfig {
    param(
        [string]$ProfilesRoot = (Join-Path $env:APPDATA 'Claude-Profiles')
    )
    return [pscustomobject]@{
        schemaVersion = $script:CurrentSchemaVersion
        claudeExePath = $null
        profilesRoot  = (Format-NormalizedPath -Path $ProfilesRoot)
        profiles      = @()
    }
}

function Get-ClaudeFixConfig {
    param(
        [string]$ConfigPath = (Get-ClaudeFixPath).ConfigPath,

        [string]$ProfilesRoot = (Join-Path $env:APPDATA 'Claude-Profiles')
    )
    if (-not (Test-Path -LiteralPath $ConfigPath)) {
        return (Get-DefaultClaudeFixConfig -ProfilesRoot $ProfilesRoot)
    }

    $raw = Get-Content -LiteralPath $ConfigPath -Raw -Encoding UTF8 -ErrorAction Stop
    if ([string]::IsNullOrWhiteSpace($raw)) {
        return (Get-DefaultClaudeFixConfig -ProfilesRoot $ProfilesRoot)
    }

    $parsed = $raw | ConvertFrom-Json -ErrorAction Stop
    if ($null -eq $parsed) {
        return (Get-DefaultClaudeFixConfig -ProfilesRoot $ProfilesRoot)
    }

    $schemaVersion = if ($parsed.PSObject.Properties['schemaVersion'] -and $null -ne $parsed.schemaVersion) {
        [int]$parsed.schemaVersion
    }
    else {
        $script:CurrentSchemaVersion
    }
    $claudeExePath = if ($parsed.PSObject.Properties['claudeExePath'] -and -not [string]::IsNullOrWhiteSpace([string]$parsed.claudeExePath)) {
        [string]$parsed.claudeExePath
    }
    else {
        $null
    }
    $resolvedProfilesRoot = if ($parsed.PSObject.Properties['profilesRoot'] -and -not [string]::IsNullOrWhiteSpace([string]$parsed.profilesRoot)) {
        Format-NormalizedPath -Path ([string]$parsed.profilesRoot)
    }
    else {
        Format-NormalizedPath -Path $ProfilesRoot
    }

    $normalizedProfiles = New-Object 'System.Collections.Generic.List[object]'
    if ($parsed.PSObject.Properties['profiles'] -and $null -ne $parsed.profiles) {
        foreach ($p in @($parsed.profiles)) {
            if ($null -eq $p) { continue }
            $normalizedProfiles.Add((ConvertTo-NormalizedProfileObject -ProfileObject $p)) | Out-Null
        }
    }

    return [pscustomobject]@{
        schemaVersion = $schemaVersion
        claudeExePath = $claudeExePath
        profilesRoot  = $resolvedProfilesRoot
        profiles      = @($normalizedProfiles.ToArray())
    }
}

function Save-ClaudeFixConfig {
    param(
        [Parameter(Mandatory = $true)]
        [object]$Config,

        [string]$ConfigPath = (Get-ClaudeFixPath).ConfigPath
    )
    $profilesList = @()
    if ($Config.PSObject.Properties['profiles'] -and $null -ne $Config.profiles) {
        $profilesList = @($Config.profiles | ForEach-Object { ConvertTo-NormalizedProfileObject -ProfileObject $_ })
    }

    $payload = [ordered]@{
        schemaVersion = $script:CurrentSchemaVersion
        claudeExePath = if ($Config.PSObject.Properties['claudeExePath'] -and -not [string]::IsNullOrWhiteSpace([string]$Config.claudeExePath)) { [string]$Config.claudeExePath } else { $null }
        profilesRoot  = if ($Config.PSObject.Properties['profilesRoot'] -and -not [string]::IsNullOrWhiteSpace([string]$Config.profilesRoot)) { Format-NormalizedPath -Path ([string]$Config.profilesRoot) } else { Format-NormalizedPath -Path (Join-Path $env:APPDATA 'Claude-Profiles') }
        profiles      = $profilesList
    }

    $json = ConvertTo-Json -InputObject $payload -Depth 10
    Write-Utf8FileAtomic -Path $ConfigPath -Content ($json + "`r`n")
}

function Get-ClaudeFixProfile {
    param(
        [Parameter(Mandatory = $true)]
        [object]$Config,

        [Parameter(Mandatory = $true)]
        [string]$NameOrSlug
    )
    if ([string]::IsNullOrWhiteSpace($NameOrSlug)) {
        return $null
    }
    $needle = $NameOrSlug.Trim()
    foreach ($p in @($Config.profiles)) {
        if ($null -eq $p) { continue }
        if (
            [string]::Equals([string]$p.slug, $needle, [System.StringComparison]::OrdinalIgnoreCase) -or
            [string]::Equals([string]$p.name, $needle, [System.StringComparison]::OrdinalIgnoreCase)
        ) {
            return $p
        }
    }
    return $null
}

function Add-ClaudeFixProfile {
    param(
        [Parameter(Mandatory = $true)]
        [object]$Config,

        [Parameter(Mandatory = $true)]
        [string]$Name,

        [string]$UserDataDir = '',

        [switch]$IsolateLocalAppData,

        [string]$LocalAppDataDir = '',

        [string]$ClaudeConfigDir = '',

        [string]$Color = '',

        [string]$InstallRoot = (Join-Path $env:USERPROFILE '.claude-fix')
    )
    $trimmedName = $Name.Trim()
    if ([string]::IsNullOrWhiteSpace($trimmedName)) {
        throw 'Profile name cannot be empty.'
    }
    $slug = ConvertTo-ProfileSlug -Name $trimmedName

    $existing = Get-ClaudeFixProfile -Config $Config -NameOrSlug $slug
    if ($null -ne $existing) {
        throw ("Profile '{0}' (slug '{1}') already exists." -f $existing.name, $existing.slug)
    }
    $existingByName = Get-ClaudeFixProfile -Config $Config -NameOrSlug $trimmedName
    if ($null -ne $existingByName) {
        throw ("Profile '{0}' already exists." -f $existingByName.name)
    }

    $resolvedColor = if ([string]::IsNullOrWhiteSpace($Color)) {
        Get-DefaultProfileColor -Slug $slug
    }
    else {
        if (-not (Test-ValidHexColor -Color $Color)) {
            throw ("Invalid hex color '{0}'. Expected #RRGGBB format (e.g. #D97757)." -f $Color)
        }
        $Color.ToUpperInvariant()
    }

    $profilesRoot = if ($Config.PSObject.Properties['profilesRoot'] -and -not [string]::IsNullOrWhiteSpace([string]$Config.profilesRoot)) {
        [string]$Config.profilesRoot
    }
    else {
        Join-Path $env:APPDATA 'Claude-Profiles'
    }

    $resolvedUserDataDir = if (-not [string]::IsNullOrWhiteSpace($UserDataDir)) {
        Format-NormalizedPath -Path ([System.IO.Path]::GetFullPath($UserDataDir))
    }
    else {
        Format-NormalizedPath -Path (Join-Path $profilesRoot $slug)
    }

    $resolvedLocalAppDataDir = $null
    if ($IsolateLocalAppData) {
        if (-not [string]::IsNullOrWhiteSpace($LocalAppDataDir)) {
            $resolvedLocalAppDataDir = Format-NormalizedPath -Path ([System.IO.Path]::GetFullPath($LocalAppDataDir))
        }
        else {
            $resolvedLocalAppDataDir = Format-NormalizedPath -Path (Join-Path $resolvedUserDataDir 'LocalAppData')
        }
    }

    $resolvedClaudeConfigDir = if (-not [string]::IsNullOrWhiteSpace($ClaudeConfigDir)) {
        Format-NormalizedPath -Path ([System.IO.Path]::GetFullPath($ClaudeConfigDir))
    }
    else {
        $null
    }

    $paths = Get-ClaudeFixPath -InstallRoot $InstallRoot -ProfilesRoot $profilesRoot
    $profileObj = [pscustomobject]@{
        name                = $trimmedName
        slug                = $slug
        userDataDir         = $resolvedUserDataDir
        localAppDataDir     = $resolvedLocalAppDataDir
        isolateLocalAppData = [bool]$IsolateLocalAppData
        claudeConfigDir     = $resolvedClaudeConfigDir
        color               = $resolvedColor
        launcherExePath     = (Join-Path $paths.LaunchersDir ('claude-{0}.exe' -f $slug))
        iconPath            = (Join-Path $paths.LaunchersDir ('claude-{0}.ico' -f $slug))
        createdAt           = (Get-Date).ToUniversalTime().ToString('o')
    }

    $list = New-Object 'System.Collections.Generic.List[object]'
    foreach ($p in @($Config.profiles)) {
        if ($null -ne $p) { $list.Add($p) | Out-Null }
    }
    $list.Add($profileObj) | Out-Null
    $Config.profiles = @($list.ToArray())
    return $profileObj
}

function Remove-ClaudeFixProfile {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)]
        [object]$Config,

        [Parameter(Mandatory = $true)]
        [string]$NameOrSlug
    )
    $target = Get-ClaudeFixProfile -Config $Config -NameOrSlug $NameOrSlug
    if ($null -eq $target) {
        return $null
    }
    if (-not $PSCmdlet.ShouldProcess([string]$target.slug, 'Remove profile from configuration')) {
        return $null
    }
    $kept = @($Config.profiles | Where-Object {
            $null -ne $_ -and -not [string]::Equals([string]$_.slug, [string]$target.slug, [System.StringComparison]::OrdinalIgnoreCase)
        })
    $Config.profiles = @($kept)
    return $target
}

function Set-ClaudeFixProfileConfigDir {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)]
        [object]$Config,

        [Parameter(Mandatory = $true)]
        [string]$NameOrSlug,

        [AllowNull()]
        [AllowEmptyString()]
        [string]$ClaudeConfigDir
    )
    $target = Get-ClaudeFixProfile -Config $Config -NameOrSlug $NameOrSlug
    if ($null -eq $target) {
        throw ("Profile '{0}' not found." -f $NameOrSlug)
    }
    if (-not $PSCmdlet.ShouldProcess([string]$target.slug, 'Update profile CLAUDE_CONFIG_DIR')) {
        return $target
    }
    if ([string]::IsNullOrWhiteSpace($ClaudeConfigDir) -or [string]::Equals($ClaudeConfigDir.Trim(), 'default', [System.StringComparison]::OrdinalIgnoreCase)) {
        $target.claudeConfigDir = $null
    }
    else {
        $target.claudeConfigDir = Format-NormalizedPath -Path ([System.IO.Path]::GetFullPath($ClaudeConfigDir))
    }
    return $target
}

function Get-ClaudeFixState {
    param(
        [string]$StatePath = (Get-ClaudeFixPath).StatePath
    )
    $defaultState = [pscustomobject]@{
        schemaVersion   = $script:CurrentSchemaVersion
        lastUsedProfile = $null
        lastUpdatedAt   = $null
    }
    if (-not (Test-Path -LiteralPath $StatePath)) {
        return $defaultState
    }
    $raw = Get-Content -LiteralPath $StatePath -Raw -Encoding UTF8 -ErrorAction Stop
    if ([string]::IsNullOrWhiteSpace($raw)) {
        return $defaultState
    }
    $parsed = $raw | ConvertFrom-Json -ErrorAction Stop
    if ($null -eq $parsed) {
        return $defaultState
    }
    return [pscustomobject]@{
        schemaVersion   = if ($parsed.PSObject.Properties['schemaVersion'] -and $null -ne $parsed.schemaVersion) { [int]$parsed.schemaVersion } else { $script:CurrentSchemaVersion }
        lastUsedProfile = if ($parsed.PSObject.Properties['lastUsedProfile'] -and -not [string]::IsNullOrWhiteSpace([string]$parsed.lastUsedProfile)) { [string]$parsed.lastUsedProfile } else { $null }
        lastUpdatedAt   = if ($parsed.PSObject.Properties['lastUpdatedAt'] -and -not [string]::IsNullOrWhiteSpace([string]$parsed.lastUpdatedAt)) { [string]$parsed.lastUpdatedAt } else { $null }
    }
}

function Save-ClaudeFixState {
    param(
        [Parameter(Mandatory = $true)]
        [object]$State,

        [string]$StatePath = (Get-ClaudeFixPath).StatePath
    )
    $payload = [ordered]@{
        schemaVersion   = $script:CurrentSchemaVersion
        lastUsedProfile = if ($State.PSObject.Properties['lastUsedProfile'] -and -not [string]::IsNullOrWhiteSpace([string]$State.lastUsedProfile)) { [string]$State.lastUsedProfile } else { $null }
        lastUpdatedAt   = if ($State.PSObject.Properties['lastUpdatedAt'] -and -not [string]::IsNullOrWhiteSpace([string]$State.lastUpdatedAt)) { [string]$State.lastUpdatedAt } else { (Get-Date).ToUniversalTime().ToString('o') }
    }
    $json = ConvertTo-Json -InputObject $payload -Depth 5
    Write-Utf8FileAtomic -Path $StatePath -Content ($json + "`r`n")
}

function Update-ClaudeFixLastUsedProfile {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)]
        [string]$Slug,

        [string]$StatePath = (Get-ClaudeFixPath).StatePath
    )
    if (-not (Test-ValidProfileSlug -Slug $Slug)) {
        throw ("Invalid profile slug '{0}'." -f $Slug)
    }
    $state = Get-ClaudeFixState -StatePath $StatePath
    if (-not $PSCmdlet.ShouldProcess($StatePath, ('Update lastUsedProfile to {0}' -f $Slug))) {
        return $state
    }
    $state.lastUsedProfile = $Slug
    $state.lastUpdatedAt = (Get-Date).ToUniversalTime().ToString('o')
    Save-ClaudeFixState -State $state -StatePath $StatePath
    return $state
}

Export-ModuleMember -Function @(
    'Format-NormalizedPath',
    'Get-ClaudeFixPath',
    'Test-ValidProfileSlug',
    'ConvertTo-ProfileSlug',
    'Test-ValidHexColor',
    'Get-DefaultProfileColor',
    'Test-PathInsideUserProfile',
    'New-ProtectedDirectory',
    'Get-DefaultClaudeFixConfig',
    'Get-ClaudeFixConfig',
    'Save-ClaudeFixConfig',
    'Get-ClaudeFixProfile',
    'Add-ClaudeFixProfile',
    'Remove-ClaudeFixProfile',
    'Set-ClaudeFixProfileConfigDir',
    'Get-ClaudeFixState',
    'Save-ClaudeFixState',
    'Update-ClaudeFixLastUsedProfile'
)
