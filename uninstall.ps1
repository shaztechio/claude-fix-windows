# Copyright (c) 2026 Shazron Abdullah (shaztechio)
# SPDX-License-Identifier: MIT

<#
.SYNOPSIS
    Zero-dependency uninstaller for claude-fix-windows.

.DESCRIPTION
    Removes claude-fix-windows launchers, shims, shortcuts, User PATH entry, and
    protocol registration on Windows 10/11 (PowerShell 5.1 and PowerShell 7+).

    If %USERPROFILE%\.claude-fix\registry-backup.json exists, any pre-existing
    registry keys and values overwritten by claude-fix (such as
    HKCU\Software\Classes\claude) are restored verbatim before %USERPROFILE%\.claude-fix
    is removed. By default, profile data directories are preserved unless -PurgeData
    is specified.

.PARAMETER PurgeData
    Also delete profile data directories under -ProfilesRoot and any custom
    userDataDir / localAppDataDir recorded in config.json.

.PARAMETER PurgeSandbox
    Also unregister any claude-fix-* WSL2 sandbox distro recorded in config.json
    and delete <InstallRoot>\sandbox (preserved by default so your WSL2 distro
    and saved sandbox logins remain intact).

.PARAMETER RemoveSpike
    Also delete the Phase 0 spike directory (-SpikeRoot) if present.

.PARAMETER OpenDefaultApps
    If Windows UserChoice / UserChoiceLatest still points to ClaudeFix.Router,
    launch ms-settings:defaultapps so you can re-select Claude Desktop.

.PARAMETER ForceRestore
    Restore backed-up Classes\claude entries even if another application
    overwrote Classes\claude\shell\open\command after claude-fix was installed.

.PARAMETER Force
    Proceed with directory deletion even if running-process enumeration via CIM/WMI
    fails (by default, deletion fails closed when running processes cannot be verified).

.PARAMETER InstallRoot
    claude-fix installation directory. Defaults to %USERPROFILE%\.claude-fix.

.PARAMETER ProfilesRoot
    Default root directory for isolated profile data. Defaults to %APPDATA%\Claude-Profiles.

.PARAMETER SpikeRoot
    Phase 0 spike directory. Defaults to %TEMP%\claude-fix-spike.

.PARAMETER RegistrySoftwareRoot
    HKCU registry root to operate under. Must begin with HKCU:\.
    Defaults to HKCU:\Software (overridable for isolated testing).

.PARAMETER ShortcutSearchDirs
    Optional explicit list of directories to scan for .lnk shortcuts targeting -InstallRoot.
    When omitted, scans Start Menu Programs\Claude Fix, Start Menu Programs, and Desktop.

.PARAMETER SkipUserPath
    Skip removing <InstallRoot>\bin from the current user's PATH environment variable.

.PARAMETER SkipRegistry
    Skip registry unregister and restore steps.

.PARAMETER SkipShortcuts
    Skip removing Start Menu / Desktop shortcuts.
#>
[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [switch]$PurgeData,

    [switch]$PurgeSandbox,

    [switch]$RemoveSpike,

    [switch]$OpenDefaultApps,

    [switch]$ForceRestore,

    [switch]$Force,

    [string]$InstallRoot = (Join-Path $env:USERPROFILE '.claude-fix'),

    [string]$ProfilesRoot = (Join-Path $env:APPDATA 'Claude-Profiles'),

    [string]$SpikeRoot = (Join-Path $env:TEMP 'claude-fix-spike'),

    [string]$RegistrySoftwareRoot = 'HKCU:\Software',

    [string[]]$ShortcutSearchDirs = @(),

    [switch]$SkipUserPath,

    [switch]$SkipRegistry,

    [switch]$SkipShortcuts
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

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

function Test-SafeDeletionPath {
    param(
        [AllowNull()]
        [AllowEmptyString()]
        [string]$Path,

        [string[]]$AdditionalProtectedPaths = @()
    )
    if ([string]::IsNullOrWhiteSpace($Path)) {
        return $false
    }
    $trimmed = $Path.Trim()
    $isDriveRooted = ($trimmed -match '^[A-Za-z]:[\\/]')
    $isUncRooted = ($trimmed -match '^\\\\[^\\/]+[\\/][^\\/]+')
    if (-not $isDriveRooted -and -not $isUncRooted) {
        return $false
    }
    if ($trimmed -match '(^|[\\/])\.\.([\\/]|$)') {
        return $false
    }

    $full = $null
    $pathRoot = $null
    try {
        $full = [System.IO.Path]::GetFullPath($trimmed)
        $pathRoot = [System.IO.Path]::GetPathRoot($full)
    }
    catch {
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

    $remainder = $normFull.Substring($normRoot.Length).Trim('\', '/')
    $segments = @($remainder -split '[\\/]' | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    if ($segments.Count -lt 2) {
        return $false
    }

    $protectedCandidates = New-Object 'System.Collections.Generic.List[string]'
    foreach ($envName in @(
            'SystemDrive',
            'WINDIR',
            'SystemRoot',
            'ProgramFiles',
            'ProgramFiles(x86)',
            'ProgramW6432',
            'ProgramData',
            'USERPROFILE',
            'APPDATA',
            'LOCALAPPDATA',
            'TEMP',
            'TMP'
        )) {
        $envVal = [System.Environment]::GetEnvironmentVariable($envName)
        if (-not [string]::IsNullOrWhiteSpace($envVal)) {
            $protectedCandidates.Add($envVal) | Out-Null
        }
    }
    foreach ($special in @('Desktop', 'MyDocuments', 'Programs', 'StartMenu', 'Startup')) {
        try {
            $folderVal = [System.Environment]::GetFolderPath($special)
            if (-not [string]::IsNullOrWhiteSpace($folderVal)) {
                $protectedCandidates.Add($folderVal) | Out-Null
            }
        }
        catch {
            Write-Verbose ("Could not resolve special folder '{0}': {1}" -f $special, $_.Exception.Message)
        }
    }
    if (-not [string]::IsNullOrWhiteSpace($env:APPDATA)) {
        $protectedCandidates.Add((Join-Path $env:APPDATA 'Claude')) | Out-Null
    }
    if (-not [string]::IsNullOrWhiteSpace($env:LOCALAPPDATA)) {
        $protectedCandidates.Add((Join-Path $env:LOCALAPPDATA 'Claude-Data')) | Out-Null
        $protectedCandidates.Add((Join-Path $env:LOCALAPPDATA 'AnthropicClaude')) | Out-Null
        $protectedCandidates.Add((Join-Path $env:LOCALAPPDATA 'Packages')) | Out-Null
        $protectedCandidates.Add((Join-Path $env:LOCALAPPDATA 'Microsoft')) | Out-Null
        $protectedCandidates.Add((Join-Path $env:LOCALAPPDATA 'Microsoft\WindowsApps')) | Out-Null
    }
    foreach ($extra in @($AdditionalProtectedPaths)) {
        if (-not [string]::IsNullOrWhiteSpace($extra)) {
            $protectedCandidates.Add($extra) | Out-Null
        }
    }

    $normFullPrefix = $normFull + '\'
    foreach ($prot in $protectedCandidates) {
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
            continue
        }
    }

    return $true
}

function Remove-DirectorySafely {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)]
        [string]$LiteralPath,

        [Parameter(Mandatory = $true)]
        [string]$Reason
    )
    if (-not (Test-SafeDeletionPath -Path $LiteralPath)) {
        Write-Warning ("Refusing to delete unsafe or protected directory path: '{0}'" -f $LiteralPath)
        return $false
    }
    $fullPath = Format-NormalizedPath -Path ([System.IO.Path]::GetFullPath($LiteralPath))
    if (-not (Test-Path -LiteralPath $fullPath)) {
        return $false
    }
    if (-not $PSCmdlet.ShouldProcess($fullPath, $Reason)) {
        return $false
    }

    $rootItem = Get-Item -LiteralPath $fullPath -Force -ErrorAction Stop
    if (($rootItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
        [System.IO.Directory]::Delete($fullPath, $false)
        return $true
    }

    # Detach nested directory reparse points (NTFS junctions/symlinks) without traversing into them (PS 5.1 safety).
    $pendingDirs = New-Object 'System.Collections.Generic.Stack[string]'
    $pendingDirs.Push($fullPath)
    while ($pendingDirs.Count -gt 0) {
        $currentDir = $pendingDirs.Pop()
        $childDirs = @(Get-ChildItem -LiteralPath $currentDir -Directory -Force -ErrorAction Stop)
        foreach ($child in $childDirs) {
            if (($child.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
                [System.IO.Directory]::Delete($child.FullName, $false)
            }
            else {
                $pendingDirs.Push($child.FullName)
            }
        }
    }

    Remove-Item -LiteralPath $fullPath -Recurse -Force
    return $true
}

function Get-FilteredPathValue {
    param(
        [AllowNull()]
        [AllowEmptyString()]
        [string]$PathValue,

        [Parameter(Mandatory = $true)]
        [string]$EntryToRemove
    )
    if ([string]::IsNullOrEmpty($PathValue)) {
        return [pscustomobject]@{
            Changed = $false
            Value   = ''
        }
    }
    $targetRawNorm = Format-NormalizedPath -Path $EntryToRemove
    $targetExpNorm = Format-NormalizedPath -Path ([System.Environment]::ExpandEnvironmentVariables($EntryToRemove))
    $segments = $PathValue -split ';'
    $kept = New-Object 'System.Collections.Generic.List[string]'
    $changed = $false
    foreach ($seg in $segments) {
        if ([string]::IsNullOrWhiteSpace($seg)) {
            continue
        }
        $segRawNorm = Format-NormalizedPath -Path $seg
        $segExpNorm = Format-NormalizedPath -Path ([System.Environment]::ExpandEnvironmentVariables($seg))
        $isMatch = (
            [string]::Equals($segRawNorm, $targetRawNorm, [System.StringComparison]::OrdinalIgnoreCase) -or
            [string]::Equals($segRawNorm, $targetExpNorm, [System.StringComparison]::OrdinalIgnoreCase) -or
            [string]::Equals($segExpNorm, $targetExpNorm, [System.StringComparison]::OrdinalIgnoreCase)
        )
        if ($isMatch) {
            $changed = $true
        }
        else {
            $kept.Add($seg) | Out-Null
        }
    }
    return [pscustomobject]@{
        Changed = $changed
        Value   = ($kept -join ';')
    }
}

function Get-ConfiguredProfilePath {
    param(
        [Parameter(Mandatory = $true)]
        [string]$ConfigPath
    )
    $dirs = New-Object 'System.Collections.Generic.List[string]'
    if (-not (Test-Path -LiteralPath $ConfigPath)) {
        return $dirs.ToArray()
    }
    try {
        $raw = Get-Content -LiteralPath $ConfigPath -Raw -Encoding UTF8 -ErrorAction Stop
        if ([string]::IsNullOrWhiteSpace($raw)) {
            return $dirs.ToArray()
        }
        $config = $raw | ConvertFrom-Json -ErrorAction Stop
        if ($null -ne $config -and $config.PSObject.Properties['profiles'] -and $null -ne $config.profiles) {
            foreach ($prof in @($config.profiles)) {
                if ($null -eq $prof) { continue }
                foreach ($propName in @('userDataDir', 'localAppDataDir')) {
                    if ($prof.PSObject.Properties[$propName]) {
                        $val = [string]$prof.$propName
                        if (-not [string]::IsNullOrWhiteSpace($val)) {
                            if (Test-SafeDeletionPath -Path $val) {
                                $dirs.Add($val) | Out-Null
                            }
                            else {
                                Write-Warning ("Ignoring unsafe profile directory '{0}' ({1}) in '{2}'." -f $val, $propName, $ConfigPath)
                            }
                        }
                    }
                }
            }
        }
    }
    catch {
        Write-Warning ("Could not parse config file '{0}': {1}" -f $ConfigPath, $_.Exception.Message)
    }
    return $dirs.ToArray()
}

function Get-RegistryBackup {
    param(
        [Parameter(Mandatory = $true)]
        [string]$BackupPath
    )
    if (-not (Test-Path -LiteralPath $BackupPath)) {
        return $null
    }
    try {
        $raw = Get-Content -LiteralPath $BackupPath -Raw -Encoding UTF8 -ErrorAction Stop
        if ([string]::IsNullOrWhiteSpace($raw)) {
            return $null
        }
        return ($raw | ConvertFrom-Json -ErrorAction Stop)
    }
    catch {
        Write-Warning ("Could not parse registry backup '{0}': {1}" -f $BackupPath, $_.Exception.Message)
        return $null
    }
}

function ConvertTo-HkcuSubKeyPath {
    param(
        [Parameter(Mandatory = $true)]
        [string]$PsRegistryPath
    )
    if ($PsRegistryPath -match '^HKCU:\\(.+)$') {
        return $Matches[1].TrimEnd('\')
    }
    throw ("RegistrySoftwareRoot must start with 'HKCU:\'. Got: '{0}'" -f $PsRegistryPath)
}

function Test-SafeRelativeRegistryPath {
    param(
        [AllowNull()]
        [AllowEmptyString()]
        [string]$RelativePath
    )
    if ([string]::IsNullOrWhiteSpace($RelativePath)) {
        return $false
    }
    if ($RelativePath -match '^[/\\]' -or $RelativePath -match ':') {
        return $false
    }
    if ($RelativePath -match '(^|[/\\])\.\.([/\\]|$)') {
        return $false
    }
    return $true
}

function Test-AllowedRegistryBackupKeyPath {
    param(
        [AllowNull()]
        [AllowEmptyString()]
        [string]$RelativePath
    )
    if (-not (Test-SafeRelativeRegistryPath -RelativePath $RelativePath)) {
        return $false
    }
    $norm = $RelativePath.Replace('/', '\').TrimEnd('\')
    return ($norm -match '^(Classes\\claude|Classes\\ClaudeFix\.Router|ClaudeFix)($|\\)')
}

function Test-AllowedRegistryBackupValueEntry {
    param(
        [AllowNull()]
        [AllowEmptyString()]
        [string]$RelativePath,

        [AllowNull()]
        [AllowEmptyString()]
        [string]$Name = ''
    )
    if (Test-AllowedRegistryBackupKeyPath -RelativePath $RelativePath) {
        return $true
    }
    if (-not (Test-SafeRelativeRegistryPath -RelativePath $RelativePath)) {
        return $false
    }
    $norm = $RelativePath.Replace('/', '\').TrimEnd('\')
    return ($norm -ieq 'RegisteredApplications' -and $Name -ieq 'ClaudeFix')
}

function Test-IsClaudeProtocolSubPath {
    param(
        [Parameter(Mandatory = $true)]
        [string]$RelativePath
    )
    $normalized = $RelativePath.Replace('/', '\').TrimEnd('\')
    return ($normalized -match '^Classes\\claude($|\\)')
}

function ConvertTo-ValidatedRegistryKind {
    param(
        [AllowNull()]
        [AllowEmptyString()]
        [string]$KindText
    )
    if ([string]::IsNullOrWhiteSpace($KindText)) {
        return [Microsoft.Win32.RegistryValueKind]::String
    }
    switch ($KindText.Trim().ToLowerInvariant()) {
        'string' { return [Microsoft.Win32.RegistryValueKind]::String }
        'expandstring' { return [Microsoft.Win32.RegistryValueKind]::ExpandString }
        'dword' { return [Microsoft.Win32.RegistryValueKind]::DWord }
        'qword' { return [Microsoft.Win32.RegistryValueKind]::QWord }
        'multistring' { return [Microsoft.Win32.RegistryValueKind]::MultiString }
        'binary' { return [Microsoft.Win32.RegistryValueKind]::Binary }
        default { return $null }
    }
}

function ConvertTo-RegistryClrValue {
    param(
        [Parameter(Mandatory = $true)]
        [Microsoft.Win32.RegistryValueKind]$Kind,

        [AllowNull()]
        [object]$Value
    )
    switch ($Kind) {
        ([Microsoft.Win32.RegistryValueKind]::String) {
            if ($null -eq $Value) { return '' }
            return [string]$Value
        }
        ([Microsoft.Win32.RegistryValueKind]::ExpandString) {
            if ($null -eq $Value) { return '' }
            return [string]$Value
        }
        ([Microsoft.Win32.RegistryValueKind]::DWord) {
            if ($null -eq $Value -or ($Value -is [string] -and [string]::IsNullOrWhiteSpace($Value))) {
                throw 'DWord value cannot be null or empty.'
            }
            $parsedInt64 = [System.Convert]::ToInt64($Value, [System.Globalization.CultureInfo]::InvariantCulture)
            if ($parsedInt64 -lt [int]::MinValue -or $parsedInt64 -gt [uint32]::MaxValue) {
                throw ("DWord value '{0}' is out of 32-bit range." -f $Value)
            }
            if ($parsedInt64 -gt [int]::MaxValue) {
                return [System.BitConverter]::ToInt32([System.BitConverter]::GetBytes([uint32]$parsedInt64), 0)
            }
            return [int]$parsedInt64
        }
        ([Microsoft.Win32.RegistryValueKind]::QWord) {
            if ($null -eq $Value -or ($Value -is [string] -and [string]::IsNullOrWhiteSpace($Value))) {
                throw 'QWord value cannot be null or empty.'
            }
            if ($Value -is [ulong]) {
                return [System.BitConverter]::ToInt64([System.BitConverter]::GetBytes([ulong]$Value), 0)
            }
            return [System.Convert]::ToInt64($Value, [System.Globalization.CultureInfo]::InvariantCulture)
        }
        ([Microsoft.Win32.RegistryValueKind]::MultiString) {
            if ($null -eq $Value) { return [string[]]@() }
            return [string[]]@($Value | ForEach-Object { [string]$_ })
        }
        ([Microsoft.Win32.RegistryValueKind]::Binary) {
            if ($null -eq $Value) { return [byte[]]@() }
            if ($Value -is [string]) {
                return [System.Convert]::FromBase64String($Value)
            }
            $bytes = New-Object 'System.Collections.Generic.List[byte]'
            foreach ($item in @($Value)) {
                $bytes.Add([System.Convert]::ToByte($item, [System.Globalization.CultureInfo]::InvariantCulture)) | Out-Null
            }
            return $bytes.ToArray()
        }
        default {
            throw ("Unsupported registry value kind '{0}'." -f $Kind)
        }
    }
}

function Set-HkcuRegistryValue {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)]
        [string]$SubKeyPath,

        [AllowEmptyString()]
        [string]$Name = '',

        [AllowNull()]
        [AllowEmptyString()]
        [string]$Kind = 'String',

        [AllowNull()]
        [object]$Value = ''
    )
    $displayName = if ([string]::IsNullOrEmpty($Name)) { '(Default)' } else { $Name }
    $valueKind = ConvertTo-ValidatedRegistryKind -KindText $Kind
    if ($null -eq $valueKind) {
        Write-Warning ("Skipping registry value 'HKCU:\{0} [{1}]': unsupported kind '{2}'." -f $SubKeyPath, $displayName, $Kind)
        return $false
    }
    $clrValue = $null
    try {
        $clrValue = ConvertTo-RegistryClrValue -Kind $valueKind -Value $Value
    }
    catch {
        Write-Warning ("Skipping registry value 'HKCU:\{0} [{1}]' ({2}): {3}" -f $SubKeyPath, $displayName, $valueKind, $_.Exception.Message)
        return $false
    }
    if (-not $PSCmdlet.ShouldProcess(("HKCU:\{0} [{1}]" -f $SubKeyPath, $displayName), ("Restore registry value ({0})" -f $valueKind))) {
        return $false
    }
    try {
        $key = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey($SubKeyPath)
        try {
            $key.SetValue($Name, $clrValue, $valueKind)
        }
        finally {
            $key.Dispose()
        }
        return $true
    }
    catch {
        Write-Warning ("Failed to write registry value 'HKCU:\{0} [{1}]' ({2}): {3}" -f $SubKeyPath, $displayName, $valueKind, $_.Exception.Message)
        return $false
    }
}

function Remove-HkcuSubKeyTree {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)]
        [string]$SubKeyPath,

        [Parameter(Mandatory = $true)]
        [string]$Reason
    )
    $existing = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey($SubKeyPath, $false)
    if ($null -eq $existing) {
        return $false
    }
    $existing.Dispose()
    if (-not $PSCmdlet.ShouldProcess(("HKCU:\{0}" -f $SubKeyPath), $Reason)) {
        return $false
    }
    [Microsoft.Win32.Registry]::CurrentUser.DeleteSubKeyTree($SubKeyPath, $false)
    return $true
}

function Remove-HkcuValueIfPresent {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)]
        [string]$SubKeyPath,

        [AllowEmptyString()]
        [string]$Name = '',

        [Parameter(Mandatory = $true)]
        [string]$Reason
    )
    $key = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey($SubKeyPath, $true)
    if ($null -eq $key) {
        return $false
    }
    try {
        $names = @($key.GetValueNames())
        if ($names -notcontains $Name) {
            return $false
        }
        $displayName = if ([string]::IsNullOrEmpty($Name)) { '(Default)' } else { $Name }
        if (-not $PSCmdlet.ShouldProcess(("HKCU:\{0} [{1}]" -f $SubKeyPath, $displayName), $Reason)) {
            return $false
        }
        $key.DeleteValue($Name, $false)
        return $true
    }
    finally {
        $key.Dispose()
    }
}

function Restore-BackedUpRegistry {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)]
        [string]$SoftwareSubKey,

        [Parameter(Mandatory = $true)]
        [object]$Backup,

        [switch]$ClaudeCommandExists,

        [switch]$ClaudeCommandOwnedByRouter,

        [switch]$Force
    )
    $restoredCount = 0
    $skippedCount = 0
    $skipClaudeProtocol = ($ClaudeCommandExists -and -not $ClaudeCommandOwnedByRouter -and -not $Force)
    if ($skipClaudeProtocol) {
        Write-Warning 'HKCU\Software\Classes\claude\shell\open\command points to another application (not claude-router.exe). Skipping restore of Classes\claude* (use -ForceRestore to override).'
    }

    $backupKeys = @()
    if ($Backup.PSObject.Properties['keys'] -and $null -ne $Backup.keys) {
        $backupKeys = @($Backup.keys)
    }

    $existingKeys = @($backupKeys | Where-Object { $null -ne $_ -and $_.PSObject.Properties['existed'] -and [bool]$_.existed } |
        Sort-Object -Property { ([string]$_.relativePath).Length })
    $missingKeys = @($backupKeys | Where-Object { $null -ne $_ -and (-not $_.PSObject.Properties['existed'] -or -not [bool]$_.existed) } |
        Sort-Object -Property { ([string]$_.relativePath).Length } -Descending)

    foreach ($entry in $existingKeys) {
        $rel = if ($entry.PSObject.Properties['relativePath']) { [string]$entry.relativePath } else { '' }
        if (-not (Test-AllowedRegistryBackupKeyPath -RelativePath $rel)) {
            Write-Warning ("Skipping disallowed or unsafe registry backup key path: '{0}'" -f $rel)
            $skippedCount++
            continue
        }
        $normRel = $rel.Replace('/', '\').TrimEnd('\')
        if ($skipClaudeProtocol -and (Test-IsClaudeProtocolSubPath -RelativePath $normRel)) {
            $skippedCount++
            continue
        }
        $fullSubKey = '{0}\{1}' -f $SoftwareSubKey, $normRel
        $backedUpValues = @()
        if ($entry.PSObject.Properties['values'] -and $null -ne $entry.values) {
            $backedUpValues = @($entry.values)
        }
        $backedUpNames = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
        foreach ($bv in $backedUpValues) {
            if ($null -eq $bv) { continue }
            $vName = if ($bv.PSObject.Properties['name'] -and $null -ne $bv.name) { [string]$bv.name } else { '' }
            $backedUpNames.Add($vName) | Out-Null
        }

        if ($PSCmdlet.ShouldProcess(("HKCU:\{0}" -f $fullSubKey), 'Restore registry key from backup')) {
            $key = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey($fullSubKey)
            try {
                $currentNames = @($key.GetValueNames())
                foreach ($cn in $currentNames) {
                    if (-not $backedUpNames.Contains($cn)) {
                        $key.DeleteValue($cn, $false)
                    }
                }
            }
            finally {
                $key.Dispose()
            }
            foreach ($bv in $backedUpValues) {
                if ($null -eq $bv) { continue }
                $vName = if ($bv.PSObject.Properties['name'] -and $null -ne $bv.name) { [string]$bv.name } else { '' }
                $vKind = if ($bv.PSObject.Properties['kind'] -and $null -ne $bv.kind) { [string]$bv.kind } else { 'String' }
                $vVal = if ($bv.PSObject.Properties['value']) { $bv.value } else { '' }
                if (-not (Set-HkcuRegistryValue -SubKeyPath $fullSubKey -Name $vName -Kind $vKind -Value $vVal -Confirm:$false)) {
                    $skippedCount++
                }
            }
            $restoredCount++
        }
    }

    foreach ($entry in $missingKeys) {
        $rel = if ($entry.PSObject.Properties['relativePath']) { [string]$entry.relativePath } else { '' }
        if (-not (Test-AllowedRegistryBackupKeyPath -RelativePath $rel)) {
            Write-Warning ("Skipping disallowed or unsafe registry backup key path: '{0}'" -f $rel)
            $skippedCount++
            continue
        }
        $normRel = $rel.Replace('/', '\').TrimEnd('\')
        if ($skipClaudeProtocol -and (Test-IsClaudeProtocolSubPath -RelativePath $normRel)) {
            $skippedCount++
            continue
        }
        $fullSubKey = '{0}\{1}' -f $SoftwareSubKey, $normRel
        if (Remove-HkcuSubKeyTree -SubKeyPath $fullSubKey -Reason 'Remove key that did not exist before claude-fix') {
            $restoredCount++
        }
    }

    $backupValues = @()
    if ($Backup.PSObject.Properties['values'] -and $null -ne $Backup.values) {
        $backupValues = @($Backup.values)
    }

    foreach ($entry in $backupValues) {
        if ($null -eq $entry) { continue }
        $rel = if ($entry.PSObject.Properties['relativePath']) { [string]$entry.relativePath } else { '' }
        $vName = if ($entry.PSObject.Properties['name'] -and $null -ne $entry.name) { [string]$entry.name } else { '' }
        if (-not (Test-AllowedRegistryBackupValueEntry -RelativePath $rel -Name $vName)) {
            Write-Warning ("Skipping disallowed or unsafe registry backup value entry: '{0}' [{1}]" -f $rel, $vName)
            $skippedCount++
            continue
        }
        $normRel = $rel.Replace('/', '\').TrimEnd('\')
        if ($skipClaudeProtocol -and (Test-IsClaudeProtocolSubPath -RelativePath $normRel)) {
            $skippedCount++
            continue
        }
        $fullSubKey = '{0}\{1}' -f $SoftwareSubKey, $normRel
        $existed = ($entry.PSObject.Properties['existed'] -and [bool]$entry.existed)
        if ($existed) {
            $vKind = if ($entry.PSObject.Properties['kind'] -and $null -ne $entry.kind) { [string]$entry.kind } else { 'String' }
            $vVal = if ($entry.PSObject.Properties['value']) { $entry.value } else { '' }
            if (Set-HkcuRegistryValue -SubKeyPath $fullSubKey -Name $vName -Kind $vKind -Value $vVal) {
                $restoredCount++
            }
            elseif (-not $WhatIfPreference) {
                $skippedCount++
            }
        }
        else {
            if (Remove-HkcuValueIfPresent -SubKeyPath $fullSubKey -Name $vName -Reason 'Remove value that did not exist before claude-fix') {
                $restoredCount++
            }
        }
    }

    return [pscustomobject]@{
        RestoredCount = $restoredCount
        SkippedCount  = $skippedCount
    }
}

function Get-CommandExecutablePath {
    param(
        [AllowNull()]
        [AllowEmptyString()]
        [string]$CommandLine
    )
    if ([string]::IsNullOrWhiteSpace($CommandLine)) {
        return ''
    }
    $trimmed = $CommandLine.Trim()
    $rawExe = ''
    if ($trimmed.StartsWith('"')) {
        $endQuote = $trimmed.IndexOf('"', 1)
        if ($endQuote -gt 1) {
            $rawExe = $trimmed.Substring(1, $endQuote - 1)
        }
        else {
            $rawExe = $trimmed.Trim('"')
        }
    }
    else {
        $parts = $trimmed -split '\s+', 2
        $rawExe = $parts[0]
    }
    if ([string]::IsNullOrWhiteSpace($rawExe)) {
        return ''
    }
    return (Format-NormalizedPath -Path ([System.Environment]::ExpandEnvironmentVariables($rawExe)))
}

function Test-IsClaudeFixRouterCommand {
    param(
        [AllowNull()]
        [AllowEmptyString()]
        [string]$CommandLine,

        [AllowNull()]
        [AllowEmptyString()]
        [string]$InstallRoot = ''
    )
    $exePath = Get-CommandExecutablePath -CommandLine $CommandLine
    if ([string]::IsNullOrWhiteSpace($exePath)) {
        return $false
    }
    if (-not [string]::IsNullOrWhiteSpace($InstallRoot)) {
        $expectedRouter = Format-NormalizedPath -Path ([System.Environment]::ExpandEnvironmentVariables((Join-Path $InstallRoot 'claude-router.exe')))
        if ([string]::Equals($exePath, $expectedRouter, [System.StringComparison]::OrdinalIgnoreCase)) {
            return $true
        }
    }
    return ($exePath -match '(?i)(^|[\\/])\.claude-fix[\\/]claude-router\.exe$')
}

function Unregister-ClaudeFixProtocol {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)]
        [string]$SoftwareRoot,

        [AllowNull()]
        [object]$Backup = $null,

        [string]$InstallRoot = '',

        [switch]$LaunchDefaultApps,

        [switch]$Force
    )
    $softwareSubKey = ConvertTo-HkcuSubKeyPath -PsRegistryPath $SoftwareRoot
    $actions = New-Object 'System.Collections.Generic.List[string]'

    # Always remove keys exclusively owned by claude-fix.
    foreach ($ownedRel in @('Classes\ClaudeFix.Router', 'ClaudeFix')) {
        $ownedSubKey = '{0}\{1}' -f $softwareSubKey, $ownedRel
        if (Remove-HkcuSubKeyTree -SubKeyPath $ownedSubKey -Reason 'Remove claude-fix registry key') {
            $actions.Add(("Removed HKCU:\{0}" -f $ownedSubKey)) | Out-Null
        }
    }

    # Inspect current Classes\claude\shell\open\command before modifying or restoring.
    $claudeCmdSubKey = '{0}\Classes\claude\shell\open\command' -f $softwareSubKey
    $claudeCmdExists = $false
    $claudeOwnedByRouter = $false
    $cmdKey = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey($claudeCmdSubKey, $false)
    if ($null -ne $cmdKey) {
        try {
            $cmdVal = $cmdKey.GetValue('')
            if ($null -ne $cmdVal) {
                $claudeCmdExists = $true
                if (Test-IsClaudeFixRouterCommand -CommandLine ([string]$cmdVal) -InstallRoot $InstallRoot) {
                    $claudeOwnedByRouter = $true
                }
            }
        }
        finally {
            $cmdKey.Dispose()
        }
    }

    $regAppsBackedUp = $false
    if ($null -ne $Backup) {
        if ($Backup.PSObject.Properties['values'] -and $null -ne $Backup.values) {
            foreach ($bv in @($Backup.values)) {
                if ($null -ne $bv -and $bv.PSObject.Properties['relativePath'] -and $bv.PSObject.Properties['name'] -and ([string]$bv.relativePath).Replace('/', '\') -ieq 'RegisteredApplications' -and [string]$bv.name -ieq 'ClaudeFix') {
                    $regAppsBackedUp = $true
                    break
                }
            }
        }
        $restoreResult = Restore-BackedUpRegistry `
            -SoftwareSubKey $softwareSubKey `
            -Backup $Backup `
            -ClaudeCommandExists:$claudeCmdExists `
            -ClaudeCommandOwnedByRouter:$claudeOwnedByRouter `
            -Force:$Force
        $actions.Add(("Restored {0} registry item(s) from backup (skipped {1})" -f $restoreResult.RestoredCount, $restoreResult.SkippedCount)) | Out-Null

        if (-not $regAppsBackedUp) {
            $regAppsSubKey = '{0}\RegisteredApplications' -f $softwareSubKey
            if (Remove-HkcuValueIfPresent -SubKeyPath $regAppsSubKey -Name 'ClaudeFix' -Reason 'Remove claude-fix RegisteredApplications entry') {
                $actions.Add(("Removed HKCU:\{0} [ClaudeFix]" -f $regAppsSubKey)) | Out-Null
            }
        }
    }
    else {
        $regAppsSubKey = '{0}\RegisteredApplications' -f $softwareSubKey
        if (Remove-HkcuValueIfPresent -SubKeyPath $regAppsSubKey -Name 'ClaudeFix' -Reason 'Remove claude-fix RegisteredApplications entry') {
            $actions.Add(("Removed HKCU:\{0} [ClaudeFix]" -f $regAppsSubKey)) | Out-Null
        }

        if ($claudeOwnedByRouter) {
            $claudeSubKey = '{0}\Classes\claude' -f $softwareSubKey
            if (Remove-HkcuSubKeyTree -SubKeyPath $claudeSubKey -Reason 'Remove claude-fix fallback claude:// handler (no backup found)') {
                $actions.Add(("Removed HKCU:\{0} (was pointing to claude-router.exe; no backup found)" -f $claudeSubKey)) | Out-Null
            }
        }
        elseif ($claudeCmdExists) {
            Write-Host 'Preserved HKCU\Software\Classes\claude (points to another handler, not claude-router.exe).'
        }
    }

    # Check Windows 10/11 UserChoice / UserChoiceLatest (protected by hash / UCPD.sys).
    $userChoiceNeedsAction = $false
    foreach ($ucRel in @(
            'Microsoft\Windows\Shell\Associations\UrlAssociations\claude\UserChoice',
            'Microsoft\Windows\Shell\Associations\UrlAssociations\claude\UserChoiceLatest\ProgId'
        )) {
        $ucSubKey = '{0}\{1}' -f $softwareSubKey, $ucRel
        $ucKey = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey($ucSubKey, $false)
        if ($null -ne $ucKey) {
            try {
                $progId = $ucKey.GetValue('ProgId')
                if ($null -ne $progId -and ([string]$progId) -ieq 'ClaudeFix.Router') {
                    $userChoiceNeedsAction = $true
                    Write-Warning ("Windows Default Apps ({0}) still selects 'ClaudeFix.Router'." -f $ucRel)
                }
            }
            finally {
                $ucKey.Dispose()
            }
        }
    }

    if ($userChoiceNeedsAction) {
        Write-Host 'To restore Claude Desktop as the default claude:// handler, open:' -ForegroundColor Yellow
        Write-Host '  Settings -> Apps -> Default apps -> Choose defaults by link type -> claude' -ForegroundColor Yellow
        if ($LaunchDefaultApps) {
            if ($PSCmdlet.ShouldProcess('ms-settings:defaultapps', 'Open Windows Default Apps settings')) {
                Start-Process -FilePath 'ms-settings:defaultapps' | Out-Null
                $actions.Add('Opened ms-settings:defaultapps') | Out-Null
            }
        }
    }

    return [pscustomobject]@{
        Actions               = $actions.ToArray()
        UserChoiceNeedsAction = $userChoiceNeedsAction
    }
}

function Test-PathBoundaryMatch {
    param(
        [AllowNull()]
        [AllowEmptyString()]
        [string]$Text,

        [AllowNull()]
        [AllowEmptyString()]
        [string]$TargetPath
    )
    if ([string]::IsNullOrWhiteSpace($Text) -or [string]::IsNullOrWhiteSpace($TargetPath)) {
        return $false
    }
    $normTarget = Format-NormalizedPath -Path $TargetPath
    if ([string]::IsNullOrWhiteSpace($normTarget)) {
        return $false
    }
    $escaped = [regex]::Escape($normTarget)
    $pattern = '(?i)(?:^|[\s"''=])' + $escaped + '(?:$|[\s"''\\/])'
    return ($Text -match $pattern)
}

function Get-RunningClaudeProcessMatch {
    param(
        [Parameter(Mandatory = $true)]
        [string[]]$TargetPaths,

        [string]$InstallRoot = '',

        [AllowNull()]
        [object[]]$ProcessList = $null
    )
    $normalizedTargets = @($TargetPaths | ForEach-Object { Format-NormalizedPath -Path $_ } | Where-Object { $_ })
    $installNorm = Format-NormalizedPath -Path $InstallRoot
    $installPrefix = if ([string]::IsNullOrWhiteSpace($installNorm)) { '' } else { $installNorm + '\' }
    $found = New-Object 'System.Collections.Generic.List[object]'
    if ($normalizedTargets.Count -eq 0) {
        return [pscustomobject]@{
            QuerySucceeded = $true
            ErrorMessage   = $null
            Matches        = $found.ToArray()
        }
    }
    try {
        $allProcs = if ($null -ne $ProcessList) {
            @($ProcessList)
        }
        else {
            @(Get-CimInstance -ClassName Win32_Process -ErrorAction Stop)
        }
        foreach ($p in $allProcs) {
            if ($null -eq $p) { continue }
            if ($p.PSObject.Properties['ProcessId'] -and [int]$p.ProcessId -eq $PID) {
                continue
            }
            $pName = if ($p.PSObject.Properties['Name']) { [string]$p.Name } else { '' }
            $exe = if ($p.PSObject.Properties['ExecutablePath']) { [string]$p.ExecutablePath } else { '' }
            $cmd = if ($p.PSObject.Properties['CommandLine']) { [string]$p.CommandLine } else { '' }
            $exeNorm = Format-NormalizedPath -Path $exe

            $isOwnedLauncherExe = (
                -not [string]::IsNullOrWhiteSpace($installNorm) -and
                -not [string]::IsNullOrWhiteSpace($exeNorm) -and (
                    [string]::Equals($exeNorm, $installNorm, [System.StringComparison]::OrdinalIgnoreCase) -or
                    $exeNorm.StartsWith($installPrefix, [System.StringComparison]::OrdinalIgnoreCase)
                )
            )
            $isClaudeOrRouter = ($pName -ieq 'Claude.exe' -or $pName -ieq 'claude-desktop.exe' -or $pName -ieq 'claude-router.exe' -or $pName -ieq 'claude-picker.exe' -or $pName -ieq 'claude-tray.exe')
            if (-not $isClaudeOrRouter -and -not $isOwnedLauncherExe) {
                continue
            }

            foreach ($target in $normalizedTargets) {
                $targetPrefix = $target + '\'
                $hitExe = (
                    -not [string]::IsNullOrWhiteSpace($exeNorm) -and (
                        [string]::Equals($exeNorm, $target, [System.StringComparison]::OrdinalIgnoreCase) -or
                        $exeNorm.StartsWith($targetPrefix, [System.StringComparison]::OrdinalIgnoreCase)
                    )
                )
                $hitCmd = (Test-PathBoundaryMatch -Text $cmd -TargetPath $target)
                if ($hitExe -or $hitCmd) {
                    $found.Add([pscustomobject]@{
                        ProcessId = $p.ProcessId
                        Name      = $pName
                        MatchedOn = $target
                    }) | Out-Null
                    break
                }
            }
        }
        return [pscustomobject]@{
            QuerySucceeded = $true
            ErrorMessage   = $null
            Matches        = $found.ToArray()
        }
    }
    catch {
        Write-Warning ("Could not inspect running processes via CIM: {0}" -f $_.Exception.Message)
        return [pscustomobject]@{
            QuerySucceeded = $false
            ErrorMessage   = $_.Exception.Message
            Matches        = $found.ToArray()
        }
    }
}

function Remove-ClaudeFixShortcut {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)]
        [string]$RootPath,

        [string[]]$SearchDirs = @()
    )
    $removed = New-Object 'System.Collections.Generic.List[string]'
    $dirsToScan = @()
    $startMenuFolder = $null

    if ($SearchDirs.Count -gt 0) {
        $dirsToScan = @($SearchDirs)
    }
    else {
        $programs = [System.Environment]::GetFolderPath('Programs')
        $desktop = [System.Environment]::GetFolderPath('Desktop')
        if (-not [string]::IsNullOrWhiteSpace($programs)) {
            $startMenuFolder = Join-Path $programs 'Claude Fix'
            $dirsToScan += $startMenuFolder
            $dirsToScan += $programs
        }
        if (-not [string]::IsNullOrWhiteSpace($desktop)) {
            $dirsToScan += $desktop
        }
    }

    $rootNorm = Format-NormalizedPath -Path $RootPath
    $rootPrefix = $rootNorm + '\'
    $shell = New-Object -ComObject WScript.Shell
    try {
        $seen = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
        foreach ($dir in $dirsToScan) {
            if ([string]::IsNullOrWhiteSpace($dir) -or -not (Test-Path -LiteralPath $dir)) {
                continue
            }
            $dirLeaf = Split-Path -Path $dir -Leaf
            $recurse = ($dirLeaf -ieq 'Claude Fix')
            $links = @(Get-ChildItem -LiteralPath $dir -Filter '*.lnk' -File -Recurse:$recurse -ErrorAction SilentlyContinue)
            foreach ($lnk in $links) {
                if (-not $seen.Add($lnk.FullName)) {
                    continue
                }
                $shortcut = $null
                $targetPath = ''
                try {
                    $shortcut = $shell.CreateShortcut($lnk.FullName)
                    $targetPath = Format-NormalizedPath -Path ([string]$shortcut.TargetPath)
                }
                catch {
                    Write-Warning ("Could not read shortcut '{0}': {1}" -f $lnk.FullName, $_.Exception.Message)
                }
                finally {
                    if ($null -ne $shortcut) {
                        [System.Runtime.InteropServices.Marshal]::FinalReleaseComObject($shortcut) | Out-Null
                    }
                }
                $matchesRoot = ($targetPath -ieq $rootNorm -or $targetPath.StartsWith($rootPrefix, [System.StringComparison]::OrdinalIgnoreCase))
                if ($matchesRoot) {
                    if ($PSCmdlet.ShouldProcess($lnk.FullName, 'Remove claude-fix shortcut')) {
                        Remove-Item -LiteralPath $lnk.FullName -Force
                        $removed.Add($lnk.FullName) | Out-Null
                    }
                }
            }
        }
    }
    finally {
        [System.Runtime.InteropServices.Marshal]::FinalReleaseComObject($shell) | Out-Null
    }

    $folderCandidates = New-Object 'System.Collections.Generic.List[string]'
    if (-not [string]::IsNullOrWhiteSpace($startMenuFolder)) {
        $folderCandidates.Add($startMenuFolder) | Out-Null
    }
    foreach ($dir in $dirsToScan) {
        if (-not [string]::IsNullOrWhiteSpace($dir) -and (Split-Path -Path $dir -Leaf) -ieq 'Claude Fix') {
            $folderCandidates.Add($dir) | Out-Null
        }
    }
    foreach ($folder in $folderCandidates) {
        if (Test-Path -LiteralPath $folder) {
            $remaining = @(Get-ChildItem -LiteralPath $folder -Force -ErrorAction SilentlyContinue)
            if ($remaining.Count -eq 0) {
                if ($PSCmdlet.ShouldProcess($folder, 'Remove empty Claude Fix Start Menu folder')) {
                    Remove-Item -LiteralPath $folder -Force
                    $removed.Add($folder) | Out-Null
                }
            }
        }
    }

    return $removed.ToArray()
}

function Send-EnvironmentSettingChange {
    try {
        if (-not ('ClaudeFix.NativeEnvironment' -as [type])) {
            Add-Type -Namespace 'ClaudeFix' -Name 'NativeEnvironment' -MemberDefinition @'
[System.Runtime.InteropServices.DllImport("user32.dll", SetLastError = true, CharSet = System.Runtime.InteropServices.CharSet.Auto)]
public static extern System.IntPtr SendMessageTimeout(
    System.IntPtr hWnd,
    uint Msg,
    System.UIntPtr wParam,
    string lParam,
    uint fuFlags,
    uint uTimeout,
    out System.UIntPtr lpdwResult);
'@ -ErrorAction Stop
        }
        $result = [System.UIntPtr]::Zero
        $null = [ClaudeFix.NativeEnvironment]::SendMessageTimeout(
            [System.IntPtr]0xffff,
            0x001A,
            [System.UIntPtr]::Zero,
            'Environment',
            0x0002,
            1000,
            [ref]$result
        )
    }
    catch {
        Write-Verbose ("WM_SETTINGCHANGE broadcast skipped: {0}" -f $_.Exception.Message)
    }
}

function Remove-ClaudeFixUserPath {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)]
        [string]$BinDir,

        [string]$EnvironmentSubKeyPath = 'Environment'
    )
    $envKey = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey($EnvironmentSubKeyPath, $true)
    if ($null -eq $envKey) {
        return $false
    }
    try {
        $actualName = $null
        foreach ($vn in @($envKey.GetValueNames())) {
            if ($vn -ieq 'Path') {
                $actualName = $vn
                break
            }
        }
        if ($null -eq $actualName) {
            return $false
        }
        $rawCurrent = [string]$envKey.GetValue($actualName, '', [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
        $existingKind = $envKey.GetValueKind($actualName)
        $filtered = Get-FilteredPathValue -PathValue $rawCurrent -EntryToRemove $BinDir
        if (-not $filtered.Changed) {
            return $false
        }
        if (-not $PSCmdlet.ShouldProcess(("User PATH (remove '{0}')" -f $BinDir), 'Update environment variable')) {
            return $false
        }
        $writeKind = [Microsoft.Win32.RegistryValueKind]::ExpandString
        if ($existingKind -eq [Microsoft.Win32.RegistryValueKind]::String -or $existingKind -eq [Microsoft.Win32.RegistryValueKind]::ExpandString) {
            $writeKind = $existingKind
        }
        $envKey.SetValue($actualName, $filtered.Value, $writeKind)
    }
    finally {
        $envKey.Dispose()
    }
    if ($EnvironmentSubKeyPath -ieq 'Environment') {
        Send-EnvironmentSettingChange
    }
    return $true
}

function Test-IsWinGetPackagePath {
    param(
        [AllowNull()]
        [AllowEmptyString()]
        [string]$Path,

        [string]$LocalAppData = $env:LOCALAPPDATA
    )
    if ([string]::IsNullOrWhiteSpace($Path) -or [string]::IsNullOrWhiteSpace($LocalAppData)) {
        return $false
    }
    try {
        $normPath = Format-NormalizedPath -Path ([System.IO.Path]::GetFullPath($Path))
        $wingetPkgs = Format-NormalizedPath -Path ([System.IO.Path]::GetFullPath((Join-Path $LocalAppData 'Microsoft\WinGet\Packages')))
        return $normPath.StartsWith(($wingetPkgs + '\'), [System.StringComparison]::OrdinalIgnoreCase)
    }
    catch {
        Write-Verbose ("Could not inspect WinGet package path '{0}': {1}" -f $Path, $_.Exception.Message)
        return $false
    }
}

function Get-ConfiguredSandboxDistroName {
    param(
        [Parameter(Mandatory = $true)]
        [string]$ConfigPath
    )
    if (-not (Test-Path -LiteralPath $ConfigPath -PathType Leaf)) {
        return $null
    }
    try {
        $raw = Get-Content -LiteralPath $ConfigPath -Raw -Encoding UTF8 -ErrorAction Stop
        if ([string]::IsNullOrWhiteSpace($raw)) {
            return $null
        }
        $cfg = $raw | ConvertFrom-Json -ErrorAction Stop
        if ($null -eq $cfg -or -not $cfg.PSObject.Properties['sandbox'] -or $null -eq $cfg.sandbox) {
            return $null
        }
        if ($cfg.sandbox.PSObject.Properties['wslDistroName'] -and -not [string]::IsNullOrWhiteSpace([string]$cfg.sandbox.wslDistroName)) {
            $name = ([string]$cfg.sandbox.wslDistroName).Trim()
            if ($name -cmatch '^claude-fix-[a-z0-9][a-z0-9_-]{0,50}$') {
                return $name
            }
            Write-Warning ("Ignoring invalid or non-claude-fix sandbox distro name '{0}' in config.json." -f $name)
        }
    }
    catch {
        Write-Warning ("Could not read sandbox configuration from '{0}': {1}" -f $ConfigPath, $_.Exception.Message)
    }
    return $null
}

function Remove-WslSandboxDistroSafe {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)]
        [string]$DistroName
    )
    if ($DistroName -cnotmatch '^claude-fix-[a-z0-9][a-z0-9_-]{0,50}$') {
        Write-Warning ("Refusing to unregister non-claude-fix WSL distro '{0}'." -f $DistroName)
        return $false
    }
    $wslExe = Join-Path $env:WINDIR 'System32\wsl.exe'
    if (-not (Test-Path -LiteralPath $wslExe -PathType Leaf)) {
        return $false
    }
    if (-not $PSCmdlet.ShouldProcess($DistroName, 'Terminate and unregister claude-fix WSL2 sandbox distro (-PurgeSandbox)')) {
        return $false
    }
    try {
        $psiTerm = New-Object System.Diagnostics.ProcessStartInfo
        $psiTerm.FileName = $wslExe
        $psiTerm.Arguments = ('--terminate ' + (ConvertTo-Win32CommandLineArgument -Argument $DistroName))
        $psiTerm.UseShellExecute = $false
        $psiTerm.CreateNoWindow = $true
        $psiTerm.EnvironmentVariables['WSL_UTF8'] = '1'
        $pTerm = [System.Diagnostics.Process]::Start($psiTerm)
        if ($null -ne $pTerm) { $null = $pTerm.WaitForExit(30000); $pTerm.Dispose() }

        $psiUnreg = New-Object System.Diagnostics.ProcessStartInfo
        $psiUnreg.FileName = $wslExe
        $psiUnreg.Arguments = ('--unregister ' + (ConvertTo-Win32CommandLineArgument -Argument $DistroName))
        $psiUnreg.UseShellExecute = $false
        $psiUnreg.CreateNoWindow = $true
        $psiUnreg.RedirectStandardError = $true
        $psiUnreg.RedirectStandardOutput = $true
        $psiUnreg.EnvironmentVariables['WSL_UTF8'] = '1'
        $pUnreg = [System.Diagnostics.Process]::Start($psiUnreg)
        if ($null -ne $pUnreg) {
            $null = $pUnreg.WaitForExit(60000)
            $ok = ($pUnreg.ExitCode -eq 0)
            $pUnreg.Dispose()
            return $ok
        }
    }
    catch {
        Write-Warning ("Could not unregister WSL2 sandbox distro '{0}': {1}" -f $DistroName, $_.Exception.Message)
    }
    return $false
}

function Invoke-ClaudeFixUninstall {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [switch]$PurgeData,

        [switch]$PurgeSandbox,

        [switch]$RemoveSpike,

        [switch]$OpenDefaultApps,

        [switch]$ForceRestore,

        [switch]$Force,

        [Parameter(Mandatory = $true)]
        [string]$InstallRoot,

        [Parameter(Mandatory = $true)]
        [string]$ProfilesRoot,

        [Parameter(Mandatory = $true)]
        [string]$SpikeRoot,

        [Parameter(Mandatory = $true)]
        [string]$RegistrySoftwareRoot,

        [string[]]$ShortcutSearchDirs = @(),

        [switch]$SkipUserPath,

        [switch]$SkipRegistry,

        [switch]$SkipShortcuts
    )
    Write-Host '=== claude-fix-windows Uninstaller ===' -ForegroundColor Cyan

    # Read config.json and registry-backup.json BEFORE removing InstallRoot.
    $configPath = Join-Path $InstallRoot 'config.json'
    $backupPath = Join-Path $InstallRoot 'registry-backup.json'
    $customProfileDirs = @(Get-ConfiguredProfilePath -ConfigPath $configPath)
    $configuredSandboxDistro = Get-ConfiguredSandboxDistroName -ConfigPath $configPath
    $registryBackup = Get-RegistryBackup -BackupPath $backupPath

    # 1. Registry unregister & restore
    if (-not $SkipRegistry) {
        $regResult = Unregister-ClaudeFixProtocol `
            -SoftwareRoot $RegistrySoftwareRoot `
            -Backup $registryBackup `
            -InstallRoot $InstallRoot `
            -LaunchDefaultApps:$OpenDefaultApps `
            -Force:$ForceRestore
        foreach ($act in @($regResult.Actions)) {
            Write-Host ('[registry] ' + $act)
        }
    }
    else {
        Write-Host '[registry] Skipped (-SkipRegistry).'
    }

    # 2. Shortcuts
    if (-not $SkipShortcuts) {
        $removedShortcuts = @(Remove-ClaudeFixShortcut -RootPath $InstallRoot -SearchDirs $ShortcutSearchDirs)
        if ($removedShortcuts.Count -gt 0) {
            Write-Host ("[shortcuts] Removed {0} shortcut/folder item(s)." -f $removedShortcuts.Count)
        }
        else {
            Write-Host '[shortcuts] No claude-fix shortcuts found.'
        }
    }
    else {
        Write-Host '[shortcuts] Skipped (-SkipShortcuts).'
    }

    # 3. User PATH
    if (-not $SkipUserPath) {
        $binDir = Join-Path $InstallRoot 'bin'
        if (Remove-ClaudeFixUserPath -BinDir $binDir) {
            Write-Host ("[path] Removed '{0}' from User PATH." -f $binDir)
        }
        else {
            Write-Host '[path] No User PATH entry found.'
        }
    }
    else {
        Write-Host '[path] Skipped (-SkipUserPath).'
    }

    # 3b. Stop claude-tray.exe and remove autostart entry (if present)
    $trayExe = Join-Path $InstallRoot 'claude-tray.exe'
    $normTrayExe = Format-NormalizedPath -Path $trayExe
    $runningTrays = @(Get-Process -Name 'claude-tray' -ErrorAction SilentlyContinue | Where-Object {
            try {
                [string]::Equals((Format-NormalizedPath -Path ([string]$_.Path)), $normTrayExe, [System.StringComparison]::OrdinalIgnoreCase)
            }
            catch {
                $false
            }
        })
    if ($runningTrays.Count -gt 0 -and $PSCmdlet.ShouldProcess($trayExe, 'Stop running claude-tray.exe')) {
        if (Test-Path -LiteralPath $trayExe -PathType Leaf) {
            try {
                $stopArgs = '--install-root {0} --stop' -f (ConvertTo-Win32CommandLineArgument -Argument $InstallRoot -AlwaysQuote)
                $stopProc = Start-Process -FilePath $trayExe -ArgumentList $stopArgs -PassThru -WindowStyle Hidden
                if ($null -ne $stopProc) { $null = $stopProc.WaitForExit(3000) }
            }
            catch {
                Write-Verbose ("Tray graceful stop failed: {0}" -f $_.Exception.Message)
            }
        }
        Start-Sleep -Milliseconds 300
        foreach ($tp in $runningTrays) {
            try {
                if (-not $tp.HasExited) {
                    Stop-Process -Id $tp.Id -Force -ErrorAction SilentlyContinue
                }
            }
            catch {
                Write-Verbose ("Could not stop claude-tray PID {0}: {1}" -f $tp.Id, $_.Exception.Message)
            }
        }
        Write-Host '[tray] Stopped running claude-tray.exe.'
    }

    if (-not $SkipRegistry) {
        $runKeyPath = Join-Path $RegistrySoftwareRoot 'Microsoft\Windows\CurrentVersion\Run'
        if (Test-Path -LiteralPath $runKeyPath) {
            $runProp = Get-ItemProperty -LiteralPath $runKeyPath -Name 'ClaudeFixTray' -ErrorAction SilentlyContinue
            if ($null -ne $runProp -and $runProp.PSObject.Properties['ClaudeFixTray']) {
                $runVal = [string]$runProp.ClaudeFixTray
                if (Test-PathBoundaryMatch -Text $runVal -TargetPath $InstallRoot) {
                    if ($PSCmdlet.ShouldProcess($runKeyPath, 'Remove ClaudeFixTray autostart value')) {
                        Remove-ItemProperty -LiteralPath $runKeyPath -Name 'ClaudeFixTray' -ErrorAction SilentlyContinue
                        Write-Host '[tray] Removed ClaudeFixTray Windows startup entry.'
                    }
                }
            }
        }
    }

    # 3c. WSL2 Sandbox distro cleanup (opt-in via -PurgeSandbox; preserved by default)
    $sandboxDir = Join-Path $InstallRoot 'sandbox'
    $preserveSandboxDir = (-not $PurgeSandbox) -and (Test-Path -LiteralPath $sandboxDir)
    if ($PurgeSandbox -and -not [string]::IsNullOrWhiteSpace($configuredSandboxDistro)) {
        if (Remove-WslSandboxDistroSafe -DistroName $configuredSandboxDistro) {
            Write-Host ("[sandbox] Unregistered WSL2 sandbox distro '{0}'." -f $configuredSandboxDistro)
        }
    }
    elseif (-not $PurgeSandbox -and (-not [string]::IsNullOrWhiteSpace($configuredSandboxDistro) -or $preserveSandboxDir)) {
        $label = if (-not [string]::IsNullOrWhiteSpace($configuredSandboxDistro)) { $configuredSandboxDistro } else { $sandboxDir }
        Write-Host ("[sandbox] Preserved WSL2 sandbox '{0}' (pass -PurgeSandbox to unregister and delete)." -f $label)
    }

    # 4. InstallRoot
    if (Test-Path -LiteralPath $InstallRoot) {
        $installProcCheck = Get-RunningClaudeProcessMatch -TargetPaths @($InstallRoot) -InstallRoot $InstallRoot
        if (-not $installProcCheck.QuerySucceeded -and -not $Force) {
            Write-Warning ("Skipping removal of '{0}' — could not verify running processes ({1}). Re-run with -Force to override." -f $InstallRoot, $installProcCheck.ErrorMessage)
        }
        elseif (@($installProcCheck.Matches).Count -gt 0) {
            Write-Warning ("Skipping removal of '{0}' — {1} running process(es) still reference it. Close them and re-run uninstall.ps1." -f $InstallRoot, @($installProcCheck.Matches).Count)
        }
        elseif ($preserveSandboxDir) {
            foreach ($childItem in @(Get-ChildItem -LiteralPath $InstallRoot -Force -ErrorAction SilentlyContinue)) {
                if ([string]::Equals($childItem.Name, 'sandbox', [System.StringComparison]::OrdinalIgnoreCase)) {
                    continue
                }
                if ($childItem.PSIsContainer) {
                    $null = Remove-DirectorySafely -LiteralPath $childItem.FullName -Reason 'Remove claude-fix install subdirectory (preserving sandbox)'
                }
                elseif ($PSCmdlet.ShouldProcess($childItem.FullName, 'Remove claude-fix file (preserving sandbox)')) {
                    Remove-Item -LiteralPath $childItem.FullName -Force -ErrorAction Stop
                }
            }
            Write-Host ("[install] Cleaned '{0}' while preserving '{1}'." -f $InstallRoot, $sandboxDir)
        }
        elseif (Remove-DirectorySafely -LiteralPath $InstallRoot -Reason 'Remove claude-fix installation directory') {
            Write-Host ("[install] Removed '{0}'." -f $InstallRoot)
        }
    }
    else {
        Write-Host ("[install] Not found ('{0}')." -f $InstallRoot)
    }

    # 5. Profile data
    if (-not $PurgeData) {
        Write-Host ("[data] Preserved profile data under '{0}' (pass -PurgeData to delete)." -f $ProfilesRoot)
    }
    else {
        $allDataDirs = New-Object 'System.Collections.Generic.List[string]'
        $seenDirs = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
        foreach ($candidate in (@($ProfilesRoot) + @($customProfileDirs))) {
            $norm = Format-NormalizedPath -Path $candidate
            if (-not [string]::IsNullOrWhiteSpace($norm) -and $seenDirs.Add($norm)) {
                $allDataDirs.Add($norm) | Out-Null
            }
        }
        foreach ($dataDir in $allDataDirs) {
            if (-not (Test-Path -LiteralPath $dataDir)) {
                continue
            }
            $dataProcCheck = Get-RunningClaudeProcessMatch -TargetPaths @($dataDir) -InstallRoot $InstallRoot
            if (-not $dataProcCheck.QuerySucceeded -and -not $Force) {
                Write-Warning ("Skipping removal of '{0}' — could not verify running processes ({1}). Re-run with -Force to override." -f $dataDir, $dataProcCheck.ErrorMessage)
                continue
            }
            if (@($dataProcCheck.Matches).Count -gt 0) {
                Write-Warning ("Skipping removal of '{0}' — {1} running process(es) still use this profile directory." -f $dataDir, @($dataProcCheck.Matches).Count)
                continue
            }
            if (Remove-DirectorySafely -LiteralPath $dataDir -Reason 'Delete profile data directory (-PurgeData)') {
                Write-Host ("[data] Removed '{0}'." -f $dataDir)
            }
        }
    }

    # 6. Optional spike directory cleanup
    if ($RemoveSpike) {
        if (Test-Path -LiteralPath $SpikeRoot) {
            $spikeProcCheck = Get-RunningClaudeProcessMatch -TargetPaths @($SpikeRoot) -InstallRoot $InstallRoot
            if (-not $spikeProcCheck.QuerySucceeded -and -not $Force) {
                Write-Warning ("Skipping removal of '{0}' — could not verify running processes ({1}). Re-run with -Force to override." -f $SpikeRoot, $spikeProcCheck.ErrorMessage)
            }
            elseif (@($spikeProcCheck.Matches).Count -gt 0) {
                Write-Warning ("Skipping removal of '{0}' — {1} running process(es) still use it." -f $SpikeRoot, @($spikeProcCheck.Matches).Count)
            }
            elseif (Remove-DirectorySafely -LiteralPath $SpikeRoot -Reason 'Remove Phase 0 spike directory (-RemoveSpike)') {
                Write-Host ("[spike] Removed '{0}'." -f $SpikeRoot)
            }
        }
        else {
            Write-Host ("[spike] Not found ('{0}')." -f $SpikeRoot)
        }
    }

    Write-Host 'Uninstall complete.' -ForegroundColor Green
    if (-not [string]::IsNullOrWhiteSpace($PSScriptRoot) -and (Test-IsWinGetPackagePath -Path $PSScriptRoot)) {
        Write-Host '[winget] Detected WinGet installation. Run "winget uninstall shaztechio.ClaudeFix" to finish removing the WinGet package.' -ForegroundColor Yellow
    }
}

if ($MyInvocation.InvocationName -ne '.') {
    Invoke-ClaudeFixUninstall `
        -PurgeData:$PurgeData `
        -PurgeSandbox:$PurgeSandbox `
        -RemoveSpike:$RemoveSpike `
        -OpenDefaultApps:$OpenDefaultApps `
        -ForceRestore:$ForceRestore `
        -Force:$Force `
        -InstallRoot $InstallRoot `
        -ProfilesRoot $ProfilesRoot `
        -SpikeRoot $SpikeRoot `
        -RegistrySoftwareRoot $RegistrySoftwareRoot `
        -ShortcutSearchDirs $ShortcutSearchDirs `
        -SkipUserPath:$SkipUserPath `
        -SkipRegistry:$SkipRegistry `
        -SkipShortcuts:$SkipShortcuts
}
