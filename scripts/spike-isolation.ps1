# Copyright (c) 2026 Shazron Abdullah (shaztechio)
# SPDX-License-Identifier: MIT

<#
.SYNOPSIS
    Phase 0 diagnostic spike for claude-fix-windows multi-profile isolation on Windows 10/11.

.DESCRIPTION
    Safely inspects Claude Desktop installation type (MSIX Alias, MSIX package, Legacy),
    csc.exe availability, claude:// registry ownership (including UserChoice / UserChoiceLatest),
    default data paths, and running processes. Optionally launches two throwaway isolated
    profiles inside -SpikeRoot to verify --user-data-dir, LOCALAPPDATA isolation, Electron
    lockfile behavior, and second-instance forwarding without touching your real profile.

.PARAMETER Mode
    Inspect (read-only), LaunchTest (runs two throwaway profiles in -SpikeRoot), or Cleanup.

.PARAMETER Target
    Which Claude.exe target to launch during LaunchTest: Auto, Alias, MsixDirect, or Legacy.

.PARAMETER IsolateLocalAppData
    When running LaunchTest, override LOCALAPPDATA per throwaway profile on the child process.

.PARAMETER TestSecondInstance
    When running LaunchTest, launch a third process for ProfileA with a claude:// test URI
    and measure whether it exits quickly (handing off via Electron second-instance).

.PARAMETER SpikeRoot
    Temporary directory for throwaway profiles and the generated report.md.

.PARAMETER WaitSeconds
    Seconds to wait after launching each throwaway profile.

.PARAMETER Force
    When running Cleanup, delete -SpikeRoot even if CIM/WMI running-process enumeration fails.
#>
[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [ValidateSet('Inspect', 'LaunchTest', 'Cleanup')]
    [string]$Mode = 'Inspect',

    [ValidateSet('Auto', 'Alias', 'MsixDirect', 'Legacy')]
    [string]$Target = 'Auto',

    [switch]$IsolateLocalAppData,

    [switch]$TestSecondInstance,

    [string]$SpikeRoot = (Join-Path $env:TEMP 'claude-fix-spike'),

    [int]$WaitSeconds = 8,

    [switch]$Force
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$script:ReportLines = New-Object 'System.Collections.Generic.List[string]'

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

function Format-RedactedReportLine {
    param(
        [AllowNull()]
        [AllowEmptyString()]
        [string]$Line = '',

        [AllowNull()]
        [AllowEmptyString()]
        [string]$UserProfile = $env:USERPROFILE,

        [AllowNull()]
        [AllowEmptyString()]
        [string]$UserName = $env:USERNAME
    )
    if ([string]::IsNullOrEmpty($Line)) {
        return ''
    }
    $redacted = $Line
    if (-not [string]::IsNullOrWhiteSpace($UserProfile)) {
        $normProfile = $UserProfile.TrimEnd('\', '/')
        if (-not [string]::IsNullOrWhiteSpace($normProfile)) {
            $escapedProfile = [regex]::Escape($normProfile)
            $redacted = [regex]::Replace($redacted, '(?i)' + $escapedProfile, '%USERPROFILE%')
            $slashProfile = [regex]::Escape($normProfile.Replace('\', '/'))
            $redacted = [regex]::Replace($redacted, '(?i)' + $slashProfile, '%USERPROFILE%')
        }
    }
    if (-not [string]::IsNullOrWhiteSpace($UserName) -and $UserName.Length -ge 2) {
        $escapedUser = [regex]::Escape($UserName)
        $redacted = [regex]::Replace($redacted, '(?i)(?<=[\\/]Users[\\/])' + $escapedUser + '(?=$|[\\/''"\s`])', '<redacted-user>')
    }
    return $redacted
}

function Add-ReportLine {
    param(
        [AllowEmptyString()]
        [string]$Line = ''
    )
    $redactedLine = Format-RedactedReportLine -Line $Line
    $script:ReportLines.Add($redactedLine) | Out-Null
    Write-Host $Line
}

function Write-SpikeReport {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path
    )
    $parent = Split-Path -Path $Path -Parent
    if (-not (Test-Path -LiteralPath $parent)) {
        New-Item -ItemType Directory -Path $parent -Force | Out-Null
    }
    $script:ReportLines | Set-Content -LiteralPath $Path -Encoding UTF8
    Write-Host ''
    Write-Host ("Report saved to: {0}" -f $Path) -ForegroundColor Green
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

function Test-SafeDeletionPath {
    param(
        [AllowNull()]
        [AllowEmptyString()]
        [string]$Path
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

function Get-RegistryValueSafe {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path,

        [Parameter(Mandatory = $true)]
        [string]$Name
    )
    try {
        if (-not (Test-Path -LiteralPath $Path)) {
            return [pscustomobject]@{
                Exists = $false
                Value  = $null
                Error  = $null
            }
        }
        $key = Get-Item -LiteralPath $Path -ErrorAction Stop
        $valueNames = $key.GetValueNames()
        if ($Name -eq '(Default)') {
            $val = $key.GetValue('')
            return [pscustomobject]@{
                Exists = ($null -ne $val)
                Value  = $val
                Error  = $null
            }
        }
        if ($valueNames -contains $Name) {
            return [pscustomobject]@{
                Exists = $true
                Value  = $key.GetValue($Name)
                Error  = $null
            }
        }
        return [pscustomobject]@{
            Exists = $false
            Value  = $null
            Error  = $null
        }
    }
    catch {
        return [pscustomobject]@{
            Exists = $false
            Value  = $null
            Error  = $_.Exception.Message
        }
    }
}

function Get-ClaudeAliasDiscovery {
    param(
        [string]$WindowsAppsDir = (Join-Path $env:LOCALAPPDATA 'Microsoft\WindowsApps'),

        [string[]]$CandidateNames = @('claude-desktop.exe', 'Claude.exe')
    )
    $checked = New-Object 'System.Collections.Generic.List[object]'
    $selected = $null

    foreach ($name in $CandidateNames) {
        $aliasPath = Join-Path $WindowsAppsDir $name
        $entry = [pscustomobject]@{
            Name       = $name
            Exists     = $false
            Path       = $aliasPath
            Attributes = $null
            LinkType   = $null
            Error      = $null
        }
        try {
            if (Test-Path -LiteralPath $aliasPath) {
                $item = Get-Item -LiteralPath $aliasPath -Force -ErrorAction Stop
                $entry.Exists = $true
                $entry.Attributes = $item.Attributes.ToString()
                if ($item.PSObject.Properties['LinkType']) {
                    $entry.LinkType = $item.LinkType
                }
            }
        }
        catch {
            $entry.Error = $_.Exception.Message
        }
        $checked.Add($entry) | Out-Null
        if ($null -eq $selected -and $entry.Exists) {
            $selected = $entry
        }
    }

    if ($null -eq $selected) {
        $selected = if ($checked.Count -gt 0) {
            $checked[0]
        }
        else {
            [pscustomobject]@{
                Name       = 'claude-desktop.exe'
                Exists     = $false
                Path       = (Join-Path $WindowsAppsDir 'claude-desktop.exe')
                Attributes = $null
                LinkType   = $null
                Error      = $null
            }
        }
    }

    return [pscustomobject]@{
        Selected = $selected
        Checked  = $checked.ToArray()
    }
}

function Get-MsixManifestInfo {
    param(
        [Parameter(Mandatory = $true)]
        [string]$InstallLocation
    )
    $manifestPath = Join-Path $InstallLocation 'AppxManifest.xml'
    $aliases = New-Object 'System.Collections.Generic.List[string]'
    $protocolParams = $null
    $manifestError = $null

    if (-not (Test-Path -LiteralPath $manifestPath)) {
        return [pscustomobject]@{
            ManifestPath   = $manifestPath
            Exists         = $false
            DesktopAliases = @()
            ProtocolParams = $null
            Error          = $null
        }
    }

    try {
        $rawXml = Get-Content -LiteralPath $manifestPath -Raw -Encoding UTF8 -ErrorAction Stop
        $xmlSettings = New-Object System.Xml.XmlReaderSettings
        $xmlSettings.DtdProcessing = [System.Xml.DtdProcessing]::Prohibit
        $xmlSettings.XmlResolver = $null
        $xml = New-Object System.Xml.XmlDocument
        $xml.XmlResolver = $null
        $sr = New-Object System.IO.StringReader($rawXml)
        try {
            $xr = [System.Xml.XmlReader]::Create($sr, $xmlSettings)
            try {
                $xml.Load($xr)
            }
            finally {
                $xr.Dispose()
            }
        }
        finally {
            $sr.Dispose()
        }
        $ns = New-Object System.Xml.XmlNamespaceManager($xml.NameTable)
        $ns.AddNamespace('uap3', 'http://schemas.microsoft.com/appx/manifest/uap/windows10/3')
        $ns.AddNamespace('uap5', 'http://schemas.microsoft.com/appx/manifest/uap/windows10/5')

        $aliasNodes = $xml.SelectNodes('//uap5:Extension[@Category="windows.appExecutionAlias"]//uap5:ExecutionAlias', $ns)
        if ($null -ne $aliasNodes) {
            foreach ($node in $aliasNodes) {
                $extNode = $node.ParentNode.ParentNode
                $execAttr = if ($null -ne $extNode) { $extNode.GetAttribute('Executable') } else { '' }
                $aliasVal = $node.GetAttribute('Alias')
                if (-not [string]::IsNullOrWhiteSpace($aliasVal) -and $execAttr -ieq 'app\Claude.exe') {
                    $aliases.Add($aliasVal) | Out-Null
                }
            }
        }

        $protoNode = $xml.SelectSingleNode('//uap3:Protocol[@Name="claude"]', $ns)
        if ($null -ne $protoNode) {
            $protocolParams = $protoNode.GetAttribute('Parameters')
        }
    }
    catch {
        $manifestError = $_.Exception.Message
    }

    return [pscustomobject]@{
        ManifestPath   = $manifestPath
        Exists         = $true
        DesktopAliases = $aliases.ToArray()
        ProtocolParams = $protocolParams
        Error          = $manifestError
    }
}

function Get-ClaudeDiscoveryInfo {
    param(
        [string]$WindowsAppsDir = (Join-Path $env:LOCALAPPDATA 'Microsoft\WindowsApps')
    )
    $msixList = New-Object 'System.Collections.Generic.List[object]'
    $manifestAliasNames = New-Object 'System.Collections.Generic.List[string]'
    try {
        $pkgs = @(Get-AppxPackage -Name '*Claude*' -ErrorAction Stop | Sort-Object -Property @{
                Expression = {
                    try { [version]$_.Version } catch { [version]'0.0.0.0' }
                }
            } -Descending)
        foreach ($pkg in $pkgs) {
            $exePath = Join-Path $pkg.InstallLocation 'app\Claude.exe'
            $exeExists = $false
            $exeReadable = $false
            $exeError = $null
            try {
                $exeExists = Test-Path -LiteralPath $exePath -ErrorAction Stop
                if ($exeExists) {
                    $null = Get-Item -LiteralPath $exePath -ErrorAction Stop
                    $exeReadable = $true
                }
            }
            catch {
                $exeError = $_.Exception.Message
            }
            $manifestInfo = Get-MsixManifestInfo -InstallLocation $pkg.InstallLocation
            foreach ($ma in $manifestInfo.DesktopAliases) {
                if ($manifestAliasNames -notcontains $ma) {
                    $manifestAliasNames.Add($ma) | Out-Null
                }
            }
            $msixList.Add([pscustomobject]@{
                Name              = $pkg.Name
                Version           = $pkg.Version
                PackageFamilyName = $pkg.PackageFamilyName
                InstallLocation   = $pkg.InstallLocation
                ExePath           = $exePath
                ExeExists         = $exeExists
                ExeReadable       = $exeReadable
                ExeError          = $exeError
                DesktopAliases    = $manifestInfo.DesktopAliases
                ProtocolParams    = $manifestInfo.ProtocolParams
                ManifestError     = $manifestInfo.Error
            }) | Out-Null
        }
    }
    catch {
        $msixList.Add([pscustomobject]@{
            Error = $_.Exception.Message
        }) | Out-Null
    }

    $aliasCandidates = New-Object 'System.Collections.Generic.List[string]'
    foreach ($name in @($manifestAliasNames) + @('claude-desktop.exe', 'Claude.exe')) {
        if (-not [string]::IsNullOrWhiteSpace($name) -and ($aliasCandidates -notcontains $name)) {
            $aliasCandidates.Add($name) | Out-Null
        }
    }
    $aliasDiscovery = Get-ClaudeAliasDiscovery -WindowsAppsDir $WindowsAppsDir -CandidateNames $aliasCandidates.ToArray()
    $aliasInfo = $aliasDiscovery.Selected

    $legacyList = New-Object 'System.Collections.Generic.List[object]'
    $legacyRoot = Join-Path $env:LOCALAPPDATA 'AnthropicClaude'
    if (Test-Path -LiteralPath $legacyRoot) {
        try {
            $appDirs = @(Get-ChildItem -LiteralPath $legacyRoot -Directory -Filter 'app-*' -ErrorAction Stop | Sort-Object -Property @{
                    Expression = {
                        $verText = $_.Name -replace '^app-', ''
                        try { [version]$verText } catch { [version]'0.0.0.0' }
                    }
                } -Descending)
            foreach ($dir in $appDirs) {
                $exePath = Join-Path $dir.FullName 'Claude.exe'
                if (Test-Path -LiteralPath $exePath) {
                    $legacyList.Add([pscustomobject]@{
                        Folder  = $dir.Name
                        ExePath = $exePath
                    }) | Out-Null
                }
            }
        }
        catch {
            $legacyList.Add([pscustomobject]@{
                Error = $_.Exception.Message
            }) | Out-Null
        }
    }

    return [pscustomobject]@{
        Alias   = $aliasInfo
        Aliases = $aliasDiscovery.Checked
        Msix    = $msixList.ToArray()
        Legacy  = $legacyList.ToArray()
    }
}

function Resolve-SpikeTarget {
    param(
        [Parameter(Mandatory = $true)]
        [string]$RequestedTarget,

        [Parameter(Mandatory = $true)]
        [object]$Discovery
    )
    $aliasCandidate = $null
    if ($Discovery.Alias.Exists) {
        $aliasCandidate = [pscustomobject]@{
            Kind = 'Alias'
            Path = $Discovery.Alias.Path
        }
    }

    $msixCandidate = $null
    foreach ($pkg in $Discovery.Msix) {
        if ($pkg.PSObject.Properties['ExePath'] -and $pkg.ExeExists) {
            $msixCandidate = [pscustomobject]@{
                Kind = 'MsixDirect'
                Path = $pkg.ExePath
            }
            break
        }
    }

    $legacyCandidate = $null
    foreach ($leg in $Discovery.Legacy) {
        if ($leg.PSObject.Properties['ExePath']) {
            $legacyCandidate = [pscustomobject]@{
                Kind = 'Legacy'
                Path = $leg.ExePath
            }
            break
        }
    }

    switch ($RequestedTarget) {
        'Alias' { return $aliasCandidate }
        'MsixDirect' { return $msixCandidate }
        'Legacy' { return $legacyCandidate }
        default {
            if ($null -ne $aliasCandidate) { return $aliasCandidate }
            if ($null -ne $msixCandidate) { return $msixCandidate }
            if ($null -ne $legacyCandidate) { return $legacyCandidate }
            return $null
        }
    }
}

function Test-IsClaudeDesktopExecutablePath {
    param(
        [AllowNull()]
        [AllowEmptyString()]
        [string]$ExecutablePath
    )
    if ([string]::IsNullOrWhiteSpace($ExecutablePath)) {
        return $true
    }
    $norm = Format-NormalizedPath -Path $ExecutablePath
    if ($norm -match '(?i)[\\/]claude-code[\\/]') {
        return $false
    }
    if ($norm -match '(?i)[\\/]Anthropic\.ClaudeCode') {
        return $false
    }
    return $true
}

function Get-ClaudeProcessInfo {
    $results = New-Object 'System.Collections.Generic.List[object]'
    try {
        $procs = @(Get-CimInstance -ClassName Win32_Process -Filter "Name = 'Claude.exe' OR Name = 'claude-desktop.exe'" -ErrorAction Stop)
        foreach ($p in $procs) {
            $exePath = [string]$p.ExecutablePath
            $isDesktop = Test-IsClaudeDesktopExecutablePath -ExecutablePath $exePath
            $cmdLine = [string]$p.CommandLine
            $isChild = ($cmdLine -match '--type=')
            $userDataDir = $null
            if ($cmdLine -match '--user-data-dir=(?:"([^"]+)"|(\S+))') {
                if ($Matches[1]) {
                    $userDataDir = $Matches[1]
                }
                else {
                    $userDataDir = $Matches[2]
                }
            }
            $results.Add([pscustomobject]@{
                ProcessId       = $p.ProcessId
                ParentProcessId = $p.ParentProcessId
                ExecutablePath  = $exePath
                IsDesktop       = $isDesktop
                IsChild         = $isChild
                UserDataDir     = $userDataDir
                CommandLine     = $cmdLine
            }) | Out-Null
        }
    }
    catch {
        $results.Add([pscustomobject]@{
            Error = $_.Exception.Message
        }) | Out-Null
    }
    return $results.ToArray()
}

function Test-ExclusiveLock {
    param(
        [Parameter(Mandatory = $true)]
        [string]$FilePath
    )
    if (-not (Test-Path -LiteralPath $FilePath)) {
        return [pscustomobject]@{
            Exists = $false
            Locked = $false
            Detail = 'missing'
        }
    }
    try {
        $fs = [System.IO.File]::Open($FilePath, [System.IO.FileMode]::Open, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
        $fs.Close()
        return [pscustomobject]@{
            Exists = $true
            Locked = $false
            Detail = 'unlocked (stale or unused)'
        }
    }
    catch [System.IO.IOException] {
        return [pscustomobject]@{
            Exists = $true
            Locked = $true
            Detail = 'locked by running process'
        }
    }
    catch {
        return [pscustomobject]@{
            Exists = $true
            Locked = $false
            Detail = ('error: ' + $_.Exception.Message)
        }
    }
}

function Start-ClaudeSpikeProcess {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)]
        [string]$ExecutablePath,

        [Parameter(Mandatory = $true)]
        [string]$UserDataDir,

        [string]$LocalAppDataOverride = '',

        [string]$ExtraArgument = ''
    )
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $ExecutablePath
    $psi.UseShellExecute = $false
    $quotedUserDataDir = ConvertTo-Win32CommandLineArgument -Argument $UserDataDir -AlwaysQuote
    $argsBuilder = '--user-data-dir={0}' -f $quotedUserDataDir
    if (-not [string]::IsNullOrEmpty($ExtraArgument)) {
        $quotedExtra = ConvertTo-Win32CommandLineArgument -Argument $ExtraArgument -AlwaysQuote
        if ($ExtraArgument.StartsWith('claude://', [System.StringComparison]::OrdinalIgnoreCase)) {
            $argsBuilder = '{0} -- {1}' -f $argsBuilder, $quotedExtra
        }
        else {
            $argsBuilder = '{0} {1}' -f $argsBuilder, $quotedExtra
        }
    }
    $psi.Arguments = $argsBuilder

    if (-not $PSCmdlet.ShouldProcess($ExecutablePath, ('Launch Claude Desktop ({0})' -f $psi.Arguments))) {
        return [pscustomobject]@{
            Success   = $false
            Process   = $null
            ProcessId = $null
            Arguments = $psi.Arguments
            Error     = 'Skipped by ShouldProcess'
        }
    }

    if (-not [string]::IsNullOrEmpty($LocalAppDataOverride)) {
        if (-not (Test-Path -LiteralPath $LocalAppDataOverride)) {
            New-Item -ItemType Directory -Path $LocalAppDataOverride -Force | Out-Null
        }
        $psi.EnvironmentVariables['LOCALAPPDATA'] = $LocalAppDataOverride
    }

    try {
        $proc = [System.Diagnostics.Process]::Start($psi)
        return [pscustomobject]@{
            Success   = $true
            Process   = $proc
            ProcessId = $proc.Id
            Arguments = $psi.Arguments
            Error     = $null
        }
    }
    catch {
        $detail = $_.Exception.Message
        $win32 = $null
        if ($_.Exception -is [System.ComponentModel.Win32Exception]) {
            $win32 = $_.Exception.NativeErrorCode
            $detail = '{0} (NativeErrorCode={1})' -f $detail, $win32
        }
        elseif ($null -ne $_.Exception.InnerException -and $_.Exception.InnerException -is [System.ComponentModel.Win32Exception]) {
            $win32 = $_.Exception.InnerException.NativeErrorCode
            $detail = '{0} (NativeErrorCode={1})' -f $detail, $win32
        }
        return [pscustomobject]@{
            Success   = $false
            Process   = $null
            ProcessId = $null
            Arguments = $psi.Arguments
            Error     = $detail
        }
    }
}

function Get-DirectorySnapshot {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path
    )
    if (-not (Test-Path -LiteralPath $Path)) {
        return @()
    }
    try {
        return @(Get-ChildItem -LiteralPath $Path -Force -ErrorAction Stop | Select-Object -ExpandProperty Name | Sort-Object)
    }
    catch {
        return @()
    }
}

function Invoke-Inspect {
    param(
        [Parameter(Mandatory = $true)]
        [object]$Discovery,

        [Parameter(Mandatory = $true)]
        [string]$RunMode,

        [Parameter(Mandatory = $true)]
        [string]$RequestedTarget,

        [switch]$UseIsolatedLocalAppData,

        [switch]$RunSecondInstanceTest
    )
    Add-ReportLine '# claude-fix-windows Phase 0 Spike Report'
    Add-ReportLine ''
    Add-ReportLine '> **Privacy Note:** Local user profile paths in this saved `report.md` are automatically redacted to `%USERPROFILE%`. Review before sharing publicly.'
    Add-ReportLine ''
    Add-ReportLine ('- **Generated:** {0}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss zzz'))
    Add-ReportLine ('- **Mode:** `{0}` | **Target:** `{1}` | **IsolateLocalAppData:** `{2}` | **TestSecondInstance:** `{3}`' -f $RunMode, $RequestedTarget, [bool]$UseIsolatedLocalAppData, [bool]$RunSecondInstanceTest)
    Add-ReportLine ''

    Add-ReportLine '## 1. System & Toolchain'
    $osCaption = [System.Environment]::OSVersion.VersionString
    try {
        $osInfo = Get-CimInstance -ClassName Win32_OperatingSystem -ErrorAction Stop
        $osCaption = '{0} {1} (Build {2})' -f $osInfo.Caption, $osInfo.Version, $osInfo.BuildNumber
    }
    catch {
        Add-ReportLine ('- **Win32_OperatingSystem note:** {0}' -f $_.Exception.Message)
    }
    Add-ReportLine ('- **OS:** {0}' -f $osCaption)
    Add-ReportLine ('- **PowerShell:** {0} ({1})' -f $PSVersionTable.PSVersion.ToString(), $PSVersionTable.PSEdition)

    $cscPath = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
    if (Test-Path -LiteralPath $cscPath) {
        $cscVer = (Get-Item -LiteralPath $cscPath).VersionInfo.FileVersion
        Add-ReportLine ('- **csc.exe:** Found (`{0}`, FileVersion `{1}`)' -f $cscPath, $cscVer)
    }
    else {
        Add-ReportLine ('- **csc.exe:** NOT FOUND at `{0}`' -f $cscPath)
    }
    Add-ReportLine ''

    Add-ReportLine '## 2. Claude Desktop Discovery'
    if ($Discovery.Alias.Exists) {
        Add-ReportLine ('- **App Execution Alias:** Found at `{0}` (Attributes: `{1}`, LinkType: `{2}`)' -f $Discovery.Alias.Path, $Discovery.Alias.Attributes, $Discovery.Alias.LinkType)
    }
    elseif ($Discovery.Alias.Error) {
        Add-ReportLine ('- **App Execution Alias:** Error checking `{0}`: {1}' -f $Discovery.Alias.Path, $Discovery.Alias.Error)
    }
    else {
        $checkedPaths = if ($Discovery.PSObject.Properties['Aliases'] -and $Discovery.Aliases.Count -gt 0) {
            ($Discovery.Aliases | ForEach-Object { '`{0}`' -f $_.Path }) -join ', '
        }
        else {
            '`{0}`' -f $Discovery.Alias.Path
        }
        Add-ReportLine ('- **App Execution Alias:** Not found (checked {0})' -f $checkedPaths)
    }

    if ($Discovery.Msix.Count -eq 0) {
        Add-ReportLine '- **MSIX Packages:** None found'
    }
    else {
        Add-ReportLine '- **MSIX Packages:**'
        foreach ($pkg in $Discovery.Msix) {
            if ($pkg.PSObject.Properties['Error']) {
                Add-ReportLine ('  - Error querying Appx packages: {0}' -f $pkg.Error)
            }
            else {
                $errSuffix = ''
                if ($pkg.ExeError) { $errSuffix = (', Error: {0}' -f $pkg.ExeError) }
                Add-ReportLine ('  - `{0}` v`{1}` (`{2}`)' -f $pkg.Name, $pkg.Version, $pkg.PackageFamilyName)
                Add-ReportLine ('    - InstallLocation: `{0}`' -f $pkg.InstallLocation)
                Add-ReportLine ('    - `app\Claude.exe`: Exists=`{0}`, Readable=`{1}`{2}' -f $pkg.ExeExists, $pkg.ExeReadable, $errSuffix)
                if ($pkg.PSObject.Properties['DesktopAliases'] -and $pkg.DesktopAliases.Count -gt 0) {
                    Add-ReportLine ('    - Manifest AppExecutionAlias (`app\Claude.exe`): `{0}`' -f ($pkg.DesktopAliases -join '`, `'))
                }
                if ($pkg.PSObject.Properties['ProtocolParams'] -and -not [string]::IsNullOrWhiteSpace($pkg.ProtocolParams)) {
                    Add-ReportLine ('    - Manifest `claude://` Parameters: `{0}`' -f $pkg.ProtocolParams)
                }
            }
        }
    }

    if ($Discovery.Legacy.Count -eq 0) {
        Add-ReportLine '- **Legacy Installs:** None found under `%LOCALAPPDATA%\AnthropicClaude`'
    }
    else {
        Add-ReportLine '- **Legacy Installs:**'
        foreach ($leg in $Discovery.Legacy) {
            if ($leg.PSObject.Properties['Error']) {
                Add-ReportLine ('  - Error scanning legacy path: {0}' -f $leg.Error)
            }
            else {
                Add-ReportLine ('  - `{0}`: `{1}`' -f $leg.Folder, $leg.ExePath)
            }
        }
    }

    $claudeCmds = @(Get-Command claude -All -ErrorAction SilentlyContinue)
    if ($claudeCmds.Count -eq 0) {
        Add-ReportLine '- **`claude` on PATH:** Not found'
    }
    else {
        Add-ReportLine '- **`claude` on PATH (order matters — WindowsApps alias shadowing check):**'
        foreach ($cmd in $claudeCmds) {
            Add-ReportLine ('  - `{0}` (`{1}`)' -f $cmd.Source, $cmd.CommandType)
        }
    }
    Add-ReportLine ''

    Add-ReportLine '## 3. `claude://` Registry State (Read-Only)'
    $regChecks = @(
        @{ Path = 'HKCU:\Software\Classes\claude'; Name = '(Default)'; Label = 'HKCU\Software\Classes\claude (Default)' },
        @{ Path = 'HKCU:\Software\Classes\claude'; Name = 'URL Protocol'; Label = 'HKCU\Software\Classes\claude [URL Protocol]' },
        @{ Path = 'HKCU:\Software\Classes\claude\shell\open\command'; Name = '(Default)'; Label = 'HKCU\Software\Classes\claude\shell\open\command' },
        @{ Path = 'HKLM:\Software\Classes\claude\shell\open\command'; Name = '(Default)'; Label = 'HKLM\Software\Classes\claude\shell\open\command' },
        @{ Path = 'HKCU:\Software\Microsoft\Windows\Shell\Associations\UrlAssociations\claude\UserChoice'; Name = 'ProgId'; Label = 'UserChoice ProgId' },
        @{ Path = 'HKCU:\Software\Microsoft\Windows\Shell\Associations\UrlAssociations\claude\UserChoice'; Name = 'Hash'; Label = 'UserChoice Hash present' },
        @{ Path = 'HKCU:\Software\Microsoft\Windows\Shell\Associations\UrlAssociations\claude\UserChoiceLatest\ProgId'; Name = 'ProgId'; Label = 'UserChoiceLatest\ProgId (Win11 24H2+)' }
    )
    foreach ($rc in $regChecks) {
        $res = Get-RegistryValueSafe -Path $rc.Path -Name $rc.Name
        if ($res.Error) {
            Add-ReportLine ('- **{0}:** Error ({1})' -f $rc.Label, $res.Error)
        }
        elseif (-not $res.Exists) {
            Add-ReportLine ('- **{0}:** `<not set>`' -f $rc.Label)
        }
        elseif ($rc.Name -eq 'Hash') {
            Add-ReportLine ('- **{0}:** `yes`' -f $rc.Label)
        }
        else {
            Add-ReportLine ('- **{0}:** `{1}`' -f $rc.Label, $res.Value)
        }
    }
    Add-ReportLine ''

    Add-ReportLine '## 4. Existing Default Data Paths (Read-Only)'
    $roamingClaude = Join-Path $env:APPDATA 'Claude'
    $localClaudeData = Join-Path $env:LOCALAPPDATA 'Claude-Data'
    Add-ReportLine ('- `%APPDATA%\Claude`: Exists=`{0}`' -f (Test-Path -LiteralPath $roamingClaude))
    Add-ReportLine ('- `%LOCALAPPDATA%\Claude-Data`: Exists=`{0}`' -f (Test-Path -LiteralPath $localClaudeData))
    $pkgRoamingMatches = @(Get-ChildItem -LiteralPath (Join-Path $env:LOCALAPPDATA 'Packages') -Directory -Filter '*Claude*' -ErrorAction SilentlyContinue)
    if ($pkgRoamingMatches.Count -eq 0) {
        Add-ReportLine '- `%LOCALAPPDATA%\Packages\*Claude*`: None found'
    }
    else {
        foreach ($pm in $pkgRoamingMatches) {
            $cachePath = Join-Path $pm.FullName 'LocalCache\Roaming\Claude'
            Add-ReportLine ('- `{0}\LocalCache\Roaming\Claude`: Exists=`{1}`' -f $pm.Name, (Test-Path -LiteralPath $cachePath))
        }
    }
    Add-ReportLine ''

    Add-ReportLine '## 5. Running Claude Processes'
    $procs = Get-ClaudeProcessInfo
    $procError = $procs | Where-Object { $_.PSObject.Properties['Error'] } | Select-Object -First 1
    if ($procError) {
        Add-ReportLine ('- Error querying `Win32_Process`: {0}' -f $procError.Error)
    }
    else {
        $desktopProcs = @($procs | Where-Object { $_.IsDesktop })
        $cliProcs = @($procs | Where-Object { -not $_.IsDesktop })
        $mainProcs = @($desktopProcs | Where-Object { -not $_.IsChild })
        $childProcs = @($desktopProcs | Where-Object { $_.IsChild })
        Add-ReportLine ('- Desktop main browser processes: **{0}** | Desktop child processes (`--type=`): **{1}** | Claude Code CLI processes (`claude.exe`): **{2}**' -f $mainProcs.Count, $childProcs.Count, $cliProcs.Count)
        foreach ($mp in $mainProcs) {
            $udd = if ($mp.UserDataDir) { $mp.UserDataDir } else { '<default>' }
            Add-ReportLine ('  - PID `{0}`: `--user-data-dir={1}`' -f $mp.ProcessId, $udd)
        }
    }
    Add-ReportLine ''
}

function Invoke-LaunchTest {
    param(
        [Parameter(Mandatory = $true)]
        [object]$Discovery,

        [Parameter(Mandatory = $true)]
        [string]$RequestedTarget,

        [Parameter(Mandatory = $true)]
        [string]$RootPath,

        [Parameter(Mandatory = $true)]
        [int]$DelaySeconds,

        [switch]$UseIsolatedLocalAppData,

        [switch]$RunSecondInstanceTest
    )
    Add-ReportLine '## 6. LaunchTest Results'
    $resolved = Resolve-SpikeTarget -RequestedTarget $RequestedTarget -Discovery $Discovery
    if ($null -eq $resolved) {
        Add-ReportLine ('- **FAILED:** Could not locate any Claude.exe target for `-Target {0}`.' -f $RequestedTarget)
        return
    }
    Add-ReportLine ('- **Selected target:** `{0}` (`{1}`)' -f $resolved.Kind, $resolved.Path)

    $profileA = Join-Path $RootPath 'ProfileA'
    $profileB = Join-Path $RootPath 'ProfileB'
    New-Item -ItemType Directory -Path $profileA -Force | Out-Null
    New-Item -ItemType Directory -Path $profileB -Force | Out-Null

    $localA = ''
    $localB = ''
    if ($UseIsolatedLocalAppData) {
        $localA = Join-Path $RootPath 'LocalAppDataA'
        $localB = Join-Path $RootPath 'LocalAppDataB'
        New-Item -ItemType Directory -Path $localA -Force | Out-Null
        New-Item -ItemType Directory -Path $localB -Force | Out-Null
    }

    $realClaudeDataPath = Join-Path $env:LOCALAPPDATA 'Claude-Data'
    $beforeRealData = Get-DirectorySnapshot -Path $realClaudeDataPath

    Add-ReportLine ('- Launching **ProfileA** (`{0}`)...' -f $profileA)
    $launchA = Start-ClaudeSpikeProcess -ExecutablePath $resolved.Path -UserDataDir $profileA -LocalAppDataOverride $localA
    if (-not $launchA.Success) {
        Add-ReportLine ('  - **ProfileA launch FAILED:** {0}' -f $launchA.Error)
        return
    }
    Add-ReportLine ('  - Spawned PID `{0}` with args: `{1}`' -f $launchA.ProcessId, $launchA.Arguments)
    Start-Sleep -Seconds $DelaySeconds

    Add-ReportLine ('- Launching **ProfileB** (`{0}`)...' -f $profileB)
    $launchB = Start-ClaudeSpikeProcess -ExecutablePath $resolved.Path -UserDataDir $profileB -LocalAppDataOverride $localB
    if (-not $launchB.Success) {
        Add-ReportLine ('  - **ProfileB launch FAILED:** {0}' -f $launchB.Error)
        return
    }
    Add-ReportLine ('  - Spawned PID `{0}` with args: `{1}`' -f $launchB.ProcessId, $launchB.Arguments)
    Start-Sleep -Seconds $DelaySeconds

    $allProcs = Get-ClaudeProcessInfo
    $mainProcs = @($allProcs | Where-Object { -not $_.PSObject.Properties['Error'] -and $_.IsDesktop -and -not $_.IsChild })
    $matchA = @($mainProcs | Where-Object { Test-PathBoundaryMatch -Text $_.CommandLine -TargetPath $profileA })
    $matchB = @($mainProcs | Where-Object { Test-PathBoundaryMatch -Text $_.CommandLine -TargetPath $profileB })

    Add-ReportLine ''
    Add-ReportLine '### Running Spike Instances'
    foreach ($entry in @(
            @{ Label = 'ProfileA'; Matches = $matchA; Dir = $profileA; LocalDir = $localA },
            @{ Label = 'ProfileB'; Matches = $matchB; Dir = $profileB; LocalDir = $localB }
        )) {
        Add-ReportLine ('- **{0}** (`{1}`): matching main processes = **{2}**' -f $entry.Label, $entry.Dir, $entry.Matches.Count)
        foreach ($m in $entry.Matches) {
            $title = '<n/a>'
            $hwnd = '<n/a>'
            try {
                $gp = Get-Process -Id $m.ProcessId -ErrorAction Stop
                $title = $gp.MainWindowTitle
                $hwnd = $gp.MainWindowHandle
            }
            catch {
                $title = '<exited>'
            }
            Add-ReportLine ('  - PID `{0}`, MainWindowHandle=`{1}`, Title=`{2}`' -f $m.ProcessId, $hwnd, $title)
        }
        $lockfileCheck = Test-ExclusiveLock -FilePath (Join-Path $entry.Dir 'lockfile')
        $singletonCheck = Test-ExclusiveLock -FilePath (Join-Path $entry.Dir 'SingletonLock')
        Add-ReportLine ('  - `lockfile`: Exists=`{0}`, Locked=`{1}` ({2})' -f $lockfileCheck.Exists, $lockfileCheck.Locked, $lockfileCheck.Detail)
        Add-ReportLine ('  - `SingletonLock`: Exists=`{0}`, Locked=`{1}` ({2})' -f $singletonCheck.Exists, $singletonCheck.Locked, $singletonCheck.Detail)
        if ($entry.LocalDir) {
            $isoDataPath = Join-Path $entry.LocalDir 'Claude-Data'
            $isoEntries = Get-DirectorySnapshot -Path $isoDataPath
            Add-ReportLine ('  - Isolated `LocalAppData\Claude-Data`: Exists=`{0}`, Entries=[{1}]' -f (Test-Path -LiteralPath $isoDataPath), ($isoEntries -join ', '))
        }
    }

    $afterRealData = Get-DirectorySnapshot -Path $realClaudeDataPath
    $newRealEntries = @($afterRealData | Where-Object { $beforeRealData -notcontains $_ })
    if ($newRealEntries.Count -gt 0) {
        Add-ReportLine ('- **WARNING:** New entries appeared in real `%LOCALAPPDATA%\Claude-Data`: {0}' -f ($newRealEntries -join ', '))
    }
    else {
        Add-ReportLine '- Real `%LOCALAPPDATA%\Claude-Data`: no new top-level entries detected.'
    }

    $isolated = ($matchA.Count -ge 1 -and $matchB.Count -ge 1)
    Add-ReportLine ''
    if ($isolated) {
        Add-ReportLine '- **Isolation Verdict:** PASS — two distinct main `Claude.exe` instances remained running for ProfileA and ProfileB.'
    }
    else {
        Add-ReportLine '- **Isolation Verdict:** FAIL/INCONCLUSIVE — expected at least 1 main process for each of ProfileA and ProfileB. Try re-running with `-IsolateLocalAppData` or a different `-Target`.'
    }

    if ($RunSecondInstanceTest) {
        Add-ReportLine ''
        Add-ReportLine '### Second-Instance Forwarding Test (`claude://`)'
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        $launch3 = Start-ClaudeSpikeProcess -ExecutablePath $resolved.Path -UserDataDir $profileA -LocalAppDataOverride $localA -ExtraArgument 'claude://claude-fix-spike-test'
        if (-not $launch3.Success) {
            Add-ReportLine ('- **Third launch FAILED:** {0}' -f $launch3.Error)
        }
        else {
            $exited = $launch3.Process.WaitForExit(10000)
            $sw.Stop()
            if ($exited) {
                Add-ReportLine ('- Secondary process (PID `{0}`) exited in **{1} ms** with ExitCode `{2}` (expected quick exit after handing off `second-instance` to ProfileA).' -f $launch3.ProcessId, $sw.ElapsedMilliseconds, $launch3.Process.ExitCode)
            }
            else {
                Add-ReportLine ('- Secondary process (PID `{0}`) did NOT exit within 10s (may have launched a new instance instead of handing off).' -f $launch3.ProcessId)
            }
            Add-ReportLine '- **Manual check:** Please note in your reply whether **ProfileA** came to the foreground while **ProfileB** stayed untouched.'
        }
    }
    Add-ReportLine ''
}

function Invoke-Cleanup {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)]
        [string]$RootPath,

        [switch]$Force
    )
    Write-Host ("Checking for running Claude.exe processes referencing: {0}" -f $RootPath)
    $procs = @(Get-ClaudeProcessInfo)
    $procErrors = @($procs | Where-Object { $_.PSObject.Properties['Error'] })
    if ($procErrors.Count -gt 0 -and -not $Force) {
        Write-Warning ("Could not inspect running Claude.exe processes ({0}). Skipping cleanup (pass -Force to override)." -f $procErrors[0].Error)
        return
    }
    $refs = @($procs | Where-Object {
            -not $_.PSObject.Properties['Error'] -and
            (Test-PathBoundaryMatch -Text $_.CommandLine -TargetPath $RootPath)
        })
    if ($refs.Count -gt 0) {
        Write-Host ("Found {0} running Claude.exe process(es) using {1}." -f $refs.Count, $RootPath) -ForegroundColor Yellow
        Write-Host 'Please close both spike Claude Desktop windows first, then re-run -Mode Cleanup.' -ForegroundColor Yellow
        return
    }
    if (Test-Path -LiteralPath $RootPath) {
        if (Remove-DirectorySafely -LiteralPath $RootPath -Reason 'Remove Phase 0 spike directory') {
            Write-Host ("Removed spike directory: {0}" -f $RootPath) -ForegroundColor Green
        }
    }
    else {
        Write-Host ("Spike directory does not exist: {0}" -f $RootPath)
    }
}

if ($MyInvocation.InvocationName -ne '.') {
    if ($Mode -eq 'Cleanup') {
        Invoke-Cleanup -RootPath $SpikeRoot -Force:$Force
    }
    else {
        $discovery = Get-ClaudeDiscoveryInfo
        Invoke-Inspect -Discovery $discovery -RunMode $Mode -RequestedTarget $Target -UseIsolatedLocalAppData:$IsolateLocalAppData -RunSecondInstanceTest:$TestSecondInstance
        if ($Mode -eq 'LaunchTest') {
            Invoke-LaunchTest -Discovery $discovery -RequestedTarget $Target -RootPath $SpikeRoot -DelaySeconds $WaitSeconds -UseIsolatedLocalAppData:$IsolateLocalAppData -RunSecondInstanceTest:$TestSecondInstance
        }

        $reportPath = Join-Path $SpikeRoot 'report.md'
        Write-SpikeReport -Path $reportPath
    }
}
