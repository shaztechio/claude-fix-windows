// Copyright (c) 2026 Shazron Abdullah (shaztechio)
// SPDX-License-Identifier: MIT

using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Threading;
using System.Windows.Forms;
using ClaudeFix.Shared;
using ClaudeFix.SharedUi;

namespace ClaudeFix.Picker
{
    internal static class Program
    {
        private const int SW_RESTORE = 9;

        [DllImport("user32.dll")]
        private static extern bool SetProcessDPIAware();

        [DllImport("user32.dll", CharSet = CharSet.Unicode)]
        private static extern IntPtr FindWindow(string lpClassName, string lpWindowName);

        [DllImport("user32.dll")]
        private static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);

        [DllImport("user32.dll")]
        private static extern bool SetForegroundWindow(IntPtr hWnd);

        [STAThread]
        private static int Main(string[] args)
        {
            bool silentErrors = false;
            try
            {
                try { SetProcessDPIAware(); } catch { }
                Application.EnableVisualStyles();
                Application.SetCompatibleTextRenderingDefault(false);

                string installRoot = null;

                if (args != null)
                {
                    for (int i = 0; i < args.Length; i++)
                    {
                        string arg = args[i];
                        if (string.IsNullOrEmpty(arg))
                        {
                            continue;
                        }

                        if (string.Equals(arg, "--install-root", StringComparison.OrdinalIgnoreCase) && i + 1 < args.Length)
                        {
                            installRoot = args[++i];
                        }
                        else if (string.Equals(arg, "--silent", StringComparison.OrdinalIgnoreCase))
                        {
                            silentErrors = true;
                        }
                    }
                }

                if (string.IsNullOrWhiteSpace(installRoot))
                {
                    installRoot = ResolveInstallRootFromExecutable(Assembly.GetExecutingAssembly().Location);
                }

                string mutexName = PickerHelper.BuildSingleInstanceMutexName(installRoot);
                bool createdNew;
                using (Mutex singleInstanceMutex = new Mutex(true, mutexName, out createdNew))
                {
                    if (!createdNew)
                    {
                        FocusExistingPickerWindow();
                        return 0;
                    }

                    string configPath = Path.Combine(installRoot, "config.json");
                    string statePath = Path.Combine(installRoot, "state.json");

                    ClaudeFixConfig config = JsonStore.LoadConfig(configPath);
                    if (config == null || config.Profiles == null || config.Profiles.Count == 0)
                    {
                        ShowError(
                            "No Claude Desktop profiles are configured yet. Run 'claude-fix setup' or 'claude-fix create <Name>' first.",
                            silentErrors);
                        return 3;
                    }

                    ClaudeFixState state = JsonStore.LoadState(statePath);
                    List<ProfileRunningStatus> statuses = ProfileDetector.GetProfileStatuses(config);

                    PickerFormOptions options = new PickerFormOptions
                    {
                        Title = PickerHelper.LaunchWindowTitle,
                        Heading = "Launch a Claude Desktop profile:",
                        Subtitle = null,
                        SubtitleMonospace = false,
                        IsLaunchMode = true,
                        RefreshStatuses = delegate
                        {
                            ClaudeFixConfig reloaded = JsonStore.LoadConfig(configPath);
                            if (reloaded != null)
                            {
                                config = reloaded;
                            }
                            return ProfileDetector.GetProfileStatuses(config);
                        },
                        ResolveCliShimPath = delegate(ProfileConfig prof)
                        {
                            return PickerHelper.ResolveSafePairedCliShim(installRoot, prof);
                        },
                        OnOpenCli = delegate(ProfileConfig prof, string shimPath)
                        {
                            return OpenPairedCliTerminal(shimPath, silentErrors);
                        },
                        OnQuitProfile = delegate(ProfileConfig prof)
                        {
                            return QuitProfileAndWaitBriefly(config, prof);
                        }
                    };

                    ProfileConfig selectedProfile = null;
                    bool selectedWasRunning = false;
                    using (PickerForm picker = new PickerForm(statuses, state != null ? state.LastUsedProfile : null, options))
                    {
                        DialogResult result = picker.ShowDialog();
                        if (result != DialogResult.OK || picker.SelectedProfile == null)
                        {
                            return 0;
                        }
                        selectedProfile = picker.SelectedProfile;
                        selectedWasRunning = picker.SelectedStatus != null && picker.SelectedStatus.IsRunning;
                    }

                    return LaunchOrFocusSelectedProfile(installRoot, config, statePath, selectedProfile, selectedWasRunning, silentErrors);
                }
            }
            catch (Exception ex)
            {
                ShowError("Unexpected Claude Profile Picker error: " + ex.Message, silentErrors);
                return 1;
            }
        }

        private static int LaunchOrFocusSelectedProfile(
            string installRoot,
            ClaudeFixConfig config,
            string statePath,
            ProfileConfig profile,
            bool wasRunning,
            bool silentErrors)
        {
            // Best-effort state.json update so OAuth router and future picker runs remember last-used.
            try
            {
                JsonStore.UpdateLastUsedProfile(statePath, profile.Slug);
            }
            catch
            {
            }

            string managedLauncher = !string.IsNullOrWhiteSpace(profile.LauncherExePath)
                ? profile.LauncherExePath
                : Path.Combine(Path.Combine(installRoot, "launchers"), "claude-" + profile.Slug + ".exe");

            if (wasRunning && TaskbarIdentity.FocusRunningProfile(profile, managedLauncher))
            {
                return 0;
            }

            // Prefer the profile's managed WinExe launcher so taskbar identity, protocol fallback
            // re-assertion, and WSL2 HTTPS URL bridging execute in the dedicated launcher process.
            if (PickerHelper.IsSafeManagedLauncherPath(installRoot, managedLauncher))
            {
                ProcessStartInfo launcherPsi = new ProcessStartInfo();
                launcherPsi.FileName = Path.GetFullPath(managedLauncher);
                launcherPsi.UseShellExecute = false;
                Process started = Process.Start(launcherPsi);
                if (started == null)
                {
                    ShowError("Failed to start profile launcher at '" + managedLauncher + "'.", silentErrors);
                    return 5;
                }
                return 0;
            }

            // Fallback when the per-profile WinExe launcher is missing.
            string claudeExe = null;
            if (!profile.IsWslSandbox)
            {
                claudeExe = ClaudePathResolver.ResolveExecutable(config);
                if (string.IsNullOrEmpty(claudeExe))
                {
                    ShowError(
                        "Could not locate Claude Desktop (checked config override, WindowsApps aliases, MSIX, and legacy paths). Run 'claude-fix doctor' for details.",
                        silentErrors);
                    return 4;
                }
            }

            HashSet<IntPtr> preLaunchRailWindows = profile.IsWslSandbox
                ? TaskbarIdentity.SnapshotWslgRailWindows()
                : null;

            Process proc = ProcessLauncher.LaunchProfile(config, claudeExe, profile, null);
            if (proc == null)
            {
                ShowError(
                    profile.IsWslSandbox
                        ? "Failed to start WSL2-sandboxed Claude Desktop via wsl.exe."
                        : "Failed to start Claude Desktop at '" + claudeExe + "'.",
                    silentErrors);
                return 5;
            }

            if (profile.IsWslSandbox)
            {
                TaskbarIdentity.WaitAndApplyToWslgWindow(proc, preLaunchRailWindows, config, profile, managedLauncher, 20000, null);
            }
            else
            {
                TaskbarIdentity.WaitAndApplyToProcess(proc, profile, managedLauncher, 15000);
            }

            return 0;
        }

        private static bool QuitProfileAndWaitBriefly(ClaudeFixConfig config, ProfileConfig profile)
        {
            if (profile == null)
            {
                return false;
            }

            bool signaled;
            if (profile.IsWslSandbox)
            {
                signaled = PickerHelper.QuitWslProfileBestEffort(config, profile);
                if (signaled)
                {
                    Thread.Sleep(500);
                }
                return signaled;
            }

            signaled = TaskbarIdentity.QuitRunningProfile(profile);
            if (signaled)
            {
                Stopwatch sw = Stopwatch.StartNew();
                while (sw.ElapsedMilliseconds < 1500)
                {
                    bool lockExists;
                    if (!ProfileDetector.IsProfileRunning(profile.UserDataDir, out lockExists))
                    {
                        break;
                    }
                    Thread.Sleep(150);
                }
            }
            return signaled;
        }

        private static bool OpenPairedCliTerminal(string shimPath, bool silentErrors)
        {
            if (string.IsNullOrWhiteSpace(shimPath) || !File.Exists(shimPath))
            {
                return false;
            }
            try
            {
                ProcessStartInfo psi = new ProcessStartInfo();
                psi.FileName = shimPath;
                psi.UseShellExecute = true;
                string userHome = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
                if (!string.IsNullOrWhiteSpace(userHome) && Directory.Exists(userHome))
                {
                    psi.WorkingDirectory = userHome;
                }
                Process.Start(psi);
                return true;
            }
            catch (Exception ex)
            {
                ShowError("Failed to launch Claude Code CLI shim '" + shimPath + "': " + ex.Message, silentErrors);
                return false;
            }
        }

        private static void FocusExistingPickerWindow()
        {
            try
            {
                IntPtr hwnd = FindWindow(null, PickerHelper.LaunchWindowTitle);
                if (hwnd != IntPtr.Zero)
                {
                    ShowWindow(hwnd, SW_RESTORE);
                    SetForegroundWindow(hwnd);
                }
            }
            catch
            {
            }
        }

        private static string ResolveInstallRootFromExecutable(string exeLocation)
        {
            try
            {
                string exeDir = Path.GetDirectoryName(Path.GetFullPath(exeLocation));
                if (!string.IsNullOrEmpty(exeDir) && File.Exists(Path.Combine(exeDir, "config.json")))
                {
                    return exeDir;
                }
            }
            catch
            {
            }
            return JsonStore.GetDefaultInstallRoot();
        }

        private static void ShowError(string message, bool silent)
        {
            if (silent)
            {
                return;
            }
            try
            {
                MessageBox.Show(message, "Claude Profile Picker", MessageBoxButtons.OK, MessageBoxIcon.Error);
            }
            catch
            {
            }
        }
    }
}
