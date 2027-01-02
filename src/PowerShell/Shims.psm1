# Copyright (c) 2026 Shazron Abdullah (shaztechio)
# SPDX-License-Identifier: MIT

<#
.SYNOPSIS
    Claude Code CLI pairing shims (claude-<slug>.cmd / .ps1) and main claude-fix shims.
    Enforces strict slug validation, absolute CLI resolution, and shell-safe quoting (SEC-W3).
#>

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

foreach ($siblingModule in @('Config', 'ClaudeDiscovery', 'Compiler')) {
    if (-not (Get-Module -Name $siblingModule)) {
        Import-Module (Join-Path $PSScriptRoot ($siblingModule + '.psm1')) -Global
    }
}

function Test-SafeShimPath {
    param(
        [AllowNull()]
        [AllowEmptyString()]
        [string]$Path
    )
    if ([string]::IsNullOrWhiteSpace($Path)) {
        return $false
    }
    if ($Path.IndexOfAny([char[]]@([char]0, [char]10, [char]13, '"')) -ge 0) {
        return $false
    }
    try {
        if (-not [System.IO.Path]::IsPathRooted($Path)) {
            return $false
        }
        $full = [System.IO.Path]::GetFullPath($Path)
        # Reject drive roots (e.g. C:\) whose trailing backslash escapes closing quotes under Win32 argv parsing.
        if ($full -match '^[A-Za-z]:[\\/]?$') {
            return $false
        }
        return $true
    }
    catch {
        Write-Verbose ("Invalid shim path '{0}': {1}" -f $Path, $_.Exception.Message)
        return $false
    }
}

function ConvertTo-CmdSafeString {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Value
    )
    if (-not (Test-SafeShimPath -Path $Value)) {
        throw ("Path '{0}' is not a valid rooted path safe for shim generation (SEC-W3)." -f $Value)
    }
    $normalized = Format-NormalizedPath -Path ([System.IO.Path]::GetFullPath($Value))
    if ($normalized.EndsWith('\')) {
        throw ("Path '{0}' ends with a trailing backslash and is unsafe for shim generation (SEC-09)." -f $Value)
    }
    # Inside double-quoted cmd.exe strings with DisableDelayedExpansion enabled,
    # doubling % prevents environment-variable expansion injection.
    return $normalized.Replace('%', '%%')
}

function ConvertTo-PsSingleQuotedLiteral {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Value
    )
    if (-not (Test-SafeShimPath -Path $Value)) {
        throw ("Path '{0}' is not a valid rooted path safe for shim generation (SEC-W3)." -f $Value)
    }
    $normalized = Format-NormalizedPath -Path ([System.IO.Path]::GetFullPath($Value))
    return $normalized.Replace("'", "''")
}

function Write-ShimTextFile {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path,

        [Parameter(Mandatory = $true)]
        [string]$Content,

        [switch]$UseUtf8Bom
    )
    $fullPath = [System.IO.Path]::GetFullPath($Path)
    $parent = Split-Path -Path $fullPath -Parent
    if (-not [string]::IsNullOrWhiteSpace($parent) -and -not (Test-Path -LiteralPath $parent)) {
        New-Item -ItemType Directory -Path $parent -Force | Out-Null
    }
    $enc = New-Object System.Text.UTF8Encoding([bool]$UseUtf8Bom)
    [System.IO.File]::WriteAllText($fullPath, $Content, $enc)
}

function New-ProfileCliShim {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)]
        [string]$Slug,

        [Parameter(Mandatory = $true)]
        [string]$ClaudeConfigDir,

        [string]$BinDir = (Get-ClaudeFixPath).BinDir,

        [string]$CliPath = ''
    )
    if (-not (Test-ValidProfileSlug -Slug $Slug)) {
        throw ("Refusing to generate shim for invalid profile slug '{0}' (must match ^[a-z0-9][a-z0-9-]{{0,62}}$)." -f $Slug)
    }

    $resolvedCli = $CliPath
    if ([string]::IsNullOrWhiteSpace($resolvedCli)) {
        $cliLookup = Resolve-ClaudeCodeCli
        if (-not $cliLookup.Found) {
            throw 'Could not resolve the Claude Code CLI on PATH (excluding WindowsApps aliases). Install Claude Code CLI or pass --cli-path <Path>.'
        }
        $resolvedCli = $cliLookup.Path
    }

    if (-not (Test-SafeShimPath -Path $resolvedCli)) {
        throw ("Resolved Claude Code CLI path is invalid or unsafe: '{0}'" -f $resolvedCli)
    }
    if (-not (Test-SafeShimPath -Path $ClaudeConfigDir)) {
        throw ("CLAUDE_CONFIG_DIR path is invalid or unsafe: '{0}'" -f $ClaudeConfigDir)
    }

    $isBatchCli = ($resolvedCli -match '\.(cmd|bat)$')
    $isPs1Cli = ($resolvedCli -match '\.ps1$')
    if ($isBatchCli -and ($resolvedCli.Contains('%') -or $resolvedCli.Contains('^'))) {
        throw ("Batch CLI path '{0}' contains '%' or '^', which cmd.exe CALL re-expands unsafely (SEC-09)." -f $resolvedCli)
    }

    $cmdConfigDir = ConvertTo-CmdSafeString -Value $ClaudeConfigDir
    $cmdCliPath = ConvertTo-CmdSafeString -Value $resolvedCli
    $psConfigDir = ConvertTo-PsSingleQuotedLiteral -Value $ClaudeConfigDir
    $psCliPath = ConvertTo-PsSingleQuotedLiteral -Value $resolvedCli

    $cmdInvoke = if ($isBatchCli) {
        'call "{0}" %*' -f $cmdCliPath
    }
    elseif ($isPs1Cli) {
        '"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File "{0}" %*' -f $cmdCliPath
    }
    else {
        '"{0}" %*' -f $cmdCliPath
    }

    $cmdContent = @(
        '@echo off',
        'rem Copyright (c) 2026 Shazron Abdullah (shaztechio)',
        'rem SPDX-License-Identifier: MIT',
        'setlocal DisableDelayedExpansion',
        ('set "CLAUDE_CONFIG_DIR={0}"' -f $cmdConfigDir),
        $cmdInvoke,
        'exit /b %ERRORLEVEL%',
        ''
    ) -join "`r`n"

    $psContent = @(
        '# Copyright (c) 2026 Shazron Abdullah (shaztechio)',
        '# SPDX-License-Identifier: MIT',
        '',
        'Set-StrictMode -Version Latest',
        '$prevClaudeConfigDir = $env:CLAUDE_CONFIG_DIR',
        ('$env:CLAUDE_CONFIG_DIR = ''{0}''' -f $psConfigDir),
        'try {',
        ('    & ''{0}'' @args' -f $psCliPath),
        '    $code = if ($null -ne $LASTEXITCODE) { [int]$LASTEXITCODE } else { 0 }',
        '}',
        'finally {',
        '    if ($null -eq $prevClaudeConfigDir) {',
        '        Remove-Item Env:CLAUDE_CONFIG_DIR -ErrorAction SilentlyContinue',
        '    }',
        '    else {',
        '        $env:CLAUDE_CONFIG_DIR = $prevClaudeConfigDir',
        '    }',
        '}',
        'exit $code',
        ''
    ) -join "`r`n"

    $cmdPath = Join-Path $BinDir ('claude-{0}.cmd' -f $Slug)
    $psPath = Join-Path $BinDir ('claude-{0}.ps1' -f $Slug)

    if (-not $PSCmdlet.ShouldProcess($cmdPath, ('Generate Claude Code CLI shims for profile {0}' -f $Slug))) {
        return [pscustomobject]@{
            Slug            = $Slug
            CmdShimPath     = $cmdPath
            PsShimPath      = $psPath
            CliPath         = [System.IO.Path]::GetFullPath($resolvedCli)
            ClaudeConfigDir = [System.IO.Path]::GetFullPath($ClaudeConfigDir)
            Created         = $false
        }
    }

    Write-ShimTextFile -Path $cmdPath -Content $cmdContent
    Write-ShimTextFile -Path $psPath -Content $psContent -UseUtf8Bom

    return [pscustomobject]@{
        Slug            = $Slug
        CmdShimPath     = $cmdPath
        PsShimPath      = $psPath
        CliPath         = [System.IO.Path]::GetFullPath($resolvedCli)
        ClaudeConfigDir = [System.IO.Path]::GetFullPath($ClaudeConfigDir)
        Created         = $true
    }
}

function Remove-ProfileCliShim {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)]
        [string]$Slug,

        [string]$BinDir = (Get-ClaudeFixPath).BinDir
    )
    if (-not (Test-ValidProfileSlug -Slug $Slug)) {
        throw ("Invalid profile slug '{0}'." -f $Slug)
    }

    $removed = New-Object 'System.Collections.Generic.List[string]'
    foreach ($ext in @('.cmd', '.ps1')) {
        $shimPath = Join-Path $BinDir ('claude-{0}{1}' -f $Slug, $ext)
        if (Test-Path -LiteralPath $shimPath -PathType Leaf) {
            if ($PSCmdlet.ShouldProcess($shimPath, ('Remove Claude Code CLI shim for {0}' -f $Slug))) {
                Remove-Item -LiteralPath $shimPath -Force
                $removed.Add($shimPath) | Out-Null
            }
        }
    }

    return [pscustomobject]@{
        Slug         = $Slug
        RemovedPaths = @($removed.ToArray())
    }
}

function New-ClaudeFixMainShim {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)]
        [string]$EntryPointScriptPath,

        [string]$BinDir = (Get-ClaudeFixPath).BinDir
    )
    if (-not (Test-SafeShimPath -Path $EntryPointScriptPath)) {
        throw ("EntryPointScriptPath is invalid or unsafe: '{0}'" -f $EntryPointScriptPath)
    }

    $cmdEntry = ConvertTo-CmdSafeString -Value $EntryPointScriptPath
    $psEntry = ConvertTo-PsSingleQuotedLiteral -Value $EntryPointScriptPath

    $cmdContent = @(
        '@echo off',
        'rem Copyright (c) 2026 Shazron Abdullah (shaztechio)',
        'rem SPDX-License-Identifier: MIT',
        'setlocal DisableDelayedExpansion',
        ('"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File "{0}" %*' -f $cmdEntry),
        'exit /b %ERRORLEVEL%',
        ''
    ) -join "`r`n"

    $psContent = @(
        '# Copyright (c) 2026 Shazron Abdullah (shaztechio)',
        '# SPDX-License-Identifier: MIT',
        '',
        'Set-StrictMode -Version Latest',
        ('& ''{0}'' @args' -f $psEntry),
        'exit $(if ($null -ne $LASTEXITCODE) { [int]$LASTEXITCODE } else { 0 })',
        ''
    ) -join "`r`n"

    $cmdPath = Join-Path $BinDir 'claude-fix.cmd'
    $psPath = Join-Path $BinDir 'claude-fix.ps1'

    if (-not $PSCmdlet.ShouldProcess($cmdPath, 'Generate main claude-fix CLI shims')) {
        return [pscustomobject]@{
            CmdShimPath = $cmdPath
            PsShimPath  = $psPath
            Created     = $false
        }
    }

    Write-ShimTextFile -Path $cmdPath -Content $cmdContent
    Write-ShimTextFile -Path $psPath -Content $psContent -UseUtf8Bom

    return [pscustomobject]@{
        CmdShimPath = $cmdPath
        PsShimPath  = $psPath
        Created     = $true
    }
}

function Add-ClaudeFixPathSegment {
    param(
        [AllowNull()]
        [AllowEmptyString()]
        [string]$PathValue,

        [Parameter(Mandatory = $true)]
        [string]$EntryToAdd
    )
    $entryRawNorm = Format-NormalizedPath -Path $EntryToAdd
    $entryExpNorm = Format-NormalizedPath -Path ([System.Environment]::ExpandEnvironmentVariables($EntryToAdd))

    $segments = New-Object 'System.Collections.Generic.List[string]'
    $alreadyPresent = $false

    if (-not [string]::IsNullOrEmpty($PathValue)) {
        foreach ($seg in ($PathValue -split ';')) {
            if ([string]::IsNullOrWhiteSpace($seg)) {
                continue
            }
            $segRawNorm = Format-NormalizedPath -Path $seg
            $segExpNorm = Format-NormalizedPath -Path ([System.Environment]::ExpandEnvironmentVariables($seg))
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

function Send-UserPathBroadcast {
    try {
        if (-not ('ClaudeFixShims.NativeMethods' -as [type])) {
            Add-Type -Namespace 'ClaudeFixShims' -Name 'NativeMethods' -MemberDefinition @'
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
        $null = [ClaudeFixShims.NativeMethods]::SendMessageTimeout(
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

function Initialize-ClaudeFixUserPath {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [string]$BinDir = (Get-ClaudeFixPath).BinDir,

        [string]$EnvironmentSubKey = 'Environment',

        [switch]$Force
    )
    if ([string]::IsNullOrWhiteSpace($BinDir)) {
        return [pscustomobject]@{
            Changed            = $false
            Skipped            = $true
            SessionPathUpdated = $false
            Entry              = ''
            ValueKind          = $null
        }
    }

    $defaultBinDir = Format-NormalizedPath -Path (Join-Path $env:USERPROFILE '.claude-fix\bin')
    $normBin = Format-NormalizedPath -Path ([System.IO.Path]::GetFullPath($BinDir))
    $isDefaultBin = [string]::Equals($normBin, $defaultBinDir, [System.StringComparison]::OrdinalIgnoreCase)
    $customSubKey = $PSBoundParameters.ContainsKey('EnvironmentSubKey') -and -not [string]::Equals($EnvironmentSubKey, 'Environment', [System.StringComparison]::OrdinalIgnoreCase)

    # Guard against modifying the real user's PATH during isolated tests unless explicitly requested.
    if (-not $isDefaultBin -and -not $customSubKey -and -not $Force) {
        return [pscustomobject]@{
            Changed            = $false
            Skipped            = $true
            SessionPathUpdated = $false
            Entry              = $normBin
            ValueKind          = $null
        }
    }

    $entryToken = if ($isDefaultBin) { '%USERPROFILE%\.claude-fix\bin' } else { $normBin }
    $changed = $false
    $valueKind = 'ExpandString'
    $sessionPathUpdated = $false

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
        $valueKind = $kind.ToString()

        $updated = Add-ClaudeFixPathSegment -PathValue ([string]$currentVal) -EntryToAdd $entryToken
        if ($updated.Changed) {
            if ($PSCmdlet.ShouldProcess(('HKCU:\{0} [Path]' -f $EnvironmentSubKey), ('Add {0} to User PATH' -f $entryToken))) {
                $envKey.SetValue('Path', $updated.Value, $kind)
                $changed = $true
                if (-not $customSubKey) {
                    Send-UserPathBroadcast
                }
            }
        }
    }
    finally {
        $envKey.Dispose()
    }

    if (-not $WhatIfPreference -and -not $customSubKey) {
        $sessionCheck = Add-ClaudeFixPathSegment -PathValue $env:PATH -EntryToAdd $normBin
        if ($sessionCheck.Changed) {
            $env:PATH = $sessionCheck.Value
            $sessionPathUpdated = $true
        }
    }

    return [pscustomobject]@{
        Changed            = $changed
        Skipped            = $false
        SessionPathUpdated = $sessionPathUpdated
        Entry              = $entryToken
        ValueKind          = $valueKind
    }
}

function New-ClaudeFixWslCliBinary {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [string]$InstallRoot = (Join-Path $env:USERPROFILE '.claude-fix'),

        [string]$ProfilesRoot = (Join-Path $env:APPDATA 'Claude-Profiles'),

        [string]$CSharpSourceRoot = (Join-Path (Split-Path -Path $PSScriptRoot -Parent) 'CSharp'),

        [switch]$Force
    )
    $paths = Get-ClaudeFixPath -InstallRoot $InstallRoot -ProfilesRoot $ProfilesRoot
    $sharedDir = Join-Path $CSharpSourceRoot 'Shared'
    $wslCliProgram = Join-Path $CSharpSourceRoot 'WslCli\Program.cs'

    if (-not (Test-Path -LiteralPath $sharedDir -PathType Container)) {
        throw ("Shared C# source directory not found: '{0}'" -f $sharedDir)
    }
    if (-not (Test-Path -LiteralPath $wslCliProgram -PathType Leaf)) {
        throw ("WslCli C# entrypoint not found: '{0}'" -f $wslCliProgram)
    }

    $sharedSources = @(Get-ChildItem -LiteralPath $sharedDir -Filter '*.cs' -File | Sort-Object Name | Select-Object -ExpandProperty FullName)
    $allSources = @($sharedSources) + @($wslCliProgram)

    if (-not $Force -and (Test-CompiledBinaryUpToDate -BinaryPath $paths.WslCliExePath -SourceFiles $allSources)) {
        return [pscustomobject]@{
            OutputPath = $paths.WslCliExePath
            Compiled   = $false
            UpToDate   = $true
        }
    }

    if (-not $PSCmdlet.ShouldProcess($paths.WslCliExePath, 'Compile claude-wsl-cli.exe WSL2 shim proxy')) {
        return [pscustomobject]@{
            OutputPath = $paths.WslCliExePath
            Compiled   = $false
            UpToDate   = $false
        }
    }

    $null = Invoke-CscCompile `
        -SourceFiles $allSources `
        -OutputPath $paths.WslCliExePath `
        -Target 'exe' `
        -References @('System.Runtime.Serialization.dll', 'System.Xml.dll') `
        -Optimize

    return [pscustomobject]@{
        OutputPath = $paths.WslCliExePath
        Compiled   = $true
        UpToDate   = $false
    }
}

function New-ProfileWslCliShim {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)]
        [string]$Slug,

        [Parameter(Mandatory = $true)]
        [string]$WslCliExePath,

        [string]$InstallRoot = (Join-Path $env:USERPROFILE '.claude-fix'),

        [string]$BinDir = (Get-ClaudeFixPath).BinDir
    )
    if (-not (Test-ValidProfileSlug -Slug $Slug)) {
        throw ("Refusing to generate WSL shim for invalid profile slug '{0}' (must match ^[a-z0-9][a-z0-9-]{{0,62}}$)." -f $Slug)
    }
    if (-not (Test-SafeShimPath -Path $WslCliExePath)) {
        throw ("WslCliExePath is invalid or unsafe: '{0}'" -f $WslCliExePath)
    }
    if (-not (Test-SafeShimPath -Path $InstallRoot)) {
        throw ("InstallRoot is invalid or unsafe: '{0}'" -f $InstallRoot)
    }

    $cmdExe = ConvertTo-CmdSafeString -Value $WslCliExePath
    $cmdRoot = ConvertTo-CmdSafeString -Value $InstallRoot
    $psExe = ConvertTo-PsSingleQuotedLiteral -Value $WslCliExePath
    $psRoot = ConvertTo-PsSingleQuotedLiteral -Value $InstallRoot

    $cmdContent = @(
        '@echo off',
        'rem Copyright (c) 2026 Shazron Abdullah (shaztechio)',
        'rem SPDX-License-Identifier: MIT',
        'setlocal DisableDelayedExpansion',
        ('"{0}" --profile {1} --install-root "{2}" -- %*' -f $cmdExe, $Slug, $cmdRoot),
        'exit /b %ERRORLEVEL%',
        ''
    ) -join "`r`n"

    $psContent = @(
        '# Copyright (c) 2026 Shazron Abdullah (shaztechio)',
        '# SPDX-License-Identifier: MIT',
        '',
        'Set-StrictMode -Version Latest',
        ('& ''{0}'' --profile ''{1}'' --install-root ''{2}'' -- @args' -f $psExe, $Slug, $psRoot),
        'exit $(if ($null -ne $LASTEXITCODE) { [int]$LASTEXITCODE } else { 0 })',
        ''
    ) -join "`r`n"

    $cmdPath = Join-Path $BinDir ('claude-{0}.cmd' -f $Slug)
    $psPath = Join-Path $BinDir ('claude-{0}.ps1' -f $Slug)

    if (-not $PSCmdlet.ShouldProcess($cmdPath, ('Generate WSL2 Claude Code CLI shims for profile {0}' -f $Slug))) {
        return [pscustomobject]@{
            Slug        = $Slug
            ShimMode    = 'wsl2'
            CmdShimPath = $cmdPath
            PsShimPath  = $psPath
            CliPath     = [System.IO.Path]::GetFullPath($WslCliExePath)
            Created     = $false
        }
    }

    Write-ShimTextFile -Path $cmdPath -Content $cmdContent
    Write-ShimTextFile -Path $psPath -Content $psContent -UseUtf8Bom

    return [pscustomobject]@{
        Slug        = $Slug
        ShimMode    = 'wsl2'
        CmdShimPath = $cmdPath
        PsShimPath  = $psPath
        CliPath     = [System.IO.Path]::GetFullPath($WslCliExePath)
        Created     = $true
    }
}

function Set-ClaudeFixProfilePairing {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)]
        [string]$NameOrSlug,

        [AllowNull()]
        [AllowEmptyString()]
        [string]$ClaudeConfigDir = '',

        [switch]$HostCli,

        [string]$InstallRoot = (Join-Path $env:USERPROFILE '.claude-fix'),

        [string]$ProfilesRoot = (Join-Path $env:APPDATA 'Claude-Profiles'),

        [string]$CliPath = '',

        [string]$CSharpSourceRoot = (Join-Path (Split-Path -Path $PSScriptRoot -Parent) 'CSharp'),

        [string]$UserProfile = $env:USERPROFILE
    )
    $paths = Get-ClaudeFixPath -InstallRoot $InstallRoot -ProfilesRoot $ProfilesRoot
    $config = Get-ClaudeFixConfig -ConfigPath $paths.ConfigPath -ProfilesRoot $paths.ProfilesRoot
    $profileObj = Get-ClaudeFixProfile -Config $config -NameOrSlug $NameOrSlug
    if ($null -eq $profileObj) {
        throw ("Profile '{0}' not found." -f $NameOrSlug)
    }

    $isWslProfile = ($profileObj.PSObject.Properties['sandboxMode'] -and [string]::Equals([string]$profileObj.sandboxMode, 'wsl2', [System.StringComparison]::OrdinalIgnoreCase))
    $trimmedCfg = if ($null -eq $ClaudeConfigDir) { '' } else { $ClaudeConfigDir.Trim() }
    $clearing = [string]::Equals($trimmedCfg, 'default', [System.StringComparison]::OrdinalIgnoreCase) -or ((-not $isWslProfile -or $HostCli) -and [string]::IsNullOrWhiteSpace($trimmedCfg))
    $useWslShim = ($isWslProfile -and -not $HostCli -and -not $clearing)

    $wslUser = if ($config.PSObject.Properties['sandbox'] -and $null -ne $config.sandbox -and -not [string]::IsNullOrWhiteSpace([string]$config.sandbox.wslUser)) {
        [string]$config.sandbox.wslUser
    }
    else {
        'claude'
    }

    if (-not $PSCmdlet.ShouldProcess([string]$profileObj.slug, ('Update CLAUDE_CONFIG_DIR pairing for {0}' -f $profileObj.name))) {
        return [pscustomobject]@{
            Profile    = $profileObj
            Paired     = (-not $clearing)
            ShimMode   = if ($clearing) { $null } elseif ($useWslShim) { 'wsl2' } else { 'host' }
            ShimResult = $null
        }
    }

    $targetMode = if ($clearing) { 'auto' } elseif ($useWslShim) { 'wsl2' } else { 'host' }
    $updated = Set-ClaudeFixProfileConfigDir `
        -Config $config `
        -NameOrSlug ([string]$profileObj.slug) `
        -ClaudeConfigDir $ClaudeConfigDir `
        -ShimMode $targetMode `
        -WslUser $wslUser

    $shimResult = $null

    if ($clearing) {
        $shimResult = Remove-ProfileCliShim -Slug ([string]$updated.slug) -BinDir $paths.BinDir
    }
    elseif ($useWslShim) {
        $binRes = New-ClaudeFixWslCliBinary `
            -InstallRoot $paths.InstallRoot `
            -ProfilesRoot $paths.ProfilesRoot `
            -CSharpSourceRoot $CSharpSourceRoot `
            -WhatIf:$WhatIfPreference
        $shimResult = New-ProfileWslCliShim `
            -Slug ([string]$updated.slug) `
            -WslCliExePath $binRes.OutputPath `
            -InstallRoot $paths.InstallRoot `
            -BinDir $paths.BinDir
        if ($null -ne $shimResult -and $shimResult.Created) {
            $null = Initialize-ClaudeFixUserPath -BinDir $paths.BinDir -WhatIf:$WhatIfPreference
        }
    }
    else {
        if ($isWslProfile -and $HostCli) {
            Write-Warning ("Profile '{0}' runs Claude Desktop in WSL2 sandbox, but --host was specified: claude-{1} will run unsandboxed on the Windows host." -f $updated.name, $updated.slug)
        }
        $null = New-ProtectedDirectory -Path ([string]$updated.claudeConfigDir) -UserProfile $UserProfile
        $shimResult = New-ProfileCliShim `
            -Slug ([string]$updated.slug) `
            -ClaudeConfigDir ([string]$updated.claudeConfigDir) `
            -BinDir $paths.BinDir `
            -CliPath $CliPath
        if ($null -ne $shimResult -and $shimResult.Created) {
            $null = Initialize-ClaudeFixUserPath -BinDir $paths.BinDir -WhatIf:$WhatIfPreference
        }
    }

    Save-ClaudeFixConfig -Config $config -ConfigPath $paths.ConfigPath

    return [pscustomobject]@{
        Profile    = $updated
        Paired     = (-not $clearing)
        ShimMode   = if ($clearing) { $null } elseif ($useWslShim) { 'wsl2' } else { 'host' }
        ShimResult = $shimResult
    }
}

Export-ModuleMember -Function @(
    'Test-SafeShimPath',
    'New-ProfileCliShim',
    'New-ClaudeFixWslCliBinary',
    'New-ProfileWslCliShim',
    'Remove-ProfileCliShim',
    'New-ClaudeFixMainShim',
    'Add-ClaudeFixPathSegment',
    'Initialize-ClaudeFixUserPath',
    'Set-ClaudeFixProfilePairing'
)
