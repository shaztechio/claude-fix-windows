// Copyright (c) 2026 Shazron Abdullah (shaztechio)
// SPDX-License-Identifier: MIT

using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Windows.Forms;
using ClaudeFix.Shared;
using ClaudeFix.SharedUi;

namespace ClaudeFix.Router
{
    internal static class Program
    {
        [DllImport("user32.dll")]
        private static extern bool SetProcessDPIAware();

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
                string claudeUri = null;
                bool testPicker = false;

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
                        else if (string.Equals(arg, "--test-picker", StringComparison.OrdinalIgnoreCase))
                        {
                            testPicker = true;
                        }
                        else if (string.Equals(arg, "--", StringComparison.Ordinal))
                        {
                            if (i + 2 != args.Length || claudeUri != null)
                            {
                                ShowError(
                                    "Blocked unexpected extra arguments passed to claude-router.exe.",
                                    silentErrors);
                                return 2;
                            }
                            claudeUri = args[++i];
                            break;
                        }
                        else if (claudeUri == null)
                        {
                            claudeUri = arg;
                        }
                        else
                        {
                            ShowError(
                                "Blocked unexpected extra arguments passed to claude-router.exe.",
                                silentErrors);
                            return 2;
                        }
                    }
                }

                if (!testPicker)
                {
                    if (!ProcessLauncher.IsValidClaudeUri(claudeUri))
                    {
                        ShowError(
                            "Blocked invalid or unsafe claude:// link. Only well-formed claude:// URIs without whitespace or control characters are forwarded.",
                            silentErrors);
                        return 2;
                    }
                }
                else if (string.IsNullOrEmpty(claudeUri))
                {
                    claudeUri = "claude://claude-fix-router-test";
                }

                if (string.IsNullOrWhiteSpace(installRoot))
                {
                    installRoot = ResolveInstallRootFromExecutable(Assembly.GetExecutingAssembly().Location);
                }

                string configPath = Path.Combine(installRoot, "config.json");
                string statePath = Path.Combine(installRoot, "state.json");

                ClaudeFixConfig config = JsonStore.LoadConfig(configPath);
                if (config == null || config.Profiles == null || config.Profiles.Count == 0)
                {
                    ShowError(
                        "No Claude Desktop profiles are configured in '" + configPath + "'. Run 'claude-fix create <Name>' first.",
                        silentErrors);
                    return 3;
                }

                ClaudeFixState state = JsonStore.LoadState(statePath);
                List<ProfileRunningStatus> statuses = ProfileDetector.GetProfileStatuses(config);
                ProfileConfig selectedProfile = testPicker
                    ? null
                    : ProfileDetector.SelectAutoRouteProfile(statuses);

                if (selectedProfile == null)
                {
                    string safeSummary = ProfileDetector.FormatSafeUriSummary(claudeUri);
                    using (PickerForm picker = new PickerForm(statuses, state != null ? state.LastUsedProfile : null, safeSummary))
                    {
                        DialogResult result = picker.ShowDialog();
                        if (result != DialogResult.OK || picker.SelectedProfile == null)
                        {
                            return 0;
                        }
                        selectedProfile = picker.SelectedProfile;
                    }
                }

                if (testPicker)
                {
                    return 0;
                }

                string claudeExe = null;
                if (!selectedProfile.IsWslSandbox)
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

                // Best-effort state.json update
                try
                {
                    JsonStore.UpdateLastUsedProfile(statePath, selectedProfile.Slug);
                }
                catch
                {
                }

                HashSet<IntPtr> preLaunchRailWindows = selectedProfile.IsWslSandbox
                    ? TaskbarIdentity.SnapshotWslgRailWindows()
                    : null;

                Process proc = ProcessLauncher.LaunchProfile(config, claudeExe, selectedProfile, claudeUri);
                if (proc == null)
                {
                    ShowError(
                        selectedProfile.IsWslSandbox
                            ? "Failed to forward claude:// link to WSL2-sandboxed Claude Desktop via wsl.exe."
                            : "Failed to forward claude:// link to Claude Desktop at '" + claudeExe + "'.",
                        silentErrors);
                    return 5;
                }

                string launcherExe = !string.IsNullOrWhiteSpace(selectedProfile.LauncherExePath)
                    ? selectedProfile.LauncherExePath
                    : Path.Combine(Path.Combine(installRoot, "launchers"), "claude-" + selectedProfile.Slug + ".exe");

                if (selectedProfile.IsWslSandbox)
                {
                    // If the routed WSL2 profile was cold-started (or already open), apply its per-profile taskbar identity.
                    TaskbarIdentity.WaitAndApplyToWslgWindow(proc, preLaunchRailWindows, config, selectedProfile, launcherExe, 20000, null);
                }
                else
                {
                    // If the routed profile was cold-started, apply its per-profile taskbar identity.
                    TaskbarIdentity.WaitAndApplyToProcess(proc, selectedProfile, launcherExe, 15000);
                }

                return 0;
            }
            catch (Exception ex)
            {
                ShowError("Unexpected claude-router error: " + ex.Message, silentErrors);
                return 1;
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
                MessageBox.Show(message, "claude-fix-windows OAuth Router", MessageBoxButtons.OK, MessageBoxIcon.Error);
            }
            catch
            {
            }
        }
    }
}
