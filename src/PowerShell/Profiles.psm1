# Copyright (c) 2026 Shazron Abdullah (shaztechio)
# SPDX-License-Identifier: MIT

<#
.SYNOPSIS
    Profile lifecycle operations (create, remove, import-default) for claude-fix-windows.
#>

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

foreach ($siblingModule in @('Config', 'ClaudeDiscovery', 'Compiler', 'IconGenerator', 'Shortcuts', 'Shims')) {
    if (-not (Get-Module -Name $siblingModule)) {
        Import-Module (Join-Path $PSScriptRoot ($siblingModule + '.psm1')) -Global
    }
}

function Test-SafeProfilePurgePath {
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
        Write-Verbose ("Could not resolve purge path '{0}': {1}" -f $Path, $_.Exception.Message)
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

    $protected = Get-ProtectedSystemDirectoryPath -IncludeDefaultClaudeDir

    $normFullPrefix = $normFull + '\'
    foreach ($prot in $protected) {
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

    return $true
}

function Test-SafeManagedLauncherArtifact {
    param(
        [AllowNull()]
        [AllowEmptyString()]
        [string]$ArtifactPath,

        [Parameter(Mandatory = $true)]
        [string]$LaunchersDir,

        [Parameter(Mandatory = $true)]
        [string[]]$AllowedExtensions
    )
    if ([string]::IsNullOrWhiteSpace($ArtifactPath)) {
        return $false
    }
    if (-not (Test-PathWithinDirectory -Path $ArtifactPath -BaseDirectory $LaunchersDir)) {
        return $false
    }
    $ext = ([System.IO.Path]::GetExtension($ArtifactPath)).ToLowerInvariant()
    if ($AllowedExtensions -notcontains $ext) {
        return $false
    }
    if (Test-Path -LiteralPath $ArtifactPath) {
        try {
            $item = Get-Item -LiteralPath $ArtifactPath -Force -ErrorAction Stop
            if (($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
                return $false
            }
        }
        catch {
            return $false
        }
    }
    return $true
}

function Remove-ProfileDirectory {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)]
        [string]$LiteralPath,

        [Parameter(Mandatory = $true)]
        [string]$Reason
    )
    if (-not (Test-SafeProfilePurgePath -Path $LiteralPath)) {
        Write-Warning ("Refusing to delete unsafe or protected directory: '{0}'" -f $LiteralPath)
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

    # Detach nested directory junctions/reparse points before recursive removal (PS 5.1 safety, SEC-01).
    $stack = New-Object 'System.Collections.Generic.Stack[string]'
    $stack.Push($fullPath)
    while ($stack.Count -gt 0) {
        $curr = $stack.Pop()
        $children = @(Get-ChildItem -LiteralPath $curr -Directory -Force -ErrorAction Stop)
        foreach ($child in $children) {
            if (($child.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
                [System.IO.Directory]::Delete($child.FullName, $false)
            }
            else {
                $stack.Push($child.FullName)
            }
        }
    }

    Remove-Item -LiteralPath $fullPath -Recurse -Force
    return $true
}

function Test-HasProfileStateFile {
    param(
        [Parameter(Mandatory = $true)]
        [string]$DirectoryPath
    )
    if (-not (Test-Path -LiteralPath $DirectoryPath -PathType Container)) {
        return $false
    }
    foreach ($marker in @('Local State', 'Preferences', 'config.json', 'claude_desktop_config.json')) {
        if (Test-Path -LiteralPath (Join-Path $DirectoryPath $marker) -PathType Leaf) {
            return $true
        }
    }
    return $false
}

function Find-DefaultClaudeDataDir {
    param(
        [string]$LocalAppData = $env:LOCALAPPDATA,

        [string]$AppData = $env:APPDATA
    )
    # 1. Current MSIX Claude-Data layout (%LOCALAPPDATA%\Claude-Data\claude_*)
    if (-not [string]::IsNullOrWhiteSpace($LocalAppData)) {
        $claudeDataRoot = Join-Path $LocalAppData 'Claude-Data'
        if (Test-Path -LiteralPath $claudeDataRoot -PathType Container) {
            $pkgDataDirs = @(Get-ChildItem -LiteralPath $claudeDataRoot -Directory -Filter 'claude*' -ErrorAction SilentlyContinue | Sort-Object LastWriteTimeUtc -Descending)
            foreach ($dir in $pkgDataDirs) {
                if (Test-HasProfileStateFile -DirectoryPath $dir.FullName) {
                    return [pscustomobject]@{
                        Found = $true
                        Kind  = 'MsixClaudeData'
                        Path  = (Format-NormalizedPath -Path $dir.FullName)
                    }
                }
            }
        }

        # 2. Older MSIX LocalCache\Roaming\Claude layout (skip migrated folders containing only .user-data-left.*)
        $packagesRoot = Join-Path $LocalAppData 'Packages'
        if (Test-Path -LiteralPath $packagesRoot -PathType Container) {
            $pkgDirs = @(Get-ChildItem -LiteralPath $packagesRoot -Directory -Filter '*Claude*' -ErrorAction SilentlyContinue)
            foreach ($pdir in $pkgDirs) {
                $roamingCandidate = Join-Path $pdir.FullName 'LocalCache\Roaming\Claude'
                if (Test-HasProfileStateFile -DirectoryPath $roamingCandidate) {
                    return [pscustomobject]@{
                        Found = $true
                        Kind  = 'MsixLocalCache'
                        Path  = (Format-NormalizedPath -Path $roamingCandidate)
                    }
                }
            }
        }
    }

    # 3. Legacy standalone installer (%APPDATA%\Claude)
    if (-not [string]::IsNullOrWhiteSpace($AppData)) {
        $legacyDir = Join-Path $AppData 'Claude'
        if (Test-HasProfileStateFile -DirectoryPath $legacyDir) {
            return [pscustomobject]@{
                Found = $true
                Kind  = 'LegacyAppData'
                Path  = (Format-NormalizedPath -Path $legacyDir)
            }
        }
    }

    return [pscustomobject]@{
        Found = $false
        Kind  = $null
        Path  = $null
    }
}

function ConvertTo-ProfileExtendedPath {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path
    )
    if ($Path.StartsWith('\\?\', [System.StringComparison]::Ordinal)) {
        return $Path
    }
    if ($Path.Length -lt 240) {
        return $Path
    }
    if ($Path.StartsWith('\\', [System.StringComparison]::Ordinal)) {
        return ('\\?\UNC\' + $Path.Substring(2))
    }
    return ('\\?\' + $Path)
}

function Copy-ProfileDataDirectory {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)]
        [string]$SourceDir,

        [Parameter(Mandatory = $true)]
        [string]$DestinationDir
    )
    $fullSrc = Format-NormalizedPath -Path ([System.IO.Path]::GetFullPath($SourceDir))
    $fullDst = Format-NormalizedPath -Path ([System.IO.Path]::GetFullPath($DestinationDir))

    if (-not (Test-Path -LiteralPath $fullSrc -PathType Container)) {
        throw ("Source profile directory does not exist: '{0}'" -f $fullSrc)
    }
    if ([string]::Equals($fullSrc, $fullDst, [System.StringComparison]::OrdinalIgnoreCase)) {
        throw 'Source and destination profile directories must be different.'
    }
    if ($fullDst.StartsWith(($fullSrc + '\'), [System.StringComparison]::OrdinalIgnoreCase)) {
        throw 'Destination profile directory cannot be inside the source directory.'
    }

    if (-not $PSCmdlet.ShouldProcess($fullDst, ('Copy default Claude profile data from {0}' -f $fullSrc))) {
        return [pscustomobject]@{
            FilesCopied = 0
            Skipped     = @()
        }
    }

    $skipFileNames = @('lockfile', 'SingletonLock', 'SingletonCookie', 'SingletonSocket')
    $filesCopied = 0
    $skipped = New-Object 'System.Collections.Generic.List[string]'

    $null = [System.IO.Directory]::CreateDirectory((ConvertTo-ProfileExtendedPath -Path $fullDst))

    $dirQueue = New-Object 'System.Collections.Generic.Queue[string]'
    $dirQueue.Enqueue('')

    while ($dirQueue.Count -gt 0) {
        $relDir = $dirQueue.Dequeue()
        $currSrc = if ([string]::IsNullOrEmpty($relDir)) { $fullSrc } else { Join-Path $fullSrc $relDir }
        $currDst = if ([string]::IsNullOrEmpty($relDir)) { $fullDst } else { Join-Path $fullDst $relDir }

        $null = [System.IO.Directory]::CreateDirectory((ConvertTo-ProfileExtendedPath -Path $currDst))

        $entries = @()
        try {
            $dirInfo = New-Object System.IO.DirectoryInfo((ConvertTo-ProfileExtendedPath -Path $currSrc))
            $entries = @($dirInfo.GetFileSystemInfos())
        }
        catch {
            Write-Warning ("Skipped unreadable directory '{0}': {1}" -f $relDir, $_.Exception.Message)
            continue
        }

        foreach ($entry in $entries) {
            if (($entry.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
                $skipped.Add($entry.FullName) | Out-Null
                continue
            }

            $childRel = if ([string]::IsNullOrEmpty($relDir)) { $entry.Name } else { Join-Path $relDir $entry.Name }
            if ($entry -is [System.IO.DirectoryInfo]) {
                $dirQueue.Enqueue($childRel)
            }
            else {
                if ($skipFileNames -contains $entry.Name) {
                    $skipped.Add($childRel) | Out-Null
                    continue
                }
                $srcFile = Join-Path $currSrc $entry.Name
                $dstFile = Join-Path $currDst $entry.Name
                try {
                    [System.IO.File]::Copy(
                        (ConvertTo-ProfileExtendedPath -Path $srcFile),
                        (ConvertTo-ProfileExtendedPath -Path $dstFile),
                        $true
                    )
                    $filesCopied++
                }
                catch {
                    Write-Warning ("Skipped locked or unreadable file '{0}': {1}" -f $childRel, $_.Exception.Message)
                    $skipped.Add($childRel) | Out-Null
                }
            }
        }
    }

    return [pscustomobject]@{
        FilesCopied = $filesCopied
        Skipped     = @($skipped.ToArray())
    }
}

function Invoke-BuildProfileArtifact {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)]
        [object]$ProfileObject,

        [Parameter(Mandatory = $true)]
        [string]$CSharpSourceRoot,

        [string]$StartMenuProgramsDir = ([System.Environment]::GetFolderPath('Programs')),

        [string]$DesktopDir = ([System.Environment]::GetFolderPath('Desktop')),

        [string]$CustomIconPath = '',

        [string]$IconLabel = '',

        [switch]$KeepExistingIcon,

        [switch]$NoDesktop
    )
    $sharedDir = Join-Path $CSharpSourceRoot 'Shared'
    $launcherProgram = Join-Path $CSharpSourceRoot 'Launcher\Program.cs'
    $sharedSources = @(Get-ChildItem -LiteralPath $sharedDir -Filter '*.cs' -File | Sort-Object Name | Select-Object -ExpandProperty FullName)
    $sourceFiles = @($sharedSources) + @($launcherProgram)

    $iconRes = $null
    $compileRes = $null
    $shortcutRes = $null

    if ($PSCmdlet.ShouldProcess([string]$ProfileObject.launcherExePath, ('Build icon, launcher WinExe, and shortcuts for profile {0}' -f $ProfileObject.slug))) {
        $launchersDir = Split-Path -Path ([string]$ProfileObject.launcherExePath) -Parent
        if (-not [string]::IsNullOrWhiteSpace($launchersDir) -and -not (Test-Path -LiteralPath $launchersDir)) {
            New-Item -ItemType Directory -Path $launchersDir -Force | Out-Null
        }

        $stagingIcon = Join-Path $launchersDir ('claude-{0}.{1}.tmp.ico' -f $ProfileObject.slug, ([guid]::NewGuid().ToString('N')))
        $generatedNewIcon = $false

        try {
            if (-not [string]::IsNullOrWhiteSpace($CustomIconPath)) {
                $iconRes = ConvertTo-ProfileIconFromImage `
                    -SourcePath $CustomIconPath `
                    -OutputPath $stagingIcon
                $generatedNewIcon = $true
            }
            elseif (-not $KeepExistingIcon -or -not (Test-Path -LiteralPath ([string]$ProfileObject.iconPath) -PathType Leaf)) {
                $badgeLabel = if (-not [string]::IsNullOrWhiteSpace($IconLabel)) { $IconLabel } else { [string]$ProfileObject.name }
                $iconRes = New-ProfileIcon `
                    -OutputPath $stagingIcon `
                    -Label $badgeLabel `
                    -Color ([string]$ProfileObject.color)
                $generatedNewIcon = $true
            }

            if ($generatedNewIcon -and (Test-Path -LiteralPath $stagingIcon -PathType Leaf)) {
                # Content-hashed filename busts Windows Explorer / Taskbar icon cache immediately.
                $hash8 = (Get-FileHash -LiteralPath $stagingIcon -Algorithm SHA256).Hash.Substring(0, 8).ToLowerInvariant()
                $versionedIconPath = Join-Path $launchersDir ('claude-{0}-{1}.ico' -f $ProfileObject.slug, $hash8)

                if (-not (Test-Path -LiteralPath $versionedIconPath -PathType Leaf)) {
                    [System.IO.File]::Move($stagingIcon, $versionedIconPath)
                }
                else {
                    Remove-Item -LiteralPath $stagingIcon -Force -ErrorAction SilentlyContinue
                }

                # Remove any stale previous icon versions for this profile only (avoid sibling prefix collisions)
                $staleIconRegex = '^claude-{0}(?:-[0-9a-f]{{8}})?\.ico$' -f [regex]::Escape([string]$ProfileObject.slug)
                foreach ($oldIco in @(Get-ChildItem -LiteralPath $launchersDir -Filter ('claude-{0}*.ico' -f $ProfileObject.slug) -File -ErrorAction SilentlyContinue)) {
                    if ($oldIco.Name -imatch $staleIconRegex -and -not [string]::Equals($oldIco.FullName, $versionedIconPath, [System.StringComparison]::OrdinalIgnoreCase)) {
                        Remove-Item -LiteralPath $oldIco.FullName -Force -ErrorAction SilentlyContinue
                    }
                }

                $ProfileObject.iconPath = $versionedIconPath
                if ($null -ne $iconRes -and $iconRes.PSObject.Properties['OutputPath']) {
                    $iconRes.OutputPath = $versionedIconPath
                }
            }
        }
        finally {
            if (Test-Path -LiteralPath $stagingIcon -PathType Leaf) {
                Remove-Item -LiteralPath $stagingIcon -Force -ErrorAction SilentlyContinue
            }
        }

        $compileRes = Invoke-CscCompile `
            -SourceFiles $sourceFiles `
            -OutputPath ([string]$ProfileObject.launcherExePath) `
            -Target 'winexe' `
            -References @('System.Runtime.Serialization.dll', 'System.Xml.dll', 'System.Windows.Forms.dll') `
            -Win32Icon ([string]$ProfileObject.iconPath) `
            -Optimize

        $shortcutRes = New-ProfileShortcutSet `
            -ProfileObject $ProfileObject `
            -StartMenuProgramsDir $StartMenuProgramsDir `
            -DesktopDir $DesktopDir `
            -NoDesktop:$NoDesktop

        Send-ShellIconRefresh
    }

    return [pscustomobject]@{
        Icon      = $iconRes
        Compile   = $compileRes
        Shortcuts = $shortcutRes
    }
}

function New-ClaudeFixManagedProfile {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)]
        [string]$Name,

        [string]$InstallRoot = (Join-Path $env:USERPROFILE '.claude-fix'),

        [string]$ProfilesRoot = (Join-Path $env:APPDATA 'Claude-Profiles'),

        [string]$UserDataDir = '',

        [switch]$IsolateLocalAppData,

        [string]$LocalAppDataDir = '',

        [string]$ClaudeConfigDir = '',

        [string]$Color = '',

        [string]$IconPath = '',

        [string]$IconLabel = '',

        [switch]$NoDesktop,

        [string]$StartMenuProgramsDir = ([System.Environment]::GetFolderPath('Programs')),

        [string]$DesktopDir = ([System.Environment]::GetFolderPath('Desktop')),

        [string]$CSharpSourceRoot = (Join-Path (Split-Path -Path $PSScriptRoot -Parent) 'CSharp'),

        [string]$UserProfile = $env:USERPROFILE
    )
    $paths = Get-ClaudeFixPath -InstallRoot $InstallRoot -ProfilesRoot $ProfilesRoot
    $config = Get-ClaudeFixConfig -ConfigPath $paths.ConfigPath -ProfilesRoot $paths.ProfilesRoot

    $profileObj = Add-ClaudeFixProfile `
        -Config $config `
        -Name $Name `
        -UserDataDir $UserDataDir `
        -IsolateLocalAppData:$IsolateLocalAppData `
        -LocalAppDataDir $LocalAppDataDir `
        -ClaudeConfigDir $ClaudeConfigDir `
        -Color $Color `
        -InstallRoot $paths.InstallRoot

    if (-not $PSCmdlet.ShouldProcess([string]$profileObj.slug, ('Create managed profile {0}' -f $profileObj.name))) {
        return [pscustomobject]@{
            Profile = $profileObj
            Created = $false
        }
    }

    $dataDirResult = New-ProtectedDirectory -Path ([string]$profileObj.userDataDir) -UserProfile $UserProfile
    $localDirResult = $null
    if ($profileObj.isolateLocalAppData -and -not [string]::IsNullOrWhiteSpace([string]$profileObj.localAppDataDir)) {
        $localDirResult = New-ProtectedDirectory -Path ([string]$profileObj.localAppDataDir) -UserProfile $UserProfile
    }
    $cliCfgDirResult = $null
    $shimResult = $null
    if (-not [string]::IsNullOrWhiteSpace([string]$profileObj.claudeConfigDir)) {
        $cliCfgDirResult = New-ProtectedDirectory -Path ([string]$profileObj.claudeConfigDir) -UserProfile $UserProfile
        $cliCheck = Resolve-ClaudeCodeCli
        if ($cliCheck.Found) {
            $shimResult = New-ProfileCliShim `
                -Slug ([string]$profileObj.slug) `
                -ClaudeConfigDir ([string]$profileObj.claudeConfigDir) `
                -BinDir $paths.BinDir `
                -CliPath $cliCheck.Path
        }
        else {
            Write-Warning ("Paired CLAUDE_CONFIG_DIR '{0}', but Claude Code CLI was not found on PATH yet. Run 'claude-fix config-dir {1} <path>' after installing Claude Code CLI to generate shims." -f $profileObj.claudeConfigDir, $profileObj.slug)
        }
    }

    $artifacts = Invoke-BuildProfileArtifact `
        -ProfileObject $profileObj `
        -CSharpSourceRoot $CSharpSourceRoot `
        -StartMenuProgramsDir $StartMenuProgramsDir `
        -DesktopDir $DesktopDir `
        -CustomIconPath $IconPath `
        -IconLabel $IconLabel `
        -NoDesktop:$NoDesktop

    Save-ClaudeFixConfig -Config $config -ConfigPath $paths.ConfigPath

    return [pscustomobject]@{
        Profile            = $profileObj
        Created            = $true
        UserDataDirResult  = $dataDirResult
        LocalAppDataResult = $localDirResult
        ClaudeConfigResult = $cliCfgDirResult
        ShimResult         = $shimResult
        Artifacts          = $artifacts
    }
}

function Remove-ClaudeFixManagedProfile {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)]
        [string]$NameOrSlug,

        [string]$InstallRoot = (Join-Path $env:USERPROFILE '.claude-fix'),

        [string]$ProfilesRoot = (Join-Path $env:APPDATA 'Claude-Profiles'),

        [switch]$PurgeData,

        [string]$StartMenuProgramsDir = ([System.Environment]::GetFolderPath('Programs')),

        [string]$DesktopDir = ([System.Environment]::GetFolderPath('Desktop'))
    )
    $paths = Get-ClaudeFixPath -InstallRoot $InstallRoot -ProfilesRoot $ProfilesRoot
    $config = Get-ClaudeFixConfig -ConfigPath $paths.ConfigPath -ProfilesRoot $paths.ProfilesRoot
    $target = Get-ClaudeFixProfile -Config $config -NameOrSlug $NameOrSlug
    if ($null -eq $target) {
        throw ("Profile '{0}' not found." -f $NameOrSlug)
    }

    if ($PurgeData -and -not [string]::IsNullOrWhiteSpace([string]$target.userDataDir)) {
        $lock = Test-ProfileLockfile -UserDataDir ([string]$target.userDataDir)
        if ($lock.IsRunning) {
            throw ("Profile '{0}' appears to be running (lockfile is locked at '{1}'). Close that Claude Desktop window before removing with --purge-data." -f $target.name, $lock.Path)
        }
    }

    if (-not $PSCmdlet.ShouldProcess([string]$target.slug, ('Remove managed profile {0}' -f $target.name))) {
        return [pscustomobject]@{
            Profile       = $target
            Removed       = $false
            PurgedData    = $false
            RemovedFiles  = @()
        }
    }

    $shortcutRes = Remove-ProfileShortcutSet `
        -ProfileObject $target `
        -StartMenuProgramsDir $StartMenuProgramsDir `
        -DesktopDir $DesktopDir

    $removedFiles = New-Object 'System.Collections.Generic.List[string]'
    foreach ($p in @($shortcutRes.RemovedPaths)) {
        $removedFiles.Add($p) | Out-Null
    }

    $shimRem = Remove-ProfileCliShim -Slug ([string]$target.slug) -BinDir $paths.BinDir
    foreach ($p in @($shimRem.RemovedPaths)) {
        $removedFiles.Add($p) | Out-Null
    }

    foreach ($artifactSpec in @(
            @{ Path = [string]$target.launcherExePath; Extensions = @('.exe') },
            @{ Path = [string]$target.iconPath; Extensions = @('.ico') }
        )) {
        $artifactPath = $artifactSpec.Path
        if (-not [string]::IsNullOrWhiteSpace($artifactPath) -and (Test-Path -LiteralPath $artifactPath -PathType Leaf)) {
            if (Test-SafeManagedLauncherArtifact -ArtifactPath $artifactPath -LaunchersDir $paths.LaunchersDir -AllowedExtensions $artifactSpec.Extensions) {
                Remove-Item -LiteralPath $artifactPath -Force
                $removedFiles.Add($artifactPath) | Out-Null
            }
            else {
                Write-Warning ("Refusing to delete managed profile artifact outside launchers directory: '{0}'" -f $artifactPath)
            }
        }
    }

    if (Test-Path -LiteralPath $paths.LaunchersDir -PathType Container) {
        $staleIconRegex = '^claude-{0}(?:-[0-9a-f]{{8}})?\.ico$' -f [regex]::Escape([string]$target.slug)
        $staleIcons = @(Get-ChildItem -LiteralPath $paths.LaunchersDir -Filter ('claude-{0}*.ico' -f $target.slug) -File -ErrorAction SilentlyContinue | Where-Object { $_.Name -imatch $staleIconRegex })
        foreach ($si in $staleIcons) {
            Remove-Item -LiteralPath $si.FullName -Force -ErrorAction SilentlyContinue
            $removedFiles.Add($si.FullName) | Out-Null
        }
    }

    $purged = $false
    if ($PurgeData) {
        foreach ($dataDir in @([string]$target.localAppDataDir, [string]$target.userDataDir)) {
            if (-not [string]::IsNullOrWhiteSpace($dataDir) -and (Test-Path -LiteralPath $dataDir)) {
                if (Remove-ProfileDirectory -LiteralPath $dataDir -Reason ('Purge profile data for {0}' -f $target.slug)) {
                    $removedFiles.Add($dataDir) | Out-Null
                    $purged = $true
                }
            }
        }
    }

    $null = Remove-ClaudeFixProfile -Config $config -NameOrSlug ([string]$target.slug)
    Save-ClaudeFixConfig -Config $config -ConfigPath $paths.ConfigPath

    if (Test-Path -LiteralPath $paths.StatePath -PathType Leaf) {
        $state = Get-ClaudeFixState -StatePath $paths.StatePath
        if ([string]::Equals([string]$state.lastUsedProfile, [string]$target.slug, [System.StringComparison]::OrdinalIgnoreCase)) {
            $state.lastUsedProfile = $null
            $state.lastUpdatedAt = (Get-Date).ToUniversalTime().ToString('o')
            Save-ClaudeFixState -State $state -StatePath $paths.StatePath
        }
    }

    return [pscustomobject]@{
        Profile      = $target
        Removed      = $true
        PurgedData   = $purged
        RemovedFiles = @($removedFiles.ToArray())
    }
}

function Import-ClaudeFixDefaultProfile {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)]
        [string]$Name,

        [string]$SourceDataDir = '',

        [string]$InstallRoot = (Join-Path $env:USERPROFILE '.claude-fix'),

        [string]$ProfilesRoot = (Join-Path $env:APPDATA 'Claude-Profiles'),

        [switch]$IsolateLocalAppData,

        [string]$Color = '',

        [string]$IconPath = '',

        [string]$IconLabel = '',

        [switch]$NoDesktop,

        [string]$StartMenuProgramsDir = ([System.Environment]::GetFolderPath('Programs')),

        [string]$DesktopDir = ([System.Environment]::GetFolderPath('Desktop')),

        [string]$CSharpSourceRoot = (Join-Path (Split-Path -Path $PSScriptRoot -Parent) 'CSharp'),

        [string]$UserProfile = $env:USERPROFILE,

        [string]$LocalAppData = $env:LOCALAPPDATA,

        [string]$AppData = $env:APPDATA
    )
    $resolvedSource = $SourceDataDir
    $sourceKind = 'Explicit'
    if ([string]::IsNullOrWhiteSpace($resolvedSource)) {
        $found = Find-DefaultClaudeDataDir -LocalAppData $LocalAppData -AppData $AppData
        if (-not $found.Found) {
            throw 'Could not locate an existing default Claude Desktop profile directory (checked %LOCALAPPDATA%\Claude-Data, MSIX LocalCache, and %APPDATA%\Claude).'
        }
        $resolvedSource = $found.Path
        $sourceKind = $found.Kind
    }
    elseif (-not (Test-Path -LiteralPath $resolvedSource -PathType Container)) {
        throw ("Specified default profile source directory does not exist: '{0}'" -f $resolvedSource)
    }

    $sourceLock = Test-ProfileLockfile -UserDataDir $resolvedSource
    if ($sourceLock.IsRunning) {
        throw ("Default Claude Desktop profile at '{0}' is currently running (lockfile is locked). Close Claude Desktop first so profile data can be imported cleanly." -f $resolvedSource)
    }

    $paths = Get-ClaudeFixPath -InstallRoot $InstallRoot -ProfilesRoot $ProfilesRoot
    $config = Get-ClaudeFixConfig -ConfigPath $paths.ConfigPath -ProfilesRoot $paths.ProfilesRoot

    $profileObj = Add-ClaudeFixProfile `
        -Config $config `
        -Name $Name `
        -IsolateLocalAppData:$IsolateLocalAppData `
        -Color $Color `
        -InstallRoot $paths.InstallRoot

    if (-not $PSCmdlet.ShouldProcess([string]$profileObj.userDataDir, ('Import default Claude profile from {0}' -f $resolvedSource))) {
        return [pscustomobject]@{
            Profile     = $profileObj
            Imported    = $false
            SourcePath  = $resolvedSource
            SourceKind  = $sourceKind
            FilesCopied = 0
        }
    }

    $null = New-ProtectedDirectory -Path ([string]$profileObj.userDataDir) -UserProfile $UserProfile
    if ($profileObj.isolateLocalAppData -and -not [string]::IsNullOrWhiteSpace([string]$profileObj.localAppDataDir)) {
        $null = New-ProtectedDirectory -Path ([string]$profileObj.localAppDataDir) -UserProfile $UserProfile
    }

    $copyRes = Copy-ProfileDataDirectory -SourceDir $resolvedSource -DestinationDir ([string]$profileObj.userDataDir)

    $artifacts = Invoke-BuildProfileArtifact `
        -ProfileObject $profileObj `
        -CSharpSourceRoot $CSharpSourceRoot `
        -StartMenuProgramsDir $StartMenuProgramsDir `
        -DesktopDir $DesktopDir `
        -CustomIconPath $IconPath `
        -IconLabel $IconLabel `
        -NoDesktop:$NoDesktop

    Save-ClaudeFixConfig -Config $config -ConfigPath $paths.ConfigPath

    return [pscustomobject]@{
        Profile     = $profileObj
        Imported    = $true
        SourcePath  = $resolvedSource
        SourceKind  = $sourceKind
        FilesCopied = $copyRes.FilesCopied
        Skipped     = $copyRes.Skipped
        Artifacts   = $artifacts
    }
}

function Set-ClaudeFixProfileIcon {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)]
        [string]$NameOrSlug,

        [string]$SourceIconPath = '',

        [string]$Color = '',

        [string]$Label = '',

        [switch]$Rebuild,

        [switch]$UseDefaultIcon,

        [string]$DefaultIconSourcePath = '',

        [switch]$NoDesktop,

        [string]$InstallRoot = (Join-Path $env:USERPROFILE '.claude-fix'),

        [string]$ProfilesRoot = (Join-Path $env:APPDATA 'Claude-Profiles'),

        [string]$StartMenuProgramsDir = ([System.Environment]::GetFolderPath('Programs')),

        [string]$DesktopDir = ([System.Environment]::GetFolderPath('Desktop')),

        [string]$CSharpSourceRoot = (Join-Path (Split-Path -Path $PSScriptRoot -Parent) 'CSharp')
    )
    $paths = Get-ClaudeFixPath -InstallRoot $InstallRoot -ProfilesRoot $ProfilesRoot
    $config = Get-ClaudeFixConfig -ConfigPath $paths.ConfigPath -ProfilesRoot $paths.ProfilesRoot
    $profileObj = Get-ClaudeFixProfile -Config $config -NameOrSlug $NameOrSlug
    if ($null -eq $profileObj) {
        throw ("Profile '{0}' not found." -f $NameOrSlug)
    }

    $hasSource = -not [string]::IsNullOrWhiteSpace($SourceIconPath)
    $hasColor = -not [string]::IsNullOrWhiteSpace($Color)
    $hasLabel = -not [string]::IsNullOrWhiteSpace($Label)

    if ($UseDefaultIcon -and ($hasSource -or $hasColor -or $hasLabel)) {
        throw 'Cannot combine --default with an image path, --color, or --label.'
    }

    if (-not $hasSource -and -not $hasColor -and -not $hasLabel -and -not $Rebuild -and -not $UseDefaultIcon) {
        throw 'Specify an image/.ico file path, --default, --color <#RRGGBB>, --label <Char>, or --rebuild.'
    }

    if ($UseDefaultIcon) {
        if (-not [string]::IsNullOrWhiteSpace($DefaultIconSourcePath)) {
            $SourceIconPath = $DefaultIconSourcePath
            $hasSource = $true
        }
        else {
            $manualOverride = if ($config.PSObject.Properties['claudeExePath']) { [string]$config.claudeExePath } else { '' }
            $defaultIcon = Find-DefaultClaudeIconSource -ManualOverridePath $manualOverride
            if (-not $defaultIcon.Found) {
                throw 'Could not locate the default Claude Desktop icon. Pass an explicit .ico/.png file path instead.'
            }
            $SourceIconPath = [string]$defaultIcon.Path
            $hasSource = $true
        }
    }

    if ($hasColor) {
        if (-not (Test-ValidHexColor -Color $Color)) {
            throw ("Invalid hex color '{0}'. Expected #RRGGBB format (e.g. #2EA8A8)." -f $Color)
        }
        $profileObj.color = $Color.ToUpperInvariant()
    }

    if ([string]::IsNullOrWhiteSpace([string]$profileObj.iconPath)) {
        $profileObj.iconPath = Join-Path $paths.LaunchersDir ('claude-{0}.ico' -f $profileObj.slug)
    }
    if ([string]::IsNullOrWhiteSpace([string]$profileObj.launcherExePath)) {
        $profileObj.launcherExePath = Join-Path $paths.LaunchersDir ('claude-{0}.exe' -f $profileObj.slug)
    }

    if (-not $PSCmdlet.ShouldProcess([string]$profileObj.slug, ('Update icon and rebuild launcher for profile {0}' -f $profileObj.name))) {
        return [pscustomobject]@{
            Profile   = $profileObj
            Updated   = $false
            Artifacts = $null
        }
    }

    $keepExisting = ($Rebuild -and -not $hasSource -and -not $hasColor -and -not $hasLabel)
    $artifacts = Invoke-BuildProfileArtifact `
        -ProfileObject $profileObj `
        -CSharpSourceRoot $CSharpSourceRoot `
        -StartMenuProgramsDir $StartMenuProgramsDir `
        -DesktopDir $DesktopDir `
        -CustomIconPath $SourceIconPath `
        -IconLabel $Label `
        -KeepExistingIcon:$keepExisting `
        -NoDesktop:$NoDesktop

    Save-ClaudeFixConfig -Config $config -ConfigPath $paths.ConfigPath

    return [pscustomobject]@{
        Profile   = $profileObj
        Updated   = $true
        Artifacts = $artifacts
    }
}

function Start-ClaudeFixProfile {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)]
        [string]$NameOrSlug,

        [string]$InstallRoot = (Join-Path $env:USERPROFILE '.claude-fix'),

        [string]$ProfilesRoot = (Join-Path $env:APPDATA 'Claude-Profiles')
    )
    $paths = Get-ClaudeFixPath -InstallRoot $InstallRoot -ProfilesRoot $ProfilesRoot
    $config = Get-ClaudeFixConfig -ConfigPath $paths.ConfigPath -ProfilesRoot $paths.ProfilesRoot
    $profileObj = Get-ClaudeFixProfile -Config $config -NameOrSlug $NameOrSlug
    if ($null -eq $profileObj) {
        throw ("Profile '{0}' not found." -f $NameOrSlug)
    }

    $launcherExe = [string]$profileObj.launcherExePath
    if ([string]::IsNullOrWhiteSpace($launcherExe) -or -not (Test-Path -LiteralPath $launcherExe -PathType Leaf)) {
        throw ("Launcher executable not found for profile '{0}' at '{1}'. Run 'claude-fix icon {2} --rebuild' to compile it." -f $profileObj.name, $launcherExe, $profileObj.slug)
    }
    if (-not (Test-SafeManagedLauncherArtifact -ArtifactPath $launcherExe -LaunchersDir $paths.LaunchersDir -AllowedExtensions @('.exe'))) {
        throw ("Refusing to execute launcher outside managed launchers directory '{0}': '{1}' (SEC-12)." -f $paths.LaunchersDir, $launcherExe)
    }

    if (-not $PSCmdlet.ShouldProcess($launcherExe, ('Launch Claude Desktop profile {0}' -f $profileObj.name))) {
        return [pscustomobject]@{
            Profile         = $profileObj
            LauncherExePath = $launcherExe
            Started         = $false
        }
    }

    $null = Start-Process -FilePath $launcherExe
    return [pscustomobject]@{
        Profile         = $profileObj
        LauncherExePath = $launcherExe
        Started         = $true
    }
}

Export-ModuleMember -Function @(
    'Test-SafeProfilePurgePath',
    'Remove-ProfileDirectory',
    'Find-DefaultClaudeDataDir',
    'Copy-ProfileDataDirectory',
    'Invoke-BuildProfileArtifact',
    'New-ClaudeFixManagedProfile',
    'Remove-ClaudeFixManagedProfile',
    'Import-ClaudeFixDefaultProfile',
    'Set-ClaudeFixProfileIcon',
    'Start-ClaudeFixProfile'
)
