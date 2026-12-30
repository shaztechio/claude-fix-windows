# Copyright (c) 2026 Shazron Abdullah (shaztechio)
# SPDX-License-Identifier: MIT

<#
.SYNOPSIS
    Per-user claude:// OAuth router registration, Default Apps ProgID setup,
    and verbatim registry backup/restore (registry-backup.json) for claude-fix-windows.
#>

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

foreach ($siblingModule in @('Config', 'Compiler', 'Doctor')) {
    if (-not (Get-Module -Name $siblingModule)) {
        Import-Module (Join-Path $PSScriptRoot ($siblingModule + '.psm1')) -Global
    }
}

function ConvertTo-RegistrySubKeyPath {
    param(
        [Parameter(Mandatory = $true)]
        [string]$PsRegistryPath
    )
    if ($PsRegistryPath -match '^HKCU:\\(.+)$') {
        return $Matches[1].TrimEnd('\')
    }
    throw ("RegistrySoftwareRoot must start with 'HKCU:\'. Got: '{0}'" -f $PsRegistryPath)
}

function Test-SafeRegistryRelativePath {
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

function Test-AllowedBackupKeyPath {
    param(
        [AllowNull()]
        [AllowEmptyString()]
        [string]$RelativePath
    )
    if (-not (Test-SafeRegistryRelativePath -RelativePath $RelativePath)) {
        return $false
    }
    $norm = $RelativePath.Replace('/', '\').TrimEnd('\')
    return ($norm -match '^(Classes\\claude|Classes\\ClaudeFix\.Router|ClaudeFix)($|\\)')
}

function Test-AllowedBackupValueEntry {
    param(
        [AllowNull()]
        [AllowEmptyString()]
        [string]$RelativePath,

        [AllowNull()]
        [AllowEmptyString()]
        [string]$Name = ''
    )
    if (Test-AllowedBackupKeyPath -RelativePath $RelativePath) {
        return $true
    }
    if (-not (Test-SafeRegistryRelativePath -RelativePath $RelativePath)) {
        return $false
    }
    $norm = $RelativePath.Replace('/', '\').TrimEnd('\')
    return ($norm -ieq 'RegisteredApplications' -and $Name -ieq 'ClaudeFix')
}

function ConvertTo-SerializedRegistryValue {
    param(
        [Parameter(Mandatory = $true)]
        [Microsoft.Win32.RegistryKey]$Key,

        [AllowEmptyString()]
        [string]$ValueName = ''
    )
    $kind = $Key.GetValueKind($ValueName)
    $rawVal = $Key.GetValue($ValueName, $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)

    $serializedVal = switch ($kind) {
        ([Microsoft.Win32.RegistryValueKind]::Binary) {
            if ($null -eq $rawVal) { '' } else { [System.Convert]::ToBase64String([byte[]]$rawVal) }
        }
        ([Microsoft.Win32.RegistryValueKind]::MultiString) {
            if ($null -eq $rawVal) { @() } else { @([string[]]$rawVal) }
        }
        default {
            $rawVal
        }
    }

    return [ordered]@{
        name  = $ValueName
        kind  = $kind.ToString()
        value = $serializedVal
    }
}

function ConvertTo-ValidatedKind {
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

function ConvertTo-ClrRegistryValue {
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

function Write-RegistryBackupFileAtomic {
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

function Get-RegistryKeySnapshotRecursive {
    param(
        [Parameter(Mandatory = $true)]
        [string]$SoftwareSubKey,

        [Parameter(Mandatory = $true)]
        [string]$RelativePath
    )
    $snapshots = New-Object 'System.Collections.Generic.List[object]'
    $fullSubKey = '{0}\{1}' -f $SoftwareSubKey, $RelativePath
    $key = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey($fullSubKey, $false)

    if ($null -eq $key) {
        $snapshots.Add([ordered]@{
            relativePath = $RelativePath
            existed      = $false
            values       = @()
        }) | Out-Null
        return @($snapshots.ToArray())
    }

    try {
        $valList = New-Object 'System.Collections.Generic.List[object]'
        foreach ($vName in @($key.GetValueNames())) {
            $valList.Add((ConvertTo-SerializedRegistryValue -Key $key -ValueName $vName)) | Out-Null
        }
        $snapshots.Add([ordered]@{
            relativePath = $RelativePath
            existed      = $true
            values       = @($valList.ToArray())
        }) | Out-Null

        foreach ($subName in @($key.GetSubKeyNames())) {
            $childRel = '{0}\{1}' -f $RelativePath, $subName
            foreach ($childSnap in @(Get-RegistryKeySnapshotRecursive -SoftwareSubKey $SoftwareSubKey -RelativePath $childRel)) {
                $snapshots.Add($childSnap) | Out-Null
            }
        }
    }
    finally {
        $key.Dispose()
    }

    return @($snapshots.ToArray())
}

function Backup-ClaudeFixRegistry {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [string]$BackupPath = (Get-ClaudeFixPath).RegistryBackupPath,

        [string]$RegistrySoftwareRoot = 'HKCU:\Software',

        [switch]$Force
    )
    $fullBackupPath = [System.IO.Path]::GetFullPath($BackupPath)
    if ((Test-Path -LiteralPath $fullBackupPath -PathType Leaf) -and -not $Force) {
        return [pscustomobject]@{
            BackupPath     = $fullBackupPath
            Created        = $false
            AlreadyExisted = $true
        }
    }

    $softwareSubKey = ConvertTo-RegistrySubKeyPath -PsRegistryPath $RegistrySoftwareRoot
    $keySnapshots = New-Object 'System.Collections.Generic.List[object]'
    $seenRelPaths = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)

    $claudeSnaps = @(Get-RegistryKeySnapshotRecursive -SoftwareSubKey $softwareSubKey -RelativePath 'Classes\claude')
    foreach ($snap in $claudeSnaps) {
        $keySnapshots.Add($snap) | Out-Null
        $seenRelPaths.Add([string]$snap.relativePath) | Out-Null
    }

    # If Classes\claude existed, ensure any subkey claude-fix will create is also tracked as existed=false if absent
    if ($claudeSnaps.Count -gt 0 -and [bool]$claudeSnaps[0].existed) {
        foreach ($neededRel in @('Classes\claude\shell', 'Classes\claude\shell\open', 'Classes\claude\shell\open\command')) {
            if (-not $seenRelPaths.Contains($neededRel)) {
                $keySnapshots.Add([ordered]@{
                    relativePath = $neededRel
                    existed      = $false
                    values       = @()
                }) | Out-Null
                $seenRelPaths.Add($neededRel) | Out-Null
            }
        }
    }

    $valueSnapshots = New-Object 'System.Collections.Generic.List[object]'
    $regAppSubKey = '{0}\RegisteredApplications' -f $softwareSubKey
    $regAppKey = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey($regAppSubKey, $false)
    $regAppExisted = $false
    $regAppKind = $null
    $regAppValue = $null
    if ($null -ne $regAppKey) {
        try {
            $names = @($regAppKey.GetValueNames())
            if ($names -contains 'ClaudeFix') {
                $ser = ConvertTo-SerializedRegistryValue -Key $regAppKey -ValueName 'ClaudeFix'
                $regAppExisted = $true
                $regAppKind = $ser.kind
                $regAppValue = $ser.value
            }
        }
        finally {
            $regAppKey.Dispose()
        }
    }

    $valueSnapshots.Add([ordered]@{
        relativePath = 'RegisteredApplications'
        name         = 'ClaudeFix'
        existed      = $regAppExisted
        kind         = $regAppKind
        value        = $regAppValue
    }) | Out-Null

    $payload = [ordered]@{
        schemaVersion = 1
        capturedAt    = (Get-Date).ToUniversalTime().ToString('o')
        keys          = @($keySnapshots.ToArray())
        values        = @($valueSnapshots.ToArray())
    }

    if (-not $PSCmdlet.ShouldProcess($fullBackupPath, 'Snapshot pre-existing claude:// registry keys and values')) {
        return [pscustomobject]@{
            BackupPath     = $fullBackupPath
            Created        = $false
            AlreadyExisted = $false
        }
    }

    $json = ConvertTo-Json -InputObject $payload -Depth 10
    Write-RegistryBackupFileAtomic -Path $fullBackupPath -Content ($json + "`r`n")

    return [pscustomobject]@{
        BackupPath     = $fullBackupPath
        Created        = $true
        AlreadyExisted = $false
    }
}

function Set-RegistryKeyStringValue {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)]
        [string]$SubKeyPath,

        [AllowEmptyString()]
        [string]$Name = '',

        [AllowEmptyString()]
        [string]$Value = ''
    )
    $disp = if ([string]::IsNullOrEmpty($Name)) { '(Default)' } else { $Name }
    if (-not $PSCmdlet.ShouldProcess(('HKCU:\{0} [{1}]' -f $SubKeyPath, $disp), 'Set registry string value')) {
        return
    }
    $key = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey($SubKeyPath)
    try {
        $key.SetValue($Name, $Value, [Microsoft.Win32.RegistryValueKind]::String)
    }
    finally {
        $key.Dispose()
    }
}

function Remove-RegistrySubKeyTreeIfPresent {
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
    if (-not $PSCmdlet.ShouldProcess(('HKCU:\' + $SubKeyPath), $Reason)) {
        return $false
    }
    [Microsoft.Win32.Registry]::CurrentUser.DeleteSubKeyTree($SubKeyPath, $false)
    return $true
}

function Remove-RegistryValueIfPresent {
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
        if (@($key.GetValueNames()) -notcontains $Name) {
            return $false
        }
        $disp = if ([string]::IsNullOrEmpty($Name)) { '(Default)' } else { $Name }
        if (-not $PSCmdlet.ShouldProcess(('HKCU:\{0} [{1}]' -f $SubKeyPath, $disp), $Reason)) {
            return $false
        }
        $key.DeleteValue($Name, $false)
        return $true
    }
    finally {
        $key.Dispose()
    }
}

function Restore-ClaudeFixRegistry {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [string]$BackupPath = (Get-ClaudeFixPath).RegistryBackupPath,

        [string]$RegistrySoftwareRoot = 'HKCU:\Software',

        [string]$RouterExePath = (Get-ClaudeFixPath).RouterExePath,

        [switch]$ForceRestore
    )
    $softwareSubKey = ConvertTo-RegistrySubKeyPath -PsRegistryPath $RegistrySoftwareRoot
    $protoBefore = Get-ClaudeProtocolStatus -RegistrySoftwareRoot $RegistrySoftwareRoot -RouterExePath $RouterExePath
    $claudeCmdExists = -not [string]::IsNullOrWhiteSpace([string]$protoBefore.ClassesClaudeCommand)
    $claudeCmdOwnedByRouter = [bool]$protoBefore.HkcuFallbackPointsToRouter

    $removedOwnKeys = 0
    foreach ($ownRel in @('Classes\ClaudeFix.Router', 'ClaudeFix')) {
        if (Remove-RegistrySubKeyTreeIfPresent -SubKeyPath ($softwareSubKey + '\' + $ownRel) -Reason 'Remove claude-fix registry key') {
            $removedOwnKeys++
        }
    }

    $restoredCount = 0
    $skippedCount = 0
    $hadBackup = Test-Path -LiteralPath $BackupPath -PathType Leaf
    $hasRegAppBackupEntry = $false

    if ($hadBackup) {
        $raw = Get-Content -LiteralPath $BackupPath -Raw -Encoding UTF8 -ErrorAction Stop
        $backup = if ([string]::IsNullOrWhiteSpace($raw)) { $null } else { $raw | ConvertFrom-Json -ErrorAction Stop }

        if ($null -ne $backup) {
            $skipClaudeProto = ($claudeCmdExists -and -not $claudeCmdOwnedByRouter -and -not $ForceRestore)
            if ($skipClaudeProto) {
                Write-Warning 'HKCU\Software\Classes\claude\shell\open\command points to another application (not claude-router.exe). Skipping restore of Classes\claude* (pass --force-restore to override).'
            }

            $backupKeys = @()
            if ($backup.PSObject.Properties['keys'] -and $null -ne $backup.keys) {
                $backupKeys = @($backup.keys)
            }
            $existingKeys = @($backupKeys | Where-Object { $null -ne $_ -and $_.PSObject.Properties['existed'] -and [bool]$_.existed } |
                Sort-Object -Property { ([string]$_.relativePath).Length })
            $missingKeys = @($backupKeys | Where-Object { $null -ne $_ -and (-not $_.PSObject.Properties['existed'] -or -not [bool]$_.existed) } |
                Sort-Object -Property { ([string]$_.relativePath).Length } -Descending)

            foreach ($entry in $existingKeys) {
                $rel = if ($entry.PSObject.Properties['relativePath']) { [string]$entry.relativePath } else { '' }
                if (-not (Test-AllowedBackupKeyPath -RelativePath $rel)) {
                    Write-Warning ("Skipping disallowed registry backup key path: '{0}'" -f $rel)
                    $skippedCount++
                    continue
                }
                $normRel = $rel.Replace('/', '\').TrimEnd('\')
                if ($skipClaudeProto -and ($normRel -match '^Classes\\claude($|\\)')) {
                    $skippedCount++
                    continue
                }
                $fullSubKey = '{0}\{1}' -f $softwareSubKey, $normRel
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

                if ($PSCmdlet.ShouldProcess(('HKCU:\' + $fullSubKey), 'Restore registry key from backup')) {
                    $key = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey($fullSubKey)
                    try {
                        foreach ($cn in @($key.GetValueNames())) {
                            if (-not $backedUpNames.Contains($cn)) {
                                $key.DeleteValue($cn, $false)
                            }
                        }
                        foreach ($bv in $backedUpValues) {
                            if ($null -eq $bv) { continue }
                            $vName = if ($bv.PSObject.Properties['name'] -and $null -ne $bv.name) { [string]$bv.name } else { '' }
                            $vKindText = if ($bv.PSObject.Properties['kind'] -and $null -ne $bv.kind) { [string]$bv.kind } else { 'String' }
                            $vVal = if ($bv.PSObject.Properties['value']) { $bv.value } else { '' }
                            $vk = ConvertTo-ValidatedKind -KindText $vKindText
                            if ($null -eq $vk) {
                                Write-Warning ("Skipping unsupported registry value kind '{0}' for '{1}'." -f $vKindText, $fullSubKey)
                                $skippedCount++
                                continue
                            }
                            try {
                                $clr = ConvertTo-ClrRegistryValue -Kind $vk -Value $vVal
                                $key.SetValue($vName, $clr, $vk)
                            }
                            catch {
                                Write-Warning ("Skipping malformed registry value '{0}' [{1}]: {2}" -f $fullSubKey, $vName, $_.Exception.Message)
                                $skippedCount++
                            }
                        }
                    }
                    finally {
                        $key.Dispose()
                    }
                    $restoredCount++
                }
            }

            foreach ($entry in $missingKeys) {
                $rel = if ($entry.PSObject.Properties['relativePath']) { [string]$entry.relativePath } else { '' }
                if (-not (Test-AllowedBackupKeyPath -RelativePath $rel)) {
                    Write-Warning ("Skipping disallowed registry backup key path: '{0}'" -f $rel)
                    $skippedCount++
                    continue
                }
                $normRel = $rel.Replace('/', '\').TrimEnd('\')
                if ($skipClaudeProto -and ($normRel -match '^Classes\\claude($|\\)')) {
                    $skippedCount++
                    continue
                }
                if (Remove-RegistrySubKeyTreeIfPresent -SubKeyPath ($softwareSubKey + '\' + $normRel) -Reason 'Remove registry key added by claude-fix') {
                    $restoredCount++
                }
            }

            $backupValues = @()
            if ($backup.PSObject.Properties['values'] -and $null -ne $backup.values) {
                $backupValues = @($backup.values)
            }
            foreach ($entry in $backupValues) {
                if ($null -eq $entry) { continue }
                $rel = if ($entry.PSObject.Properties['relativePath']) { [string]$entry.relativePath } else { '' }
                $vName = if ($entry.PSObject.Properties['name'] -and $null -ne $entry.name) { [string]$entry.name } else { '' }
                if (-not (Test-AllowedBackupValueEntry -RelativePath $rel -Name $vName)) {
                    Write-Warning ("Skipping disallowed registry backup value entry: '{0}' [{1}]" -f $rel, $vName)
                    $skippedCount++
                    continue
                }
                $normRel = $rel.Replace('/', '\').TrimEnd('\')
                if ($skipClaudeProto -and ($normRel -match '^Classes\\claude($|\\)')) {
                    $skippedCount++
                    continue
                }
                if ($normRel -ieq 'RegisteredApplications' -and $vName -ieq 'ClaudeFix') {
                    $hasRegAppBackupEntry = $true
                }
                $fullSubKey = '{0}\{1}' -f $softwareSubKey, $normRel
                $existed = ($entry.PSObject.Properties['existed'] -and [bool]$entry.existed)
                if ($existed) {
                    $vKindText = if ($entry.PSObject.Properties['kind'] -and $null -ne $entry.kind) { [string]$entry.kind } else { 'String' }
                    $vVal = if ($entry.PSObject.Properties['value']) { $entry.value } else { '' }
                    $vk = ConvertTo-ValidatedKind -KindText $vKindText
                    if ($null -eq $vk) {
                        Write-Warning ("Skipping unsupported registry value kind '{0}' for '{1}' [{2}]." -f $vKindText, $fullSubKey, $vName)
                        $skippedCount++
                        continue
                    }
                    if ($PSCmdlet.ShouldProcess(('HKCU:\{0} [{1}]' -f $fullSubKey, $vName), 'Restore registry value from backup')) {
                        try {
                            $clr = ConvertTo-ClrRegistryValue -Kind $vk -Value $vVal
                            $k = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey($fullSubKey)
                            try { $k.SetValue($vName, $clr, $vk) } finally { $k.Dispose() }
                            $restoredCount++
                        }
                        catch {
                            Write-Warning ("Skipping malformed registry value '{0}' [{1}]: {2}" -f $fullSubKey, $vName, $_.Exception.Message)
                            $skippedCount++
                        }
                    }
                }
                else {
                    if (Remove-RegistryValueIfPresent -SubKeyPath $fullSubKey -Name $vName -Reason 'Remove registry value added by claude-fix') {
                        $restoredCount++
                    }
                }
            }
        }
    }
    else {
        # No backup file: only remove Classes\claude if it points to claude-router.exe
        if ($claudeCmdOwnedByRouter) {
            if (Remove-RegistrySubKeyTreeIfPresent -SubKeyPath ($softwareSubKey + '\Classes\claude') -Reason 'Remove claude-router.exe fallback handler') {
                $restoredCount++
            }
        }
    }

    if (-not $hasRegAppBackupEntry) {
        $null = Remove-RegistryValueIfPresent -SubKeyPath ($softwareSubKey + '\RegisteredApplications') -Name 'ClaudeFix' -Reason 'Remove RegisteredApplications\ClaudeFix'
    }

    return [pscustomobject]@{
        HadBackup      = $hadBackup
        RemovedOwnKeys = $removedOwnKeys
        RestoredCount  = $restoredCount
        SkippedCount   = $skippedCount
    }
}

function Invoke-BuildOAuthRouter {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [string]$OutputPath = (Get-ClaudeFixPath).RouterExePath,

        [string]$CSharpSourceRoot = (Join-Path (Split-Path -Path $PSScriptRoot -Parent) 'CSharp')
    )
    $sharedDir = Join-Path $CSharpSourceRoot 'Shared'
    $sharedUiDir = Join-Path $CSharpSourceRoot 'SharedUi'
    $routerDir = Join-Path $CSharpSourceRoot 'Router'
    $sharedSources = @(Get-ChildItem -LiteralPath $sharedDir -Filter '*.cs' -File | Sort-Object Name | Select-Object -ExpandProperty FullName)
    $sharedUiSources = @(Get-ChildItem -LiteralPath $sharedUiDir -Filter '*.cs' -File | Sort-Object Name | Select-Object -ExpandProperty FullName)
    $routerSources = @(Get-ChildItem -LiteralPath $routerDir -Filter '*.cs' -File | Sort-Object Name | Select-Object -ExpandProperty FullName)
    $sources = @($sharedSources) + @($sharedUiSources) + @($routerSources)

    if (-not $PSCmdlet.ShouldProcess($OutputPath, 'Compile claude-router.exe WinExe')) {
        return [pscustomobject]@{
            Success    = $false
            OutputPath = $OutputPath
        }
    }

    return (Invoke-CscCompile `
            -SourceFiles $sources `
            -OutputPath $OutputPath `
            -Target 'winexe' `
            -References @('System.Runtime.Serialization.dll', 'System.Xml.dll', 'System.Windows.Forms.dll', 'System.Drawing.dll') `
            -Optimize)
}

function Enable-ClaudeFixOAuthRouter {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [string]$InstallRoot = (Join-Path $env:USERPROFILE '.claude-fix'),

        [string]$ProfilesRoot = (Join-Path $env:APPDATA 'Claude-Profiles'),

        [string]$RegistrySoftwareRoot = 'HKCU:\Software',

        [string]$CSharpSourceRoot = (Join-Path (Split-Path -Path $PSScriptRoot -Parent) 'CSharp'),

        [switch]$SkipCompile,

        [switch]$OpenDefaultApps
    )
    $paths = Get-ClaudeFixPath -InstallRoot $InstallRoot -ProfilesRoot $ProfilesRoot
    $softwareSubKey = ConvertTo-RegistrySubKeyPath -PsRegistryPath $RegistrySoftwareRoot
    $routerExe = $paths.RouterExePath

    $compileResult = $null
    if (-not $SkipCompile) {
        $compileResult = Invoke-BuildOAuthRouter -OutputPath $routerExe -CSharpSourceRoot $CSharpSourceRoot
    }

    $backupResult = Backup-ClaudeFixRegistry -BackupPath $paths.RegistryBackupPath -RegistrySoftwareRoot $RegistrySoftwareRoot
    $commandString = '"{0}" -- "%1"' -f $routerExe

    if ($PSCmdlet.ShouldProcess(('HKCU:\' + $softwareSubKey), 'Register ClaudeFix.Router ProgID, Default Apps Capabilities, and HKCU claude:// fallback')) {
        # 1. Named ProgID: Classes\ClaudeFix.Router
        $progIdRoot = $softwareSubKey + '\Classes\ClaudeFix.Router'
        Set-RegistryKeyStringValue -SubKeyPath $progIdRoot -Name '' -Value 'URL:Claude Fix Router'
        Set-RegistryKeyStringValue -SubKeyPath $progIdRoot -Name 'URL Protocol' -Value ''
        Set-RegistryKeyStringValue -SubKeyPath ($progIdRoot + '\DefaultIcon') -Name '' -Value ($routerExe + ',0')
        Set-RegistryKeyStringValue -SubKeyPath ($progIdRoot + '\shell\open\command') -Name '' -Value $commandString

        # 2. Windows Default Apps Capabilities + RegisteredApplications
        $capSubKey = $softwareSubKey + '\ClaudeFix\Capabilities'
        Set-RegistryKeyStringValue -SubKeyPath $capSubKey -Name 'ApplicationName' -Value 'Claude Fix Router'
        Set-RegistryKeyStringValue -SubKeyPath $capSubKey -Name 'ApplicationDescription' -Value 'Routes claude:// OAuth and connector links to the active Claude Desktop profile.'
        Set-RegistryKeyStringValue -SubKeyPath ($capSubKey + '\URLAssociations') -Name 'claude' -Value 'ClaudeFix.Router'
        Set-RegistryKeyStringValue -SubKeyPath ($softwareSubKey + '\RegisteredApplications') -Name 'ClaudeFix' -Value $capSubKey

        # 3. Direct HKCU\Software\Classes\claude fallback (effective when UserChoice is not set)
        $claudeClassRoot = $softwareSubKey + '\Classes\claude'
        Set-RegistryKeyStringValue -SubKeyPath $claudeClassRoot -Name '' -Value 'URL:Claude Protocol'
        Set-RegistryKeyStringValue -SubKeyPath $claudeClassRoot -Name 'URL Protocol' -Value ''
        Set-RegistryKeyStringValue -SubKeyPath ($claudeClassRoot + '\shell\open\command') -Name '' -Value $commandString
    }

    $protoStatus = Get-ClaudeProtocolStatus -RegistrySoftwareRoot $RegistrySoftwareRoot -RouterExePath $routerExe
    $needsDefaultApps = [bool]$protoStatus.UserChoiceLockedToOther

    if ($OpenDefaultApps -and $PSCmdlet.ShouldProcess('ms-settings:defaultapps', 'Open Windows Default Apps settings')) {
        Start-Process 'ms-settings:defaultapps'
    }

    return [pscustomobject]@{
        Enabled                   = $true
        RouterExePath             = $routerExe
        CompileResult             = $compileResult
        BackupResult              = $backupResult
        ProtocolStatus            = $protoStatus
        NeedsDefaultAppsSelection = $needsDefaultApps
    }
}

function Disable-ClaudeFixOAuthRouter {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [string]$InstallRoot = (Join-Path $env:USERPROFILE '.claude-fix'),

        [string]$ProfilesRoot = (Join-Path $env:APPDATA 'Claude-Profiles'),

        [string]$RegistrySoftwareRoot = 'HKCU:\Software',

        [switch]$ForceRestore,

        [switch]$KeepBinary,

        [switch]$OpenDefaultApps
    )
    $paths = Get-ClaudeFixPath -InstallRoot $InstallRoot -ProfilesRoot $ProfilesRoot
    $restoreResult = Restore-ClaudeFixRegistry `
        -BackupPath $paths.RegistryBackupPath `
        -RegistrySoftwareRoot $RegistrySoftwareRoot `
        -RouterExePath $paths.RouterExePath `
        -ForceRestore:$ForceRestore

    if ($restoreResult.HadBackup -and $restoreResult.SkippedCount -eq 0 -and (Test-Path -LiteralPath $paths.RegistryBackupPath -PathType Leaf)) {
        if ($PSCmdlet.ShouldProcess($paths.RegistryBackupPath, 'Remove consumed registry-backup.json after clean restore')) {
            Remove-Item -LiteralPath $paths.RegistryBackupPath -Force
        }
    }

    $removedBinary = $false
    if (-not $KeepBinary -and (Test-Path -LiteralPath $paths.RouterExePath -PathType Leaf)) {
        if ($PSCmdlet.ShouldProcess($paths.RouterExePath, 'Remove claude-router.exe')) {
            Remove-Item -LiteralPath $paths.RouterExePath -Force
            $removedBinary = $true
        }
    }

    $protoStatus = Get-ClaudeProtocolStatus -RegistrySoftwareRoot $RegistrySoftwareRoot -RouterExePath $paths.RouterExePath
    $stillSelectedInUserChoice = [bool]$protoStatus.UserChoiceOwnedByRouter

    if ($OpenDefaultApps -and $stillSelectedInUserChoice -and $PSCmdlet.ShouldProcess('ms-settings:defaultapps', 'Open Windows Default Apps settings')) {
        Start-Process 'ms-settings:defaultapps'
    }

    return [pscustomobject]@{
        Disabled                  = $true
        RestoreResult             = $restoreResult
        RemovedBinary             = $removedBinary
        ProtocolStatus            = $protoStatus
        StillSelectedInUserChoice = $stillSelectedInUserChoice
    }
}

Export-ModuleMember -Function @(
    'Backup-ClaudeFixRegistry',
    'Restore-ClaudeFixRegistry',
    'Invoke-BuildOAuthRouter',
    'Enable-ClaudeFixOAuthRouter',
    'Disable-ClaudeFixOAuthRouter'
)
