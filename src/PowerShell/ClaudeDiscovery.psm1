# Copyright (c) 2026 Shazron Abdullah (shaztechio)
# SPDX-License-Identifier: MIT

<#
.SYNOPSIS
    Claude Desktop executable discovery, Claude Code CLI resolution, and lockfile state probing.
#>

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Format-DiscoveryPath {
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

function Test-IsClaudeDesktopExecutablePath {
    param(
        [AllowNull()]
        [AllowEmptyString()]
        [string]$ExecutablePath
    )
    if ([string]::IsNullOrWhiteSpace($ExecutablePath)) {
        return $true
    }
    $norm = Format-DiscoveryPath -Path $ExecutablePath
    if ($norm -match '(?i)[\\/]claude-code[\\/]') {
        return $false
    }
    if ($norm -match '(?i)[\\/]Anthropic\.ClaudeCode') {
        return $false
    }
    return $true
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
                    if ($aliases -notcontains $aliasVal) {
                        $aliases.Add($aliasVal) | Out-Null
                    }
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
        DesktopAliases = @($aliases.ToArray())
        ProtocolParams = $protocolParams
        Error          = $manifestError
    }
}

function ConvertTo-SafeVersion {
    param(
        [AllowNull()]
        [AllowEmptyString()]
        [string]$VersionText
    )
    if ([string]::IsNullOrWhiteSpace($VersionText)) {
        return [version]'0.0.0.0'
    }
    try {
        return [version]$VersionText
    }
    catch {
        Write-Verbose ("Could not parse version '{0}': {1}" -f $VersionText, $_.Exception.Message)
        return [version]'0.0.0.0'
    }
}

function Get-ClaudeDesktopInstallation {
    param(
        [AllowNull()]
        [AllowEmptyString()]
        [string]$ManualOverridePath = '',

        [string]$WindowsAppsDir = (Join-Path $env:LOCALAPPDATA 'Microsoft\WindowsApps'),

        [string]$LegacyRoot = (Join-Path $env:LOCALAPPDATA 'AnthropicClaude'),

        [AllowNull()]
        [object[]]$AppxPackages = $null,

        [switch]$SkipAppxLookup
    )

    $manualCandidate = $null
    $manualError = $null
    if (-not [string]::IsNullOrWhiteSpace($ManualOverridePath)) {
        $normOverride = Format-DiscoveryPath -Path $ManualOverridePath
        if (Test-Path -LiteralPath $normOverride -PathType Leaf) {
            $manualCandidate = [pscustomobject]@{
                Kind              = 'ManualOverride'
                Path              = $normOverride
                Version           = $null
                PackageFamilyName = $null
                ProtocolParams    = $null
            }
        }
        else {
            $manualError = ("Configured claudeExePath does not exist: '{0}'" -f $normOverride)
        }
    }

    $msixPackages = New-Object 'System.Collections.Generic.List[object]'
    $manifestAliasNames = New-Object 'System.Collections.Generic.List[string]'
    $rawPackages = @()

    if ($null -ne $AppxPackages) {
        $rawPackages = @($AppxPackages)
    }
    elseif (-not $SkipAppxLookup) {
        try {
            $rawPackages = @(Get-AppxPackage -Name '*Claude*' -ErrorAction Stop)
        }
        catch {
            Write-Verbose ("Get-AppxPackage lookup failed: {0}" -f $_.Exception.Message)
            $rawPackages = @()
        }
    }

    $sortedPackages = @($rawPackages | Sort-Object -Property @{
            Expression = { ConvertTo-SafeVersion -VersionText ([string]$_.Version) }
        } -Descending)

    foreach ($pkg in $sortedPackages) {
        if ($null -eq $pkg) { continue }
        $installLoc = [string]$pkg.InstallLocation
        if ([string]::IsNullOrWhiteSpace($installLoc)) { continue }

        $exePath = Join-Path $installLoc 'app\Claude.exe'
        $exeExists = $false
        $exeReadable = $false
        $exeError = $null
        try {
            $exeExists = Test-Path -LiteralPath $exePath -PathType Leaf -ErrorAction Stop
            if ($exeExists) {
                $null = Get-Item -LiteralPath $exePath -ErrorAction Stop
                $exeReadable = $true
            }
        }
        catch {
            $exeError = $_.Exception.Message
        }

        $manifestInfo = Get-MsixManifestInfo -InstallLocation $installLoc
        foreach ($ma in @($manifestInfo.DesktopAliases)) {
            if (-not [string]::IsNullOrWhiteSpace($ma) -and ($manifestAliasNames -notcontains $ma)) {
                $manifestAliasNames.Add($ma) | Out-Null
            }
        }

        $msixPackages.Add([pscustomobject]@{
            Name              = [string]$pkg.Name
            Version           = [string]$pkg.Version
            PackageFamilyName = [string]$pkg.PackageFamilyName
            InstallLocation   = Format-DiscoveryPath -Path $installLoc
            ExePath           = Format-DiscoveryPath -Path $exePath
            ExeExists         = $exeExists
            ExeReadable       = $exeReadable
            ExeError          = $exeError
            DesktopAliases    = @($manifestInfo.DesktopAliases)
            ProtocolParams    = $manifestInfo.ProtocolParams
            ManifestError     = $manifestInfo.Error
        }) | Out-Null
    }

    $aliasCandidateNames = New-Object 'System.Collections.Generic.List[string]'
    foreach ($name in @($manifestAliasNames.ToArray()) + @('claude-desktop.exe', 'Claude.exe')) {
        if (-not [string]::IsNullOrWhiteSpace($name) -and ($aliasCandidateNames -notcontains $name)) {
            $aliasCandidateNames.Add($name) | Out-Null
        }
    }

    $aliases = New-Object 'System.Collections.Generic.List[object]'
    $aliasCandidate = $null
    $topMsix = if ($msixPackages.Count -gt 0) { $msixPackages[0] } else { $null }

    foreach ($aliasName in $aliasCandidateNames) {
        $aliasPath = Format-DiscoveryPath -Path (Join-Path $WindowsAppsDir $aliasName)
        $exists = $false
        $errMsg = $null
        try {
            $exists = Test-Path -LiteralPath $aliasPath -ErrorAction Stop
        }
        catch {
            $errMsg = $_.Exception.Message
        }
        $aliases.Add([pscustomobject]@{
            Name   = $aliasName
            Path   = $aliasPath
            Exists = $exists
            Error  = $errMsg
        }) | Out-Null

        if ($null -eq $aliasCandidate -and $exists) {
            $aliasCandidate = [pscustomobject]@{
                Kind              = 'MsixAlias'
                Path              = $aliasPath
                Version           = if ($null -ne $topMsix) { $topMsix.Version } else { $null }
                PackageFamilyName = if ($null -ne $topMsix) { $topMsix.PackageFamilyName } else { $null }
                ProtocolParams    = if ($null -ne $topMsix) { $topMsix.ProtocolParams } else { $null }
            }
        }
    }

    $msixDirectCandidate = $null
    foreach ($mp in $msixPackages) {
        if ($mp.ExeExists) {
            $msixDirectCandidate = [pscustomobject]@{
                Kind              = 'MsixDirect'
                Path              = $mp.ExePath
                Version           = $mp.Version
                PackageFamilyName = $mp.PackageFamilyName
                ProtocolParams    = $mp.ProtocolParams
            }
            break
        }
    }

    $legacyInstalls = New-Object 'System.Collections.Generic.List[object]'
    $legacyCandidate = $null
    if (-not [string]::IsNullOrWhiteSpace($LegacyRoot) -and (Test-Path -LiteralPath $LegacyRoot -PathType Container)) {
        $appDirs = @(Get-ChildItem -LiteralPath $LegacyRoot -Directory -Filter 'app-*' -ErrorAction SilentlyContinue | Sort-Object -Property @{
                Expression = { ConvertTo-SafeVersion -VersionText ($_.Name -replace '^app-', '') }
            } -Descending)
        foreach ($dir in $appDirs) {
            $exePath = Format-DiscoveryPath -Path (Join-Path $dir.FullName 'Claude.exe')
            if (Test-Path -LiteralPath $exePath -PathType Leaf) {
                $verText = $dir.Name -replace '^app-', ''
                $legacyInstalls.Add([pscustomobject]@{
                    Folder  = $dir.Name
                    Version = $verText
                    ExePath = $exePath
                }) | Out-Null
                if ($null -eq $legacyCandidate) {
                    $legacyCandidate = [pscustomobject]@{
                        Kind              = 'Legacy'
                        Path              = $exePath
                        Version           = $verText
                        PackageFamilyName = $null
                        ProtocolParams    = $null
                    }
                }
            }
        }
    }

    $candidates = New-Object 'System.Collections.Generic.List[object]'
    foreach ($c in @($manualCandidate, $aliasCandidate, $msixDirectCandidate, $legacyCandidate)) {
        if ($null -ne $c) {
            $candidates.Add($c) | Out-Null
        }
    }

    $selected = if ($candidates.Count -gt 0) { $candidates[0] } else { $null }

    return [pscustomobject]@{
        Selected       = $selected
        Candidates     = @($candidates.ToArray())
        ManualOverride = [pscustomobject]@{
            RequestedPath = $ManualOverridePath
            Valid         = ($null -ne $manualCandidate)
            Error         = $manualError
        }
        Aliases        = @($aliases.ToArray())
        MsixPackages   = @($msixPackages.ToArray())
        LegacyInstalls = @($legacyInstalls.ToArray())
    }
}

function Resolve-ClaudeCodeCli {
    param(
        [AllowNull()]
        [string[]]$CommandSources = $null,

        [string]$WindowsAppsDir = (Join-Path $env:LOCALAPPDATA 'Microsoft\WindowsApps')
    )
    $normWinApps = Format-DiscoveryPath -Path $WindowsAppsDir
    $winAppsPrefix = if (-not [string]::IsNullOrWhiteSpace($normWinApps)) { $normWinApps + '\' } else { '' }

    $sources = New-Object 'System.Collections.Generic.List[string]'
    if ($null -ne $CommandSources) {
        foreach ($s in $CommandSources) {
            if (-not [string]::IsNullOrWhiteSpace($s)) {
                $sources.Add((Format-DiscoveryPath -Path $s)) | Out-Null
            }
        }
    }
    else {
        foreach ($cmd in @(Get-Command -Name 'claude' -All -ErrorAction SilentlyContinue)) {
            if (-not [string]::IsNullOrWhiteSpace($cmd.Source)) {
                $sources.Add((Format-DiscoveryPath -Path $cmd.Source)) | Out-Null
            }
        }
    }

    $resolved = $null
    $shadowedByWindowsApps = $false
    $shadowingPath = $null
    $seenFirst = $false

    foreach ($src in $sources) {
        $isWindowsAppsAlias = (-not [string]::IsNullOrWhiteSpace($winAppsPrefix)) -and $src.StartsWith($winAppsPrefix, [System.StringComparison]::OrdinalIgnoreCase)
        if (-not $seenFirst) {
            $seenFirst = $true
            if ($isWindowsAppsAlias) {
                $shadowedByWindowsApps = $true
                $shadowingPath = $src
            }
        }
        if (-not $isWindowsAppsAlias -and $null -eq $resolved) {
            $resolved = $src
        }
    }

    return [pscustomobject]@{
        Found                 = ($null -ne $resolved)
        Path                  = $resolved
        ShadowedByWindowsApps = $shadowedByWindowsApps
        ShadowingPath         = $shadowingPath
        AllSources            = @($sources.ToArray())
    }
}

function Test-ProfileLockfile {
    param(
        [Parameter(Mandatory = $true)]
        [string]$UserDataDir
    )
    $lockfilePath = Join-Path $UserDataDir 'lockfile'
    if (-not (Test-Path -LiteralPath $lockfilePath -PathType Leaf)) {
        return [pscustomobject]@{
            Path      = $lockfilePath
            Exists    = $false
            IsRunning = $false
            Detail    = 'missing'
        }
    }

    try {
        $fs = [System.IO.File]::Open(
            $lockfilePath,
            [System.IO.FileMode]::Open,
            [System.IO.FileAccess]::ReadWrite,
            [System.IO.FileShare]::None
        )
        $fs.Close()
        return [pscustomobject]@{
            Path      = $lockfilePath
            Exists    = $true
            IsRunning = $false
            Detail    = 'unlocked (not running)'
        }
    }
    catch [System.IO.IOException] {
        return [pscustomobject]@{
            Path      = $lockfilePath
            Exists    = $true
            IsRunning = $true
            Detail    = 'locked by running process'
        }
    }
    catch {
        return [pscustomobject]@{
            Path      = $lockfilePath
            Exists    = $true
            IsRunning = $false
            Detail    = ('error: ' + $_.Exception.Message)
        }
    }
}

function Find-DefaultClaudeIconSource {
    param(
        [AllowNull()]
        [AllowEmptyString()]
        [string]$ManualOverridePath = '',

        [string]$WindowsAppsDir = (Join-Path $env:LOCALAPPDATA 'Microsoft\WindowsApps'),

        [string]$LegacyRoot = (Join-Path $env:LOCALAPPDATA 'AnthropicClaude'),

        [AllowNull()]
        [object[]]$AppxPackages = $null,

        [switch]$SkipAppxLookup
    )
    $discovery = Get-ClaudeDesktopInstallation `
        -ManualOverridePath $ManualOverridePath `
        -WindowsAppsDir $WindowsAppsDir `
        -LegacyRoot $LegacyRoot `
        -AppxPackages $AppxPackages `
        -SkipAppxLookup:$SkipAppxLookup

    # 1. Prefer high-resolution 256px+ PNG assets bundled with the Claude Desktop MSIX package
    $preferredAssets = @(
        'Square44x44Logo.targetsize-256_altform-unplated.png',
        'Square44x44Logo.targetsize-256.png',
        'Square150x150Logo.scale-400.png',
        'Square310x310Logo.scale-400.png',
        'Square44x44Logo.scale-400.png',
        'Square44x44Logo.png'
    )
    foreach ($mp in @($discovery.MsixPackages)) {
        if ($null -eq $mp -or [string]::IsNullOrWhiteSpace([string]$mp.InstallLocation)) {
            continue
        }
        $assetsDir = Join-Path ([string]$mp.InstallLocation) 'assets'
        if (-not (Test-Path -LiteralPath $assetsDir -PathType Container)) {
            continue
        }
        foreach ($assetName in $preferredAssets) {
            $candidatePath = Join-Path $assetsDir $assetName
            if (Test-Path -LiteralPath $candidatePath -PathType Leaf) {
                return [pscustomobject]@{
                    Found = $true
                    Kind  = 'MsixAsset'
                    Path  = (Format-DiscoveryPath -Path $candidatePath)
                }
            }
        }
    }

    # 2. Fall back to a real Claude executable (not a 0-byte WindowsApps App Execution Alias)
    if ($discovery.ManualOverride.Valid -and $null -ne $discovery.Selected -and $discovery.Selected.Kind -eq 'ManualOverride') {
        return [pscustomobject]@{
            Found = $true
            Kind  = 'ExecutableResource'
            Path  = (Format-DiscoveryPath -Path ([string]$discovery.Selected.Path))
        }
    }

    foreach ($mp in @($discovery.MsixPackages)) {
        if ($null -ne $mp -and $mp.ExeExists -and -not [string]::IsNullOrWhiteSpace([string]$mp.ExePath)) {
            return [pscustomobject]@{
                Found = $true
                Kind  = 'ExecutableResource'
                Path  = (Format-DiscoveryPath -Path ([string]$mp.ExePath))
            }
        }
    }

    foreach ($leg in @($discovery.LegacyInstalls)) {
        if ($null -ne $leg -and -not [string]::IsNullOrWhiteSpace([string]$leg.ExePath) -and (Test-Path -LiteralPath ([string]$leg.ExePath) -PathType Leaf)) {
            return [pscustomobject]@{
                Found = $true
                Kind  = 'ExecutableResource'
                Path  = (Format-DiscoveryPath -Path ([string]$leg.ExePath))
            }
        }
    }

    return [pscustomobject]@{
        Found = $false
        Kind  = $null
        Path  = $null
    }
}

Export-ModuleMember -Function @(
    'Test-IsClaudeDesktopExecutablePath',
    'Get-MsixManifestInfo',
    'Get-ClaudeDesktopInstallation',
    'Find-DefaultClaudeIconSource',
    'Resolve-ClaudeCodeCli',
    'Test-ProfileLockfile'
)
