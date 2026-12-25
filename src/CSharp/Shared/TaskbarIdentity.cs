// Copyright (c) 2026 Shazron Abdullah (shaztechio)
// SPDX-License-Identifier: MIT

using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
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
        private const ushort VT_LPWSTR = 31;
        private const uint GW_OWNER = 4;
        private const uint IMAGE_ICON = 1;
        private const uint LR_LOADFROMFILE = 0x0010;
        private const uint WM_SETICON = 0x0080;
        private const uint SMTO_ABORTIFHUNG = 0x0002;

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
            public IntPtr ptr;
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

        private delegate bool EnumWindowsProc(IntPtr hWnd, IntPtr lParam);

        [DllImport("shell32.dll")]
        private static extern int SHGetPropertyStoreForWindow(IntPtr hwnd, ref Guid iid, out IPropertyStore propertyStore);

        [DllImport("ole32.dll")]
        private static extern int PropVariantClear(ref PROPVARIANT pvar);

        [DllImport("user32.dll")]
        private static extern bool EnumWindows(EnumWindowsProc lpEnumFunc, IntPtr lParam);

        [DllImport("user32.dll")]
        private static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint lpdwProcessId);

        [DllImport("user32.dll")]
        private static extern bool IsWindowVisible(IntPtr hWnd);

        [DllImport("user32.dll")]
        private static extern IntPtr GetWindow(IntPtr hWnd, uint uCmd);

        [DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        private static extern IntPtr LoadImage(IntPtr hInst, string lpszName, uint uType, int cxDesired, int cyDesired, uint fuLoad);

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

        public static string BuildRelaunchCommand(string launcherExePath)
        {
            if (string.IsNullOrWhiteSpace(launcherExePath))
            {
                return string.Empty;
            }
            return ProcessLauncher.EscapeCommandLineArgument(Path.GetFullPath(launcherExePath), true);
        }

        public static string BuildRelaunchIconResource(ProfileConfig profile, string launcherExePath)
        {
            if (profile != null && !string.IsNullOrWhiteSpace(profile.IconPath) && File.Exists(profile.IconPath))
            {
                return Path.GetFullPath(profile.IconPath) + ",0";
            }
            if (!string.IsNullOrWhiteSpace(launcherExePath))
            {
                return Path.GetFullPath(launcherExePath) + ",0";
            }
            return string.Empty;
        }

        public static bool ApplyToWindow(IntPtr hwnd, ProfileConfig profile, string launcherExePath)
        {
            if (hwnd == IntPtr.Zero || profile == null || !JsonStore.IsValidSlug(profile.Slug))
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

                string aumid = BuildAppUserModelId(profile.Slug);
                string relaunchCmd = BuildRelaunchCommand(launcherExePath);
                string relaunchIcon = BuildRelaunchIconResource(profile, launcherExePath);
                string relaunchName = BuildRelaunchDisplayName(profile);

                int hrId = SetStringProperty(store, PID_AppUserModelId, aumid);
                if (!string.IsNullOrEmpty(relaunchCmd))
                {
                    SetStringProperty(store, PID_RelaunchCommand, relaunchCmd);
                }
                if (!string.IsNullOrEmpty(relaunchIcon))
                {
                    SetStringProperty(store, PID_RelaunchIconResource, relaunchIcon);
                }
                SetStringProperty(store, PID_RelaunchDisplayNameResource, relaunchName);

                int hrCommit = store.Commit();

                // Also apply WM_SETICON directly so unpinned taskbar buttons, titlebar, and Alt+Tab
                // immediately render the profile's custom .ico file.
                if (!string.IsNullOrWhiteSpace(profile.IconPath) && File.Exists(profile.IconPath))
                {
                    ApplyWindowIcons(hwnd, Path.GetFullPath(profile.IconPath));
                }

                return hrId == 0 && hrCommit == 0;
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

        /// <summary>
        /// Waits for a visible top-level window of the spawned Claude Desktop process
        /// and applies per-profile AppUserModelID + RelaunchIconResource so Windows 10/11
        /// renders a separate taskbar button with the profile's custom badge icon.
        /// </summary>
        public static bool WaitAndApplyToProcess(Process spawnedProcess, ProfileConfig profile, string launcherExePath, int timeoutMs)
        {
            if (spawnedProcess == null || profile == null)
            {
                return false;
            }

            int targetPid;
            try
            {
                targetPid = spawnedProcess.Id;
            }
            catch
            {
                return false;
            }

            Stopwatch sw = Stopwatch.StartNew();
            bool applied = false;
            IntPtr appliedHwnd = IntPtr.Zero;

            while (sw.ElapsedMilliseconds < timeoutMs)
            {
                try
                {
                    if (spawnedProcess.HasExited)
                    {
                        break;
                    }
                }
                catch
                {
                    break;
                }

                List<IntPtr> windows = FindVisibleTopLevelWindowsForPid(targetPid);
                if (windows.Count > 0)
                {
                    for (int i = 0; i < windows.Count; i++)
                    {
                        if (ApplyToWindow(windows[i], profile, launcherExePath))
                        {
                            applied = true;
                            appliedHwnd = windows[i];
                        }
                    }
                    if (applied)
                    {
                        // Re-apply once briefly in case Electron finishes initializing window state right after show.
                        Thread.Sleep(1500);
                        List<IntPtr> postWindows = FindVisibleTopLevelWindowsForPid(targetPid);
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
                        return true;
                    }
                }

                Thread.Sleep(250);
            }

            return applied;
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

        private static void ApplyWindowIcons(IntPtr hwnd, string iconPath)
        {
            try
            {
                IntPtr hBig = LoadImage(IntPtr.Zero, iconPath, IMAGE_ICON, 32, 32, LR_LOADFROMFILE);
                IntPtr hSmall = LoadImage(IntPtr.Zero, iconPath, IMAGE_ICON, 16, 16, LR_LOADFROMFILE);
                IntPtr result;
                if (hBig != IntPtr.Zero)
                {
                    SendMessageTimeout(hwnd, WM_SETICON, new IntPtr(1), hBig, SMTO_ABORTIFHUNG, 3000, out result);
                }
                if (hSmall != IntPtr.Zero)
                {
                    SendMessageTimeout(hwnd, WM_SETICON, IntPtr.Zero, hSmall, SMTO_ABORTIFHUNG, 3000, out result);
                }
            }
            catch
            {
            }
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
