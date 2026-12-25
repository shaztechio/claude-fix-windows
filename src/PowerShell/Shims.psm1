# Copyright (c) 2026 Shazron Abdullah (shaztechio)
# SPDX-License-Identifier: MIT

<#
.SYNOPSIS
    Claude Code CLI pairing shims (claude-<slug>.cmd / .ps1) and main claude-fix shims.
    Enforces strict slug validation, absolute CLI resolution, and shell-safe quoting (SEC-W3).
#>

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

foreach ($siblingModule in @('Config', 'ClaudeDiscovery')) {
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

function Set-ClaudeFixProfilePairing {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)]
        [string]$NameOrSlug,

        [Parameter(Mandatory = $true)]
        [string]$ClaudeConfigDir,

        [string]$InstallRoot = (Join-Path $env:USERPROFILE '.claude-fix'),

        [string]$ProfilesRoot = (Join-Path $env:APPDATA 'Claude-Profiles'),

        [string]$CliPath = '',

        [string]$UserProfile = $env:USERPROFILE
    )
    $paths = Get-ClaudeFixPath -InstallRoot $InstallRoot -ProfilesRoot $ProfilesRoot
    $config = Get-ClaudeFixConfig -ConfigPath $paths.ConfigPath -ProfilesRoot $paths.ProfilesRoot
    $profileObj = Get-ClaudeFixProfile -Config $config -NameOrSlug $NameOrSlug
    if ($null -eq $profileObj) {
        throw ("Profile '{0}' not found." -f $NameOrSlug)
    }

    $clearing = [string]::IsNullOrWhiteSpace($ClaudeConfigDir) -or [string]::Equals($ClaudeConfigDir.Trim(), 'default', [System.StringComparison]::OrdinalIgnoreCase)

    if (-not $PSCmdlet.ShouldProcess([string]$profileObj.slug, ('Update CLAUDE_CONFIG_DIR pairing for {0}' -f $profileObj.name))) {
        return [pscustomobject]@{
            Profile    = $profileObj
            Paired     = (-not $clearing)
            ShimResult = $null
        }
    }

    $updated = Set-ClaudeFixProfileConfigDir -Config $config -NameOrSlug ([string]$profileObj.slug) -ClaudeConfigDir $ClaudeConfigDir
    $shimResult = $null

    if ($clearing) {
        $shimResult = Remove-ProfileCliShim -Slug ([string]$updated.slug) -BinDir $paths.BinDir
    }
    else {
        $null = New-ProtectedDirectory -Path ([string]$updated.claudeConfigDir) -UserProfile $UserProfile
        $shimResult = New-ProfileCliShim `
            -Slug ([string]$updated.slug) `
            -ClaudeConfigDir ([string]$updated.claudeConfigDir) `
            -BinDir $paths.BinDir `
            -CliPath $CliPath
    }

    Save-ClaudeFixConfig -Config $config -ConfigPath $paths.ConfigPath

    return [pscustomobject]@{
        Profile    = $updated
        Paired     = (-not $clearing)
        ShimResult = $shimResult
    }
}

Export-ModuleMember -Function @(
    'Test-SafeShimPath',
    'New-ProfileCliShim',
    'Remove-ProfileCliShim',
    'New-ClaudeFixMainShim',
    'Set-ClaudeFixProfilePairing'
)
