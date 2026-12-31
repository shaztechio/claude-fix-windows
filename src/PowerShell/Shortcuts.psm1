# Copyright (c) 2026 Shazron Abdullah (shaztechio)
# SPDX-License-Identifier: MIT

<#
.SYNOPSIS
    Start Menu and Desktop .lnk shortcut management via native WScript.Shell COM.
#>

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Initialize-ShortcutShellHelper {
    if ('ClaudeFixShortcuts.ShellLinkHelper' -as [type]) {
        return
    }
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;

namespace ClaudeFixShortcuts
{
    [StructLayout(LayoutKind.Sequential, Pack = 4)]
    internal struct PROPERTYKEY
    {
        public Guid fmtid;
        public uint pid;
    }

    [StructLayout(LayoutKind.Explicit, Size = 24)]
    internal struct PROPVARIANT
    {
        [FieldOffset(0)]
        public ushort vt;

        [FieldOffset(8)]
        public IntPtr ptr;
    }

    [ComImport]
    [Guid("0000010b-0000-0000-C000-000000000046")]
    [InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    internal interface IPersistFile
    {
        void GetClassID(out Guid pClassID);
        [PreserveSig] int IsDirty();
        [PreserveSig] int Load([MarshalAs(UnmanagedType.LPWStr)] string pszFileName, uint dwMode);
        [PreserveSig] int Save([MarshalAs(UnmanagedType.LPWStr)] string pszFileName, [MarshalAs(UnmanagedType.Bool)] bool fRemember);
        [PreserveSig] int SaveCompleted([MarshalAs(UnmanagedType.LPWStr)] string pszFileName);
        [PreserveSig] int GetCurFile([MarshalAs(UnmanagedType.LPWStr)] out string ppszFileName);
    }

    [ComImport]
    [Guid("886D8EEB-8CF2-4446-8D02-CDBA1DBDCF99")]
    [InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    internal interface IPropertyStore
    {
        [PreserveSig] int GetCount(out uint cProps);
        [PreserveSig] int GetAt(uint iProp, out PROPERTYKEY pkey);
        [PreserveSig] int GetValue(ref PROPERTYKEY key, out PROPVARIANT pv);
        [PreserveSig] int SetValue(ref PROPERTYKEY key, ref PROPVARIANT pv);
        [PreserveSig] int Commit();
    }

    [ComImport]
    [Guid("00021401-0000-0000-C000-000000000046")]
    internal class ShellLinkCoClass
    {
    }

    public static class ShellLinkHelper
    {
        private static readonly Guid FMTID_AppUserModel = new Guid("9F4C2855-9F79-4B39-A8D0-E1D42DE1D5F3");
        private const uint PID_AppUserModelId = 5;
        private const ushort VT_LPWSTR = 31;
        private const uint STGM_READWRITE = 0x00000002;
        private const uint STGM_READ = 0x00000000;

        [DllImport("ole32.dll")]
        private static extern int PropVariantClear(ref PROPVARIANT pvar);

        [DllImport("shell32.dll")]
        private static extern void SHChangeNotify(int wEventId, uint uFlags, IntPtr dwItem1, IntPtr dwItem2);

        [DllImport("shell32.dll", CharSet = CharSet.Unicode)]
        private static extern void SHChangeNotify(int wEventId, uint uFlags, [MarshalAs(UnmanagedType.LPWStr)] string dwItem1, IntPtr dwItem2);

        public static bool SetShortcutAppUserModelId(string shortcutPath, string appUserModelId)
        {
            object shellLink = null;
            try
            {
                shellLink = new ShellLinkCoClass();
                IPersistFile persistFile = (IPersistFile)shellLink;
                int hrLoad = persistFile.Load(shortcutPath, STGM_READWRITE);
                if (hrLoad != 0)
                {
                    return false;
                }

                IPropertyStore propStore = (IPropertyStore)shellLink;
                PROPERTYKEY key = new PROPERTYKEY { fmtid = FMTID_AppUserModel, pid = PID_AppUserModelId };
                PROPVARIANT pv = new PROPVARIANT { vt = VT_LPWSTR, ptr = Marshal.StringToCoTaskMemUni(appUserModelId) };
                try
                {
                    if (propStore.SetValue(ref key, ref pv) != 0)
                    {
                        return false;
                    }
                    if (propStore.Commit() != 0)
                    {
                        return false;
                    }
                }
                finally
                {
                    PropVariantClear(ref pv);
                }

                return persistFile.Save(shortcutPath, true) == 0;
            }
            finally
            {
                if (shellLink != null)
                {
                    try { Marshal.FinalReleaseComObject(shellLink); } catch { }
                }
            }
        }

        public static string GetShortcutAppUserModelId(string shortcutPath)
        {
            object shellLink = null;
            try
            {
                shellLink = new ShellLinkCoClass();
                IPersistFile persistFile = (IPersistFile)shellLink;
                if (persistFile.Load(shortcutPath, STGM_READ) != 0)
                {
                    return null;
                }

                IPropertyStore propStore = (IPropertyStore)shellLink;
                PROPERTYKEY key = new PROPERTYKEY { fmtid = FMTID_AppUserModel, pid = PID_AppUserModelId };
                PROPVARIANT pv;
                if (propStore.GetValue(ref key, out pv) != 0)
                {
                    return null;
                }
                try
                {
                    if (pv.vt == VT_LPWSTR && pv.ptr != IntPtr.Zero)
                    {
                        return Marshal.PtrToStringUni(pv.ptr);
                    }
                    return null;
                }
                finally
                {
                    PropVariantClear(ref pv);
                }
            }
            finally
            {
                if (shellLink != null)
                {
                    try { Marshal.FinalReleaseComObject(shellLink); } catch { }
                }
            }
        }

        public static void NotifyShellIconChange()
        {
            // SHCNE_ASSOCCHANGED (0x08000000) | SHCNF_IDLIST (0x0000)
            SHChangeNotify(0x08000000, 0x0000, IntPtr.Zero, IntPtr.Zero);
        }

        public static void NotifyShortcutItemChange(string shortcutPath)
        {
            if (string.IsNullOrWhiteSpace(shortcutPath))
            {
                return;
            }
            const int SHCNE_UPDATEDIR = 0x00001000;
            const int SHCNE_UPDATEITEM = 0x00002000;
            const int SHCNE_ASSOCCHANGED = 0x08000000;
            const uint SHCNF_PATHW = 0x0005;
            const uint SHCNF_FLUSH = 0x1000;

            SHChangeNotify(SHCNE_UPDATEITEM, SHCNF_PATHW | SHCNF_FLUSH, shortcutPath, IntPtr.Zero);
            string parentDir = System.IO.Path.GetDirectoryName(shortcutPath);
            if (!string.IsNullOrWhiteSpace(parentDir))
            {
                SHChangeNotify(SHCNE_UPDATEDIR, SHCNF_PATHW | SHCNF_FLUSH, parentDir, IntPtr.Zero);
            }
            SHChangeNotify(SHCNE_ASSOCCHANGED, SHCNF_FLUSH, IntPtr.Zero, IntPtr.Zero);
        }
    }
}
'@
}

function Set-ShortcutAppUserModelId {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)]
        [string]$ShortcutPath,

        [Parameter(Mandatory = $true)]
        [string]$AppUserModelId
    )
    $fullPath = [System.IO.Path]::GetFullPath($ShortcutPath)
    if (-not $PSCmdlet.ShouldProcess($fullPath, ('Set System.AppUserModel.ID to {0}' -f $AppUserModelId))) {
        return $false
    }
    Initialize-ShortcutShellHelper
    return [ClaudeFixShortcuts.ShellLinkHelper]::SetShortcutAppUserModelId($fullPath, $AppUserModelId)
}

function Get-ShortcutAppUserModelId {
    param(
        [Parameter(Mandatory = $true)]
        [string]$ShortcutPath
    )
    $fullPath = [System.IO.Path]::GetFullPath($ShortcutPath)
    if (-not (Test-Path -LiteralPath $fullPath -PathType Leaf)) {
        return $null
    }
    Initialize-ShortcutShellHelper
    return [ClaudeFixShortcuts.ShellLinkHelper]::GetShortcutAppUserModelId($fullPath)
}

function Send-ShellIconRefresh {
    try {
        Initialize-ShortcutShellHelper
        [ClaudeFixShortcuts.ShellLinkHelper]::NotifyShellIconChange()
    }
    catch {
        Write-Verbose ("Shell icon refresh notification failed: {0}" -f $_.Exception.Message)
    }
}

function Send-ShortcutItemRefresh {
    param(
        [Parameter(Mandatory = $true)]
        [string]$ShortcutPath
    )
    try {
        Initialize-ShortcutShellHelper
        if ($null -ne [ClaudeFixShortcuts.ShellLinkHelper].GetMethod('NotifyShortcutItemChange')) {
            [ClaudeFixShortcuts.ShellLinkHelper]::NotifyShortcutItemChange($ShortcutPath)
        }
        else {
            [ClaudeFixShortcuts.ShellLinkHelper]::NotifyShellIconChange()
        }
    }
    catch {
        Write-Verbose ("Shortcut item refresh notification failed for '{0}': {1}" -f $ShortcutPath, $_.Exception.Message)
    }
}

function Update-PinnedProfileShortcut {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)]
        [AllowEmptyString()]
        [string]$TargetExePath,

        [Parameter(Mandatory = $true)]
        [AllowEmptyString()]
        [string]$IconPath,

        [string]$AppUserModelId = '',

        [string]$UserPinnedDir = (Join-Path ([System.Environment]::GetFolderPath('ApplicationData')) 'Microsoft\Internet Explorer\Quick Launch\User Pinned'),

        [switch]$SkipShellRefresh
    )
    if (
        [string]::IsNullOrWhiteSpace($TargetExePath) -or
        [string]::IsNullOrWhiteSpace($IconPath) -or
        [string]::IsNullOrWhiteSpace($UserPinnedDir) -or
        -not (Test-Path -LiteralPath $IconPath -PathType Leaf) -or
        -not (Test-Path -LiteralPath $UserPinnedDir -PathType Container)
    ) {
        return @()
    }

    $normTarget = ([System.IO.Path]::GetFullPath($TargetExePath)).Replace('/', '\').TrimEnd('\')
    $expectedIconLocation = ([System.IO.Path]::GetFullPath($IconPath)) + ',0'

    $candidateFiles = New-Object 'System.Collections.Generic.List[System.IO.FileInfo]'
    foreach ($subName in @('TaskBar', 'ImplicitAppShortcuts')) {
        $subDir = Join-Path $UserPinnedDir $subName
        if (-not (Test-Path -LiteralPath $subDir -PathType Container)) {
            continue
        }
        foreach ($file in @(Get-ChildItem -LiteralPath $subDir -Recurse -Filter '*.lnk' -File -Force -ErrorAction SilentlyContinue)) {
            if (($file.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -eq 0) {
                $candidateFiles.Add($file) | Out-Null
            }
        }
    }

    if ($candidateFiles.Count -eq 0) {
        return @()
    }

    $updated = New-Object 'System.Collections.Generic.List[string]'
    $shell = New-Object -ComObject WScript.Shell
    try {
        foreach ($lnkFile in $candidateFiles) {
            $sc = $null
            $didSave = $false
            try {
                $sc = $shell.CreateShortcut($lnkFile.FullName)
                $rawTarget = [string]$sc.TargetPath
                if ([string]::IsNullOrWhiteSpace($rawTarget)) {
                    continue
                }
                $candTarget = ''
                try {
                    $candTarget = ([System.IO.Path]::GetFullPath($rawTarget)).Replace('/', '\').TrimEnd('\')
                }
                catch {
                    Write-Verbose ("Skipping pinned shortcut with invalid target '{0}': {1}" -f $lnkFile.FullName, $_.Exception.Message)
                    continue
                }
                if (-not [string]::Equals($candTarget, $normTarget, [System.StringComparison]::OrdinalIgnoreCase)) {
                    continue
                }
                if (-not $PSCmdlet.ShouldProcess($lnkFile.FullName, ('Update pinned taskbar shortcut icon to {0}' -f $expectedIconLocation))) {
                    continue
                }

                $sc.IconLocation = $expectedIconLocation
                $sc.Save()
                $didSave = $true
            }
            catch {
                Write-Verbose ("Could not inspect or update pinned shortcut '{0}': {1}" -f $lnkFile.FullName, $_.Exception.Message)
            }
            finally {
                if ($null -ne $sc) {
                    $null = [System.Runtime.InteropServices.Marshal]::FinalReleaseComObject($sc)
                }
            }

            if ($didSave) {
                if (-not [string]::IsNullOrWhiteSpace($AppUserModelId)) {
                    try {
                        $null = Set-ShortcutAppUserModelId -ShortcutPath $lnkFile.FullName -AppUserModelId $AppUserModelId -Confirm:$false
                    }
                    catch {
                        Write-Verbose ("Could not preserve AppUserModelID on pinned shortcut '{0}': {1}" -f $lnkFile.FullName, $_.Exception.Message)
                    }
                }
                $updated.Add($lnkFile.FullName) | Out-Null
            }
        }
    }
    finally {
        if ($null -ne $shell) {
            $null = [System.Runtime.InteropServices.Marshal]::FinalReleaseComObject($shell)
        }
    }

    if ($updated.Count -gt 0 -and -not $SkipShellRefresh) {
        foreach ($uPath in $updated) {
            Send-ShortcutItemRefresh -ShortcutPath $uPath
        }
        $ie4uinit = Join-Path $env:WINDIR 'System32\ie4uinit.exe'
        if (Test-Path -LiteralPath $ie4uinit -PathType Leaf) {
            try {
                & $ie4uinit -show
            }
            catch {
                Write-Verbose ("ie4uinit.exe icon cache refresh failed: {0}" -f $_.Exception.Message)
            }
        }
    }

    return @($updated.ToArray())
}

function Get-SafeShortcutDisplayName {
    param(
        [Parameter(Mandatory = $true)]
        [string]$ProfileName
    )
    $invalidChars = [System.IO.Path]::GetInvalidFileNameChars()
    $sb = New-Object System.Text.StringBuilder
    foreach ($ch in $ProfileName.Trim().ToCharArray()) {
        if ($invalidChars -contains $ch) {
            $null = $sb.Append('-')
        }
        else {
            $null = $sb.Append($ch)
        }
    }
    $clean = $sb.ToString().Trim(' ', '.')
    if ([string]::IsNullOrWhiteSpace($clean)) {
        return 'Profile'
    }
    return $clean
}

function Get-ClaudeFixShortcutPath {
    param(
        [Parameter(Mandatory = $true)]
        [string]$ProfileName,

        [string]$StartMenuProgramsDir = ([System.Environment]::GetFolderPath('Programs')),

        [string]$DesktopDir = ([System.Environment]::GetFolderPath('Desktop'))
    )
    $safeName = Get-SafeShortcutDisplayName -ProfileName $ProfileName
    $fileName = 'Claude ({0}).lnk' -f $safeName
    $startMenuFolder = Join-Path $StartMenuProgramsDir 'Claude Fix'

    return [pscustomobject]@{
        DisplayName       = $safeName
        FileName          = $fileName
        StartMenuFolder   = $startMenuFolder
        StartMenuShortcut = (Join-Path $startMenuFolder $fileName)
        DesktopShortcut   = (Join-Path $DesktopDir $fileName)
    }
}

function New-ClaudeFixShortcut {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)]
        [string]$ShortcutPath,

        [Parameter(Mandatory = $true)]
        [string]$TargetPath,

        [string]$Arguments = '',

        [string]$IconPath = '',

        [string]$Description = '',

        [string]$WorkingDirectory = '',

        [string]$AppUserModelId = ''
    )
    $fullShortcutPath = [System.IO.Path]::GetFullPath($ShortcutPath)
    $fullTargetPath = [System.IO.Path]::GetFullPath($TargetPath)

    if (-not $PSCmdlet.ShouldProcess($fullShortcutPath, ('Create shortcut targeting {0}' -f $fullTargetPath))) {
        return $false
    }

    $parentDir = Split-Path -Path $fullShortcutPath -Parent
    if (-not [string]::IsNullOrWhiteSpace($parentDir) -and -not (Test-Path -LiteralPath $parentDir)) {
        New-Item -ItemType Directory -Path $parentDir -Force | Out-Null
    }

    $shell = New-Object -ComObject WScript.Shell
    $shortcut = $null
    try {
        $shortcut = $shell.CreateShortcut($fullShortcutPath)
        $shortcut.TargetPath = $fullTargetPath
        if (-not [string]::IsNullOrEmpty($Arguments)) {
            $shortcut.Arguments = $Arguments
        }
        if (-not [string]::IsNullOrWhiteSpace($WorkingDirectory)) {
            $shortcut.WorkingDirectory = [System.IO.Path]::GetFullPath($WorkingDirectory)
        }
        else {
            $shortcut.WorkingDirectory = Split-Path -Path $fullTargetPath -Parent
        }
        if (-not [string]::IsNullOrWhiteSpace($IconPath)) {
            $shortcut.IconLocation = ([System.IO.Path]::GetFullPath($IconPath)) + ',0'
        }
        if (-not [string]::IsNullOrWhiteSpace($Description)) {
            $shortcut.Description = $Description
        }
        $shortcut.Save()
    }
    finally {
        if ($null -ne $shortcut) {
            $null = [System.Runtime.InteropServices.Marshal]::FinalReleaseComObject($shortcut)
        }
        if ($null -ne $shell) {
            $null = [System.Runtime.InteropServices.Marshal]::FinalReleaseComObject($shell)
        }
    }

    if (-not [string]::IsNullOrWhiteSpace($AppUserModelId)) {
        try {
            $null = Set-ShortcutAppUserModelId -ShortcutPath $fullShortcutPath -AppUserModelId $AppUserModelId -Confirm:$false
        }
        catch {
            Write-Verbose ("Could not set AppUserModelID on shortcut '{0}': {1}" -f $fullShortcutPath, $_.Exception.Message)
        }
    }

    return $true
}

function New-ProfileShortcutSet {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)]
        [object]$ProfileObject,

        [string]$StartMenuProgramsDir = ([System.Environment]::GetFolderPath('Programs')),

        [string]$DesktopDir = ([System.Environment]::GetFolderPath('Desktop')),

        [string]$UserPinnedDir = (Join-Path ([System.Environment]::GetFolderPath('ApplicationData')) 'Microsoft\Internet Explorer\Quick Launch\User Pinned'),

        [switch]$NoDesktop
    )
    $paths = Get-ClaudeFixShortcutPath `
        -ProfileName ([string]$ProfileObject.name) `
        -StartMenuProgramsDir $StartMenuProgramsDir `
        -DesktopDir $DesktopDir

    $targetExe = [string]$ProfileObject.launcherExePath
    $iconPath = if ($ProfileObject.PSObject.Properties['iconPath'] -and -not [string]::IsNullOrWhiteSpace([string]$ProfileObject.iconPath)) {
        [string]$ProfileObject.iconPath
    }
    else {
        ''
    }
    $desc = 'Launch Claude Desktop ({0} profile)' -f $ProfileObject.name
    $aumid = if ($ProfileObject.PSObject.Properties['slug'] -and -not [string]::IsNullOrWhiteSpace([string]$ProfileObject.slug)) {
        'ClaudeFix.Profile.{0}' -f $ProfileObject.slug
    }
    else {
        ''
    }

    $created = New-Object 'System.Collections.Generic.List[string]'
    if ($PSCmdlet.ShouldProcess($paths.StartMenuShortcut, 'Create Start Menu shortcut')) {
        $ok = New-ClaudeFixShortcut `
            -ShortcutPath $paths.StartMenuShortcut `
            -TargetPath $targetExe `
            -IconPath $iconPath `
            -Description $desc `
            -AppUserModelId $aumid
        if ($ok) {
            $created.Add($paths.StartMenuShortcut) | Out-Null
        }
    }

    if (-not $NoDesktop) {
        if ($PSCmdlet.ShouldProcess($paths.DesktopShortcut, 'Create Desktop shortcut')) {
            $ok = New-ClaudeFixShortcut `
                -ShortcutPath $paths.DesktopShortcut `
                -TargetPath $targetExe `
                -IconPath $iconPath `
                -Description $desc `
                -AppUserModelId $aumid
            if ($ok) {
                $created.Add($paths.DesktopShortcut) | Out-Null
            }
        }
    }

    $pinnedUpdated = @()
    if (-not [string]::IsNullOrWhiteSpace($iconPath) -and (Test-Path -LiteralPath $iconPath -PathType Leaf)) {
        $pinnedUpdated = @(Update-PinnedProfileShortcut `
                -TargetExePath $targetExe `
                -IconPath $iconPath `
                -AppUserModelId $aumid `
                -UserPinnedDir $UserPinnedDir)
    }

    return [pscustomobject]@{
        StartMenuShortcut  = $paths.StartMenuShortcut
        DesktopShortcut    = if (-not $NoDesktop) { $paths.DesktopShortcut } else { $null }
        CreatedPaths       = @($created.ToArray())
        UpdatedPinnedPaths = @($pinnedUpdated)
    }
}

function Remove-ProfileShortcutSet {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)]
        [object]$ProfileObject,

        [string]$StartMenuProgramsDir = ([System.Environment]::GetFolderPath('Programs')),

        [string]$DesktopDir = ([System.Environment]::GetFolderPath('Desktop'))
    )
    $paths = Get-ClaudeFixShortcutPath `
        -ProfileName ([string]$ProfileObject.name) `
        -StartMenuProgramsDir $StartMenuProgramsDir `
        -DesktopDir $DesktopDir

    $removed = New-Object 'System.Collections.Generic.List[string]'
    foreach ($lnkPath in @($paths.StartMenuShortcut, $paths.DesktopShortcut)) {
        if (Test-Path -LiteralPath $lnkPath -PathType Leaf) {
            if ($PSCmdlet.ShouldProcess($lnkPath, 'Remove profile shortcut')) {
                Remove-Item -LiteralPath $lnkPath -Force
                $removed.Add($lnkPath) | Out-Null
            }
        }
    }

    if (Test-Path -LiteralPath $paths.StartMenuFolder -PathType Container) {
        $remaining = @(Get-ChildItem -LiteralPath $paths.StartMenuFolder -Force -ErrorAction SilentlyContinue)
        if ($remaining.Count -eq 0) {
            if ($PSCmdlet.ShouldProcess($paths.StartMenuFolder, 'Remove empty Claude Fix Start Menu folder')) {
                Remove-Item -LiteralPath $paths.StartMenuFolder -Force
            }
        }
    }

    return [pscustomobject]@{
        RemovedPaths = @($removed.ToArray())
    }
}

function Get-ClaudeFixPickerShortcutPath {
    param(
        [string]$StartMenuProgramsDir = ([System.Environment]::GetFolderPath('Programs')),

        [string]$DesktopDir = ([System.Environment]::GetFolderPath('Desktop'))
    )
    $fileName = 'Claude Profile Picker.lnk'
    $startMenuFolder = Join-Path $StartMenuProgramsDir 'Claude Fix'

    return [pscustomobject]@{
        DisplayName       = 'Claude Profile Picker'
        FileName          = $fileName
        StartMenuFolder   = $startMenuFolder
        StartMenuShortcut = (Join-Path $startMenuFolder $fileName)
        DesktopShortcut   = (Join-Path $DesktopDir $fileName)
    }
}

function New-PickerShortcutSet {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)]
        [string]$PickerExePath,

        [string]$IconPath = '',

        [string]$StartMenuProgramsDir = ([System.Environment]::GetFolderPath('Programs')),

        [string]$DesktopDir = ([System.Environment]::GetFolderPath('Desktop')),

        [switch]$NoDesktop
    )
    $paths = Get-ClaudeFixPickerShortcutPath `
        -StartMenuProgramsDir $StartMenuProgramsDir `
        -DesktopDir $DesktopDir

    $desc = 'Choose and launch a Claude Desktop profile'
    $aumid = 'ClaudeFix.Picker'

    $created = New-Object 'System.Collections.Generic.List[string]'
    if ($PSCmdlet.ShouldProcess($paths.StartMenuShortcut, 'Create Claude Profile Picker Start Menu shortcut')) {
        $ok = New-ClaudeFixShortcut `
            -ShortcutPath $paths.StartMenuShortcut `
            -TargetPath $PickerExePath `
            -IconPath $IconPath `
            -Description $desc `
            -AppUserModelId $aumid
        if ($ok) {
            $created.Add($paths.StartMenuShortcut) | Out-Null
        }
    }

    if (-not $NoDesktop) {
        if ($PSCmdlet.ShouldProcess($paths.DesktopShortcut, 'Create Claude Profile Picker Desktop shortcut')) {
            $ok = New-ClaudeFixShortcut `
                -ShortcutPath $paths.DesktopShortcut `
                -TargetPath $PickerExePath `
                -IconPath $IconPath `
                -Description $desc `
                -AppUserModelId $aumid
            if ($ok) {
                $created.Add($paths.DesktopShortcut) | Out-Null
            }
        }
    }

    $pinnedUpdated = @()
    if (-not [string]::IsNullOrWhiteSpace($iconPath) -and (Test-Path -LiteralPath $iconPath -PathType Leaf)) {
        $pinnedUpdated = @(Update-PinnedProfileShortcut `
                -TargetExePath $targetExe `
                -IconPath $iconPath `
                -AppUserModelId $aumid `
                -UserPinnedDir $UserPinnedDir)
    }

    return [pscustomobject]@{
        StartMenuShortcut  = $paths.StartMenuShortcut
        DesktopShortcut    = if (-not $NoDesktop) { $paths.DesktopShortcut } else { $null }
        CreatedPaths       = @($created.ToArray())
        UpdatedPinnedPaths = @($pinnedUpdated)
    }
}

function Remove-PickerShortcutSet {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [string]$StartMenuProgramsDir = ([System.Environment]::GetFolderPath('Programs')),

        [string]$DesktopDir = ([System.Environment]::GetFolderPath('Desktop'))
    )
    $paths = Get-ClaudeFixPickerShortcutPath `
        -StartMenuProgramsDir $StartMenuProgramsDir `
        -DesktopDir $DesktopDir

    $removed = New-Object 'System.Collections.Generic.List[string]'
    foreach ($lnkPath in @($paths.StartMenuShortcut, $paths.DesktopShortcut)) {
        if (Test-Path -LiteralPath $lnkPath -PathType Leaf) {
            if ($PSCmdlet.ShouldProcess($lnkPath, 'Remove Claude Profile Picker shortcut')) {
                Remove-Item -LiteralPath $lnkPath -Force
                $removed.Add($lnkPath) | Out-Null
            }
        }
    }

    if (Test-Path -LiteralPath $paths.StartMenuFolder -PathType Container) {
        $remaining = @(Get-ChildItem -LiteralPath $paths.StartMenuFolder -Force -ErrorAction SilentlyContinue)
        if ($remaining.Count -eq 0) {
            if ($PSCmdlet.ShouldProcess($paths.StartMenuFolder, 'Remove empty Claude Fix Start Menu folder')) {
                Remove-Item -LiteralPath $paths.StartMenuFolder -Force
            }
        }
    }

    return [pscustomobject]@{
        RemovedPaths = @($removed.ToArray())
    }
}

Export-ModuleMember -Function @(
    'Get-SafeShortcutDisplayName',
    'Get-ClaudeFixShortcutPath',
    'Get-ClaudeFixPickerShortcutPath',
    'New-ClaudeFixShortcut',
    'New-ProfileShortcutSet',
    'Remove-ProfileShortcutSet',
    'New-PickerShortcutSet',
    'Remove-PickerShortcutSet',
    'Set-ShortcutAppUserModelId',
    'Get-ShortcutAppUserModelId',
    'Send-ShellIconRefresh',
    'Update-PinnedProfileShortcut'
)
