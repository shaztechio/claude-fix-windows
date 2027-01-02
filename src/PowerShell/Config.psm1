# Copyright (c) 2026 Shazron Abdullah (shaztechio)
# SPDX-License-Identifier: MIT

<#
.SYNOPSIS
    Configuration, state, slug validation, and directory ACL helpers for claude-fix-windows.
#>

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$script:CurrentSchemaVersion = 1
$script:ReservedProfileSlugs = @('fix', 'router', 'tray', 'picker', 'desktop', 'sandbox')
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
        PickerExePath      = (Join-Path $normInstall 'claude-picker.exe')
        PickerIconPath     = (Join-Path $normInstall 'claude-picker.ico')
        TrayExePath        = (Join-Path $normInstall 'claude-tray.exe')
        TrayIconPath       = (Join-Path $normInstall 'claude-tray.ico')
        WslCliExePath      = (Join-Path $normInstall 'claude-wsl-cli.exe')
        SandboxDir         = (Join-Path $normInstall 'sandbox')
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
    if ($Slug -cnotmatch '^[a-z0-9][a-z0-9-]{0,62}$') {
        return $false
    }
    if ($script:ReservedProfileSlugs -contains $Slug) {
        return $false
    }
    return $true
}

function ConvertTo-Win32CommandLineArgument {
    param(
        [AllowNull()]
        [AllowEmptyString()]
        [string]$Argument = '',

        [switch]$AlwaysQuote
    )
    if ($null -eq $Argument) {
        return '""'
    }
    if ($Argument.IndexOfAny([char[]]@([char]0, [char]10, [char]13)) -ge 0) {
        throw 'Command-line argument contains disallowed control characters (NUL, CR, or LF).'
    }
    if ($Argument.Length -eq 0) {
        return '""'
    }
    if (-not $AlwaysQuote -and $Argument -notmatch '[\s"]') {
        return $Argument
    }

    $sb = New-Object System.Text.StringBuilder
    $null = $sb.Append('"')
    $backslashes = 0
    foreach ($ch in $Argument.ToCharArray()) {
        if ($ch -eq '\') {
            $backslashes++
        }
        elseif ($ch -eq '"') {
            $null = $sb.Append('\', ($backslashes * 2) + 1)
            $null = $sb.Append('"')
            $backslashes = 0
        }
        else {
            if ($backslashes -gt 0) {
                $null = $sb.Append('\', $backslashes)
                $backslashes = 0
            }
            $null = $sb.Append($ch)
        }
    }
    if ($backslashes -gt 0) {
        $null = $sb.Append('\', $backslashes * 2)
    }
    $null = $sb.Append('"')
    return $sb.ToString()
}

function Test-PathWithinDirectory {
    param(
        [AllowNull()]
        [AllowEmptyString()]
        [string]$Path,

        [Parameter(Mandatory = $true)]
        [string]$BaseDirectory
    )
    if ([string]::IsNullOrWhiteSpace($Path) -or [string]::IsNullOrWhiteSpace($BaseDirectory)) {
        return $false
    }
    try {
        $normTarget = Format-NormalizedPath -Path ([System.IO.Path]::GetFullPath($Path))
        $normBase = Format-NormalizedPath -Path ([System.IO.Path]::GetFullPath($BaseDirectory))
    }
    catch {
        Write-Verbose ("Could not resolve containment check for '{0}': {1}" -f $Path, $_.Exception.Message)
        return $false
    }
    return $normTarget.StartsWith(($normBase + '\'), [System.StringComparison]::OrdinalIgnoreCase)
}

function Get-ProtectedSystemDirectoryPath {
    param(
        [switch]$IncludeDefaultClaudeDir
    )
    $protected = New-Object 'System.Collections.Generic.List[string]'
    foreach ($envName in @(
            'SystemDrive', 'WINDIR', 'SystemRoot', 'ProgramFiles', 'ProgramFiles(x86)',
            'ProgramW6432', 'ProgramData', 'USERPROFILE', 'APPDATA', 'LOCALAPPDATA', 'TEMP', 'TMP'
        )) {
        $v = [System.Environment]::GetEnvironmentVariable($envName)
        if (-not [string]::IsNullOrWhiteSpace($v)) {
            $protected.Add($v) | Out-Null
        }
    }
    foreach ($special in @('Desktop', 'MyDocuments', 'Programs', 'StartMenu', 'Startup')) {
        try {
            $folderVal = [System.Environment]::GetFolderPath($special)
            if (-not [string]::IsNullOrWhiteSpace($folderVal)) {
                $protected.Add($folderVal) | Out-Null
            }
        }
        catch {
            Write-Verbose ("Could not resolve special folder '{0}': {1}" -f $special, $_.Exception.Message)
        }
    }
    if ($IncludeDefaultClaudeDir -and -not [string]::IsNullOrWhiteSpace($env:APPDATA)) {
        $protected.Add((Join-Path $env:APPDATA 'Claude')) | Out-Null
    }
    if (-not [string]::IsNullOrWhiteSpace($env:LOCALAPPDATA)) {
        $protected.Add((Join-Path $env:LOCALAPPDATA 'Claude-Data')) | Out-Null
        $protected.Add((Join-Path $env:LOCALAPPDATA 'AnthropicClaude')) | Out-Null
        $protected.Add((Join-Path $env:LOCALAPPDATA 'Packages')) | Out-Null
        $protected.Add((Join-Path $env:LOCALAPPDATA 'Microsoft')) | Out-Null
        $protected.Add((Join-Path $env:LOCALAPPDATA 'Microsoft\WindowsApps')) | Out-Null
    }
    return @($protected.ToArray())
}

function Test-PathOverlap {
    param(
        [AllowNull()]
        [AllowEmptyString()]
        [string]$PathA,

        [AllowNull()]
        [AllowEmptyString()]
        [string]$PathB
    )
    if ([string]::IsNullOrWhiteSpace($PathA) -or [string]::IsNullOrWhiteSpace($PathB)) {
        return $false
    }
    try {
        $normA = Format-NormalizedPath -Path ([System.IO.Path]::GetFullPath($PathA))
        $normB = Format-NormalizedPath -Path ([System.IO.Path]::GetFullPath($PathB))
    }
    catch {
        Write-Verbose ("Could not resolve path overlap check between '{0}' and '{1}': {2}" -f $PathA, $PathB, $_.Exception.Message)
        return $false
    }
    if ([string]::Equals($normA, $normB, [System.StringComparison]::OrdinalIgnoreCase)) {
        return $true
    }
    return (
        $normA.StartsWith(($normB + '\'), [System.StringComparison]::OrdinalIgnoreCase) -or
        $normB.StartsWith(($normA + '\'), [System.StringComparison]::OrdinalIgnoreCase)
    )
}

function Test-SafeManagedProfileDataDir {
    param(
        [AllowNull()]
        [AllowEmptyString()]
        [string]$Path,

        [string]$InstallRoot = '',

        [string]$ProfilesRoot = ''
    )
    if ([string]::IsNullOrWhiteSpace($Path)) {
        return $false
    }
    $trimmed = $Path.Trim()
    if ($trimmed.IndexOfAny([char[]]@([char]0, [char]10, [char]13)) -ge 0) {
        return $false
    }

    $full = $null
    $pathRoot = $null
    try {
        $full = [System.IO.Path]::GetFullPath($trimmed)
        $pathRoot = [System.IO.Path]::GetPathRoot($full)
    }
    catch {
        Write-Verbose ("Could not resolve profile data directory '{0}': {1}" -f $Path, $_.Exception.Message)
        return $false
    }
    if ([string]::IsNullOrWhiteSpace($full) -or [string]::IsNullOrWhiteSpace($pathRoot)) {
        return $false
    }

    $normFull = Format-NormalizedPath -Path $full
    $normRoot = Format-NormalizedPath -Path $pathRoot
    if ([string]::Equals($normFull, $normRoot, [System.StringComparison]::OrdinalIgnoreCase)) {
        return $false
    }

    $normFullPrefix = $normFull + '\'
    foreach ($prot in (Get-ProtectedSystemDirectoryPath -IncludeDefaultClaudeDir)) {
        try {
            $normProt = Format-NormalizedPath -Path ([System.IO.Path]::GetFullPath($prot))
            if ([string]::Equals($normFull, $normProt, [System.StringComparison]::OrdinalIgnoreCase)) {
                return $false
            }
            if ($normProt.StartsWith($normFullPrefix, [System.StringComparison]::OrdinalIgnoreCase)) {
                return $false
            }
        }
        catch {
            Write-Verbose ("Skipping invalid protected path candidate '{0}': {1}" -f $prot, $_.Exception.Message)
        }
    }

    # Refuse placing a managed profile inside system/default-Claude directories.
    $noDescendantRoots = New-Object 'System.Collections.Generic.List[string]'
    foreach ($envName in @('WINDIR', 'SystemRoot', 'ProgramFiles', 'ProgramFiles(x86)', 'ProgramW6432')) {
        $v = [System.Environment]::GetEnvironmentVariable($envName)
        if (-not [string]::IsNullOrWhiteSpace($v)) {
            $noDescendantRoots.Add($v) | Out-Null
        }
    }
    if (-not [string]::IsNullOrWhiteSpace($env:APPDATA)) {
        $noDescendantRoots.Add((Join-Path $env:APPDATA 'Claude')) | Out-Null
    }
    if (-not [string]::IsNullOrWhiteSpace($env:LOCALAPPDATA)) {
        $noDescendantRoots.Add((Join-Path $env:LOCALAPPDATA 'Claude-Data')) | Out-Null
        $noDescendantRoots.Add((Join-Path $env:LOCALAPPDATA 'AnthropicClaude')) | Out-Null
        $noDescendantRoots.Add((Join-Path $env:LOCALAPPDATA 'Packages')) | Out-Null
        $noDescendantRoots.Add((Join-Path $env:LOCALAPPDATA 'Microsoft\WindowsApps')) | Out-Null
    }
    foreach ($rootDir in $noDescendantRoots) {
        try {
            $normNoDesc = Format-NormalizedPath -Path ([System.IO.Path]::GetFullPath($rootDir))
            if (
                [string]::Equals($normFull, $normNoDesc, [System.StringComparison]::OrdinalIgnoreCase) -or
                $normFull.StartsWith(($normNoDesc + '\'), [System.StringComparison]::OrdinalIgnoreCase)
            ) {
                return $false
            }
        }
        catch {
            Write-Verbose ("Skipping invalid restricted root '{0}': {1}" -f $rootDir, $_.Exception.Message)
        }
    }

    if (-not [string]::IsNullOrWhiteSpace($InstallRoot)) {
        if (Test-PathOverlap -PathA $normFull -PathB $InstallRoot) {
            return $false
        }
    }

    if (-not [string]::IsNullOrWhiteSpace($ProfilesRoot)) {
        try {
            $normProfilesRoot = Format-NormalizedPath -Path ([System.IO.Path]::GetFullPath($ProfilesRoot))
            if (
                [string]::Equals($normFull, $normProfilesRoot, [System.StringComparison]::OrdinalIgnoreCase) -or
                $normProfilesRoot.StartsWith($normFullPrefix, [System.StringComparison]::OrdinalIgnoreCase)
            ) {
                return $false
            }
        }
        catch {
            Write-Verbose ("Could not resolve profilesRoot '{0}': {1}" -f $ProfilesRoot, $_.Exception.Message)
        }
    }

    return $true
}

function Find-ProfilePathConflict {
    param(
        [Parameter(Mandatory = $true)]
        [object]$Config,

        [AllowNull()]
        [AllowEmptyString()]
        [string]$UserDataDir = '',

        [AllowNull()]
        [AllowEmptyString()]
        [string]$LocalAppDataDir = '',

        [AllowNull()]
        [AllowEmptyString()]
        [string]$ExcludeSlug = ''
    )
    $normUser = if (-not [string]::IsNullOrWhiteSpace($UserDataDir)) {
        Format-NormalizedPath -Path ([System.IO.Path]::GetFullPath($UserDataDir))
    }
    else {
        ''
    }
    $normLocal = if (-not [string]::IsNullOrWhiteSpace($LocalAppDataDir)) {
        Format-NormalizedPath -Path ([System.IO.Path]::GetFullPath($LocalAppDataDir))
    }
    else {
        ''
    }

    if (
        -not [string]::IsNullOrWhiteSpace($normUser) -and
        -not [string]::IsNullOrWhiteSpace($normLocal) -and
        [string]::Equals($normUser, $normLocal, [System.StringComparison]::OrdinalIgnoreCase)
    ) {
        return [pscustomobject]@{
            Kind            = 'SelfLocalAppDataEqualsUserData'
            Profile         = $null
            RequestedPath   = $normLocal
            ConflictingPath = $normUser
            Message         = ("Profile localAppDataDir cannot be the same directory as userDataDir ('{0}')." -f $normUser)
        }
    }

    foreach ($p in @($Config.profiles)) {
        if ($null -eq $p) { continue }
        if (-not [string]::IsNullOrWhiteSpace($ExcludeSlug) -and [string]::Equals([string]$p.slug, $ExcludeSlug, [System.StringComparison]::OrdinalIgnoreCase)) {
            continue
        }

        $otherUser = if ($p.PSObject.Properties['userDataDir'] -and -not [string]::IsNullOrWhiteSpace([string]$p.userDataDir)) {
            Format-NormalizedPath -Path ([System.IO.Path]::GetFullPath([string]$p.userDataDir))
        }
        else {
            ''
        }
        $otherLocal = if ($p.PSObject.Properties['localAppDataDir'] -and -not [string]::IsNullOrWhiteSpace([string]$p.localAppDataDir)) {
            Format-NormalizedPath -Path ([System.IO.Path]::GetFullPath([string]$p.localAppDataDir))
        }
        else {
            ''
        }

        if (-not [string]::IsNullOrWhiteSpace($normUser)) {
            if (-not [string]::IsNullOrWhiteSpace($otherUser) -and (Test-PathOverlap -PathA $normUser -PathB $otherUser)) {
                return [pscustomobject]@{
                    Kind            = 'UserDataDir'
                    Profile         = $p
                    RequestedPath   = $normUser
                    ConflictingPath = $otherUser
                    Message         = ("Profile data directory '{0}' conflicts with existing profile '{1}' (slug '{2}', userDataDir '{3}'). Choose a different profile name or --user-data-dir." -f $normUser, $p.name, $p.slug, $otherUser)
                }
            }
            if (-not [string]::IsNullOrWhiteSpace($otherLocal) -and (Test-PathOverlap -PathA $normUser -PathB $otherLocal)) {
                return [pscustomobject]@{
                    Kind            = 'UserDataDirVsLocalAppDataDir'
                    Profile         = $p
                    RequestedPath   = $normUser
                    ConflictingPath = $otherLocal
                    Message         = ("Profile data directory '{0}' conflicts with existing profile '{1}' (slug '{2}', localAppDataDir '{3}'). Choose a different profile name or --user-data-dir." -f $normUser, $p.name, $p.slug, $otherLocal)
                }
            }
        }

        if (-not [string]::IsNullOrWhiteSpace($normLocal)) {
            if (-not [string]::IsNullOrWhiteSpace($otherUser) -and (Test-PathOverlap -PathA $normLocal -PathB $otherUser)) {
                return [pscustomobject]@{
                    Kind            = 'LocalAppDataDirVsUserDataDir'
                    Profile         = $p
                    RequestedPath   = $normLocal
                    ConflictingPath = $otherUser
                    Message         = ("Profile localAppDataDir '{0}' conflicts with existing profile '{1}' (slug '{2}', userDataDir '{3}')." -f $normLocal, $p.name, $p.slug, $otherUser)
                }
            }
            if (-not [string]::IsNullOrWhiteSpace($otherLocal) -and (Test-PathOverlap -PathA $normLocal -PathB $otherLocal)) {
                return [pscustomobject]@{
                    Kind            = 'LocalAppDataDir'
                    Profile         = $p
                    RequestedPath   = $normLocal
                    ConflictingPath = $otherLocal
                    Message         = ("Profile localAppDataDir '{0}' conflicts with existing profile '{1}' (slug '{2}', localAppDataDir '{3}')." -f $normLocal, $p.name, $p.slug, $otherLocal)
                }
            }
        }
    }

    return $null
}

function Get-ClaudeFixConfigIntegrityIssue {
    param(
        [Parameter(Mandatory = $true)]
        [object]$Config
    )
    $issues = New-Object 'System.Collections.Generic.List[string]'
    $profiles = @($Config.profiles | Where-Object { $null -ne $_ })

    $seenSlugs = @{}
    $seenNames = @{}

    for ($i = 0; $i -lt $profiles.Count; $i++) {
        $p = $profiles[$i]
        $slugKey = ([string]$p.slug).ToLowerInvariant()
        $nameKey = ([string]$p.name).Trim().ToLowerInvariant()

        if (-not [string]::IsNullOrWhiteSpace($slugKey)) {
            if ($seenSlugs.ContainsKey($slugKey)) {
                $issues.Add(("Duplicate profile slug '{0}' ('{1}' and '{2}')." -f $p.slug, $seenSlugs[$slugKey], $p.name)) | Out-Null
            }
            else {
                $seenSlugs[$slugKey] = [string]$p.name
            }
        }

        if (-not [string]::IsNullOrWhiteSpace($nameKey)) {
            if ($seenNames.ContainsKey($nameKey)) {
                $issues.Add(("Duplicate profile name '{0}' (slugs '{1}' and '{2}')." -f $p.name, $seenNames[$nameKey], $p.slug)) | Out-Null
            }
            else {
                $seenNames[$nameKey] = [string]$p.slug
            }
        }

        $pUser = if ($p.PSObject.Properties['userDataDir'] -and -not [string]::IsNullOrWhiteSpace([string]$p.userDataDir)) { [string]$p.userDataDir } else { '' }
        $pLocal = if ($p.PSObject.Properties['localAppDataDir'] -and -not [string]::IsNullOrWhiteSpace([string]$p.localAppDataDir)) { [string]$p.localAppDataDir } else { '' }

        if (-not [string]::IsNullOrWhiteSpace($pUser) -and -not [string]::IsNullOrWhiteSpace($pLocal)) {
            try {
                $normU = Format-NormalizedPath -Path ([System.IO.Path]::GetFullPath($pUser))
                $normL = Format-NormalizedPath -Path ([System.IO.Path]::GetFullPath($pLocal))
                if ([string]::Equals($normU, $normL, [System.StringComparison]::OrdinalIgnoreCase)) {
                    $issues.Add(("Profile '{0}' has identical userDataDir and localAppDataDir ('{1}')." -f $p.name, $normU)) | Out-Null
                }
            }
            catch {
                Write-Verbose ("Could not normalize paths for profile '{0}': {1}" -f $p.name, $_.Exception.Message)
            }
        }

        for ($j = $i + 1; $j -lt $profiles.Count; $j++) {
            $q = $profiles[$j]
            $qUser = if ($q.PSObject.Properties['userDataDir'] -and -not [string]::IsNullOrWhiteSpace([string]$q.userDataDir)) { [string]$q.userDataDir } else { '' }
            $qLocal = if ($q.PSObject.Properties['localAppDataDir'] -and -not [string]::IsNullOrWhiteSpace([string]$q.localAppDataDir)) { [string]$q.localAppDataDir } else { '' }

            if (-not [string]::IsNullOrWhiteSpace($pUser) -and -not [string]::IsNullOrWhiteSpace($qUser) -and (Test-PathOverlap -PathA $pUser -PathB $qUser)) {
                $issues.Add(("Overlapping userDataDir between profiles '{0}' ('{1}') and '{2}' ('{3}')." -f $p.name, $pUser, $q.name, $qUser)) | Out-Null
            }
            if (-not [string]::IsNullOrWhiteSpace($pLocal) -and -not [string]::IsNullOrWhiteSpace($qLocal) -and (Test-PathOverlap -PathA $pLocal -PathB $qLocal)) {
                $issues.Add(("Overlapping localAppDataDir between profiles '{0}' ('{1}') and '{2}' ('{3}')." -f $p.name, $pLocal, $q.name, $qLocal)) | Out-Null
            }
            if (-not [string]::IsNullOrWhiteSpace($pUser) -and -not [string]::IsNullOrWhiteSpace($qLocal) -and (Test-PathOverlap -PathA $pUser -PathB $qLocal)) {
                $issues.Add(("Profile '{0}' userDataDir ('{1}') overlaps profile '{2}' localAppDataDir ('{3}')." -f $p.name, $pUser, $q.name, $qLocal)) | Out-Null
            }
            if (-not [string]::IsNullOrWhiteSpace($pLocal) -and -not [string]::IsNullOrWhiteSpace($qUser) -and (Test-PathOverlap -PathA $pLocal -PathB $qUser)) {
                $issues.Add(("Profile '{0}' localAppDataDir ('{1}') overlaps profile '{2}' userDataDir ('{3}')." -f $p.name, $pLocal, $q.name, $qUser)) | Out-Null
            }
        }
    }

    return @($issues.ToArray())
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

    $needsAcl = ($outsideUserProfile -or $ForceAcl)

    $restrictedSecurity = $null
    if ($needsAcl) {
        try {
            $restrictedSecurity = New-Object System.Security.AccessControl.DirectorySecurity
            $restrictedSecurity.SetAccessRuleProtection($true, $false)

            $inheritFlags = [System.Security.AccessControl.InheritanceFlags]::ContainerInherit -bor [System.Security.AccessControl.InheritanceFlags]::ObjectInherit
            $propFlags = [System.Security.AccessControl.PropagationFlags]::None
            $fullControl = [System.Security.AccessControl.FileSystemRights]::FullControl
            $allow = [System.Security.AccessControl.AccessControlType]::Allow

            $currentUserSid = [System.Security.Principal.WindowsIdentity]::GetCurrent().User
            $systemSid = New-Object System.Security.Principal.SecurityIdentifier([System.Security.Principal.WellKnownSidType]::LocalSystemSid, $null)
            $adminsSid = New-Object System.Security.Principal.SecurityIdentifier([System.Security.Principal.WellKnownSidType]::BuiltinAdministratorsSid, $null)

            foreach ($sid in @($currentUserSid, $systemSid, $adminsSid)) {
                $rule = New-Object System.Security.AccessControl.FileSystemAccessRule($sid, $fullControl, $inheritFlags, $propFlags, $allow)
                $restrictedSecurity.AddAccessRule($rule)
            }
        }
        catch {
            $aclWarning = ("Directory '{0}' is outside %USERPROFILE% and NTFS ACL initialization failed: {1}" -f $fullPath, $_.Exception.Message)
            Write-Warning $aclWarning
            $restrictedSecurity = $null
        }
    }

    if (-not (Test-Path -LiteralPath $fullPath)) {
        if ($needsAcl -and $null -ne $restrictedSecurity) {
            try {
                $parentDir = Split-Path -Path $fullPath -Parent
                if (-not [string]::IsNullOrWhiteSpace($parentDir) -and -not (Test-Path -LiteralPath $parentDir)) {
                    New-Item -ItemType Directory -Path $parentDir -Force | Out-Null
                }
                if ([System.IO.Directory].GetMethod('CreateDirectory', [type[]]@([string], [System.Security.AccessControl.DirectorySecurity]))) {
                    $null = [System.IO.Directory]::CreateDirectory($fullPath, $restrictedSecurity)
                }
                elseif (('System.IO.FileSystemAclExtensions' -as [type]) -and [System.IO.FileSystemAclExtensions].GetMethod('CreateDirectory', [type[]]@([System.Security.AccessControl.DirectorySecurity], [string]))) {
                    $null = [System.IO.FileSystemAclExtensions]::CreateDirectory($restrictedSecurity, $fullPath)
                }
                else {
                    New-Item -ItemType Directory -Path $fullPath -Force | Out-Null
                    Set-Acl -LiteralPath $fullPath -AclObject $restrictedSecurity
                }
                $created = $true
                $aclRestricted = $true
            }
            catch {
                if (-not (Test-Path -LiteralPath $fullPath)) {
                    New-Item -ItemType Directory -Path $fullPath -Force | Out-Null
                    $created = $true
                }
                $aclWarning = ("Directory '{0}' is outside %USERPROFILE% and NTFS ACL hardening failed: {1}" -f $fullPath, $_.Exception.Message)
                Write-Warning $aclWarning
            }
        }
        else {
            New-Item -ItemType Directory -Path $fullPath -Force | Out-Null
            $created = $true
        }
    }
    elseif ($needsAcl -and $null -ne $restrictedSecurity) {
        $existingItem = Get-Item -LiteralPath $fullPath -Force -ErrorAction Stop
        if (($existingItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
            throw ("Refusing to apply NTFS ACLs through a reparse point/junction: '{0}'" -f $fullPath)
        }
        try {
            $acl = Get-Acl -LiteralPath $fullPath
            $acl.SetAccessRuleProtection($true, $false)

            foreach ($existing in @($acl.Access)) {
                $null = $acl.RemoveAccessRule($existing)
            }
            foreach ($rule in @($restrictedSecurity.Access)) {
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

function Test-ValidSandboxMode {
    param(
        [AllowNull()]
        [AllowEmptyString()]
        [string]$Mode
    )
    if ([string]::IsNullOrWhiteSpace($Mode)) {
        return $true
    }
    return ($Mode.Trim().ToLowerInvariant() -in @('none', 'wsl2'))
}

function Test-ValidClaudeShimMode {
    param(
        [AllowNull()]
        [AllowEmptyString()]
        [string]$Mode
    )
    if ([string]::IsNullOrWhiteSpace($Mode)) {
        return $true
    }
    return ($Mode.Trim().ToLowerInvariant() -in @('wsl2', 'host'))
}

function Test-ValidWslLinuxHomePath {
    param(
        [AllowNull()]
        [AllowEmptyString()]
        [string]$LinuxPath,

        [string]$LinuxUser = 'claude'
    )
    if ([string]::IsNullOrWhiteSpace($LinuxPath) -or [string]::IsNullOrWhiteSpace($LinuxUser)) {
        return $false
    }
    $user = $LinuxUser.Trim()
    if ($user -cnotmatch '^[a-z_][a-z0-9_-]{0,31}$' -or [string]::Equals($user, 'root', [System.StringComparison]::OrdinalIgnoreCase)) {
        return $false
    }
    $trimmed = $LinuxPath.Trim()
    if ($trimmed.Length -eq 0 -or $trimmed.Length -gt 1024) {
        return $false
    }
    if ($trimmed -match '[\x00-\x1F\x7F-\x9F\s\\;''"`$]') {
        return $false
    }
    $homePrefix = '/home/' + $user
    $normalized = if ($trimmed.Length -gt $homePrefix.Length) { $trimmed.TrimEnd('/') } else { $trimmed }
    $isExact = [string]::Equals($normalized, $homePrefix, [System.StringComparison]::Ordinal)
    $isUnder = $normalized.StartsWith(($homePrefix + '/'), [System.StringComparison]::Ordinal)
    if (-not $isExact -and -not $isUnder) {
        return $false
    }
    foreach ($seg in ($normalized -split '/')) {
        if ($seg -eq '.' -or $seg -eq '..') {
            return $false
        }
    }
    return $true
}

function ConvertTo-NormalizedSandboxObject {
    param(
        [AllowNull()]
        [object]$SandboxObject
    )
    if ($null -eq $SandboxObject) {
        return $null
    }
    $distro = if ($SandboxObject.PSObject.Properties['wslDistroName'] -and -not [string]::IsNullOrWhiteSpace([string]$SandboxObject.wslDistroName)) {
        ([string]$SandboxObject.wslDistroName).Trim()
    }
    else {
        'claude-fix-sandbox'
    }
    $wslUser = if ($SandboxObject.PSObject.Properties['wslUser'] -and -not [string]::IsNullOrWhiteSpace([string]$SandboxObject.wslUser)) {
        ([string]$SandboxObject.wslUser).Trim()
    }
    else {
        'claude'
    }
    # Never trust a hand-edited or tampered config.json to name the WSL2 distro / Linux user that
    # claude-fix passes to "wsl.exe -d <distro> -u <user>" or embeds in guest paths (SEC-18).
    if ($distro -cnotmatch '^claude-fix-[a-z0-9][a-z0-9_-]{0,50}$') {
        Write-Warning ("Ignoring invalid or non-claude-fix sandbox distro name '{0}' in configuration; using 'claude-fix-sandbox'." -f $distro)
        $distro = 'claude-fix-sandbox'
    }
    if ($wslUser -cnotmatch '^[a-z_][a-z0-9_-]{0,31}$' -or [string]::Equals($wslUser, 'root', [System.StringComparison]::OrdinalIgnoreCase)) {
        Write-Warning ("Ignoring invalid or privileged sandbox Linux username '{0}' in configuration; using 'claude'." -f $wslUser)
        $wslUser = 'claude'
    }

    $baseDistro = if ($SandboxObject.PSObject.Properties['baseDistro'] -and -not [string]::IsNullOrWhiteSpace([string]$SandboxObject.baseDistro)) {
        ([string]$SandboxObject.baseDistro).Trim()
    }
    else {
        'Ubuntu-24.04'
    }
    $oauthMode = if ($SandboxObject.PSObject.Properties['oauthBrowserMode'] -and -not [string]::IsNullOrWhiteSpace([string]$SandboxObject.oauthBrowserMode)) {
        ([string]$SandboxObject.oauthBrowserMode).Trim().ToLowerInvariant()
    }
    else {
        'host'
    }
    if ($oauthMode -notin @('host', 'sandbox')) {
        $oauthMode = 'host'
    }

    $normMounts = New-Object 'System.Collections.Generic.List[object]'
    if ($SandboxObject.PSObject.Properties['mounts'] -and $null -ne $SandboxObject.mounts) {
        foreach ($m in @($SandboxObject.mounts)) {
            if ($null -eq $m) { continue }
            $mHost = if ($m.PSObject.Properties['hostPath']) { Format-NormalizedPath -Path ([string]$m.hostPath) } else { '' }
            $mGuest = if ($m.PSObject.Properties['guestPath']) { ([string]$m.guestPath).Trim() } else { '' }
            $mName = if ($m.PSObject.Properties['name'] -and -not [string]::IsNullOrWhiteSpace([string]$m.name)) { ([string]$m.name).Trim() } else { '' }
            $mRo = if ($m.PSObject.Properties['readOnly']) { [bool]$m.readOnly } else { $false }
            if (-not [string]::IsNullOrWhiteSpace($mHost) -and -not [string]::IsNullOrWhiteSpace($mGuest)) {
                $normMounts.Add([pscustomobject]@{
                    name      = $mName
                    hostPath  = $mHost
                    guestPath = $mGuest
                    readOnly  = $mRo
                }) | Out-Null
            }
        }
    }

    return [pscustomobject]@{
        wslDistroName    = $distro
        wslUser          = $wslUser
        baseDistro       = $baseDistro
        oauthBrowserMode = $oauthMode
        mounts           = @($normMounts.ToArray())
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
    $sandboxMode = if ($ProfileObject.PSObject.Properties['sandboxMode'] -and -not [string]::IsNullOrWhiteSpace([string]$ProfileObject.sandboxMode)) {
        ([string]$ProfileObject.sandboxMode).Trim().ToLowerInvariant()
    }
    else {
        'none'
    }
    if (-not (Test-ValidSandboxMode -Mode $sandboxMode)) {
        throw ("Invalid sandboxMode '{0}' for profile '{1}'. Expected 'none' or 'wsl2'." -f $sandboxMode, $slug)
    }
    $wslUserDataDir = if ($ProfileObject.PSObject.Properties['wslUserDataDir'] -and -not [string]::IsNullOrWhiteSpace([string]$ProfileObject.wslUserDataDir)) {
        ([string]$ProfileObject.wslUserDataDir).Trim()
    }
    elseif ($sandboxMode -eq 'wsl2') {
        ('/home/claude/.claude-profiles/' + $slug)
    }
    else {
        $null
    }
    $claudeShimMode = if ($ProfileObject.PSObject.Properties['claudeShimMode'] -and -not [string]::IsNullOrWhiteSpace([string]$ProfileObject.claudeShimMode)) {
        ([string]$ProfileObject.claudeShimMode).Trim().ToLowerInvariant()
    }
    else {
        $null
    }
    if (-not (Test-ValidClaudeShimMode -Mode $claudeShimMode)) {
        $claudeShimMode = $null
    }
    $wslClaudeConfigDir = if ($ProfileObject.PSObject.Properties['wslClaudeConfigDir'] -and -not [string]::IsNullOrWhiteSpace([string]$ProfileObject.wslClaudeConfigDir)) {
        ([string]$ProfileObject.wslClaudeConfigDir).Trim()
    }
    else {
        $null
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
        sandboxMode         = $sandboxMode
        wslUserDataDir      = $wslUserDataDir
        claudeShimMode      = $claudeShimMode
        wslClaudeConfigDir  = $wslClaudeConfigDir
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
        sandbox       = $null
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

    $normalizedSandbox = if ($parsed.PSObject.Properties['sandbox'] -and $null -ne $parsed.sandbox) {
        ConvertTo-NormalizedSandboxObject -SandboxObject $parsed.sandbox
    }
    else {
        $null
    }

    return [pscustomobject]@{
        schemaVersion = $schemaVersion
        claudeExePath = $claudeExePath
        profilesRoot  = $resolvedProfilesRoot
        sandbox       = $normalizedSandbox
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

    $normalizedSandbox = if ($Config.PSObject.Properties['sandbox'] -and $null -ne $Config.sandbox) {
        ConvertTo-NormalizedSandboxObject -SandboxObject $Config.sandbox
    }
    else {
        $null
    }

    $payload = [ordered]@{
        schemaVersion = $script:CurrentSchemaVersion
        claudeExePath = if ($Config.PSObject.Properties['claudeExePath'] -and -not [string]::IsNullOrWhiteSpace([string]$Config.claudeExePath)) { [string]$Config.claudeExePath } else { $null }
        profilesRoot  = if ($Config.PSObject.Properties['profilesRoot'] -and -not [string]::IsNullOrWhiteSpace([string]$Config.profilesRoot)) { Format-NormalizedPath -Path ([string]$Config.profilesRoot) } else { Format-NormalizedPath -Path (Join-Path $env:APPDATA 'Claude-Profiles') }
        profiles      = $profilesList
    }
    if ($null -ne $normalizedSandbox) {
        $payload['sandbox'] = $normalizedSandbox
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

        [string]$ClaudeShimMode = '',

        [string]$WslClaudeConfigDir = '',

        [string]$Color = '',

        [string]$SandboxMode = 'none',

        [string]$InstallRoot = (Join-Path $env:USERPROFILE '.claude-fix')
    )
    $normalizedSandboxMode = if ([string]::IsNullOrWhiteSpace($SandboxMode)) { 'none' } else { $SandboxMode.Trim().ToLowerInvariant() }
    if (-not (Test-ValidSandboxMode -Mode $normalizedSandboxMode)) {
        throw ("Invalid sandbox mode '{0}'. Expected 'none' or 'wsl2'." -f $SandboxMode)
    }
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
    if (-not (Test-SafeManagedProfileDataDir -Path $resolvedUserDataDir -InstallRoot $InstallRoot -ProfilesRoot $profilesRoot)) {
        throw ("Refusing to use unsafe or protected directory as profile userDataDir: '{0}'." -f $resolvedUserDataDir)
    }

    $resolvedLocalAppDataDir = $null
    if ($IsolateLocalAppData) {
        if (-not [string]::IsNullOrWhiteSpace($LocalAppDataDir)) {
            $resolvedLocalAppDataDir = Format-NormalizedPath -Path ([System.IO.Path]::GetFullPath($LocalAppDataDir))
        }
        else {
            $resolvedLocalAppDataDir = Format-NormalizedPath -Path (Join-Path $resolvedUserDataDir 'LocalAppData')
        }
        if (-not (Test-SafeManagedProfileDataDir -Path $resolvedLocalAppDataDir -InstallRoot $InstallRoot -ProfilesRoot $profilesRoot)) {
            throw ("Refusing to use unsafe or protected directory as profile localAppDataDir: '{0}'." -f $resolvedLocalAppDataDir)
        }
    }

    $pathConflict = Find-ProfilePathConflict -Config $Config -UserDataDir $resolvedUserDataDir -LocalAppDataDir $resolvedLocalAppDataDir
    if ($null -ne $pathConflict) {
        throw $pathConflict.Message
    }

    $resolvedClaudeConfigDir = if (-not [string]::IsNullOrWhiteSpace($ClaudeConfigDir)) {
        Format-NormalizedPath -Path ([System.IO.Path]::GetFullPath($ClaudeConfigDir))
    }
    else {
        $null
    }

    $wslUser = if ($Config.PSObject.Properties['sandbox'] -and $null -ne $Config.sandbox -and -not [string]::IsNullOrWhiteSpace([string]$Config.sandbox.wslUser)) {
        [string]$Config.sandbox.wslUser
    }
    else {
        'claude'
    }
    $resolvedShimMode = if (-not [string]::IsNullOrWhiteSpace($ClaudeShimMode)) {
        $m = $ClaudeShimMode.Trim().ToLowerInvariant()
        if (-not (Test-ValidClaudeShimMode -Mode $m)) {
            throw ("Invalid claudeShimMode '{0}'. Expected 'wsl2' or 'host'." -f $ClaudeShimMode)
        }
        $m
    }
    else {
        $null
    }
    $resolvedWslClaudeConfigDir = if (-not [string]::IsNullOrWhiteSpace($WslClaudeConfigDir)) {
        $candLinux = $WslClaudeConfigDir.Trim()
        if ([string]::Equals($candLinux, 'auto', [System.StringComparison]::OrdinalIgnoreCase)) {
            $candLinux = ('/home/' + $wslUser + '/.claude-profiles/' + $slug + '/claude-config')
        }
        if (-not (Test-ValidWslLinuxHomePath -LinuxPath $candLinux -LinuxUser $wslUser)) {
            throw ("Invalid WSL CLAUDE_CONFIG_DIR path '{0}'. Must be under /home/{1}/ without traversal or shell characters." -f $candLinux, $wslUser)
        }
        $candLinux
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
        sandboxMode         = $normalizedSandboxMode
        wslUserDataDir      = if ($normalizedSandboxMode -eq 'wsl2') { ('/home/' + $wslUser + '/.claude-profiles/' + $slug) } else { $null }
        claudeShimMode      = $resolvedShimMode
        wslClaudeConfigDir  = $resolvedWslClaudeConfigDir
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
        [string]$ClaudeConfigDir = '',

        [ValidateSet('auto', 'wsl2', 'host')]
        [string]$ShimMode = 'auto',

        [string]$WslUser = 'claude'
    )
    $target = Get-ClaudeFixProfile -Config $Config -NameOrSlug $NameOrSlug
    if ($null -eq $target) {
        throw ("Profile '{0}' not found." -f $NameOrSlug)
    }
    if (-not $PSCmdlet.ShouldProcess([string]$target.slug, 'Update profile CLAUDE_CONFIG_DIR')) {
        return $target
    }

    $isWslProfile = ($target.PSObject.Properties['sandboxMode'] -and [string]::Equals([string]$target.sandboxMode, 'wsl2', [System.StringComparison]::OrdinalIgnoreCase))
    $effectiveMode = if ($ShimMode -eq 'auto') {
        if ($isWslProfile) { 'wsl2' } else { 'host' }
    }
    else {
        $ShimMode
    }
    $trimmedVal = if ($null -eq $ClaudeConfigDir) { '' } else { $ClaudeConfigDir.Trim() }
    $isClearing = [string]::Equals($trimmedVal, 'default', [System.StringComparison]::OrdinalIgnoreCase) -or ($effectiveMode -eq 'host' -and [string]::IsNullOrWhiteSpace($trimmedVal))

    if (-not $target.PSObject.Properties['claudeShimMode']) {
        $target | Add-Member -NotePropertyName 'claudeShimMode' -NotePropertyValue $null
    }
    if (-not $target.PSObject.Properties['wslClaudeConfigDir']) {
        $target | Add-Member -NotePropertyName 'wslClaudeConfigDir' -NotePropertyValue $null
    }

    if ($isClearing) {
        $target.claudeConfigDir = $null
        $target.wslClaudeConfigDir = $null
        $target.claudeShimMode = $null
        return $target
    }

    if ($effectiveMode -eq 'wsl2') {
        if (-not $isWslProfile) {
            throw ("Profile '{0}' is not a WSL2 sandbox profile." -f $target.name)
        }
        $effectiveUser = if (-not [string]::IsNullOrWhiteSpace($WslUser)) { $WslUser.Trim() } else { 'claude' }
        $resolvedLinux = if ([string]::IsNullOrWhiteSpace($trimmedVal) -or [string]::Equals($trimmedVal, 'auto', [System.StringComparison]::OrdinalIgnoreCase)) {
            ('/home/' + $effectiveUser + '/.claude-profiles/' + [string]$target.slug + '/claude-config')
        }
        elseif ($trimmedVal.StartsWith('~/', [System.StringComparison]::Ordinal)) {
            ('/home/' + $effectiveUser + '/' + $trimmedVal.Substring(2))
        }
        else {
            $trimmedVal
        }
        if (-not (Test-ValidWslLinuxHomePath -LinuxPath $resolvedLinux -LinuxUser $effectiveUser)) {
            throw ("Invalid WSL CLAUDE_CONFIG_DIR path '{0}'. Must be under /home/{1}/ without traversal or shell characters (or pass --host for a Windows path)." -f $resolvedLinux, $effectiveUser)
        }
        $target.wslClaudeConfigDir = $resolvedLinux
        $target.claudeShimMode = 'wsl2'
        $target.claudeConfigDir = $null
        return $target
    }

    $target.claudeConfigDir = Format-NormalizedPath -Path ([System.IO.Path]::GetFullPath($trimmedVal))
    $target.claudeShimMode = 'host'
    $target.wslClaudeConfigDir = $null
    return $target
}

function Get-ClaudeFixState {
    param(
        [string]$StatePath = (Get-ClaudeFixPath).StatePath
    )
    $defaultState = [pscustomobject]@{
        schemaVersion            = $script:CurrentSchemaVersion
        lastUsedProfile          = $null
        lastUpdatedAt            = $null
        dismissedWslgCloseNotice = $false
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
        schemaVersion            = if ($parsed.PSObject.Properties['schemaVersion'] -and $null -ne $parsed.schemaVersion) { [int]$parsed.schemaVersion } else { $script:CurrentSchemaVersion }
        lastUsedProfile          = if ($parsed.PSObject.Properties['lastUsedProfile'] -and -not [string]::IsNullOrWhiteSpace([string]$parsed.lastUsedProfile)) { [string]$parsed.lastUsedProfile } else { $null }
        lastUpdatedAt            = if ($parsed.PSObject.Properties['lastUpdatedAt'] -and -not [string]::IsNullOrWhiteSpace([string]$parsed.lastUpdatedAt)) { [string]$parsed.lastUpdatedAt } else { $null }
        dismissedWslgCloseNotice = if ($parsed.PSObject.Properties['dismissedWslgCloseNotice'] -and $null -ne $parsed.dismissedWslgCloseNotice) { [bool]$parsed.dismissedWslgCloseNotice } else { $false }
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
    if ($State.PSObject.Properties['dismissedWslgCloseNotice'] -and [bool]$State.dismissedWslgCloseNotice) {
        $payload['dismissedWslgCloseNotice'] = $true
    }
    $json = ConvertTo-Json -InputObject $payload -Depth 5
    Write-Utf8FileAtomic -Path $StatePath -Content ($json + "`r`n")
}

function Set-ClaudeFixWslgCloseNotice {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)]
        [bool]$Dismissed,

        [string]$StatePath = (Get-ClaudeFixPath).StatePath
    )
    $state = Get-ClaudeFixState -StatePath $StatePath
    $wasDismissed = [bool]$state.dismissedWslgCloseNotice
    if (-not $PSCmdlet.ShouldProcess($StatePath, ("Set dismissedWslgCloseNotice to {0}" -f $Dismissed))) {
        return [pscustomobject]@{
            StatePath                = $StatePath
            PreviousDismissed        = $wasDismissed
            DismissedWslgCloseNotice = $wasDismissed
            Changed                  = $false
        }
    }
    $state.dismissedWslgCloseNotice = $Dismissed
    $state.lastUpdatedAt = (Get-Date).ToUniversalTime().ToString('o')
    Save-ClaudeFixState -State $state -StatePath $StatePath
    return [pscustomobject]@{
        StatePath                = $StatePath
        PreviousDismissed        = $wasDismissed
        DismissedWslgCloseNotice = $Dismissed
        Changed                  = ($wasDismissed -ne $Dismissed)
    }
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
    'Test-ValidSandboxMode',
    'Test-ValidClaudeShimMode',
    'Test-ValidWslLinuxHomePath',
    'ConvertTo-NormalizedSandboxObject',
    'ConvertTo-ProfileSlug',
    'ConvertTo-Win32CommandLineArgument',
    'Test-PathWithinDirectory',
    'Test-PathOverlap',
    'Test-SafeManagedProfileDataDir',
    'Find-ProfilePathConflict',
    'Get-ClaudeFixConfigIntegrityIssue',
    'Get-ProtectedSystemDirectoryPath',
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
    'Update-ClaudeFixLastUsedProfile',
    'Set-ClaudeFixWslgCloseNotice'
)
