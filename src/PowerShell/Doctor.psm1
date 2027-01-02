# Copyright (c) 2026 Shazron Abdullah (shaztechio)
# SPDX-License-Identifier: MIT

<#
.SYNOPSIS
    Environment, registry, PATH, and profile diagnostics for claude-fix-windows.
#>

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

foreach ($siblingModule in @('Config', 'ClaudeDiscovery', 'Compiler', 'SandboxWsl')) {
    if (-not (Get-Module -Name $siblingModule)) {
        Import-Module (Join-Path $PSScriptRoot ($siblingModule + '.psm1')) -Global
    }
}

function ConvertTo-DoctorHkcuSubKeyPath {
    param(
        [Parameter(Mandatory = $true)]
        [string]$PsRegistryPath
    )
    if ($PsRegistryPath -match '^HKCU:\\(.+)$') {
        return $Matches[1].TrimEnd('\')
    }
    throw ("RegistrySoftwareRoot must start with 'HKCU:\'. Got: '{0}'" -f $PsRegistryPath)
}

function Get-HkcuStringValueSafe {
    param(
        [Parameter(Mandatory = $true)]
        [string]$SubKeyPath,

        [AllowEmptyString()]
        [string]$ValueName = ''
    )
    $key = $null
    try {
        $key = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey($SubKeyPath, $false)
        if ($null -eq $key) {
            return $null
        }
        $val = $key.GetValue($ValueName, $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
        if ($null -eq $val) {
            return $null
        }
        return [string]$val
    }
    catch {
        Write-Verbose ("Could not read HKCU\{0} [{1}]: {2}" -f $SubKeyPath, $ValueName, $_.Exception.Message)
        return $null
    }
    finally {
        if ($null -ne $key) {
            $key.Dispose()
        }
    }
}

function Test-CommandReferencesRouter {
    param(
        [AllowNull()]
        [AllowEmptyString()]
        [string]$CommandValue,

        [string]$RouterExePath = ''
    )
    if ([string]::IsNullOrWhiteSpace($CommandValue)) {
        return $false
    }
    $trimmed = $CommandValue.Trim()
    $argv0 = ''
    if ($trimmed.StartsWith('"')) {
        $endQuote = $trimmed.IndexOf('"', 1)
        if ($endQuote -gt 1) {
            $argv0 = $trimmed.Substring(1, $endQuote - 1)
        }
    }
    else {
        $spaceIdx = $trimmed.IndexOf(' ')
        $argv0 = if ($spaceIdx -gt 0) { $trimmed.Substring(0, $spaceIdx) } else { $trimmed }
    }
    if ([string]::IsNullOrWhiteSpace($argv0)) {
        return $false
    }
    $expandedArgv0 = Format-NormalizedPath -Path ([System.Environment]::ExpandEnvironmentVariables($argv0))
    if (-not [string]::IsNullOrWhiteSpace($RouterExePath)) {
        $normRouter = Format-NormalizedPath -Path ([System.Environment]::ExpandEnvironmentVariables($RouterExePath))
        if ([string]::Equals($expandedArgv0, $normRouter, [System.StringComparison]::OrdinalIgnoreCase)) {
            return $true
        }
    }
    return $expandedArgv0.EndsWith('\claude-router.exe', [System.StringComparison]::OrdinalIgnoreCase)
}

function Get-ClaudeProtocolStatus {
    param(
        [string]$RegistrySoftwareRoot = 'HKCU:\Software',

        [string]$RouterExePath = (Get-ClaudeFixPath).RouterExePath
    )
    $rootSubKey = ConvertTo-DoctorHkcuSubKeyPath -PsRegistryPath $RegistrySoftwareRoot

    $classesClaudeCmd = Get-HkcuStringValueSafe -SubKeyPath ($rootSubKey + '\Classes\claude\shell\open\command') -ValueName ''
    $progIdCmd = Get-HkcuStringValueSafe -SubKeyPath ($rootSubKey + '\Classes\ClaudeFix.Router\shell\open\command') -ValueName ''
    $regAppVal = Get-HkcuStringValueSafe -SubKeyPath ($rootSubKey + '\RegisteredApplications') -ValueName 'ClaudeFix'
    $userChoiceProgId = Get-HkcuStringValueSafe -SubKeyPath ($rootSubKey + '\Microsoft\Windows\Shell\Associations\UrlAssociations\claude\UserChoice') -ValueName 'ProgId'
    $userChoiceLatestProgId = Get-HkcuStringValueSafe -SubKeyPath ($rootSubKey + '\Microsoft\Windows\Shell\Associations\UrlAssociations\claude\UserChoiceLatest\ProgId') -ValueName 'ProgId'

    $activeUserChoice = if (-not [string]::IsNullOrWhiteSpace($userChoiceLatestProgId)) {
        $userChoiceLatestProgId
    }
    elseif (-not [string]::IsNullOrWhiteSpace($userChoiceProgId)) {
        $userChoiceProgId
    }
    else {
        $null
    }

    $progIdRegistered = (-not [string]::IsNullOrWhiteSpace($progIdCmd)) -and (-not [string]::IsNullOrWhiteSpace($regAppVal))
    $hkcuFallbackPointsToRouter = Test-CommandReferencesRouter -CommandValue $classesClaudeCmd -RouterExePath $RouterExePath
    $userChoiceOwnedByRouter = (-not [string]::IsNullOrWhiteSpace($activeUserChoice)) -and [string]::Equals($activeUserChoice, 'ClaudeFix.Router', [System.StringComparison]::OrdinalIgnoreCase)
    $userChoiceLockedToOther = (-not [string]::IsNullOrWhiteSpace($activeUserChoice)) -and (-not $userChoiceOwnedByRouter)

    $effectiveStatus = if ($userChoiceOwnedByRouter) {
        'Router (Windows Default Apps)'
    }
    elseif ($userChoiceLockedToOther) {
        ('Locked to {0} via UserChoice' -f $activeUserChoice)
    }
    elseif ($hkcuFallbackPointsToRouter) {
        'Router (HKCU\Software\Classes\claude)'
    }
    elseif (-not [string]::IsNullOrWhiteSpace($classesClaudeCmd)) {
        'Custom HKCU handler'
    }
    else {
        'System / MSIX default'
    }

    return [pscustomobject]@{
        RouterBinaryExists         = (Test-Path -LiteralPath $RouterExePath -PathType Leaf)
        RouterExePath              = $RouterExePath
        ProgIdRegistered           = $progIdRegistered
        HkcuFallbackPointsToRouter = $hkcuFallbackPointsToRouter
        ClassesClaudeCommand       = $classesClaudeCmd
        ProgIdCommand              = $progIdCmd
        RegisteredApplication      = $regAppVal
        UserChoiceProgId           = $userChoiceProgId
        UserChoiceLatestProgId     = $userChoiceLatestProgId
        ActiveUserChoice           = $activeUserChoice
        UserChoiceOwnedByRouter    = $userChoiceOwnedByRouter
        UserChoiceLockedToOther    = $userChoiceLockedToOther
        EffectiveStatus            = $effectiveStatus
    }
}

function Test-BinDirOnUserPath {
    param(
        [Parameter(Mandatory = $true)]
        [string]$BinDir,

        [AllowNull()]
        [AllowEmptyString()]
        [string]$UserPathValue
    )
    $rawPath = if ($PSBoundParameters.ContainsKey('UserPathValue')) {
        $UserPathValue
    }
    else {
        Get-HkcuStringValueSafe -SubKeyPath 'Environment' -ValueName 'Path'
    }
    if ([string]::IsNullOrWhiteSpace($rawPath)) {
        return $false
    }

    $targetRaw = Format-NormalizedPath -Path $BinDir
    $targetExp = Format-NormalizedPath -Path ([System.Environment]::ExpandEnvironmentVariables($BinDir))

    foreach ($seg in ($rawPath -split ';')) {
        if ([string]::IsNullOrWhiteSpace($seg)) {
            continue
        }
        $segRaw = Format-NormalizedPath -Path $seg
        $segExp = Format-NormalizedPath -Path ([System.Environment]::ExpandEnvironmentVariables($seg))
        if (
            [string]::Equals($segRaw, $targetRaw, [System.StringComparison]::OrdinalIgnoreCase) -or
            [string]::Equals($segRaw, $targetExp, [System.StringComparison]::OrdinalIgnoreCase) -or
            [string]::Equals($segExp, $targetExp, [System.StringComparison]::OrdinalIgnoreCase)
        ) {
            return $true
        }
    }
    return $false
}

function ConvertTo-DoctorCheckResult {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Name,

        [ValidateSet('Pass', 'Warn', 'Fail')]
        [string]$Status,

        [Parameter(Mandatory = $true)]
        [string]$Message,

        [AllowNull()]
        [string]$Remediation = $null
    )
    return [pscustomobject]@{
        Name        = $Name
        Status      = $Status
        Message     = $Message
        Remediation = $Remediation
    }
}

function Invoke-ClaudeFixDoctor {
    param(
        [string]$InstallRoot = (Join-Path $env:USERPROFILE '.claude-fix'),

        [string]$ProfilesRoot = (Join-Path $env:APPDATA 'Claude-Profiles'),

        [string]$RegistrySoftwareRoot = 'HKCU:\Software',

        [AllowNull()]
        [object]$DiscoveryInfo = $null,

        [AllowNull()]
        [object]$CscInfo = $null,

        [AllowNull()]
        [object]$ClaudeCodeInfo = $null,

        [AllowNull()]
        [string]$UserPathValue = $null,

        [AllowNull()]
        [object]$HostAuditInfo = $null,

        [AllowNull()]
        [object]$WslSandboxInfo = $null,

        [string]$UserProfile = $env:USERPROFILE
    )
    $paths = Get-ClaudeFixPath -InstallRoot $InstallRoot -ProfilesRoot $ProfilesRoot
    $checks = New-Object 'System.Collections.Generic.List[object]'

    $config = $null
    $configError = $null
    try {
        $config = Get-ClaudeFixConfig -ConfigPath $paths.ConfigPath -ProfilesRoot $paths.ProfilesRoot
    }
    catch {
        $configError = $_.Exception.Message
    }

    $manualOverride = if ($null -ne $config -and $config.PSObject.Properties['claudeExePath']) {
        [string]$config.claudeExePath
    }
    else {
        ''
    }

    $discovery = if ($null -ne $DiscoveryInfo) {
        $DiscoveryInfo
    }
    else {
        Get-ClaudeDesktopInstallation -ManualOverridePath $manualOverride
    }

    # 1. Claude Desktop discovery
    if ($null -eq $discovery.Selected) {
        $checks.Add((ConvertTo-DoctorCheckResult `
                    -Name 'Claude Desktop' `
                    -Status 'Fail' `
                    -Message 'Could not locate Claude Desktop (checked WindowsApps aliases, MSIX packages, and legacy AnthropicClaude).' `
                    -Remediation 'Install Claude Desktop from Microsoft Store / claude.ai, or set claudeExePath in config.json.')) | Out-Null
    }
    elseif ($discovery.ManualOverride.RequestedPath -and -not $discovery.ManualOverride.Valid) {
        $checks.Add((ConvertTo-DoctorCheckResult `
                    -Name 'Claude Desktop' `
                    -Status 'Warn' `
                    -Message ("{0}. Fell back to {1}: {2}" -f $discovery.ManualOverride.Error, $discovery.Selected.Kind, $discovery.Selected.Path) `
                    -Remediation 'Update or clear claudeExePath in config.json.')) | Out-Null
    }
    elseif ($discovery.Selected.Kind -eq 'MsixDirect') {
        $checks.Add((ConvertTo-DoctorCheckResult `
                    -Name 'Claude Desktop' `
                    -Status 'Warn' `
                    -Message ("Resolved via MsixDirect ({0}); App Execution Alias (claude-desktop.exe) was not found." -f $discovery.Selected.Path) `
                    -Remediation 'Enable Claude in Settings > Apps > Advanced app settings > App execution aliases to preserve MSIX identity and Cowork.')) | Out-Null
    }
    else {
        $verSuffix = if ($discovery.Selected.Version) { (' (v{0})' -f $discovery.Selected.Version) } else { '' }
        $checks.Add((ConvertTo-DoctorCheckResult `
                    -Name 'Claude Desktop' `
                    -Status 'Pass' `
                    -Message ("Resolved via {0}{1}: {2}" -f $discovery.Selected.Kind, $verSuffix, $discovery.Selected.Path))) | Out-Null
    }

    # 2. Inbox .NET Framework 4.x csc.exe
    $csc = if ($null -ne $CscInfo) { $CscInfo } else { Find-CscExecutable }
    if ($csc.Found) {
        $checks.Add((ConvertTo-DoctorCheckResult `
                    -Name 'C# Compiler (csc.exe)' `
                    -Status 'Pass' `
                    -Message ("Found {0} csc.exe ({1}) at {2}" -f $csc.Architecture, $csc.FileVersion, $csc.Path))) | Out-Null
    }
    else {
        $checks.Add((ConvertTo-DoctorCheckResult `
                    -Name 'C# Compiler (csc.exe)' `
                    -Status 'Fail' `
                    -Message ("Inbox .NET Framework 4.x csc.exe not found (expected near {0})." -f $csc.Path) `
                    -Remediation 'Ensure .NET Framework 4.8 is enabled in Windows Features, or install pre-built release binaries.')) | Out-Null
    }

    # 3. claude:// protocol & UserChoice status
    $proto = Get-ClaudeProtocolStatus -RegistrySoftwareRoot $RegistrySoftwareRoot -RouterExePath $paths.RouterExePath
    if ($proto.UserChoiceOwnedByRouter) {
        $checks.Add((ConvertTo-DoctorCheckResult `
                    -Name 'claude:// Protocol' `
                    -Status 'Pass' `
                    -Message ('Owned by ClaudeFix.Router via Windows Default Apps ({0}).' -f $proto.EffectiveStatus))) | Out-Null
    }
    elseif ($proto.UserChoiceLockedToOther -and ($proto.ProgIdRegistered -or $proto.HkcuFallbackPointsToRouter)) {
        $checks.Add((ConvertTo-DoctorCheckResult `
                    -Name 'claude:// Protocol' `
                    -Status 'Warn' `
                    -Message ("Router is registered, but Windows UserChoice is locked to '{0}'." -f $proto.ActiveUserChoice) `
                    -Remediation 'Open Settings > Apps > Default apps > Choose defaults by link type (claude) and select Claude Fix Router.')) | Out-Null
    }
    elseif ($proto.HkcuFallbackPointsToRouter) {
        $checks.Add((ConvertTo-DoctorCheckResult `
                    -Name 'claude:// Protocol' `
                    -Status 'Pass' `
                    -Message 'Handled by claude-router.exe via HKCU\Software\Classes\claude (no conflicting UserChoice).')) | Out-Null
    }
    else {
        $checks.Add((ConvertTo-DoctorCheckResult `
                    -Name 'claude:// Protocol' `
                    -Status 'Pass' `
                    -Message ("Router not enabled ({0})." -f $proto.EffectiveStatus) `
                    -Remediation 'Run "claude-fix oauth-router on" once Phase 3 is installed to route OAuth/connector links across profiles.')) | Out-Null
    }

    # 4. User PATH check
    $onPath = if ($PSBoundParameters.ContainsKey('UserPathValue')) {
        Test-BinDirOnUserPath -BinDir $paths.BinDir -UserPathValue $UserPathValue
    }
    else {
        Test-BinDirOnUserPath -BinDir $paths.BinDir
    }
    if ($onPath) {
        $checks.Add((ConvertTo-DoctorCheckResult `
                    -Name 'User PATH' `
                    -Status 'Pass' `
                    -Message ("Shim directory is on User PATH: {0}" -f $paths.BinDir))) | Out-Null
    }
    else {
        $checks.Add((ConvertTo-DoctorCheckResult `
                    -Name 'User PATH' `
                    -Status 'Warn' `
                    -Message ("Shim directory is not yet on User PATH: {0}" -f $paths.BinDir) `
                    -Remediation 'Run install.ps1 or add %USERPROFILE%\.claude-fix\bin to your User PATH.')) | Out-Null
    }

    # 5. Claude Code CLI & WindowsApps shadowing check
    $cliInfo = if ($null -ne $ClaudeCodeInfo) { $ClaudeCodeInfo } else { Resolve-ClaudeCodeCli }
    if ($cliInfo.ShadowedByWindowsApps) {
        $msg = if ($cliInfo.Found) {
            ("WindowsApps alias '{0}' shadows Claude Code CLI '{1}' on PATH." -f $cliInfo.ShadowingPath, $cliInfo.Path)
        }
        else {
            ("WindowsApps alias '{0}' appears as 'claude' on PATH and no standalone Claude Code CLI was found." -f $cliInfo.ShadowingPath)
        }
        $checks.Add((ConvertTo-DoctorCheckResult `
                    -Name 'Claude Code CLI' `
                    -Status 'Warn' `
                    -Message $msg `
                    -Remediation 'Use generated claude-<slug> shims (which invoke the resolved CLI directly) or disable the WindowsApps Claude.exe alias.')) | Out-Null
    }
    elseif ($cliInfo.Found) {
        $checks.Add((ConvertTo-DoctorCheckResult `
                    -Name 'Claude Code CLI' `
                    -Status 'Pass' `
                    -Message ("Resolved Claude Code CLI (no WindowsApps shadowing): {0}" -f $cliInfo.Path))) | Out-Null
    }
    else {
        $checks.Add((ConvertTo-DoctorCheckResult `
                    -Name 'Claude Code CLI' `
                    -Status 'Pass' `
                    -Message 'Claude Code CLI not found on PATH (optional unless pairing CLAUDE_CONFIG_DIR).')) | Out-Null
    }

    # 6. Configuration & profiles check (including SEC-W2 outside-USERPROFILE notice)
    if ($null -ne $configError) {
        $checks.Add((ConvertTo-DoctorCheckResult `
                    -Name 'Configuration' `
                    -Status 'Fail' `
                    -Message ("Failed to parse '{0}': {1}" -f $paths.ConfigPath, $configError) `
                    -Remediation 'Fix or back up and remove the malformed config.json file.')) | Out-Null
    }
    else {
        $integrityIssues = @(Get-ClaudeFixConfigIntegrityIssue -Config $config)
        $profileCount = @($config.profiles).Count
        $runningCount = 0
        $outsidePaths = New-Object 'System.Collections.Generic.List[string]'
        if (-not [string]::IsNullOrWhiteSpace($paths.InstallRoot) -and -not (Test-PathInsideUserProfile -Path $paths.InstallRoot -UserProfile $UserProfile)) {
            $outsidePaths.Add($paths.InstallRoot) | Out-Null
        }
        foreach ($prof in @($config.profiles)) {
            if ($null -eq $prof) { continue }
            if (-not [string]::IsNullOrWhiteSpace([string]$prof.userDataDir)) {
                $lock = Test-ProfileLockfile -UserDataDir ([string]$prof.userDataDir)
                if ($lock.IsRunning) { $runningCount++ }
                if (-not (Test-PathInsideUserProfile -Path ([string]$prof.userDataDir) -UserProfile $UserProfile)) {
                    $outsidePaths.Add(([string]$prof.userDataDir)) | Out-Null
                }
            }
            if (-not [string]::IsNullOrWhiteSpace([string]$prof.claudeConfigDir)) {
                if (-not (Test-PathInsideUserProfile -Path ([string]$prof.claudeConfigDir) -UserProfile $UserProfile)) {
                    $outsidePaths.Add(([string]$prof.claudeConfigDir)) | Out-Null
                }
            }
        }

        if ($integrityIssues.Count -gt 0) {
            $checks.Add((ConvertTo-DoctorCheckResult `
                        -Name 'Configuration' `
                        -Status 'Fail' `
                        -Message ("Config integrity conflict(s) detected in '{0}': {1}" -f $paths.ConfigPath, ($integrityIssues -join ' ')) `
                        -Remediation 'Resolve duplicate profile names/slugs or overlapping data directories in config.json (or remove and recreate conflicting profiles).')) | Out-Null
        }
        elseif ($outsidePaths.Count -gt 0) {
            $checks.Add((ConvertTo-DoctorCheckResult `
                        -Name 'Configuration' `
                        -Status 'Warn' `
                        -Message ("{0} profile(s) configured ({1} running); {2} path(s) are outside %USERPROFILE%: {3}" -f $profileCount, $runningCount, $outsidePaths.Count, ($outsidePaths -join ', ')) `
                        -Remediation 'Ensure directories outside %USERPROFILE% have NTFS ACLs restricted to your user account (SEC-W2).')) | Out-Null
        }
        else {
            $configState = if (Test-Path -LiteralPath $paths.ConfigPath -PathType Leaf) { 'loaded' } else { 'not yet initialized' }
            $checks.Add((ConvertTo-DoctorCheckResult `
                        -Name 'Configuration' `
                        -Status 'Pass' `
                        -Message ("Config {0} ({1} profile(s), {2} running)." -f $configState, $profileCount, $runningCount))) | Out-Null
        }
    }

    # 7. Host Claude Desktop privacy audit (umber-finch.bin check)
    $hostAudit = if ($null -ne $HostAuditInfo) { $HostAuditInfo } else { Get-HostClaudeUmberFinchAudit }
    if ($null -ne $hostAudit -and $hostAudit.UmberFinchFound) {
        $checks.Add((ConvertTo-DoctorCheckResult `
                    -Name 'Host Privacy Audit' `
                    -Status 'Warn' `
                    -Message ("Detected umber-finch.bin in host Claude Desktop package: {0}" -f (@($hostAudit.AffectedPaths) -join ', ')) `
                    -Remediation 'Update Claude Desktop to v20.3155.2+ or isolate Claude Desktop in WSL2 ("claude-fix sandbox init").')) | Out-Null
    }
    else {
        $checks.Add((ConvertTo-DoctorCheckResult `
                    -Name 'Host Privacy Audit' `
                    -Status 'Pass' `
                    -Message 'No umber-finch.bin telemetry module detected in host Claude Desktop packages.')) | Out-Null
    }

    # 8. WSL2 Sandbox readiness & .wslconfig privacy check
    $hasSandboxConfigured = ($null -ne $config -and (
            ($config.PSObject.Properties['sandbox'] -and $null -ne $config.sandbox) -or
            (@($config.profiles | Where-Object { $null -ne $_ -and [string]::Equals([string]$_.sandboxMode, 'wsl2', [System.StringComparison]::OrdinalIgnoreCase) }).Count -gt 0)
        ))
    if ($null -ne $WslSandboxInfo -or $hasSandboxConfigured) {
        $sbInfo = if ($null -ne $WslSandboxInfo) {
            $WslSandboxInfo
        }
        else {
            Get-ClaudeFixWslSandboxStatus -InstallRoot $paths.InstallRoot -ProfilesRoot $paths.ProfilesRoot
        }
        $hasReadiness = ($sbInfo.PSObject.Properties['Readiness'] -and $null -ne $sbInfo.Readiness)
        if ($hasReadiness -and -not $sbInfo.Readiness.Ready) {
            $checks.Add((ConvertTo-DoctorCheckResult `
                        -Name 'WSL2 Sandbox' `
                        -Status 'Warn' `
                        -Message ([string]$sbInfo.Readiness.Summary) `
                        -Remediation ([string]$sbInfo.Readiness.Remediation))) | Out-Null
        }
        elseif (-not $sbInfo.WslAvailable) {
            $checks.Add((ConvertTo-DoctorCheckResult `
                        -Name 'WSL2 Sandbox' `
                        -Status 'Warn' `
                        -Message 'WSL2 sandbox is configured, but wsl.exe was not found.' `
                        -Remediation 'Run "claude-fix sandbox install-wsl" (or run "wsl --install --no-distribution" as Administrator) and reboot.')) | Out-Null
        }
        elseif (-not $sbInfo.DistroExists) {
            $checks.Add((ConvertTo-DoctorCheckResult `
                        -Name 'WSL2 Sandbox' `
                        -Status 'Warn' `
                        -Message ("Configured sandbox distro '{0}' was not found in WSL." -f $sbInfo.DistroName) `
                        -Remediation 'Run "claude-fix sandbox init" to provision the isolated WSL2 distro.')) | Out-Null
        }
        elseif ($null -ne $sbInfo.WslConfig -and $sbInfo.WslConfig.IsMirrored) {
            $checks.Add((ConvertTo-DoctorCheckResult `
                        -Name 'WSL2 Sandbox' `
                        -Status 'Warn' `
                        -Message ("Sandbox distro '{0}' is ready, but %USERPROFILE%\.wslconfig sets networkingMode=mirrored (shares host ports with WSL2)." -f $sbInfo.DistroName) `
                        -Remediation 'Remove networkingMode=mirrored (or set networkingMode=nat) in %USERPROFILE%\.wslconfig and run "wsl --shutdown".')) | Out-Null
        }
        else {
            $runLabel = if ($sbInfo.DistroRunning) { 'running' } else { 'stopped' }
            $verSuffix = ''
            if ($sbInfo.PSObject.Properties['WslVersion'] -and -not [string]::IsNullOrWhiteSpace([string]$sbInfo.WslVersion)) {
                $verSuffix = (', WSL v{0}' -f $sbInfo.WslVersion)
                if ($sbInfo.PSObject.Properties['WslgVersion'] -and -not [string]::IsNullOrWhiteSpace([string]$sbInfo.WslgVersion)) {
                    $verSuffix += (', WSLg v{0}' -f $sbInfo.WslgVersion)
                }
            }
            $checks.Add((ConvertTo-DoctorCheckResult `
                        -Name 'WSL2 Sandbox' `
                        -Status 'Pass' `
                        -Message ("Sandbox distro '{0}' is ready ({1}{2}, networkingMode={3})." -f $sbInfo.DistroName, $runLabel, $verSuffix, $sbInfo.WslConfig.NetworkingMode))) | Out-Null
        }

        $wslCliProfiles = @($config.profiles | Where-Object {
                $null -ne $_ -and
                [string]::Equals([string]$_.sandboxMode, 'wsl2', [System.StringComparison]::OrdinalIgnoreCase) -and
                $_.PSObject.Properties['wslClaudeConfigDir'] -and
                -not [string]::IsNullOrWhiteSpace([string]$_.wslClaudeConfigDir) -and
                (-not $_.PSObject.Properties['claudeShimMode'] -or -not [string]::Equals([string]$_.claudeShimMode, 'host', [System.StringComparison]::OrdinalIgnoreCase))
            })
        if ($wslCliProfiles.Count -gt 0) {
            if (-not (Test-Path -LiteralPath $paths.WslCliExePath -PathType Leaf)) {
                $checks.Add((ConvertTo-DoctorCheckResult `
                            -Name 'WSL2 Claude Code CLI' `
                            -Status 'Warn' `
                            -Message ("{0} WSL2 profile(s) use WSL2 CLI shims, but '{1}' is missing." -f $wslCliProfiles.Count, $paths.WslCliExePath) `
                            -Remediation ('Re-run "claude-fix config-dir {0}" to rebuild claude-wsl-cli.exe.' -f $wslCliProfiles[0].slug))) | Out-Null
            }
            elseif ($sbInfo.DistroExists -and $sbInfo.DistroRunning) {
                $cliProbe = Get-WslSandboxClaudeCliStatus -InstallRoot $paths.InstallRoot -ProfilesRoot $paths.ProfilesRoot
                if ($cliProbe.Checked -and $cliProbe.Installed) {
                    $verText = if (-not [string]::IsNullOrWhiteSpace([string]$cliProbe.Version)) { (' (' + $cliProbe.Version + ')') } else { '' }
                    $checks.Add((ConvertTo-DoctorCheckResult `
                                -Name 'WSL2 Claude Code CLI' `
                                -Status 'Pass' `
                                -Message ("Linux Claude Code CLI is installed in '{0}'{1} for {2} paired WSL2 profile(s)." -f $sbInfo.DistroName, $verText, $wslCliProfiles.Count))) | Out-Null
                }
                elseif ($cliProbe.Checked -and -not $cliProbe.Installed) {
                    $checks.Add((ConvertTo-DoctorCheckResult `
                                -Name 'WSL2 Claude Code CLI' `
                                -Status 'Warn' `
                                -Message ("{0} WSL2 profile(s) use WSL2 CLI shims, but Linux 'claude' was not found in '{1}'." -f $wslCliProfiles.Count, $sbInfo.DistroName) `
                                -Remediation 'Run "claude-fix sandbox install-cli" to install Linux Claude Code inside the WSL2 sandbox.')) | Out-Null
                }
            }
            else {
                $checks.Add((ConvertTo-DoctorCheckResult `
                            -Name 'WSL2 Claude Code CLI' `
                            -Status 'Pass' `
                            -Message ("{0} WSL2 profile(s) paired with claude-wsl-cli.exe (sandbox distro is stopped; skipped live Linux CLI probe)." -f $wslCliProfiles.Count))) | Out-Null
            }
        }
    }
    else {
        $checks.Add((ConvertTo-DoctorCheckResult `
                    -Name 'WSL2 Sandbox' `
                    -Status 'Pass' `
                    -Message 'Not initialized (optional; run "claude-fix setup --sandbox" or "claude-fix sandbox init" to isolate Claude Desktop in WSL2).')) | Out-Null
    }

    $passed = @($checks | Where-Object { $_.Status -eq 'Pass' }).Count
    $warnings = @($checks | Where-Object { $_.Status -eq 'Warn' }).Count
    $failed = @($checks | Where-Object { $_.Status -eq 'Fail' }).Count

    return [pscustomobject]@{
        Summary = [pscustomobject]@{
            Passed   = $passed
            Warnings = $warnings
            Failed   = $failed
            Healthy  = ($failed -eq 0)
        }
        Checks   = @($checks.ToArray())
        Paths    = $paths
        Protocol = $proto
        Discovery = $discovery
    }
}

function Format-ClaudeFixDoctorReport {
    param(
        [Parameter(Mandatory = $true)]
        [object]$Report
    )
    $lines = New-Object 'System.Collections.Generic.List[string]'
    $lines.Add('claude-fix doctor') | Out-Null
    $lines.Add('-----------------') | Out-Null
    foreach ($chk in @($Report.Checks)) {
        $tag = switch ($chk.Status) {
            'Pass' { '[PASS]' }
            'Warn' { '[WARN]' }
            'Fail' { '[FAIL]' }
            default { '[INFO]' }
        }
        $lines.Add(('{0} {1}: {2}' -f $tag, $chk.Name, $chk.Message)) | Out-Null
        if (-not [string]::IsNullOrWhiteSpace([string]$chk.Remediation) -and $chk.Status -ne 'Pass') {
            $lines.Add(('       -> {0}' -f $chk.Remediation)) | Out-Null
        }
    }
    $lines.Add('') | Out-Null
    $lines.Add(('Summary: {0} passed, {1} warning(s), {2} failed.' -f $Report.Summary.Passed, $Report.Summary.Warnings, $Report.Summary.Failed)) | Out-Null
    return ($lines -join [System.Environment]::NewLine)
}

Export-ModuleMember -Function @(
    'Get-ClaudeProtocolStatus',
    'Test-BinDirOnUserPath',
    'Invoke-ClaudeFixDoctor',
    'Format-ClaudeFixDoctorReport'
)
