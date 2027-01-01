// Copyright (c) 2026 Shazron Abdullah (shaztechio)
// SPDX-License-Identifier: MIT

using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;

namespace ClaudeFix.Shared
{
    public static class TaskbarIdentity
    {
        private static readonly Guid IID_IPropertyStore = new Guid("886D8EEB-8CF2-4446-8D02-CDBA1DBDCF99");
        private static readonly Guid FMTID_AppUserModel = new Guid("9F4C2855-9F79-4B39-A8D0-E1D42DE1D5F3");

        private const uint PID_RelaunchCommand = 2;
        private const uint PID_RelaunchIconResource = 3;
        private const uint PID_RelaunchDisplayNameResource = 4;
        private const uint PID_AppUserModelId = 5;
        private const uint PID_PreventPinning = 9;
        private const ushort VT_EMPTY = 0;
        private const ushort VT_BOOL = 11;
        private const ushort VT_LPWSTR = 31;

        private const uint GW_OWNER = 4;
        private const int GWL_STYLE = -16;
        private const int WS_CAPTION = 0x00C00000;

        private const uint IMAGE_ICON = 1;
        private const uint LR_LOADFROMFILE = 0x0010;
        private const uint WM_GETICON = 0x007F;
        private const uint WM_SETICON = 0x0080;
        private const uint SMTO_ABORTIFHUNG = 0x0002;
        private const string WslgRailWindowClass = "RAIL_WINDOW";
        private const string WslgIdentityMutexName = @"Local\ClaudeFix.WslgIdentityLock";

        private const int SW_SHOW = 5;
        private const int SW_SHOWMINNOACTIVE = 7;
        private const int SW_RESTORE = 9;

        private const uint NIM_MODIFY = 0x00000001;
        private const uint NIF_ICON = 0x00000002;
        private const uint NIF_TIP = 0x00000004;
        private const uint NIF_SHOWTIP = 0x00000080;

        private static readonly uint[] TrayUidProbeOrder = new uint[] { 3, 0, 1, 2, 4, 5, 6, 7, 8, 9, 10 };

        private sealed class CachedIconHandles
        {
            public string CacheKey;
            public IntPtr BigIcon;
            public IntPtr SmallIcon;
        }

        private static readonly object IconCacheLock = new object();
        private static readonly Dictionary<string, CachedIconHandles> WindowIconCache = new Dictionary<string, CachedIconHandles>(StringComparer.OrdinalIgnoreCase);

        [StructLayout(LayoutKind.Sequential, Pack = 4)]
        private struct PROPERTYKEY
        {
            public Guid fmtid;
            public uint pid;
        }

        // PROPVARIANT is 24 bytes on 64-bit Windows (16 bytes on 32-bit); 24 covers both safely.
        [StructLayout(LayoutKind.Explicit, Size = 24)]
        private struct PROPVARIANT
        {
            [FieldOffset(0)]
            public ushort vt;

            [FieldOffset(8)]
            public short boolVal;

            [FieldOffset(8)]
            public IntPtr ptr;
        }

        [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
        private struct NOTIFYICONDATA
        {
            public uint cbSize;
            public IntPtr hWnd;
            public uint uID;
            public uint uFlags;
            public uint uCallbackMessage;
            public IntPtr hIcon;

            [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)]
            public string szTip;

            public uint dwState;
            public uint dwStateMask;

            [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 256)]
            public string szInfo;

            public uint uTimeoutOrVersion;

            [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 64)]
            public string szInfoTitle;

            public uint dwInfoFlags;
            public Guid guidItem;
            public IntPtr hBalloonIcon;
        }

        [ComImport]
        [Guid("886D8EEB-8CF2-4446-8D02-CDBA1DBDCF99")]
        [InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
        private interface IPropertyStore
        {
            [PreserveSig]
            int GetCount(out uint cProps);

            [PreserveSig]
            int GetAt(uint iProp, out PROPERTYKEY pkey);

            [PreserveSig]
            int GetValue(ref PROPERTYKEY key, out PROPVARIANT pv);

            [PreserveSig]
            int SetValue(ref PROPERTYKEY key, ref PROPVARIANT pv);

            [PreserveSig]
            int Commit();
        }

        [ComImport]
        [Guid("56FDF344-FD6D-11d0-958A-006097C9A090")]
        private class TaskbarListCoClass
        {
        }

        [ComImport]
        [Guid("56FDF342-FD6D-11d0-958A-006097C9A090")]
        [InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
        private interface ITaskbarList
        {
            [PreserveSig]
            int HrInit();

            [PreserveSig]
            int AddTab(IntPtr hwnd);

            [PreserveSig]
            int DeleteTab(IntPtr hwnd);

            [PreserveSig]
            int ActivateTab(IntPtr hwnd);

            [PreserveSig]
            int SetActiveAlt(IntPtr hwnd);
        }

        private delegate bool EnumWindowsProc(IntPtr hWnd, IntPtr lParam);

        [DllImport("shell32.dll")]
        private static extern int SHGetPropertyStoreForWindow(IntPtr hwnd, ref Guid iid, out IPropertyStore propertyStore);

        [DllImport("shell32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        private static extern bool Shell_NotifyIconW(uint dwMessage, ref NOTIFYICONDATA lpData);

        [DllImport("ole32.dll")]
        private static extern int PropVariantClear(ref PROPVARIANT pvar);

        [DllImport("user32.dll")]
        private static extern bool EnumWindows(EnumWindowsProc lpEnumFunc, IntPtr lParam);

        [DllImport("user32.dll", CharSet = CharSet.Unicode)]
        private static extern IntPtr FindWindowExW(IntPtr hWndParent, IntPtr hWndChildAfter, string lpszClass, string lpszWindow);

        [DllImport("user32.dll")]
        private static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint lpdwProcessId);

        [DllImport("user32.dll", CharSet = CharSet.Unicode)]
        private static extern int GetClassNameW(IntPtr hWnd, StringBuilder lpClassName, int nMaxCount);

        [DllImport("user32.dll", CharSet = CharSet.Unicode)]
        private static extern int GetWindowTextW(IntPtr hWnd, StringBuilder lpString, int nMaxCount);

        [DllImport("user32.dll")]
        private static extern bool IsWindow(IntPtr hWnd);

        [DllImport("user32.dll")]
        private static extern bool IsWindowVisible(IntPtr hWnd);

        [DllImport("user32.dll")]
        private static extern bool IsIconic(IntPtr hWnd);

        [DllImport("user32.dll")]
        private static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);

        [DllImport("user32.dll")]
        private static extern bool SetForegroundWindow(IntPtr hWnd);

        [DllImport("user32.dll")]
        private static extern IntPtr GetForegroundWindow();

        [DllImport("user32.dll")]
        private static extern IntPtr GetWindow(IntPtr hWnd, uint uCmd);

        [DllImport("user32.dll", EntryPoint = "GetWindowLongW")]
        private static extern int GetWindowLong(IntPtr hWnd, int nIndex);

        [DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        private static extern IntPtr LoadImage(IntPtr hInst, string lpszName, uint uType, int cxDesired, int cyDesired, uint fuLoad);

        [DllImport("user32.dll")]
        private static extern bool DestroyIcon(IntPtr hIcon);

        [DllImport("user32.dll", SetLastError = true)]
        private static extern IntPtr SendMessageTimeout(IntPtr hWnd, uint Msg, IntPtr wParam, IntPtr lParam, uint fuFlags, uint uTimeout, out IntPtr lpdwResult);

        public static string BuildAppUserModelId(string slug)
        {
            if (!JsonStore.IsValidSlug(slug))
            {
                throw new ArgumentException("Invalid profile slug for AppUserModelID: " + slug, "slug");
            }
            return "ClaudeFix.Profile." + slug;
        }

        public static string BuildRelaunchDisplayName(ProfileConfig profile)
        {
            if (profile == null || string.IsNullOrWhiteSpace(profile.Name))
            {
                return "Claude";
            }
            return "Claude (" + profile.Name.Trim() + ")";
        }

        public static string BuildTrayTooltip(ProfileConfig profile)
        {
            string tip = BuildRelaunchDisplayName(profile);
            if (tip.Length > 127)
            {
                tip = tip.Substring(0, 127);
            }
            return tip;
        }

        public static string NormalizeUserDataDir(string userDataDir)
        {
            if (string.IsNullOrWhiteSpace(userDataDir))
            {
                return string.Empty;
            }
            string trimmed = userDataDir.Trim();
            try
            {
                string full = Path.GetFullPath(trimmed);
                if (full.Length == 3 && full[1] == ':' && (full[2] == '\\' || full[2] == '/'))
                {
                    return full.Substring(0, 2) + "\\";
                }
                return full.Replace('/', '\\').TrimEnd('\\');
            }
            catch
            {
                return trimmed.Replace('/', '\\').TrimEnd('\\');
            }
        }

        public static string BuildRelaunchCommand(string launcherExePath)
        {
            if (string.IsNullOrWhiteSpace(launcherExePath))
            {
                return string.Empty;
            }
            return ProcessLauncher.EscapeCommandLineArgument(Path.GetFullPath(launcherExePath), true);
        }

        /// <summary>
        /// Validates that an icon path is an existing local drive-letter .ico file (not a UNC path,
        /// device path, relative path, or reparse point) to prevent SMB/NTLM leaks or symlink abuse.
        /// </summary>
        public static bool IsSafeLocalIconPath(string iconPath)
        {
            if (string.IsNullOrWhiteSpace(iconPath))
            {
                return false;
            }
            string trimmed = iconPath.Trim();
            if (trimmed.StartsWith("\\\\", StringComparison.Ordinal) ||
                trimmed.StartsWith("//", StringComparison.Ordinal))
            {
                return false;
            }
            if (trimmed.Length < 4 || !char.IsLetter(trimmed[0]) || trimmed[1] != ':' || (trimmed[2] != '\\' && trimmed[2] != '/'))
            {
                return false;
            }
            try
            {
                string full = Path.GetFullPath(trimmed);
                if (!full.EndsWith(".ico", StringComparison.OrdinalIgnoreCase))
                {
                    return false;
                }
                if (!File.Exists(full))
                {
                    return false;
                }
                FileAttributes attrs = File.GetAttributes(full);
                if ((attrs & FileAttributes.ReparsePoint) != 0)
                {
                    return false;
                }
                return true;
            }
            catch
            {
                return false;
            }
        }

        public static string BuildRelaunchIconResource(ProfileConfig profile, string launcherExePath)
        {
            if (profile != null && IsSafeLocalIconPath(profile.IconPath))
            {
                return Path.GetFullPath(profile.IconPath) + ",0";
            }
            if (!string.IsNullOrWhiteSpace(launcherExePath))
            {
                return Path.GetFullPath(launcherExePath) + ",0";
            }
            return string.Empty;
        }

        /// <summary>
        /// Verifies that a process looks like a Claude Desktop executable (not an unrelated app or bundled CLI).
        /// </summary>
        public static bool IsVerifiedClaudeDesktopProcess(Process proc)
        {
            if (proc == null)
            {
                return false;
            }
            try
            {
                string name = proc.ProcessName ?? string.Empty;
                if (!string.Equals(name, "Claude", StringComparison.OrdinalIgnoreCase) &&
                    !string.Equals(name, "claude-desktop", StringComparison.OrdinalIgnoreCase))
                {
                    return false;
                }

                try
                {
                    ProcessModule mod = proc.MainModule;
                    if (mod != null && !string.IsNullOrEmpty(mod.FileName))
                    {
                        string path = mod.FileName.Replace('/', '\\');
                        if (path.IndexOf("\\claude-code\\", StringComparison.OrdinalIgnoreCase) >= 0 ||
                            path.IndexOf("\\Anthropic.ClaudeCode", StringComparison.OrdinalIgnoreCase) >= 0)
                        {
                            return false;
                        }
                    }
                }
                catch
                {
                    // Reading MainModule can fail on MSIX/protected processes; ProcessName match still holds.
                }

                return true;
            }
            catch
            {
                return false;
            }
        }

        public static bool IsVerifiedClaudeDesktopPid(int pid)
        {
            if (pid <= 0)
            {
                return false;
            }
            try
            {
                using (Process proc = Process.GetProcessById(pid))
                {
                    return IsVerifiedClaudeDesktopProcess(proc);
                }
            }
            catch
            {
                return false;
            }
        }

        /// <summary>
        /// Deterministically locates the Electron browser process PID owning a given
        /// --user-data-dir by matching Chromium's HWND_MESSAGE Chrome_MessageWindow title
        /// and verifying the owning process is Claude Desktop (SEC-17).
        /// </summary>
        public static int FindBrowserPidForUserDataDir(string userDataDir)
        {
            string target = NormalizeUserDataDir(userDataDir);
            if (string.IsNullOrEmpty(target))
            {
                return 0;
            }

            IntPtr hwndMessage = new IntPtr(-3);
            IntPtr h = IntPtr.Zero;
            StringBuilder titleBuf = new StringBuilder(1024);

            while ((h = FindWindowExW(hwndMessage, h, "Chrome_MessageWindow", null)) != IntPtr.Zero)
            {
                titleBuf.Length = 0;
                int len = GetWindowTextW(h, titleBuf, titleBuf.Capacity);
                if (len <= 0)
                {
                    continue;
                }
                string winDir = NormalizeUserDataDir(titleBuf.ToString());
                if (string.Equals(winDir, target, StringComparison.OrdinalIgnoreCase))
                {
                    uint pid;
                    GetWindowThreadProcessId(h, out pid);
                    if (pid > 0 && IsVerifiedClaudeDesktopPid((int)pid))
                    {
                        return (int)pid;
                    }
                }
            }

            return 0;
        }

        public static bool ApplyToWindow(IntPtr hwnd, ProfileConfig profile, string launcherExePath)
        {
            if (hwnd == IntPtr.Zero || profile == null || !JsonStore.IsValidSlug(profile.Slug))
            {
                return false;
            }

            IPropertyStore store = null;
            bool hadPreventPinning = false;
            bool committed = false;
            try
            {
                Guid iid = IID_IPropertyStore;
                int hr = SHGetPropertyStoreForWindow(hwnd, ref iid, out store);
                if (hr != 0 || store == null)
                {
                    return false;
                }

                string aumid = BuildAppUserModelId(profile.Slug);
                string relaunchCmd = BuildRelaunchCommand(launcherExePath);
                string relaunchIcon = BuildRelaunchIconResource(profile, launcherExePath);
                string relaunchName = BuildRelaunchDisplayName(profile);

                // WSLg/msrdc.exe sets PKEY_AppUserModel_PreventPinning = VARIANT_TRUE on RAIL_WINDOW
                // instances without a matching Linux .desktop entry, hiding "Pin to taskbar" and
                // causing Explorer to ignore Relaunch* properties. Clear AUMID + PreventPinning first,
                // then write Relaunch* properties BEFORE AppUserModel.ID (per Microsoft Shell rules).
                hadPreventPinning = IsPreventPinningEnabled(store);
                if (hadPreventPinning)
                {
                    ClearProperty(store, PID_AppUserModelId);
                    ClearProperty(store, PID_PreventPinning);
                }

                if (!string.IsNullOrEmpty(relaunchCmd))
                {
                    SetStringProperty(store, PID_RelaunchCommand, relaunchCmd);
                }
                if (!string.IsNullOrEmpty(relaunchIcon))
                {
                    SetStringProperty(store, PID_RelaunchIconResource, relaunchIcon);
                }
                SetStringProperty(store, PID_RelaunchDisplayNameResource, relaunchName);

                int hrId = SetStringProperty(store, PID_AppUserModelId, aumid);
                int hrCommit = store.Commit();
                committed = (hrId == 0 && hrCommit == 0);
            }
            catch
            {
                return false;
            }
            finally
            {
                if (store != null)
                {
                    try { Marshal.ReleaseComObject(store); } catch { }
                }
            }

            try
            {
                // Explorer caches a window's unpinnable state when the taskbar button is first created
                // with PreventPinning = TRUE. Recreating the tab once after clearing PreventPinning
                // makes "Pin to taskbar" appear immediately without affecting already-pinnable windows.
                if (committed && hadPreventPinning && IsWindowVisible(hwnd))
                {
                    RefreshTaskbarTab(hwnd);
                }

                // Also apply WM_SETICON directly so unpinned taskbar buttons, titlebar, and Alt+Tab
                // immediately render the profile's custom .ico file.
                if (IsSafeLocalIconPath(profile.IconPath))
                {
                    ApplyWindowIcons(hwnd, Path.GetFullPath(profile.IconPath));
                }
            }
            catch
            {
            }

            return committed;
        }

        /// <summary>
        /// Updates Electron's system tray icon (Electron_NotifyIconHostWindow) via
        /// Shell_NotifyIconW(NIM_MODIFY) with the profile's .ico and "Claude (&lt;Name&gt;)"
        /// hover tooltip (NIF_SHOWTIP for Windows 10/11 NOTIFYICON_VERSION_4 compatibility).
        /// </summary>
        public static bool ApplyTrayIdentity(int pid, ProfileConfig profile)
        {
            if (pid <= 0 || profile == null)
            {
                return false;
            }

            List<IntPtr> trayHosts = FindNotifyIconHostWindowsForPid(pid);
            if (trayHosts.Count == 0)
            {
                return false;
            }

            IntPtr hIcon = IntPtr.Zero;
            if (IsSafeLocalIconPath(profile.IconPath))
            {
                string fullIcon = Path.GetFullPath(profile.IconPath);
                hIcon = LoadImage(IntPtr.Zero, fullIcon, IMAGE_ICON, 32, 32, LR_LOADFROMFILE);
                if (hIcon == IntPtr.Zero)
                {
                    hIcon = LoadImage(IntPtr.Zero, fullIcon, IMAGE_ICON, 16, 16, LR_LOADFROMFILE);
                }
            }

            string tip = BuildTrayTooltip(profile);
            bool modifiedAny = false;

            try
            {
                for (int i = 0; i < trayHosts.Count; i++)
                {
                    IntPtr trayHwnd = trayHosts[i];
                    for (int u = 0; u < TrayUidProbeOrder.Length; u++)
                    {
                        NOTIFYICONDATA nid = new NOTIFYICONDATA();
                        nid.cbSize = (uint)Marshal.SizeOf(typeof(NOTIFYICONDATA));
                        nid.hWnd = trayHwnd;
                        nid.uID = TrayUidProbeOrder[u];
                        nid.uFlags = NIF_TIP | NIF_SHOWTIP | (hIcon != IntPtr.Zero ? NIF_ICON : 0u);
                        nid.hIcon = hIcon;
                        nid.szTip = tip;

                        if (Shell_NotifyIconW(NIM_MODIFY, ref nid))
                        {
                            modifiedAny = true;
                            break;
                        }
                    }
                }
            }
            catch
            {
            }
            finally
            {
                if (hIcon != IntPtr.Zero)
                {
                    try { DestroyIcon(hIcon); } catch { }
                }
            }

            return modifiedAny;
        }

        public static string ResolveSandboxDistroName(ClaudeFixConfig config)
        {
            if (config != null && config.Sandbox != null && !string.IsNullOrWhiteSpace(config.Sandbox.WslDistroName))
            {
                return config.Sandbox.WslDistroName.Trim();
            }
            return "claude-fix-sandbox";
        }

        public static bool IsProfileOwnedAppUserModelId(string aumid)
        {
            if (string.IsNullOrWhiteSpace(aumid))
            {
                return false;
            }
            return aumid.Trim().StartsWith("ClaudeFix.Profile.", StringComparison.OrdinalIgnoreCase);
        }

        /// <summary>
        /// Checks whether a WSLg RAIL_WINDOW title belongs to Claude Desktop inside the given
        /// WSL2 sandbox distro (e.g. "Claude (claude-fix-sandbox)"), while excluding unrelated
        /// sandbox helper windows such as the fallback Zenity sign-in prompt.
        /// </summary>
        public static bool IsWslgClaudeWindowTitle(string title, string distroName)
        {
            if (string.IsNullOrWhiteSpace(title) || string.IsNullOrWhiteSpace(distroName))
            {
                return false;
            }

            string trimmed = title.Trim();
            string suffix = " (" + distroName.Trim() + ")";
            if (!trimmed.EndsWith(suffix, StringComparison.OrdinalIgnoreCase))
            {
                return false;
            }

            string baseTitle = trimmed.Substring(0, trimmed.Length - suffix.Length).Trim();
            if (string.IsNullOrEmpty(baseTitle))
            {
                return false;
            }

            if (baseTitle.StartsWith("claude-fix Sandbox", StringComparison.OrdinalIgnoreCase))
            {
                return false;
            }

            return baseTitle.IndexOf("Claude", StringComparison.OrdinalIgnoreCase) >= 0;
        }

        public static bool IsVerifiedWslgProcess(int pid)
        {
            if (pid <= 0)
            {
                return false;
            }
            try
            {
                using (Process proc = Process.GetProcessById(pid))
                {
                    string name = proc.ProcessName ?? string.Empty;
                    return string.Equals(name, "msrdc", StringComparison.OrdinalIgnoreCase);
                }
            }
            catch
            {
                return false;
            }
        }

        public static string GetWindowAppUserModelId(IntPtr hwnd)
        {
            if (hwnd == IntPtr.Zero)
            {
                return string.Empty;
            }

            IPropertyStore store = null;
            try
            {
                Guid iid = IID_IPropertyStore;
                int hr = SHGetPropertyStoreForWindow(hwnd, ref iid, out store);
                if (hr != 0 || store == null)
                {
                    return string.Empty;
                }

                PROPERTYKEY key = new PROPERTYKEY
                {
                    fmtid = FMTID_AppUserModel,
                    pid = PID_AppUserModelId
                };
                PROPVARIANT pv;
                hr = store.GetValue(ref key, out pv);
                if (hr == 0 && pv.vt == VT_LPWSTR && pv.ptr != IntPtr.Zero)
                {
                    try
                    {
                        return Marshal.PtrToStringUni(pv.ptr) ?? string.Empty;
                    }
                    finally
                    {
                        PropVariantClear(ref pv);
                    }
                }
                return string.Empty;
            }
            catch
            {
                return string.Empty;
            }
            finally
            {
                if (store != null)
                {
                    try { Marshal.ReleaseComObject(store); } catch { }
                }
            }
        }

        public static bool IsWindowPreventPinningSet(IntPtr hwnd)
        {
            if (hwnd == IntPtr.Zero)
            {
                return false;
            }

            IPropertyStore store = null;
            try
            {
                Guid iid = IID_IPropertyStore;
                int hr = SHGetPropertyStoreForWindow(hwnd, ref iid, out store);
                if (hr != 0 || store == null)
                {
                    return false;
                }
                return IsPreventPinningEnabled(store);
            }
            catch
            {
                return false;
            }
            finally
            {
                if (store != null)
                {
                    try { Marshal.ReleaseComObject(store); } catch { }
                }
            }
        }

        private static bool IsPreventPinningEnabled(IPropertyStore store)
        {
            if (store == null)
            {
                return false;
            }

            PROPERTYKEY key = new PROPERTYKEY
            {
                fmtid = FMTID_AppUserModel,
                pid = PID_PreventPinning
            };
            PROPVARIANT pv;
            int hr = store.GetValue(ref key, out pv);
            if (hr != 0)
            {
                return false;
            }
            try
            {
                return pv.vt == VT_BOOL && pv.boolVal != 0;
            }
            finally
            {
                PropVariantClear(ref pv);
            }
        }

        private static bool RefreshTaskbarTab(IntPtr hwnd)
        {
            if (hwnd == IntPtr.Zero || !IsWindow(hwnd))
            {
                return false;
            }

            object taskbarObj = null;
            try
            {
                taskbarObj = new TaskbarListCoClass();
                ITaskbarList taskbar = (ITaskbarList)taskbarObj;
                if (taskbar.HrInit() != 0)
                {
                    return false;
                }

                bool wasForeground = (GetForegroundWindow() == hwnd);
                taskbar.DeleteTab(hwnd);
                Thread.Sleep(200);
                if (!IsWindow(hwnd))
                {
                    return false;
                }
                int hrAdd = taskbar.AddTab(hwnd);
                if (hrAdd == 0 && wasForeground)
                {
                    taskbar.ActivateTab(hwnd);
                }
                return hrAdd == 0;
            }
            catch
            {
                return false;
            }
            finally
            {
                if (taskbarObj != null)
                {
                    try { Marshal.ReleaseComObject(taskbarObj); } catch { }
                }
            }
        }

        private static IntPtr GetWindowBigIconHandle(IntPtr hwnd)
        {
            if (hwnd == IntPtr.Zero)
            {
                return IntPtr.Zero;
            }
            try
            {
                IntPtr iconHandle;
                IntPtr ok = SendMessageTimeout(hwnd, WM_GETICON, new IntPtr(1), IntPtr.Zero, SMTO_ABORTIFHUNG, 1500, out iconHandle);
                return ok != IntPtr.Zero ? iconHandle : IntPtr.Zero;
            }
            catch
            {
                return IntPtr.Zero;
            }
        }

        private static bool IsVisibleTopLevelWslgRailWindow(IntPtr hWnd)
        {
            if (hWnd == IntPtr.Zero || !IsWindowVisible(hWnd) || GetWindow(hWnd, GW_OWNER) != IntPtr.Zero)
            {
                return false;
            }

            StringBuilder clsBuf = new StringBuilder(64);
            if (GetClassNameW(hWnd, clsBuf, clsBuf.Capacity) <= 0 ||
                !string.Equals(clsBuf.ToString(), WslgRailWindowClass, StringComparison.Ordinal))
            {
                return false;
            }

            uint winPid;
            GetWindowThreadProcessId(hWnd, out winPid);
            return winPid > 0 && IsVerifiedWslgProcess((int)winPid);
        }

        /// <summary>
        /// Snapshots all currently visible top-level WSLg RAIL_WINDOW handles owned by msrdc.exe
        /// immediately before launching a WSL2 profile so the newly created window can be detected.
        /// </summary>
        public static HashSet<IntPtr> SnapshotWslgRailWindows()
        {
            HashSet<IntPtr> result = new HashSet<IntPtr>();
            EnumWindows(delegate(IntPtr hWnd, IntPtr lParam)
            {
                if (IsVisibleTopLevelWslgRailWindow(hWnd))
                {
                    result.Add(hWnd);
                }
                return true;
            }, IntPtr.Zero);
            return result;
        }

        /// <summary>
        /// Locates visible top-level WSLg RAIL_WINDOW handles already stamped with this profile's
        /// AppUserModelID (pure local Win32 enumeration; never invokes wsl.exe).
        /// </summary>
        public static List<IntPtr> FindWslgWindowsForProfile(ProfileConfig profile)
        {
            List<IntPtr> found = new List<IntPtr>();
            if (profile == null || !JsonStore.IsValidSlug(profile.Slug))
            {
                return found;
            }

            string expectedAumid = BuildAppUserModelId(profile.Slug);
            EnumWindows(delegate(IntPtr hWnd, IntPtr lParam)
            {
                if (!IsVisibleTopLevelWslgRailWindow(hWnd))
                {
                    return true;
                }
                string aumid = GetWindowAppUserModelId(hWnd);
                if (string.Equals(aumid, expectedAumid, StringComparison.OrdinalIgnoreCase))
                {
                    found.Add(hWnd);
                }
                return true;
            }, IntPtr.Zero);

            return found;
        }

        private static IntPtr FindNewUnassignedWslgClaudeWindow(HashSet<IntPtr> preLaunchSnapshot, string distroName)
        {
            IntPtr match = IntPtr.Zero;
            StringBuilder titleBuf = new StringBuilder(512);

            EnumWindows(delegate(IntPtr hWnd, IntPtr lParam)
            {
                if (preLaunchSnapshot != null && preLaunchSnapshot.Contains(hWnd))
                {
                    return true;
                }
                if (!IsVisibleTopLevelWslgRailWindow(hWnd))
                {
                    return true;
                }

                titleBuf.Length = 0;
                if (GetWindowTextW(hWnd, titleBuf, titleBuf.Capacity) <= 0)
                {
                    return true;
                }
                if (!IsWslgClaudeWindowTitle(titleBuf.ToString(), distroName))
                {
                    return true;
                }

                string existingAumid = GetWindowAppUserModelId(hWnd);
                if (IsProfileOwnedAppUserModelId(existingAumid))
                {
                    return true;
                }

                match = hWnd;
                return false;
            }, IntPtr.Zero);

            return match;
        }

        private static bool ClaimAndApplyToWslgWindow(IntPtr hwnd, ProfileConfig profile, string launcherExePath)
        {
            if (hwnd == IntPtr.Zero || profile == null || !JsonStore.IsValidSlug(profile.Slug))
            {
                return false;
            }

            string expectedAumid = BuildAppUserModelId(profile.Slug);
            Mutex claimMutex = null;
            bool acquired = false;
            try
            {
                claimMutex = new Mutex(false, WslgIdentityMutexName);
                try
                {
                    acquired = claimMutex.WaitOne(2000);
                }
                catch (AbandonedMutexException)
                {
                    acquired = true;
                }

                string currentAumid = GetWindowAppUserModelId(hwnd);
                if (IsProfileOwnedAppUserModelId(currentAumid) &&
                    !string.Equals(currentAumid, expectedAumid, StringComparison.OrdinalIgnoreCase))
                {
                    return false;
                }

                return ApplyToWindow(hwnd, profile, launcherExePath);
            }
            catch
            {
                return false;
            }
            finally
            {
                if (acquired && claimMutex != null)
                {
                    try { claimMutex.ReleaseMutex(); } catch { }
                }
                if (claimMutex != null)
                {
                    try { claimMutex.Close(); } catch { }
                }
            }
        }

        /// <summary>
        /// Waits for a WSL2-sandboxed Claude Desktop WSLg RAIL_WINDOW to appear and applies
        /// per-profile AppUserModelID, RelaunchIconResource, RelaunchCommand, and WM_SETICON.
        /// </summary>
        public static IntPtr WaitAndApplyToWslgWindow(
            Process spawnedWslProcess,
            HashSet<IntPtr> preLaunchSnapshot,
            ClaudeFixConfig config,
            ProfileConfig profile,
            string launcherExePath,
            int timeoutMs,
            ManualResetEvent stopSignal)
        {
            if (profile == null || !profile.IsWslSandbox || !JsonStore.IsValidSlug(profile.Slug))
            {
                return IntPtr.Zero;
            }

            string distroName = ResolveSandboxDistroName(config);
            string effectiveLauncher = !string.IsNullOrWhiteSpace(launcherExePath) ? launcherExePath : profile.LauncherExePath;
            Stopwatch sw = Stopwatch.StartNew();
            long exitedAtMs = -1;

            while (sw.ElapsedMilliseconds < timeoutMs)
            {
                if (stopSignal != null && stopSignal.WaitOne(0))
                {
                    return IntPtr.Zero;
                }

                // 1. If this profile already has a stamped WSLg window (e.g., second-instance handoff), refresh it.
                List<IntPtr> owned = FindWslgWindowsForProfile(profile);
                if (owned.Count > 0)
                {
                    for (int i = 0; i < owned.Count; i++)
                    {
                        ApplyToWindow(owned[i], profile, effectiveLauncher);
                    }
                    return owned[0];
                }

                // 2. Look for a newly appeared unassigned WSLg Claude window for this sandbox distro.
                IntPtr candidate = FindNewUnassignedWslgClaudeWindow(preLaunchSnapshot, distroName);
                if (candidate != IntPtr.Zero && ClaimAndApplyToWslgWindow(candidate, profile, effectiveLauncher))
                {
                    return candidate;
                }

                // Allow a brief grace window if wsl.exe exited quickly (e.g., --exec handed off to an existing instance).
                if (spawnedWslProcess != null)
                {
                    bool hasExited = false;
                    try { hasExited = spawnedWslProcess.HasExited; } catch { hasExited = true; }
                    if (hasExited)
                    {
                        if (exitedAtMs < 0)
                        {
                            exitedAtMs = sw.ElapsedMilliseconds;
                        }
                        else if ((sw.ElapsedMilliseconds - exitedAtMs) >= 3000)
                        {
                            break;
                        }
                    }
                }

                if (stopSignal != null)
                {
                    if (stopSignal.WaitOne(250))
                    {
                        return IntPtr.Zero;
                    }
                }
                else
                {
                    Thread.Sleep(250);
                }
            }

            return IntPtr.Zero;
        }

        /// <summary>
        /// Keeps a WSL2 profile's WSLg RAIL_WINDOW taskbar identity and icon applied for the
        /// lifetime of the launcher's URL-bridge process, re-applying if WSLg/msrdc resets the
        /// window icon or if the user updates the profile's icon in config.json.
        /// </summary>
        public static void MaintainWslgWindowIdentity(
            Process spawnedWslProcess,
            HashSet<IntPtr> preLaunchSnapshot,
            string configPath,
            ClaudeFixConfig initialConfig,
            ProfileConfig initialProfile,
            string launcherExePath,
            ManualResetEvent stopSignal)
        {
            if (initialProfile == null || !initialProfile.IsWslSandbox || !JsonStore.IsValidSlug(initialProfile.Slug))
            {
                return;
            }

            ClaudeFixConfig currentConfig = initialConfig;
            ProfileConfig currentProfile = initialProfile;
            string effectiveLauncher = !string.IsNullOrWhiteSpace(launcherExePath) ? launcherExePath : currentProfile.LauncherExePath;
            string expectedAumid = BuildAppUserModelId(currentProfile.Slug);
            long lastConfigTicks = GetFileLastWriteTicksSafe(configPath);

            IntPtr trackedHwnd = WaitAndApplyToWslgWindow(
                spawnedWslProcess,
                preLaunchSnapshot,
                currentConfig,
                currentProfile,
                effectiveLauncher,
                30000,
                stopSignal);

            if (trackedHwnd != IntPtr.Zero)
            {
                // Re-apply once briefly after initial RAIL window map settles.
                if (stopSignal != null ? !stopSignal.WaitOne(1500) : true)
                {
                    if (stopSignal == null)
                    {
                        Thread.Sleep(1500);
                    }
                    if (IsWindow(trackedHwnd))
                    {
                        ApplyToWindow(trackedHwnd, currentProfile, effectiveLauncher);
                    }
                }
            }

            while (stopSignal == null || !stopSignal.WaitOne(3000))
            {
                if (spawnedWslProcess != null)
                {
                    bool exited = false;
                    try { exited = spawnedWslProcess.HasExited; } catch { exited = true; }
                    if (exited)
                    {
                        break;
                    }
                }

                bool configChanged = false;
                long nowConfigTicks = GetFileLastWriteTicksSafe(configPath);
                if (nowConfigTicks != 0 && nowConfigTicks != lastConfigTicks)
                {
                    lastConfigTicks = nowConfigTicks;
                    try
                    {
                        ClaudeFixConfig reloaded = JsonStore.LoadConfig(configPath);
                        ProfileConfig updatedProfile = JsonStore.FindProfile(reloaded, currentProfile.Slug);
                        if (updatedProfile != null)
                        {
                            currentConfig = reloaded;
                            currentProfile = updatedProfile;
                            if (!string.IsNullOrWhiteSpace(updatedProfile.LauncherExePath))
                            {
                                effectiveLauncher = updatedProfile.LauncherExePath;
                            }
                            configChanged = true;
                        }
                    }
                    catch
                    {
                    }
                }

                if (trackedHwnd != IntPtr.Zero && IsWindow(trackedHwnd))
                {
                    string currAumid = GetWindowAppUserModelId(trackedHwnd);
                    bool preventPinningSet = IsWindowPreventPinningSet(trackedHwnd);
                    IntPtr currBigIcon = GetWindowBigIconHandle(trackedHwnd);
                    bool needsReapply = configChanged ||
                        preventPinningSet ||
                        !string.Equals(currAumid, expectedAumid, StringComparison.OrdinalIgnoreCase) ||
                        (currBigIcon == IntPtr.Zero && IsSafeLocalIconPath(currentProfile.IconPath));

                    if (needsReapply)
                    {
                        ApplyToWindow(trackedHwnd, currentProfile, effectiveLauncher);
                    }
                }
                else
                {
                    trackedHwnd = IntPtr.Zero;
                    List<IntPtr> owned = FindWslgWindowsForProfile(currentProfile);
                    if (owned.Count > 0)
                    {
                        trackedHwnd = owned[0];
                        ApplyToWindow(trackedHwnd, currentProfile, effectiveLauncher);
                    }
                    else
                    {
                        string distroName = ResolveSandboxDistroName(currentConfig);
                        IntPtr candidate = FindNewUnassignedWslgClaudeWindow(preLaunchSnapshot, distroName);
                        if (candidate != IntPtr.Zero && ClaimAndApplyToWslgWindow(candidate, currentProfile, effectiveLauncher))
                        {
                            trackedHwnd = candidate;
                        }
                    }
                }

                if (stopSignal == null)
                {
                    Thread.Sleep(3000);
                }
            }
        }

        private static long GetFileLastWriteTicksSafe(string path)
        {
            if (string.IsNullOrWhiteSpace(path))
            {
                return 0;
            }
            try
            {
                return File.Exists(path) ? File.GetLastWriteTimeUtc(path).Ticks : 0;
            }
            catch
            {
                return 0;
            }
        }

        /// <summary>
        /// Applies taskbar identity (AppUserModelID, Relaunch, WM_SETICON) and system tray
        /// icon + hover tooltip to an already-running profile matched by its --user-data-dir
        /// (or stamped WSLg RAIL_WINDOW for WSL2 profiles).
        /// </summary>
        public static bool ApplyAllToRunningProfile(ProfileConfig profile, string launcherExePath)
        {
            if (profile == null)
            {
                return false;
            }

            string effectiveLauncher = !string.IsNullOrWhiteSpace(launcherExePath) ? launcherExePath : profile.LauncherExePath;

            if (profile.IsWslSandbox)
            {
                List<IntPtr> wslgWindows = FindWslgWindowsForProfile(profile);
                bool appliedWslg = false;
                for (int i = 0; i < wslgWindows.Count; i++)
                {
                    if (ApplyToWindow(wslgWindows[i], profile, effectiveLauncher))
                    {
                        appliedWslg = true;
                    }
                }
                return appliedWslg;
            }

            int pid = FindBrowserPidForUserDataDir(profile.UserDataDir);
            if (pid <= 0)
            {
                return false;
            }

            bool any = false;

            List<IntPtr> windows = FindVisibleTopLevelWindowsForPid(pid);
            for (int i = 0; i < windows.Count; i++)
            {
                if (ApplyToWindow(windows[i], profile, effectiveLauncher))
                {
                    any = true;
                }
            }

            if (ApplyTrayIdentity(pid, profile))
            {
                any = true;
            }

            return any;
        }

        /// <summary>
        /// If a running profile's main Claude window was hidden to tray (e.g. clicking 'X'),
        /// transitions it to minimized-without-focus (SW_SHOWMINNOACTIVE) and re-stamps its
        /// taskbar identity so the Windows taskbar still shows the profile's running indicator.
        /// </summary>
        public static bool EnsureClosedWindowInTaskbar(ProfileConfig profile, string launcherExePath)
        {
            if (profile == null)
            {
                return false;
            }

            int pid = FindBrowserPidForUserDataDir(profile.UserDataDir);
            if (pid <= 0)
            {
                return false;
            }

            // Already has a visible (normal or minimized) taskbar window.
            List<IntPtr> visible = FindVisibleTopLevelWindowsForPid(pid);
            if (visible.Count > 0)
            {
                return false;
            }

            IntPtr hiddenMain = FindHiddenMainAppWindowForPid(pid);
            if (hiddenMain == IntPtr.Zero)
            {
                return false;
            }

            string effectiveLauncher = !string.IsNullOrWhiteSpace(launcherExePath) ? launcherExePath : profile.LauncherExePath;
            ApplyToWindow(hiddenMain, profile, effectiveLauncher);
            ShowWindow(hiddenMain, SW_SHOWMINNOACTIVE);
            ApplyToWindow(hiddenMain, profile, effectiveLauncher);
            return true;
        }

        /// <summary>
        /// Restores and focuses a running profile's main Claude window if present.
        /// Returns false if the profile is not running or has no restorable window.
        /// </summary>
        public static bool FocusRunningProfile(ProfileConfig profile, string launcherExePath)
        {
            if (profile == null)
            {
                return false;
            }

            string effectiveLauncher = !string.IsNullOrWhiteSpace(launcherExePath) ? launcherExePath : profile.LauncherExePath;

            if (profile.IsWslSandbox)
            {
                List<IntPtr> wslgWindows = FindWslgWindowsForProfile(profile);
                if (wslgWindows.Count == 0)
                {
                    return false;
                }

                IntPtr wslTarget = wslgWindows[0];
                ApplyToWindow(wslTarget, profile, effectiveLauncher);
                if (!IsWindowVisible(wslTarget) || IsIconic(wslTarget))
                {
                    ShowWindow(wslTarget, SW_RESTORE);
                }
                else
                {
                    ShowWindow(wslTarget, SW_SHOW);
                }
                SetForegroundWindow(wslTarget);
                return true;
            }

            int pid = FindBrowserPidForUserDataDir(profile.UserDataDir);
            if (pid <= 0)
            {
                return false;
            }

            IntPtr target = IntPtr.Zero;
            List<IntPtr> visible = FindVisibleTopLevelWindowsForPid(pid);
            if (visible.Count > 0)
            {
                target = visible[0];
            }
            else
            {
                target = FindHiddenMainAppWindowForPid(pid);
            }

            if (target == IntPtr.Zero)
            {
                return false;
            }

            ApplyToWindow(target, profile, effectiveLauncher);

            if (!IsWindowVisible(target) || IsIconic(target))
            {
                ShowWindow(target, SW_RESTORE);
            }
            else
            {
                ShowWindow(target, SW_SHOW);
            }

            SetForegroundWindow(target);
            ApplyTrayIdentity(pid, profile);
            return true;
        }

        /// <summary>
        /// Stops a specific running profile by terminating its verified Electron browser PID
        /// (matched strictly via its Chrome_MessageWindow --user-data-dir title).
        /// </summary>
        public static bool QuitRunningProfile(ProfileConfig profile)
        {
            if (profile == null)
            {
                return false;
            }

            int pid = FindBrowserPidForUserDataDir(profile.UserDataDir);
            if (pid <= 0)
            {
                return false;
            }

            try
            {
                using (Process proc = Process.GetProcessById(pid))
                {
                    if (!IsVerifiedClaudeDesktopProcess(proc))
                    {
                        return false;
                    }
                    if (!proc.HasExited)
                    {
                        proc.Kill();
                        proc.WaitForExit(3000);
                    }
                    return true;
                }
            }
            catch
            {
                return false;
            }
        }

        /// <summary>
        /// Waits for a visible top-level window (and system tray icon) of the launched
        /// Claude Desktop profile and applies per-profile AppUserModelID, RelaunchIconResource,
        /// WM_SETICON, and system tray icon + hover tooltip.
        /// </summary>
        public static bool WaitAndApplyToProcess(Process spawnedProcess, ProfileConfig profile, string launcherExePath, int timeoutMs)
        {
            if (spawnedProcess == null || profile == null)
            {
                return false;
            }

            int spawnedPid = 0;
            try
            {
                spawnedPid = spawnedProcess.Id;
            }
            catch
            {
                spawnedPid = 0;
            }

            Stopwatch sw = Stopwatch.StartNew();
            bool windowApplied = false;
            bool trayApplied = false;
            IntPtr appliedHwnd = IntPtr.Zero;

            while (sw.ElapsedMilliseconds < timeoutMs)
            {
                int browserPid = FindBrowserPidForUserDataDir(profile.UserDataDir);
                int effectivePid = browserPid > 0 ? browserPid : spawnedPid;

                bool spawnedExited = false;
                try
                {
                    spawnedExited = spawnedProcess.HasExited;
                }
                catch
                {
                    spawnedExited = true;
                }

                if (effectivePid > 0)
                {
                    List<IntPtr> windows = FindVisibleTopLevelWindowsForPid(effectivePid);
                    for (int i = 0; i < windows.Count; i++)
                    {
                        if (ApplyToWindow(windows[i], profile, launcherExePath))
                        {
                            windowApplied = true;
                            appliedHwnd = windows[i];
                        }
                    }

                    if (!trayApplied && ApplyTrayIdentity(effectivePid, profile))
                    {
                        trayApplied = true;
                    }
                }

                if (windowApplied && trayApplied)
                {
                    // Re-apply once briefly in case Electron finishes initializing window/tray state right after show.
                    Thread.Sleep(1500);
                    int postPid = FindBrowserPidForUserDataDir(profile.UserDataDir);
                    if (postPid <= 0)
                    {
                        postPid = effectivePid;
                    }
                    if (postPid > 0)
                    {
                        List<IntPtr> postWindows = FindVisibleTopLevelWindowsForPid(postPid);
                        if (postWindows.Count > 0)
                        {
                            for (int i = 0; i < postWindows.Count; i++)
                            {
                                ApplyToWindow(postWindows[i], profile, launcherExePath);
                            }
                        }
                        else if (appliedHwnd != IntPtr.Zero)
                        {
                            ApplyToWindow(appliedHwnd, profile, launcherExePath);
                        }
                        ApplyTrayIdentity(postPid, profile);
                    }
                    return true;
                }

                // If the launcher's child exited because this profile was already running
                // (Electron second-instance handoff), apply once to the existing browser PID and finish.
                if (spawnedExited && browserPid <= 0)
                {
                    break;
                }
                if (spawnedExited && browserPid > 0 && (windowApplied || trayApplied))
                {
                    Thread.Sleep(400);
                    ApplyAllToRunningProfile(profile, launcherExePath);
                    return true;
                }

                Thread.Sleep(250);
            }

            if (windowApplied && !trayApplied)
            {
                int finalPid = FindBrowserPidForUserDataDir(profile.UserDataDir);
                if (finalPid <= 0)
                {
                    finalPid = spawnedPid;
                }
                if (finalPid > 0)
                {
                    ApplyTrayIdentity(finalPid, profile);
                }
            }

            return windowApplied || trayApplied;
        }

        public static List<IntPtr> FindVisibleTopLevelWindowsForPid(int pid)
        {
            List<IntPtr> found = new List<IntPtr>();
            if (pid <= 0)
            {
                return found;
            }

            uint targetPid = (uint)pid;
            EnumWindows(delegate(IntPtr hWnd, IntPtr lParam)
            {
                uint winPid;
                GetWindowThreadProcessId(hWnd, out winPid);
                if (winPid == targetPid && IsWindowVisible(hWnd) && GetWindow(hWnd, GW_OWNER) == IntPtr.Zero)
                {
                    found.Add(hWnd);
                }
                return true;
            }, IntPtr.Zero);

            return found;
        }

        public static List<IntPtr> FindNotifyIconHostWindowsForPid(int pid)
        {
            List<IntPtr> found = new List<IntPtr>();
            if (pid <= 0)
            {
                return found;
            }

            uint targetPid = (uint)pid;
            StringBuilder clsBuf = new StringBuilder(128);
            EnumWindows(delegate(IntPtr hWnd, IntPtr lParam)
            {
                uint winPid;
                GetWindowThreadProcessId(hWnd, out winPid);
                if (winPid == targetPid)
                {
                    clsBuf.Length = 0;
                    if (GetClassNameW(hWnd, clsBuf, clsBuf.Capacity) > 0 &&
                        string.Equals(clsBuf.ToString(), "Electron_NotifyIconHostWindow", StringComparison.Ordinal))
                    {
                        found.Add(hWnd);
                    }
                }
                return true;
            }, IntPtr.Zero);

            return found;
        }

        private static IntPtr FindHiddenMainAppWindowForPid(int pid)
        {
            if (pid <= 0)
            {
                return IntPtr.Zero;
            }

            uint targetPid = (uint)pid;
            IntPtr match = IntPtr.Zero;
            StringBuilder clsBuf = new StringBuilder(128);
            StringBuilder titleBuf = new StringBuilder(256);

            EnumWindows(delegate(IntPtr hWnd, IntPtr lParam)
            {
                uint winPid;
                GetWindowThreadProcessId(hWnd, out winPid);
                if (winPid != targetPid || GetWindow(hWnd, GW_OWNER) != IntPtr.Zero)
                {
                    return true;
                }

                clsBuf.Length = 0;
                if (GetClassNameW(hWnd, clsBuf, clsBuf.Capacity) <= 0 ||
                    !string.Equals(clsBuf.ToString(), "Chrome_WidgetWin_1", StringComparison.Ordinal))
                {
                    return true;
                }

                int style = GetWindowLong(hWnd, GWL_STYLE);
                if ((style & WS_CAPTION) != WS_CAPTION)
                {
                    return true;
                }

                titleBuf.Length = 0;
                if (GetWindowTextW(hWnd, titleBuf, titleBuf.Capacity) > 0 &&
                    !string.IsNullOrWhiteSpace(titleBuf.ToString()))
                {
                    match = hWnd;
                    return false;
                }
                return true;
            }, IntPtr.Zero);

            return match;
        }

        private static CachedIconHandles GetOrLoadWindowIcons(string iconPath)
        {
            string normPath = NormalizeUserDataDir(iconPath);
            long stampTicks = 0;
            try
            {
                stampTicks = File.GetLastWriteTimeUtc(normPath).Ticks;
            }
            catch
            {
            }
            string cacheKey = normPath + "|" + stampTicks.ToString();

            lock (IconCacheLock)
            {
                CachedIconHandles existing;
                if (WindowIconCache.TryGetValue(normPath, out existing))
                {
                    if (string.Equals(existing.CacheKey, cacheKey, StringComparison.Ordinal))
                    {
                        return existing;
                    }
                    if (existing.BigIcon != IntPtr.Zero)
                    {
                        try { DestroyIcon(existing.BigIcon); } catch { }
                    }
                    if (existing.SmallIcon != IntPtr.Zero)
                    {
                        try { DestroyIcon(existing.SmallIcon); } catch { }
                    }
                    WindowIconCache.Remove(normPath);
                }

                IntPtr hBig = LoadImage(IntPtr.Zero, normPath, IMAGE_ICON, 32, 32, LR_LOADFROMFILE);
                IntPtr hSmall = LoadImage(IntPtr.Zero, normPath, IMAGE_ICON, 16, 16, LR_LOADFROMFILE);
                CachedIconHandles created = new CachedIconHandles
                {
                    CacheKey = cacheKey,
                    BigIcon = hBig,
                    SmallIcon = hSmall
                };
                WindowIconCache[normPath] = created;
                return created;
            }
        }

        public static void ClearCachedWindowIcons()
        {
            lock (IconCacheLock)
            {
                foreach (CachedIconHandles item in WindowIconCache.Values)
                {
                    if (item == null) { continue; }
                    if (item.BigIcon != IntPtr.Zero)
                    {
                        try { DestroyIcon(item.BigIcon); } catch { }
                    }
                    if (item.SmallIcon != IntPtr.Zero)
                    {
                        try { DestroyIcon(item.SmallIcon); } catch { }
                    }
                }
                WindowIconCache.Clear();
            }
        }

        private static void ApplyWindowIcons(IntPtr hwnd, string iconPath)
        {
            try
            {
                CachedIconHandles icons = GetOrLoadWindowIcons(iconPath);
                IntPtr result;
                if (icons.BigIcon != IntPtr.Zero)
                {
                    SendMessageTimeout(hwnd, WM_SETICON, new IntPtr(1), icons.BigIcon, SMTO_ABORTIFHUNG, 3000, out result);
                }
                if (icons.SmallIcon != IntPtr.Zero)
                {
                    SendMessageTimeout(hwnd, WM_SETICON, IntPtr.Zero, icons.SmallIcon, SMTO_ABORTIFHUNG, 3000, out result);
                }
            }
            catch
            {
            }
        }

        private static int ClearProperty(IPropertyStore store, uint pid)
        {
            PROPERTYKEY key = new PROPERTYKEY
            {
                fmtid = FMTID_AppUserModel,
                pid = pid
            };
            PROPVARIANT pv = new PROPVARIANT
            {
                vt = VT_EMPTY
            };
            return store.SetValue(ref key, ref pv);
        }

        private static int SetStringProperty(IPropertyStore store, uint pid, string value)
        {
            PROPERTYKEY key = new PROPERTYKEY
            {
                fmtid = FMTID_AppUserModel,
                pid = pid
            };
            PROPVARIANT pv = new PROPVARIANT
            {
                vt = VT_LPWSTR,
                ptr = Marshal.StringToCoTaskMemUni(value ?? string.Empty)
            };
            try
            {
                return store.SetValue(ref key, ref pv);
            }
            finally
            {
                PropVariantClear(ref pv);
            }
        }
    }
}
