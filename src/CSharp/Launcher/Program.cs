// Copyright (c) 2026 Shazron Abdullah (shaztechio)
// SPDX-License-Identifier: MIT

using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Reflection;
using System.Threading;
using System.Windows.Forms;
using Microsoft.Win32;
using ClaudeFix.Shared;

namespace ClaudeFix.Launcher
{
    internal static class Program
    {
        [STAThread]
        private static int Main(string[] args)
        {
            bool silentErrors = false;
            try
            {
                string installRoot = null;
                string profileSlug = null;
                string claudeUri = null;
                bool skipReassert = false;

                if (args != null)
                {
                    for (int i = 0; i < args.Length; i++)
                    {
                        string arg = args[i];
                        if (string.IsNullOrEmpty(arg))
                        {
                            continue;
                        }

                        if (string.Equals(arg, "--profile", StringComparison.OrdinalIgnoreCase) && i + 1 < args.Length)
                        {
                            profileSlug = args[++i];
                        }
                        else if (string.Equals(arg, "--install-root", StringComparison.OrdinalIgnoreCase) && i + 1 < args.Length)
                        {
                            installRoot = args[++i];
                        }
                        else if (string.Equals(arg, "--no-reassert", StringComparison.OrdinalIgnoreCase))
                        {
                            skipReassert = true;
                        }
                        else if (string.Equals(arg, "--silent", StringComparison.OrdinalIgnoreCase))
                        {
                            silentErrors = true;
                        }
                        else if (string.Equals(arg, "--", StringComparison.Ordinal) && i + 1 < args.Length)
                        {
                            string next = args[++i];
                            if (ProcessLauncher.IsValidClaudeUri(next))
                            {
                                claudeUri = next;
                            }
                        }
                        else if (ProcessLauncher.IsValidClaudeUri(arg))
                        {
                            claudeUri = arg;
                        }
                    }
                }

                string exeLocation = Assembly.GetExecutingAssembly().Location;
                if (string.IsNullOrWhiteSpace(installRoot))
                {
                    installRoot = ResolveInstallRootFromExecutable(exeLocation);
                }

                if (string.IsNullOrWhiteSpace(profileSlug))
                {
                    profileSlug = ExtractSlugFromExecutableName(exeLocation);
                }

                if (!JsonStore.IsValidSlug(profileSlug))
                {
                    ShowError(
                        "Could not determine a valid profile slug from launcher filename '" + Path.GetFileName(exeLocation) + "'.",
                        silentErrors);
                    return 2;
                }

                string configPath = Path.Combine(installRoot, "config.json");
                string statePath = Path.Combine(installRoot, "state.json");
                ClaudeFixConfig config = JsonStore.LoadConfig(configPath);
                ProfileConfig profile = JsonStore.FindProfile(config, profileSlug);

                if (profile == null)
                {
                    ShowError(
                        "Profile '" + profileSlug + "' was not found in '" + configPath + "'.",
                        silentErrors);
                    return 3;
                }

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

                // Update state.json best-effort so OAuth router knows the most recently launched profile.
                try
                {
                    JsonStore.UpdateLastUsedProfile(statePath, profile.Slug);
                }
                catch
                {
                    // Never block launching Claude on a transient state.json lock.
                }

                Stopwatch postLaunchWatch = Stopwatch.StartNew();
                bool useWslUrlBridge = profile.IsWslSandbox && string.IsNullOrEmpty(claudeUri);

                // If this WSL2 profile already has a stamped WSLg window, focus it directly
                // instead of spawning a redundant wsl.exe / URL-bridge launcher process.
                if (useWslUrlBridge && TaskbarIdentity.FocusRunningProfile(profile, exeLocation))
                {
                    return 0;
                }

                HashSet<IntPtr> preLaunchRailWindows = profile.IsWslSandbox
                    ? TaskbarIdentity.SnapshotWslgRailWindows()
                    : null;

                Process proc = ProcessLauncher.LaunchProfile(config, claudeExe, profile, claudeUri, useWslUrlBridge);
                if (proc == null)
                {
                    ShowError(
                        profile.IsWslSandbox
                            ? "Failed to start WSL2-sandboxed Claude Desktop via wsl.exe."
                            : "Failed to start Claude Desktop at '" + claudeExe + "'.",
                        silentErrors);
                    return 5;
                }

                if (useWslUrlBridge)
                {
                    // Stamp and maintain per-profile AppUserModelID + RelaunchIconResource + WM_SETICON
                    // on the WSLg RAIL_WINDOW while keeping the one-way https:// URL bridge attached.
                    using (ManualResetEvent stopIdentityWatch = new ManualResetEvent(false))
                    {
                        Thread identityThread = new Thread(delegate()
                        {
                            try
                            {
                                TaskbarIdentity.MaintainWslgWindowIdentity(
                                    proc,
                                    preLaunchRailWindows,
                                    configPath,
                                    config,
                                    profile,
                                    exeLocation,
                                    stopIdentityWatch);
                            }
                            catch
                            {
                            }
                        });
                        identityThread.IsBackground = true;
                        identityThread.SetApartmentState(ApartmentState.STA);
                        identityThread.Start();

                        try
                        {
                            // Stay attached quietly to wsl.exe stdout while Claude Desktop is open,
                            // opening strictly validated https:// URLs in the Windows default browser
                            // while keeping WSL2 interop=false completely locked.
                            RunWslHttpsUrlBridgeLoop(proc);
                        }
                        finally
                        {
                            stopIdentityWatch.Set();
                            try { identityThread.Join(1000); } catch { }
                        }
                    }
                    return 0;
                }

                if (profile.IsWslSandbox)
                {
                    TaskbarIdentity.WaitAndApplyToWslgWindow(proc, preLaunchRailWindows, config, profile, exeLocation, 20000, null);
                }
                else
                {
                    // Assign per-profile AppUserModelID + RelaunchIconResource so Windows Taskbar
                    // renders a separate taskbar button with this profile's custom icon.
                    TaskbarIdentity.WaitAndApplyToProcess(proc, profile, exeLocation, 15000);
                }

                if (!skipReassert)
                {
                    TryReassertProtocolFallbackIfNeeded(installRoot, postLaunchWatch.ElapsedMilliseconds);
                }

                return 0;
            }
            catch (Exception ex)
            {
                ShowError("Unexpected launcher error: " + ex.Message, silentErrors);
                return 1;
            }
        }

        private static string ResolveInstallRootFromExecutable(string exeLocation)
        {
            try
            {
                string exeDir = Path.GetDirectoryName(Path.GetFullPath(exeLocation));
                if (!string.IsNullOrEmpty(exeDir))
                {
                    string folderName = Path.GetFileName(exeDir);
                    if (string.Equals(folderName, "launchers", StringComparison.OrdinalIgnoreCase))
                    {
                        string parent = Path.GetDirectoryName(exeDir);
                        if (!string.IsNullOrEmpty(parent))
                        {
                            return parent;
                        }
                    }
                }
            }
            catch
            {
            }
            return JsonStore.GetDefaultInstallRoot();
        }

        private static string ExtractSlugFromExecutableName(string exeLocation)
        {
            string baseName = Path.GetFileNameWithoutExtension(exeLocation);
            if (string.IsNullOrEmpty(baseName))
            {
                return null;
            }
            if (baseName.StartsWith("claude-", StringComparison.OrdinalIgnoreCase) && baseName.Length > 7)
            {
                return baseName.Substring(7).ToLowerInvariant();
            }
            return baseName.ToLowerInvariant();
        }

        /// <summary>
        /// When claude-router.exe is installed AND no Windows UserChoice / UserChoiceLatest
        /// entry exists, wait briefly for Electron's startup app.setAsDefaultProtocolClient()
        /// and re-assert HKCU\Software\Classes\claude\shell\open\command if overwritten.
        /// </summary>
        private static void TryReassertProtocolFallbackIfNeeded(string installRoot, long alreadyElapsedMs)
        {
            try
            {
                string routerPath = Path.Combine(installRoot, "claude-router.exe");
                if (!File.Exists(routerPath))
                {
                    return;
                }

                // Only re-assert if ClaudeFix.Router ProgID is actively registered for this router binary and no UserChoice lock exists.
                if (!IsRouterProgIdRegistered(routerPath) || HasUserChoiceForClaude())
                {
                    return;
                }

                int remainingWait = (int)(4000 - alreadyElapsedMs);
                if (remainingWait > 0)
                {
                    Thread.Sleep(remainingWait);
                }

                if (HasUserChoiceForClaude())
                {
                    return;
                }

                string expectedCmd = "\"" + routerPath + "\" -- \"%1\"";
                using (RegistryKey cmdKey = Registry.CurrentUser.OpenSubKey("Software\\Classes\\claude\\shell\\open\\command", true))
                {
                    if (cmdKey == null)
                    {
                        return;
                    }
                    string current = cmdKey.GetValue(string.Empty) as string;
                    if (!string.Equals(current, expectedCmd, StringComparison.OrdinalIgnoreCase))
                    {
                        cmdKey.SetValue(string.Empty, expectedCmd, RegistryValueKind.String);
                    }
                }
            }
            catch
            {
                // Best-effort safeguard; never fail a profile launch.
            }
        }

        private static bool IsRouterProgIdRegistered(string expectedRouterPath)
        {
            using (RegistryKey key = Registry.CurrentUser.OpenSubKey("Software\\Classes\\ClaudeFix.Router\\shell\\open\\command", false))
            {
                if (key == null)
                {
                    return false;
                }
                string val = key.GetValue(string.Empty) as string;
                if (string.IsNullOrWhiteSpace(val))
                {
                    return false;
                }
                string trimmed = val.Trim();
                string argv0;
                if (trimmed.StartsWith("\"", StringComparison.Ordinal))
                {
                    int endQuote = trimmed.IndexOf('"', 1);
                    if (endQuote <= 1)
                    {
                        return false;
                    }
                    argv0 = trimmed.Substring(1, endQuote - 1);
                }
                else
                {
                    int spaceIdx = trimmed.IndexOf(' ');
                    argv0 = spaceIdx > 0 ? trimmed.Substring(0, spaceIdx) : trimmed;
                }
                string normActual = TaskbarIdentity.NormalizeUserDataDir(Environment.ExpandEnvironmentVariables(argv0));
                string normExpected = TaskbarIdentity.NormalizeUserDataDir(Environment.ExpandEnvironmentVariables(expectedRouterPath));
                return string.Equals(normActual, normExpected, StringComparison.OrdinalIgnoreCase);
            }
        }

        private static bool HasUserChoiceForClaude()
        {
            string[] paths = new string[]
            {
                "Software\\Microsoft\\Windows\\Shell\\Associations\\UrlAssociations\\claude\\UserChoice",
                "Software\\Microsoft\\Windows\\Shell\\Associations\\UrlAssociations\\claude\\UserChoiceLatest\\ProgId"
            };

            for (int i = 0; i < paths.Length; i++)
            {
                using (RegistryKey key = Registry.CurrentUser.OpenSubKey(paths[i], false))
                {
                    if (key != null)
                    {
                        string progId = key.GetValue("ProgId") as string;
                        if (!string.IsNullOrWhiteSpace(progId))
                        {
                            return true;
                        }
                    }
                }
            }
            return false;
        }

        /// <summary>
        /// Reads strictly validated https:// URL directives emitted by /usr/local/bin/claude-fix-launch
        /// and opens them in the Windows default browser (rate-limited to 1 open/sec).
        /// </summary>
        private static void RunWslHttpsUrlBridgeLoop(Process wslProcess)
        {
            const long MinIntervalMs = 1000;
            Stopwatch rateWatch = Stopwatch.StartNew();
            long lastOpenMs = -MinIntervalMs;

            try
            {
                string line;
                while ((line = wslProcess.StandardOutput.ReadLine()) != null)
                {
                    string url = ProcessLauncher.TryExtractOpenUrlFromBridgeLine(line);
                    if (string.IsNullOrEmpty(url))
                    {
                        continue;
                    }

                    long nowMs = rateWatch.ElapsedMilliseconds;
                    if ((nowMs - lastOpenMs) < MinIntervalMs)
                    {
                        continue;
                    }
                    lastOpenMs = nowMs;

                    try
                    {
                        ProcessStartInfo openPsi = new ProcessStartInfo(url);
                        openPsi.UseShellExecute = true;
                        Process.Start(openPsi);
                    }
                    catch
                    {
                    }
                }
            }
            catch
            {
            }
            finally
            {
                try { wslProcess.Dispose(); } catch { }
            }
        }

        private static void ShowError(string message, bool silent)
        {
            if (silent)
            {
                return;
            }
            try
            {
                MessageBox.Show(message, "claude-fix-windows", MessageBoxButtons.OK, MessageBoxIcon.Error);
            }
            catch
            {
            }
        }
    }
}
