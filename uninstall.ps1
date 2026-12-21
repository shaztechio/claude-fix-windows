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

.PARAMETER RemoveSpike
    Also delete the Phase 0 spike directory (-SpikeRoot) if present.

.PARAMETER OpenDefaultApps
    If Windows UserChoice / UserChoiceLatest still points to ClaudeFix.Router,
    launch ms-settings:defaultapps so you can re-select Claude Desktop.

.PARAMETER ForceRestore
    Restore backed-up Classes\claude entries even if another application
    overwrote Classes\claude\shell\open\command after claude-fix was installed.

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

    [switch]$RemoveSpike,

    [switch]$OpenDefaultApps,

    [switch]$ForceRestore,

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

function Format-NormalizedPath {
    param(
        [AllowEmptyString()]
        [string]$Path
    )
    if ([string]::IsNullOrWhiteSpace($Path)) {
        return ''
    }
    $trimmed = $Path.Trim()
    if ($trimmed -match '^[A-Za-z]:\\$') {
        return $trimmed
    }
    return $trimmed.TrimEnd('\', '/')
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
    $targetNorm = Format-NormalizedPath -Path $EntryToRemove
    $segments = $PathValue -split ';'
    $kept = New-Object 'System.Collections.Generic.List[string]'
    $changed = $false
    foreach ($seg in $segments) {
        if ([string]::IsNullOrWhiteSpace($seg)) {
            continue
        }
        $segNorm = Format-NormalizedPath -Path $seg
        if ([string]::Equals($segNorm, $targetNorm, [System.StringComparison]::OrdinalIgnoreCase)) {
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
                            $dirs.Add($val) | Out-Null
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

function Test-IsClaudeProtocolSubPath {
    param(
        [Parameter(Mandatory = $true)]
        [string]$RelativePath
    )
    $normalized = $RelativePath.Replace('/', '\').TrimEnd('\')
    return ($normalized -match '^Classes\\claude($|\\)')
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
            return [int]$Value
        }
        ([Microsoft.Win32.RegistryValueKind]::QWord) {
            return [long]$Value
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
            return [byte[]]@($Value | ForEach-Object { [byte]$_ })
        }
        default {
            if ($null -eq $Value) { return '' }
            return [string]$Value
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

        [string]$Kind = 'String',

        [AllowNull()]
        [object]$Value = ''
    )
    $displayName = if ([string]::IsNullOrEmpty($Name)) { '(Default)' } else { $Name }
    if (-not $PSCmdlet.ShouldProcess(("HKCU:\{0} [{1}]" -f $SubKeyPath, $displayName), ("Restore registry value ({0})" -f $Kind))) {
        return $false
    }
    $valueKind = [Microsoft.Win32.RegistryValueKind]::String
    if (-not [string]::IsNullOrWhiteSpace($Kind)) {
        $valueKind = [Microsoft.Win32.RegistryValueKind]([System.Enum]::Parse([Microsoft.Win32.RegistryValueKind], $Kind, $true))
    }
    $clrValue = ConvertTo-RegistryClrValue -Kind $valueKind -Value $Value
    $key = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey($SubKeyPath)
    try {
        $key.SetValue($Name, $clrValue, $valueKind)
    }
    finally {
        $key.Dispose()
    }
    return $true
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
        $rel = [string]$entry.relativePath
        if (-not (Test-SafeRelativeRegistryPath -RelativePath $rel)) {
            Write-Warning ("Skipping unsafe registry backup key path: '{0}'" -f $rel)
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
                $vName = if ($bv.PSObject.Properties['name'] -and $null -ne $bv.name) { [string]$bv.name } else { '' }
                $vKind = if ($bv.PSObject.Properties['kind'] -and $null -ne $bv.kind) { [string]$bv.kind } else { 'String' }
                $vVal = if ($bv.PSObject.Properties['value']) { $bv.value } else { '' }
                $null = Set-HkcuRegistryValue -SubKeyPath $fullSubKey -Name $vName -Kind $vKind -Value $vVal -Confirm:$false
            }
            $restoredCount++
        }
    }

    foreach ($entry in $missingKeys) {
        $rel = [string]$entry.relativePath
        if (-not (Test-SafeRelativeRegistryPath -RelativePath $rel)) {
            Write-Warning ("Skipping unsafe registry backup key path: '{0}'" -f $rel)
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
        $rel = [string]$entry.relativePath
        if (-not (Test-SafeRelativeRegistryPath -RelativePath $rel)) {
            Write-Warning ("Skipping unsafe registry backup value path: '{0}'" -f $rel)
            $skippedCount++
            continue
        }
        $normRel = $rel.Replace('/', '\').TrimEnd('\')
        if ($skipClaudeProtocol -and (Test-IsClaudeProtocolSubPath -RelativePath $normRel)) {
            $skippedCount++
            continue
        }
        $fullSubKey = '{0}\{1}' -f $SoftwareSubKey, $normRel
        $vName = if ($entry.PSObject.Properties['name'] -and $null -ne $entry.name) { [string]$entry.name } else { '' }
        $existed = ($entry.PSObject.Properties['existed'] -and [bool]$entry.existed)
        if ($existed) {
            $vKind = if ($entry.PSObject.Properties['kind'] -and $null -ne $entry.kind) { [string]$entry.kind } else { 'String' }
            $vVal = if ($entry.PSObject.Properties['value']) { $entry.value } else { '' }
            if (Set-HkcuRegistryValue -SubKeyPath $fullSubKey -Name $vName -Kind $vKind -Value $vVal) {
                $restoredCount++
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

function Unregister-ClaudeFixProtocol {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)]
        [string]$SoftwareRoot,

        [AllowNull()]
        [object]$Backup = $null,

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
                if (([string]$cmdVal) -like '*claude-router.exe*') {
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
                if ($null -ne $bv -and ([string]$bv.relativePath).Replace('/', '\') -ieq 'RegisteredApplications' -and [string]$bv.name -ieq 'ClaudeFix') {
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

function Get-RunningClaudeProcessMatch {
    param(
        [Parameter(Mandatory = $true)]
        [string[]]$TargetPaths
    )
    $normalizedTargets = @($TargetPaths | ForEach-Object { Format-NormalizedPath -Path $_ } | Where-Object { $_ })
    $found = New-Object 'System.Collections.Generic.List[object]'
    if ($normalizedTargets.Count -eq 0) {
        return $found.ToArray()
    }
    try {
        $procs = @(Get-CimInstance -ClassName Win32_Process -ErrorAction Stop | Where-Object {
                $_.Name -eq 'Claude.exe' -or $_.Name -eq 'claude-router.exe'
            })
        foreach ($p in $procs) {
            $exe = [string]$p.ExecutablePath
            $cmd = [string]$p.CommandLine
            foreach ($target in $normalizedTargets) {
                $hitExe = (-not [string]::IsNullOrEmpty($exe) -and $exe.IndexOf($target, [System.StringComparison]::OrdinalIgnoreCase) -ge 0)
                $hitCmd = (-not [string]::IsNullOrEmpty($cmd) -and $cmd.IndexOf($target, [System.StringComparison]::OrdinalIgnoreCase) -ge 0)
                if ($hitExe -or $hitCmd) {
                    $found.Add([pscustomobject]@{
                        ProcessId = $p.ProcessId
                        Name      = $p.Name
                        MatchedOn = $target
                    }) | Out-Null
                    break
                }
            }
        }
    }
    catch {
        Write-Warning ("Could not inspect running processes via CIM: {0}" -f $_.Exception.Message)
    }
    return $found.ToArray()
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

function Remove-ClaudeFixUserPath {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)]
        [string]$BinDir
    )
    $current = [System.Environment]::GetEnvironmentVariable('Path', 'User')
    $filtered = Get-FilteredPathValue -PathValue $current -EntryToRemove $BinDir
    if (-not $filtered.Changed) {
        return $false
    }
    if (-not $PSCmdlet.ShouldProcess(("User PATH (remove '{0}')" -f $BinDir), 'Update environment variable')) {
        return $false
    }
    [System.Environment]::SetEnvironmentVariable('Path', $filtered.Value, 'User')
    return $true
}

function Invoke-ClaudeFixUninstall {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [switch]$PurgeData,

        [switch]$RemoveSpike,

        [switch]$OpenDefaultApps,

        [switch]$ForceRestore,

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
    $registryBackup = Get-RegistryBackup -BackupPath $backupPath

    # 1. Registry unregister & restore
    if (-not $SkipRegistry) {
        $regResult = Unregister-ClaudeFixProtocol `
            -SoftwareRoot $RegistrySoftwareRoot `
            -Backup $registryBackup `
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

    # 4. InstallRoot
    if (Test-Path -LiteralPath $InstallRoot) {
        $installProcs = @(Get-RunningClaudeProcessMatch -TargetPaths @($InstallRoot))
        if ($installProcs.Count -gt 0) {
            Write-Warning ("Skipping removal of '{0}' — {1} running process(es) still reference it. Close them and re-run uninstall.ps1." -f $InstallRoot, $installProcs.Count)
        }
        elseif ($PSCmdlet.ShouldProcess($InstallRoot, 'Remove claude-fix installation directory')) {
            Remove-Item -LiteralPath $InstallRoot -Recurse -Force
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
            $dataProcs = @(Get-RunningClaudeProcessMatch -TargetPaths @($dataDir))
            if ($dataProcs.Count -gt 0) {
                Write-Warning ("Skipping removal of '{0}' — {1} running process(es) still use this profile directory." -f $dataDir, $dataProcs.Count)
                continue
            }
            if ($PSCmdlet.ShouldProcess($dataDir, 'Delete profile data directory (-PurgeData)')) {
                Remove-Item -LiteralPath $dataDir -Recurse -Force
                Write-Host ("[data] Removed '{0}'." -f $dataDir)
            }
        }
    }

    # 6. Optional spike directory cleanup
    if ($RemoveSpike) {
        if (Test-Path -LiteralPath $SpikeRoot) {
            $spikeProcs = @(Get-RunningClaudeProcessMatch -TargetPaths @($SpikeRoot))
            if ($spikeProcs.Count -gt 0) {
                Write-Warning ("Skipping removal of '{0}' — {1} running process(es) still use it." -f $SpikeRoot, $spikeProcs.Count)
            }
            elseif ($PSCmdlet.ShouldProcess($SpikeRoot, 'Remove Phase 0 spike directory (-RemoveSpike)')) {
                Remove-Item -LiteralPath $SpikeRoot -Recurse -Force
                Write-Host ("[spike] Removed '{0}'." -f $SpikeRoot)
            }
        }
        else {
            Write-Host ("[spike] Not found ('{0}')." -f $SpikeRoot)
        }
    }

    Write-Host 'Uninstall complete.' -ForegroundColor Green
}

if ($MyInvocation.InvocationName -ne '.') {
    Invoke-ClaudeFixUninstall `
        -PurgeData:$PurgeData `
        -RemoveSpike:$RemoveSpike `
        -OpenDefaultApps:$OpenDefaultApps `
        -ForceRestore:$ForceRestore `
        -InstallRoot $InstallRoot `
        -ProfilesRoot $ProfilesRoot `
        -SpikeRoot $SpikeRoot `
        -RegistrySoftwareRoot $RegistrySoftwareRoot `
        -ShortcutSearchDirs $ShortcutSearchDirs `
        -SkipUserPath:$SkipUserPath `
        -SkipRegistry:$SkipRegistry `
        -SkipShortcuts:$SkipShortcuts
}
