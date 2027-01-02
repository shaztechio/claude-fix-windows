// Copyright (c) 2026 Shazron Abdullah (shaztechio)
// SPDX-License-Identifier: MIT

using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using ClaudeFix.Shared;

namespace ClaudeFix.Tests
{
    internal static class Win32Argv
    {
        [DllImport("shell32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
        private static extern IntPtr CommandLineToArgvW(string lpCmdLine, out int pNumArgs);

        [DllImport("kernel32.dll")]
        private static extern IntPtr LocalFree(IntPtr hMem);

        public static string[] Parse(string commandLine)
        {
            int count;
            IntPtr ptr = CommandLineToArgvW(commandLine, out count);
            if (ptr == IntPtr.Zero)
            {
                throw new Win32Exception(Marshal.GetLastWin32Error());
            }

            try
            {
                string[] result = new string[count];
                for (int i = 0; i < count; i++)
                {
                    IntPtr itemPtr = Marshal.ReadIntPtr(ptr, i * IntPtr.Size);
                    result[i] = Marshal.PtrToStringUni(itemPtr);
                }
                return result;
            }
            finally
            {
                LocalFree(ptr);
            }
        }
    }

    internal static class SharedTests
    {
        private static int _passed = 0;
        private static int _failed = 0;

        private static int Main()
        {
            Run("EscapeCommandLineArgument round-trips tricky paths and OAuth strings via CommandLineToArgvW", TestWin32ArgvRoundTrip);
            Run("EscapeCommandLineArgument rejects NUL, CR, and LF control characters", TestEscapeRejectsControlChars);
            Run("IsValidClaudeUri accepts valid OAuth/connector URIs and rejects unsafe inputs (SEC-W1)", TestValidateClaudeUri);
            Run("BuildClaudeArguments inserts -- delimiter before claude:// URI", TestBuildClaudeArguments);
            Run("CreateStartInfo preserves shared launch semantics and optional env vars", TestCreateStartInfo);
            Run("JsonStore persists and reloads config.json and state.json cleanly", TestJsonStoreRoundTrip);
            Run("ClaudePathResolver follows ManualOverride > Alias > MsixDirect > Legacy priority", TestClaudePathResolverPriority);
            Run("ProfileDetector probes lockfile, selects auto-route, computes picker default, and redacts URI query", TestProfileDetector);
            Run("TaskbarIdentity builds valid AppUserModelID, RelaunchCommand, DisplayName, and IconResource", TestTaskbarIdentityHelpers);
            Run("TaskbarIdentity.ApplyToWindow clears PreventPinning and writes Relaunch properties + AUMID", TestTaskbarIdentityClearsPreventPinning);
            Run("TaskbarIdentity WSLg helpers validate distro names, RAIL titles, and profile AUMIDs", TestTaskbarIdentityWslgHelpers);
            Run("CliHelper resolves sibling/app entry scripts, strips extended prefixes, and escapes PowerShell args", TestCliHelper);
            Run("WSL2 sandbox config round-trips via JsonStore and validates distro/user names", TestWslSandboxConfigRoundTrip);
            Run("BuildWslSandboxArguments builds direct --exec argv safely and rejects unsafe inputs", TestWslSandboxLaunchArguments);
            Run("ProfileDetector.ParseWslStatusOutput parses running/lock flags and strips UTF-16 NULs", TestWslStatusParser);
            Run("WSL2 https:// URL bridge validates safe HTTPS URLs and blocks unsafe schemes/chars", TestWslHttpsUrlBridge);
            Run("PickerHelper formats subtitles, resolves action labels, and validates launcher/CLI paths", TestPickerHelper);
            Run("WslCliHelper validates paths, maps mounts, detects git roots, guards host paths, and builds direct argv", TestWslCliHelper);
            Run("WslCliHelper hardens root mount/unmount scripts, blocks forbidden host trees, and ProcessLauncher.ReadLineBounded caps lines", TestWslCliSecurityHardening);

            Console.WriteLine();
            Console.WriteLine(string.Format("C# Shared Tests: {0} passed, {1} failed.", _passed, _failed));
            return _failed == 0 ? 0 : 1;
        }

        private static void Run(string name, Action test)
        {
            try
            {
                test();
                _passed++;
                Console.WriteLine("[PASS] " + name);
            }
            catch (Exception ex)
            {
                _failed++;
                Console.Error.WriteLine("[FAIL] " + name);
                Console.Error.WriteLine("       " + ex.Message);
            }
        }

        private static void AssertEqual(object expected, object actual, string message)
        {
            if (!Equals(expected, actual))
            {
                throw new Exception(string.Format("{0} (expected: '{1}', actual: '{2}')", message, expected, actual));
            }
        }

        private static void AssertTrue(bool condition, string message)
        {
            if (!condition)
            {
                throw new Exception(message);
            }
        }

        private static void AssertThrows<TException>(Action action, string message) where TException : Exception
        {
            try
            {
                action();
            }
            catch (TException)
            {
                return;
            }
            throw new Exception("Expected " + typeof(TException).Name + " for: " + message);
        }

        private static void TestWin32ArgvRoundTrip()
        {
            string[] cases = new string[]
            {
                @"C:\Users\Alice\AppData\Roaming\Claude-Profiles\work",
                @"C:\Temp\Profile With Spaces\Trailing\",
                @"C:\Temp\Bracket[1]\Double\\",
                @"C:\Weird\""Quoted""\Path\",
                "claude://oauth/callback?code=abc&state=123^456%20&scope=read%3Aall",
                "claude://evil\" --gpu-launcher=\"cmd.exe /c calc.exe"
            };

            for (int i = 0; i < cases.Length; i++)
            {
                string raw = cases[i];
                string qDir = ProcessLauncher.EscapeCommandLineArgument(raw, true);
                string qArg = ProcessLauncher.EscapeCommandLineArgument(raw, true);
                string cmdLine = "\"C:\\App\\Claude.exe\" --user-data-dir=" + qDir + " -- " + qArg;

                string[] parsed = Win32Argv.Parse(cmdLine);
                AssertEqual(4, parsed.Length, "Argument count mismatch for case " + i);
                AssertEqual(@"C:\App\Claude.exe", parsed[0], "argv[0] mismatch");
                AssertEqual("--user-data-dir=" + raw, parsed[1], "argv[1] mismatch for case " + i);
                AssertEqual("--", parsed[2], "argv[2] delimiter mismatch");
                AssertEqual(raw, parsed[3], "argv[3] mismatch for case " + i);
            }
        }

        private static void TestEscapeRejectsControlChars()
        {
            AssertThrows<ArgumentException>(() => ProcessLauncher.EscapeCommandLineArgument("abc\ndef", true), "LF");
            AssertThrows<ArgumentException>(() => ProcessLauncher.EscapeCommandLineArgument("abc\rdef", true), "CR");
            AssertThrows<ArgumentException>(() => ProcessLauncher.EscapeCommandLineArgument("abc\0def", true), "NUL");
        }

        private static void TestValidateClaudeUri()
        {
            AssertTrue(ProcessLauncher.IsValidClaudeUri("claude://oauth/callback?code=123&state=xyz"), "OAuth callback URI");
            AssertTrue(ProcessLauncher.IsValidClaudeUri("CLAUDE://connector/gmail?token=a%2Bb"), "Uppercase scheme");
            AssertTrue(ProcessLauncher.IsValidClaudeUri("claude://claude-fix-spike-test"), "Simple host URI");

            AssertTrue(!ProcessLauncher.IsValidClaudeUri(null), "null");
            AssertTrue(!ProcessLauncher.IsValidClaudeUri(""), "empty");
            AssertTrue(!ProcessLauncher.IsValidClaudeUri("https://claude.ai"), "https scheme");
            AssertTrue(!ProcessLauncher.IsValidClaudeUri("file:///C:/Windows/win.ini"), "file scheme");
            AssertTrue(!ProcessLauncher.IsValidClaudeUri("claude:opaque-no-slashes"), "missing //");
            AssertTrue(!ProcessLauncher.IsValidClaudeUri("claude://host --gpu-launcher=calc"), "embedded space");
            AssertTrue(!ProcessLauncher.IsValidClaudeUri("claude://host\tbad"), "embedded tab");
            AssertTrue(!ProcessLauncher.IsValidClaudeUri("claude://host\n--inspect"), "embedded LF");
            AssertTrue(!ProcessLauncher.IsValidClaudeUri("claude://host\0bad"), "embedded NUL");
            AssertTrue(!ProcessLauncher.IsValidClaudeUri("claude://host/path?x=\"quoted\""), "embedded double quote (SEC-16)");
            AssertTrue(!ProcessLauncher.IsValidClaudeUri("claude://host/\u0085c1"), "embedded C1 control char (SEC-16)");
            AssertTrue(!ProcessLauncher.IsValidClaudeUri("claude://host/" + new string('a', ProcessLauncher.MaxClaudeUriLength)), "oversized URI (SEC-16)");
            AssertTrue(!ProcessLauncher.IsValidClaudeUri("--gpu-launcher=calc.exe"), "bare flag");
        }

        private static void TestBuildClaudeArguments()
        {
            string noUri = ProcessLauncher.BuildClaudeArguments(@"C:\Profiles\Work", null);
            AssertEqual("--user-data-dir=\"C:\\Profiles\\Work\"", noUri, "No-URI args mismatch");

            string withUri = ProcessLauncher.BuildClaudeArguments(@"C:\Profiles\Work", "claude://oauth/callback?code=1&state=2");
            AssertEqual("--user-data-dir=\"C:\\Profiles\\Work\" -- \"claude://oauth/callback?code=1&state=2\"", withUri, "With-URI args mismatch");

            AssertThrows<ArgumentException>(
                () => ProcessLauncher.BuildClaudeArguments(@"C:\Profiles\Work", "https://evil.example"),
                "Reject non-claude URI in BuildClaudeArguments");
        }

        private static void TestCreateStartInfo()
        {
            ProfileConfig isolated = new ProfileConfig
            {
                Name = "Work",
                Slug = "work",
                UserDataDir = @"C:\Profiles\work",
                IsolateLocalAppData = true,
                LocalAppDataDir = @"C:\Profiles\work\LocalAppData",
                ClaudeConfigDir = @"C:\Users\Test\.claude-work"
            };

            ProcessStartInfo psi = ProcessLauncher.CreateStartInfo(@"C:\WinApps\claude-desktop.exe", isolated, "claude://oauth/callback?x=1");
            AssertEqual(false, psi.UseShellExecute, "UseShellExecute must be false");
            AssertEqual(@"C:\WinApps\claude-desktop.exe", psi.FileName, "FileName mismatch");
            AssertEqual(@"C:\Users\Test\.claude-work", psi.EnvironmentVariables["CLAUDE_CONFIG_DIR"], "CLAUDE_CONFIG_DIR mismatch");
            AssertEqual(@"C:\Profiles\work\LocalAppData", psi.EnvironmentVariables["LOCALAPPDATA"], "LOCALAPPDATA mismatch");

            ProfileConfig standard = new ProfileConfig
            {
                Name = "Personal",
                Slug = "personal",
                UserDataDir = @"C:\Profiles\personal",
                IsolateLocalAppData = false,
                LocalAppDataDir = @"C:\ShouldNotBeApplied"
            };

            string originalLocalAppData = Environment.GetEnvironmentVariable("LOCALAPPDATA");
            ProcessStartInfo psi2 = ProcessLauncher.CreateStartInfo(@"C:\WinApps\claude-desktop.exe", standard, null);
            AssertEqual(originalLocalAppData, psi2.EnvironmentVariables["LOCALAPPDATA"], "LOCALAPPDATA must stay inherited when IsolateLocalAppData is false");
        }

        private static void TestJsonStoreRoundTrip()
        {
            string tmpRoot = Path.Combine(Path.GetTempPath(), "cf-cs-test-" + Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(tmpRoot);
            try
            {
                string cfgPath = Path.Combine(tmpRoot, "config.json");
                string statePath = Path.Combine(tmpRoot, "state.json");

                ClaudeFixConfig cfg = new ClaudeFixConfig();
                cfg.ClaudeExePath = @"C:\Custom\Claude.exe";
                cfg.ProfilesRoot = Path.Combine(tmpRoot, "Profiles");
                cfg.Profiles.Add(new ProfileConfig
                {
                    Name = "Work",
                    Slug = "work",
                    UserDataDir = Path.Combine(tmpRoot, "Profiles\\work"),
                    IsolateLocalAppData = false,
                    Color = "#4A90D9"
                });

                JsonStore.SaveConfigAtomic(cfgPath, cfg);
                // Second save verifies File.Replace overwrite path
                JsonStore.SaveConfigAtomic(cfgPath, cfg);

                ClaudeFixConfig loaded = JsonStore.LoadConfig(cfgPath);
                AssertEqual(1, loaded.SchemaVersion, "SchemaVersion mismatch");
                AssertEqual(@"C:\Custom\Claude.exe", loaded.ClaudeExePath, "ClaudeExePath mismatch");
                AssertEqual(1, loaded.Profiles.Count, "Profiles count mismatch");

                ProfileConfig found = JsonStore.FindProfile(loaded, "WORK");
                AssertTrue(found != null, "FindProfile should match case-insensitively");
                AssertEqual("work", found.Slug, "Slug mismatch");

                ClaudeFixState state = JsonStore.UpdateLastUsedProfile(statePath, "work");
                AssertEqual("work", state.LastUsedProfile, "Updated LastUsedProfile mismatch");
                AssertEqual(false, state.DismissedWslgCloseNotice, "DismissedWslgCloseNotice should default to false");

                ClaudeFixState dismissedState = JsonStore.SetWslgCloseNoticeDismissed(statePath, true);
                AssertEqual(true, dismissedState.DismissedWslgCloseNotice, "DismissedWslgCloseNotice should be true");
                AssertEqual("work", dismissedState.LastUsedProfile, "SetWslgCloseNoticeDismissed should preserve LastUsedProfile");

                // Updating last-used profile must preserve dismissedWslgCloseNotice
                ClaudeFixState afterLastUsed = JsonStore.UpdateLastUsedProfile(statePath, "personal");
                AssertEqual("personal", afterLastUsed.LastUsedProfile, "Updated LastUsedProfile to personal mismatch");
                AssertEqual(true, afterLastUsed.DismissedWslgCloseNotice, "UpdateLastUsedProfile should preserve DismissedWslgCloseNotice");

                // Resetting notice back to false must preserve LastUsedProfile
                ClaudeFixState resetState = JsonStore.SetWslgCloseNoticeDismissed(statePath, false);
                AssertEqual(false, resetState.DismissedWslgCloseNotice, "Reset DismissedWslgCloseNotice should be false");
                AssertEqual("personal", resetState.LastUsedProfile, "Reset should preserve LastUsedProfile");

                ClaudeFixState stateReloaded = JsonStore.LoadState(statePath);
                AssertEqual("personal", stateReloaded.LastUsedProfile, "Reloaded LastUsedProfile mismatch");
                AssertEqual(false, stateReloaded.DismissedWslgCloseNotice, "Reloaded DismissedWslgCloseNotice mismatch");

                AssertTrue(JsonStore.IsValidSlug("work-1"), "Valid slug");
                AssertTrue(!JsonStore.IsValidSlug("Work"), "Uppercase invalid");
                AssertTrue(!JsonStore.IsValidSlug("../evil"), "Traversal invalid");
            }
            finally
            {
                if (Directory.Exists(tmpRoot))
                {
                    Directory.Delete(tmpRoot, true);
                }
            }
        }

        private static void TestClaudePathResolverPriority()
        {
            string tmpRoot = Path.Combine(Path.GetTempPath(), "cf-res-test-" + Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(tmpRoot);
            try
            {
                string winApps = Path.Combine(tmpRoot, "WinApps");
                string legacyRoot = Path.Combine(tmpRoot, "AnthropicClaude");
                string pfWinApps = Path.Combine(tmpRoot, "PFWinApps");
                Directory.CreateDirectory(winApps);
                Directory.CreateDirectory(Path.Combine(legacyRoot, "app-0.9.0"));
                Directory.CreateDirectory(Path.Combine(legacyRoot, "app-0.10.1"));
                Directory.CreateDirectory(Path.Combine(pfWinApps, "Claude_3.0.0.0_x64__abc\\app"));
                Directory.CreateDirectory(Path.Combine(pfWinApps, "Claude_19.56994.1.0_x64__abc\\app"));

                string legLow = Path.Combine(legacyRoot, "app-0.9.0\\Claude.exe");
                string legHigh = Path.Combine(legacyRoot, "app-0.10.1\\Claude.exe");
                string msixLow = Path.Combine(pfWinApps, "Claude_3.0.0.0_x64__abc\\app\\Claude.exe");
                string msixHigh = Path.Combine(pfWinApps, "Claude_19.56994.1.0_x64__abc\\app\\Claude.exe");
                string aliasOld = Path.Combine(winApps, "Claude.exe");
                string aliasNew = Path.Combine(winApps, "claude-desktop.exe");
                string customExe = Path.Combine(tmpRoot, "CustomClaude.exe");

                File.WriteAllText(legLow, "");
                File.WriteAllText(legHigh, "");
                AssertEqual(legHigh, ClaudePathResolver.ResolveExecutable(null, winApps, legacyRoot, pfWinApps), "Legacy highest version");

                File.WriteAllText(msixLow, "");
                File.WriteAllText(msixHigh, "");
                AssertEqual(msixHigh, ClaudePathResolver.ResolveExecutable(null, winApps, legacyRoot, pfWinApps), "MSIX highest version over Legacy");

                File.WriteAllText(aliasOld, "");
                AssertEqual(aliasOld, ClaudePathResolver.ResolveExecutable(null, winApps, legacyRoot, pfWinApps), "Claude.exe alias over MsixDirect");

                File.WriteAllText(aliasNew, "");
                AssertEqual(aliasNew, ClaudePathResolver.ResolveExecutable(null, winApps, legacyRoot, pfWinApps), "claude-desktop.exe over Claude.exe alias");

                File.WriteAllText(customExe, "");
                ClaudeFixConfig cfg = new ClaudeFixConfig { ClaudeExePath = customExe };
                AssertEqual(customExe, ClaudePathResolver.ResolveExecutable(cfg, winApps, legacyRoot, pfWinApps), "Manual override over everything");
            }
            finally
            {
                if (Directory.Exists(tmpRoot))
                {
                    Directory.Delete(tmpRoot, true);
                }
            }
        }

        private static void TestProfileDetector()
        {
            string tmpRoot = Path.Combine(Path.GetTempPath(), "cf-det-test-" + Guid.NewGuid().ToString("N"));
            string dirWork = Path.Combine(tmpRoot, "work");
            string dirPersonal = Path.Combine(tmpRoot, "personal");
            Directory.CreateDirectory(dirWork);
            Directory.CreateDirectory(dirPersonal);

            try
            {
                ClaudeFixConfig cfg = new ClaudeFixConfig();
                cfg.Profiles.Add(new ProfileConfig { Name = "Work", Slug = "work", UserDataDir = dirWork });
                cfg.Profiles.Add(new ProfileConfig { Name = "Personal", Slug = "personal", UserDataDir = dirPersonal });

                // 0 running -> auto-route returns null
                List<ProfileRunningStatus> noneRunning = ProfileDetector.GetProfileStatuses(cfg);
                AssertEqual(2, noneRunning.Count, "Expected 2 statuses");
                AssertTrue(!noneRunning[0].IsRunning && !noneRunning[1].IsRunning, "Expected 0 running");
                AssertTrue(ProfileDetector.SelectAutoRouteProfile(noneRunning) == null, "0 running should not auto-route");
                AssertEqual(1, ProfileDetector.GetDefaultPickerIndex(noneRunning, "personal"), "Last-used stopped profile should be preselected");

                string lockWork = Path.Combine(dirWork, "lockfile");
                string lockPersonal = Path.Combine(dirPersonal, "lockfile");
                File.WriteAllText(lockWork, "");
                File.WriteAllText(lockPersonal, "");

                // 1 running -> auto-route picks it
                using (FileStream fsWork = new FileStream(lockWork, FileMode.Open, FileAccess.ReadWrite, FileShare.None))
                {
                    List<ProfileRunningStatus> oneRunning = ProfileDetector.GetProfileStatuses(cfg);
                    AssertTrue(oneRunning[0].IsRunning && !oneRunning[1].IsRunning, "Expected only Work running");
                    ProfileConfig autoTarget = ProfileDetector.SelectAutoRouteProfile(oneRunning);
                    AssertTrue(autoTarget != null && autoTarget.Slug == "work", "Expected auto-route to work");

                    // 2 running -> auto-route returns null, picker preselects last-used running profile
                    using (FileStream fsPersonal = new FileStream(lockPersonal, FileMode.Open, FileAccess.ReadWrite, FileShare.None))
                    {
                        List<ProfileRunningStatus> twoRunning = ProfileDetector.GetProfileStatuses(cfg);
                        AssertTrue(twoRunning[0].IsRunning && twoRunning[1].IsRunning, "Expected both running");
                        AssertTrue(ProfileDetector.SelectAutoRouteProfile(twoRunning) == null, "2 running should not auto-route");
                        AssertEqual(1, ProfileDetector.GetDefaultPickerIndex(twoRunning, "personal"), "Should preselect running last-used");
                    }
                }

                // Safe URI summary strips OAuth query secrets
                string summary = ProfileDetector.FormatSafeUriSummary("claude://oauth/callback?code=SUPER_SECRET&state=xyz#frag");
                AssertEqual("claude://oauth/callback", summary, "Safe URI summary should strip query/fragment");
            }
            finally
            {
                if (Directory.Exists(tmpRoot))
                {
                    Directory.Delete(tmpRoot, true);
                }
            }
        }

        private static void TestTaskbarIdentityHelpers()
        {
            AssertEqual("ClaudeFix.Profile.work", TaskbarIdentity.BuildAppUserModelId("work"), "AUMID mismatch");
            AssertThrows<ArgumentException>(() => TaskbarIdentity.BuildAppUserModelId("Bad Slug"), "Reject invalid slug in AUMID");

            string tmpIcon = Path.Combine(Path.GetTempPath(), "cf-tb-ico-" + Guid.NewGuid().ToString("N") + ".ico");
            File.WriteAllText(tmpIcon, "");
            try
            {
                ProfileConfig prof = new ProfileConfig
                {
                    Name = "Work",
                    Slug = "work",
                    IconPath = tmpIcon
                };

                AssertEqual("Claude (Work)", TaskbarIdentity.BuildRelaunchDisplayName(prof), "RelaunchDisplayName mismatch");
                AssertEqual("Claude (Work)", TaskbarIdentity.BuildTrayTooltip(prof), "TrayTooltip mismatch");
                ProfileConfig longNameProf = new ProfileConfig { Name = new string('A', 200), Slug = "long" };
                AssertEqual(127, TaskbarIdentity.BuildTrayTooltip(longNameProf).Length, "TrayTooltip should clamp to 127 chars");
                AssertEqual(@"C:\Users\Test\Profiles\work", TaskbarIdentity.NormalizeUserDataDir(@"C:/Users/Test/Profiles/work/\"), "NormalizeUserDataDir should strip trailing slashes");
                AssertEqual(@"C:\", TaskbarIdentity.NormalizeUserDataDir(@"C:\"), "NormalizeUserDataDir should preserve drive root");
                AssertEqual("\"C:\\Users\\Test\\.claude-fix\\launchers\\claude-work.exe\"", TaskbarIdentity.BuildRelaunchCommand(@"C:\Users\Test\.claude-fix\launchers\claude-work.exe"), "RelaunchCommand mismatch");
                AssertEqual(Path.GetFullPath(tmpIcon) + ",0", TaskbarIdentity.BuildRelaunchIconResource(prof, @"C:\Fallback\claude-work.exe"), "RelaunchIconResource should prefer existing .ico");
                AssertTrue(!TaskbarIdentity.ApplyToWindow(IntPtr.Zero, prof, @"C:\Fallback\claude-work.exe"), "IntPtr.Zero should return false safely");
                AssertTrue(!TaskbarIdentity.IsWindowPreventPinningSet(IntPtr.Zero), "IntPtr.Zero PreventPinning check should return false");
                AssertTrue(!TaskbarIdentity.ApplyTrayIdentity(0, prof), "PID 0 tray apply should return false safely");
                AssertTrue(!TaskbarIdentity.IsVerifiedClaudeDesktopPid(Process.GetCurrentProcess().Id), "Test runner process must not pass Claude Desktop identity check (SEC-17)");
                TaskbarIdentity.ClearCachedWindowIcons();
            }
            finally
            {
                if (File.Exists(tmpIcon))
                {
                    File.Delete(tmpIcon);
                }
            }
        }

        private static void TestCliHelper()
        {
            AssertEqual(@"C:\Users\Test\claude-fix.exe", CliHelper.StripExtendedPathPrefix(@"\\?\C:\Users\Test\claude-fix.exe"), "Strip \\\\?\\ prefix");
            AssertEqual(@"\\server\share\claude-fix.exe", CliHelper.StripExtendedPathPrefix(@"\\?\UNC\server\share\claude-fix.exe"), "Strip \\\\?\\UNC\\ prefix");
            AssertTrue(File.Exists(CliHelper.ResolvePowerShellExecutable()), "Inbox powershell.exe should exist");

            string tmpRoot = Path.Combine(Path.GetTempPath(), "cf-cli-test-" + Guid.NewGuid().ToString("N"));
            string directDir = Path.Combine(tmpRoot, "direct");
            string binAppRoot = Path.Combine(tmpRoot, "binapp");
            string binDir = Path.Combine(binAppRoot, "bin");
            string appDir = Path.Combine(binAppRoot, "app");
            string emptyDir = Path.Combine(tmpRoot, "empty");
            Directory.CreateDirectory(directDir);
            Directory.CreateDirectory(binDir);
            Directory.CreateDirectory(appDir);
            Directory.CreateDirectory(emptyDir);

            try
            {
                string directScript = Path.Combine(directDir, "claude-fix.ps1");
                string directExe = Path.Combine(directDir, "claude-fix.exe");
                File.WriteAllText(directScript, "");
                File.WriteAllText(directExe, "");
                AssertEqual(directScript, CliHelper.ResolveEntryScriptPath(directExe), "Direct sibling script resolution");

                string appScript = Path.Combine(appDir, "claude-fix.ps1");
                string binExe = Path.Combine(binDir, "claude-fix.exe");
                File.WriteAllText(appScript, "");
                File.WriteAllText(binExe, "");
                AssertEqual(appScript, CliHelper.ResolveEntryScriptPath(binExe), "bin\\ -> ..\\app\\ script resolution");

                string emptyExe = Path.Combine(emptyDir, "claude-fix.exe");
                File.WriteAllText(emptyExe, "");
                AssertTrue(CliHelper.ResolveEntryScriptPath(emptyExe) == null, "Missing script should return null");

                string psArgs = CliHelper.BuildPowerShellArguments(directScript, new string[] { "create", "Work & Co", "--user-data-dir", @"C:\Profiles\Trailing\" });
                string[] parsed = Win32Argv.Parse("\"powershell.exe\" " + psArgs);
                AssertEqual(10, parsed.Length, "PowerShell arg count mismatch");
                AssertEqual("-NoProfile", parsed[1], "Arg 1");
                AssertEqual("-ExecutionPolicy", parsed[2], "Arg 2");
                AssertEqual("Bypass", parsed[3], "Arg 3");
                AssertEqual("-File", parsed[4], "Arg 4");
                AssertEqual(directScript, parsed[5], "Arg 5 script");
                AssertEqual("create", parsed[6], "Arg 6");
                AssertEqual("Work & Co", parsed[7], "Arg 7");
                AssertEqual("--user-data-dir", parsed[8], "Arg 8");
                AssertEqual(@"C:\Profiles\Trailing\", parsed[9], "Arg 9 trailing backslash");
            }
            finally
            {
                if (Directory.Exists(tmpRoot))
                {
                    Directory.Delete(tmpRoot, true);
                }
            }
        }

        private static void TestWslSandboxConfigRoundTrip()
        {
            AssertTrue(JsonStore.IsValidSandboxDistroName("claude-fix-sandbox"), "Valid default distro");
            AssertTrue(JsonStore.IsValidSandboxDistroName("claude-fix-work_1"), "Valid custom distro");
            AssertTrue(!JsonStore.IsValidSandboxDistroName("Ubuntu-24.04"), "Reject non-claude-fix distro");
            AssertTrue(!JsonStore.IsValidSandboxDistroName("claude-fix-bad;id"), "Reject metacharacters in distro");
            AssertTrue(JsonStore.IsValidLinuxUserName("claude"), "Valid linux user");
            AssertTrue(!JsonStore.IsValidLinuxUserName("root"), "Reject privileged root linux user");
            AssertTrue(!JsonStore.IsValidLinuxUserName("ROOT"), "Reject privileged ROOT linux user");
            AssertTrue(!JsonStore.IsValidLinuxUserName("root;id"), "Reject bad linux user");

            string tmpRoot = Path.Combine(Path.GetTempPath(), "cf-wsl-cfg-" + Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(tmpRoot);
            try
            {
                string cfgPath = Path.Combine(tmpRoot, "config.json");
                ClaudeFixConfig cfg = new ClaudeFixConfig();
                cfg.ProfilesRoot = @"C:\Profiles";
                cfg.Sandbox = new SandboxConfig
                {
                    WslDistroName = "claude-fix-sandbox",
                    WslUser = "claude",
                    BaseDistro = "Ubuntu-24.04",
                    OAuthBrowserMode = "host",
                    Mounts = new List<SandboxMountConfig>
                    {
                        new SandboxMountConfig { Name = "app", HostPath = @"C:\Projects\app", GuestPath = "/home/claude/workspace/app", ReadOnly = true }
                    }
                };
                cfg.Profiles.Add(new ProfileConfig
                {
                    Name = "Sandboxed Work",
                    Slug = "sandboxed-work",
                    UserDataDir = @"C:\Profiles\sandboxed-work",
                    SandboxMode = "wsl2",
                    WslUserDataDir = "/home/claude/.claude-profiles/sandboxed-work"
                });
                JsonStore.SaveConfigAtomic(cfgPath, cfg);

                ClaudeFixConfig loaded = JsonStore.LoadConfig(cfgPath);
                AssertTrue(loaded.Sandbox != null, "Sandbox block persisted");
                AssertEqual("claude-fix-sandbox", loaded.Sandbox.WslDistroName, "Distro round-trip");
                AssertEqual(1, loaded.Sandbox.Mounts.Count, "Mount count");
                AssertTrue(loaded.Sandbox.Mounts[0].ReadOnly, "Mount readOnly");
                AssertEqual(1, loaded.Profiles.Count, "Profile count");
                AssertTrue(loaded.Profiles[0].IsWslSandbox, "IsWslSandbox should be true");
                AssertEqual("/home/claude/.claude-profiles/sandboxed-work", loaded.Profiles[0].WslUserDataDir, "WslUserDataDir round-trip");
            }
            finally
            {
                if (Directory.Exists(tmpRoot))
                {
                    Directory.Delete(tmpRoot, true);
                }
            }
        }

        private static void TestWslSandboxLaunchArguments()
        {
            string noUri = ProcessLauncher.BuildWslSandboxArguments("claude-fix-sandbox", "claude", "work", null);
            AssertEqual("-d claude-fix-sandbox -u claude --exec /usr/local/bin/claude-fix-launch work", noUri, "No-URI WSL args");

            string oauth = "claude://oauth/callback?code=abc&state=123^456%20";
            string withUri = ProcessLauncher.BuildWslSandboxArguments("claude-fix-sandbox", "claude", "work", oauth);
            string[] parsed = Win32Argv.Parse("\"C:\\Windows\\System32\\wsl.exe\" " + withUri);
            AssertEqual(10, parsed.Length, "WSL argv count");
            AssertEqual("-d", parsed[1], "Arg 1");
            AssertEqual("claude-fix-sandbox", parsed[2], "Arg 2 distro");
            AssertEqual("-u", parsed[3], "Arg 3");
            AssertEqual("claude", parsed[4], "Arg 4 user");
            AssertEqual("--exec", parsed[5], "Arg 5 --exec");
            AssertEqual("/usr/local/bin/claude-fix-launch", parsed[6], "Arg 6 wrapper");
            AssertEqual("work", parsed[7], "Arg 7 slug");
            AssertEqual("--", parsed[8], "Arg 8 delimiter");
            AssertEqual(oauth, parsed[9], "Arg 9 OAuth URI");

            AssertThrows<ArgumentException>(() => ProcessLauncher.BuildWslSandboxArguments("Ubuntu-24.04", "claude", "work", null), "Non-claude-fix distro");
            AssertThrows<ArgumentException>(() => ProcessLauncher.BuildWslSandboxArguments("claude-fix-sandbox", "bad;user", "work", null), "Bad linux user");
            AssertThrows<ArgumentException>(() => ProcessLauncher.BuildWslSandboxArguments("claude-fix-sandbox", "claude", "bad;slug", null), "Bad slug");
            AssertThrows<ArgumentException>(() => ProcessLauncher.BuildWslSandboxArguments("claude-fix-sandbox", "claude", "work", "https://evil.example"), "Non-claude URI");

            ClaudeFixConfig cfg = new ClaudeFixConfig { Sandbox = new SandboxConfig { WslDistroName = "claude-fix-sandbox", WslUser = "claude" } };
            ProfileConfig prof = new ProfileConfig { Name = "Work", Slug = "work", SandboxMode = "wsl2" };
            ProcessStartInfo psi = ProcessLauncher.CreateWslStartInfo(@"C:\Windows\System32\wsl.exe", cfg, prof, oauth);
            AssertEqual(false, psi.UseShellExecute, "UseShellExecute false");
            AssertEqual(true, psi.CreateNoWindow, "CreateNoWindow true");
            AssertEqual("1", psi.EnvironmentVariables["WSL_UTF8"], "WSL_UTF8 set");
        }

        private static void TestWslStatusParser()
        {
            string raw = "\uFEFFw\0o\0r\0k\0=\01\0:\01\0\r\npersonal=0:1\nbad line\n;invalid=1:1\nclient=0:0\n";
            Dictionary<string, WslProfileProbeState> map = ProfileDetector.ParseWslStatusOutput(raw);
            AssertEqual(3, map.Count, "Valid parsed slug count");
            AssertTrue(map["work"].IsRunning, "work running");
            AssertTrue(map["work"].LockfileExists, "work lockfile");
            AssertTrue(!map["personal"].IsRunning, "personal stopped");
            AssertTrue(map["personal"].LockfileExists, "personal lockfile");
            AssertTrue(!map["client"].IsRunning, "client stopped");
            AssertTrue(!map["client"].LockfileExists, "client no lockfile");
        }

        private static void TestWslHttpsUrlBridge()
        {
            string goodUrl = "https://claude.ai/login?returnTo=%2Fapp&state=abc123";
            AssertTrue(ProcessLauncher.IsValidExternalHttpsUrl(goodUrl), "Valid HTTPS login URL");
            AssertEqual(goodUrl, ProcessLauncher.TryExtractOpenUrlFromBridgeLine(ProcessLauncher.WslOpenUrlPrefix + goodUrl), "Extract valid bridge line");
            AssertEqual(goodUrl, ProcessLauncher.TryExtractOpenUrlFromBridgeLine("\uFEFF" + ProcessLauncher.WslOpenUrlPrefix + goodUrl + "\r\n"), "Extract with BOM/CRLF");

            AssertTrue(!ProcessLauncher.IsValidExternalHttpsUrl("http://claude.ai/login"), "Reject plain http://");
            AssertTrue(!ProcessLauncher.IsValidExternalHttpsUrl("file:///C:/Windows/System32/calc.exe"), "Reject file://");
            AssertTrue(!ProcessLauncher.IsValidExternalHttpsUrl("ms-msdt:/id"), "Reject ms-msdt:");
            AssertTrue(!ProcessLauncher.IsValidExternalHttpsUrl(@"\\evil\share\payload.exe"), "Reject UNC path");
            AssertTrue(!ProcessLauncher.IsValidExternalHttpsUrl("https://claude.ai/login --evil"), "Reject whitespace");
            AssertTrue(!ProcessLauncher.IsValidExternalHttpsUrl("https://claude.ai/login\"bad"), "Reject double quote");
            AssertTrue(!ProcessLauncher.IsValidExternalHttpsUrl("https://claude.ai/<script>"), "Reject angle brackets");
            AssertTrue(!ProcessLauncher.IsValidExternalHttpsUrl("https://claude.ai\\evil"), "Reject backslash");
            AssertTrue(!ProcessLauncher.IsValidExternalHttpsUrl("https://claude.ai@evil.example/login"), "Reject embedded userinfo");
            AssertTrue(!ProcessLauncher.IsValidExternalHttpsUrl("https://localhost:8443/admin"), "Reject localhost");
            AssertTrue(!ProcessLauncher.IsValidExternalHttpsUrl("https://app.localhost/admin"), "Reject *.localhost");
            AssertTrue(!ProcessLauncher.IsValidExternalHttpsUrl("https://127.0.0.1:8443/admin"), "Reject 127.0.0.1");
            AssertTrue(!ProcessLauncher.IsValidExternalHttpsUrl("https://[::1]:8443/admin"), "Reject IPv6 loopback");
            AssertTrue(!ProcessLauncher.IsValidExternalHttpsUrl("https://[::ffff:127.0.0.1]/admin"), "Reject IPv4-mapped IPv6 loopback");
            AssertTrue(!ProcessLauncher.IsValidExternalHttpsUrl("https://169.254.169.254/latest/meta-data/"), "Reject link-local metadata IP");
            AssertTrue(!ProcessLauncher.IsValidExternalHttpsUrl("https://0.0.0.0/"), "Reject unspecified IPv4");
            AssertTrue(!ProcessLauncher.IsValidExternalHttpsUrl("https://10.0.0.1/admin"), "Reject RFC 1918 10/8");
            AssertTrue(!ProcessLauncher.IsValidExternalHttpsUrl("https://172.16.0.1:8443/"), "Reject RFC 1918 172.16/12 (WSL2 host vEthernet)");
            AssertTrue(!ProcessLauncher.IsValidExternalHttpsUrl("https://192.168.1.1/"), "Reject RFC 1918 192.168/16");
            AssertTrue(!ProcessLauncher.IsValidExternalHttpsUrl("https://100.64.0.1/"), "Reject CGNAT 100.64/10");
            AssertTrue(!ProcessLauncher.IsValidExternalHttpsUrl("https://224.0.0.1/"), "Reject IPv4 multicast");
            AssertTrue(!ProcessLauncher.IsValidExternalHttpsUrl("https://[fc00::1]/"), "Reject IPv6 ULA fc00::/7");
            AssertTrue(!ProcessLauncher.IsValidExternalHttpsUrl("https://[fd12:3456::1]/"), "Reject IPv6 ULA fd00::/8");
            AssertTrue(!ProcessLauncher.IsValidExternalHttpsUrl("https://[::ffff:192.168.1.1]/"), "Reject IPv4-mapped IPv6 RFC 1918");
            AssertTrue(!ProcessLauncher.IsValidExternalHttpsUrl("https://localhost.localdomain/"), "Reject localhost.localdomain");
            AssertTrue(!ProcessLauncher.IsValidExternalHttpsUrl("https://ip6-localhost/"), "Reject ip6-localhost");
            AssertTrue(!TaskbarIdentity.IsSafeLocalIconPath(@"\\attacker\share\evil.ico"), "Reject UNC icon path");
            AssertTrue(!TaskbarIdentity.IsSafeLocalIconPath(@"C:\Windows\System32\cmd.exe"), "Reject non-.ico icon path");
            AssertTrue(ProcessLauncher.TryExtractOpenUrlFromBridgeLine("normal log line https://claude.ai") == null, "Ignore non-bridge stdout");
            AssertTrue(ProcessLauncher.TryExtractOpenUrlFromBridgeLine(ProcessLauncher.WslOpenUrlPrefix + "file:///etc/passwd") == null, "Reject non-HTTPS bridge line");

            string bridgeArgs = ProcessLauncher.BuildWslSandboxArguments("claude-fix-sandbox", "claude", "work", null, true);
            AssertEqual("-d claude-fix-sandbox -u claude --exec /usr/local/bin/claude-fix-launch --url-bridge work", bridgeArgs, "Bridge launch args");

            ClaudeFixConfig cfg = new ClaudeFixConfig { Sandbox = new SandboxConfig { WslDistroName = "claude-fix-sandbox", WslUser = "claude" } };
            ProfileConfig prof = new ProfileConfig { Name = "Work", Slug = "work", SandboxMode = "wsl2" };
            ProcessStartInfo psi = ProcessLauncher.CreateWslStartInfo(@"C:\Windows\System32\wsl.exe", cfg, prof, null, true);
            AssertEqual(true, psi.RedirectStandardOutput, "Bridge enables RedirectStandardOutput");
        }

        [StructLayout(LayoutKind.Sequential, Pack = 4)]
        private struct TestPropertyKey
        {
            public Guid fmtid;
            public uint pid;
        }

        [StructLayout(LayoutKind.Explicit, Size = 24)]
        private struct TestPropVariant
        {
            [FieldOffset(0)]
            public ushort vt;

            [FieldOffset(8)]
            public short boolVal;

            [FieldOffset(8)]
            public IntPtr ptr;
        }

        [ComImport]
        [Guid("886D8EEB-8CF2-4446-8D02-CDBA1DBDCF99")]
        [InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
        private interface ITestPropertyStore
        {
            [PreserveSig] int GetCount(out uint cProps);
            [PreserveSig] int GetAt(uint iProp, out TestPropertyKey pkey);
            [PreserveSig] int GetValue(ref TestPropertyKey key, out TestPropVariant pv);
            [PreserveSig] int SetValue(ref TestPropertyKey key, ref TestPropVariant pv);
            [PreserveSig] int Commit();
        }

        [DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        private static extern IntPtr CreateWindowExW(
            uint dwExStyle,
            string lpClassName,
            string lpWindowName,
            uint dwStyle,
            int x,
            int y,
            int nWidth,
            int nHeight,
            IntPtr hWndParent,
            IntPtr hMenu,
            IntPtr hInstance,
            IntPtr lpParam);

        [DllImport("user32.dll", SetLastError = true)]
        private static extern bool DestroyWindow(IntPtr hWnd);

        [DllImport("shell32.dll")]
        private static extern int SHGetPropertyStoreForWindow(IntPtr hwnd, ref Guid iid, out ITestPropertyStore propertyStore);

        [DllImport("ole32.dll")]
        private static extern int PropVariantClear(ref TestPropVariant pvar);

        private static string ReadWindowAppUserModelString(ITestPropertyStore store, uint pid)
        {
            TestPropertyKey key = new TestPropertyKey
            {
                fmtid = new Guid("9F4C2855-9F79-4B39-A8D0-E1D42DE1D5F3"),
                pid = pid
            };
            TestPropVariant pv;
            if (store.GetValue(ref key, out pv) == 0 && pv.vt == 31 && pv.ptr != IntPtr.Zero)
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

        private static void TestTaskbarIdentityClearsPreventPinning()
        {
            IntPtr hwnd = CreateWindowExW(0, "STATIC", "ClaudeFixPreventPinningTest", 0, 0, 0, 10, 10, IntPtr.Zero, IntPtr.Zero, IntPtr.Zero, IntPtr.Zero);
            AssertTrue(hwnd != IntPtr.Zero, "CreateWindowExW should create a hidden test window");

            string tmpIcon = Path.Combine(Path.GetTempPath(), "cf-pin-ico-" + Guid.NewGuid().ToString("N") + ".ico");
            File.WriteAllText(tmpIcon, "");
            try
            {
                Guid iid = new Guid("886D8EEB-8CF2-4446-8D02-CDBA1DBDCF99");
                Guid fmtid = new Guid("9F4C2855-9F79-4B39-A8D0-E1D42DE1D5F3");

                // Simulate WSLg/msrdc.exe stamping PreventPinning = VARIANT_TRUE and a RemoteApp AUMID.
                ITestPropertyStore preStore;
                AssertEqual(0, SHGetPropertyStoreForWindow(hwnd, ref iid, out preStore), "SHGetPropertyStoreForWindow pre-setup");
                try
                {
                    TestPropertyKey pinKey = new TestPropertyKey { fmtid = fmtid, pid = 9 };
                    TestPropVariant pinVal = new TestPropVariant { vt = 11, boolVal = -1 };
                    AssertEqual(0, preStore.SetValue(ref pinKey, ref pinVal), "Set PreventPinning=TRUE");

                    TestPropertyKey idKey = new TestPropertyKey { fmtid = fmtid, pid = 5 };
                    TestPropVariant idVal = new TestPropVariant { vt = 31, ptr = Marshal.StringToCoTaskMemUni("Microsoft.RemoteApp.Test") };
                    try
                    {
                        AssertEqual(0, preStore.SetValue(ref idKey, ref idVal), "Set RemoteApp AUMID");
                    }
                    finally
                    {
                        PropVariantClear(ref idVal);
                    }
                    AssertEqual(0, preStore.Commit(), "Pre-setup Commit");
                }
                finally
                {
                    Marshal.ReleaseComObject(preStore);
                }

                AssertTrue(TaskbarIdentity.IsWindowPreventPinningSet(hwnd), "PreventPinning should be detected before ApplyToWindow");

                string fakeLauncher = Path.Combine(Path.GetTempPath(), "claude-wslpin.exe");
                ProfileConfig prof = new ProfileConfig
                {
                    Name = "WslPin",
                    Slug = "wslpin",
                    SandboxMode = "wsl2",
                    IconPath = tmpIcon
                };

                AssertTrue(TaskbarIdentity.ApplyToWindow(hwnd, prof, fakeLauncher), "ApplyToWindow should succeed");
                AssertTrue(!TaskbarIdentity.IsWindowPreventPinningSet(hwnd), "ApplyToWindow must clear PreventPinning");
                AssertEqual("ClaudeFix.Profile.wslpin", TaskbarIdentity.GetWindowAppUserModelId(hwnd), "AUMID must match profile");

                ITestPropertyStore postStore;
                AssertEqual(0, SHGetPropertyStoreForWindow(hwnd, ref iid, out postStore), "SHGetPropertyStoreForWindow post-check");
                try
                {
                    AssertEqual(TaskbarIdentity.BuildRelaunchCommand(fakeLauncher), ReadWindowAppUserModelString(postStore, 2), "RelaunchCommand must be set");
                    AssertEqual(Path.GetFullPath(tmpIcon) + ",0", ReadWindowAppUserModelString(postStore, 3), "RelaunchIconResource must be set");
                    AssertEqual("Claude (WslPin)", ReadWindowAppUserModelString(postStore, 4), "RelaunchDisplayNameResource must be set");

                    // Clear properties prior to DestroyWindow per Microsoft SHGetPropertyStoreForWindow guidance.
                    uint[] pids = new uint[] { 2, 3, 4, 5, 9 };
                    for (int i = 0; i < pids.Length; i++)
                    {
                        TestPropertyKey k = new TestPropertyKey { fmtid = fmtid, pid = pids[i] };
                        TestPropVariant empty = new TestPropVariant { vt = 0 };
                        postStore.SetValue(ref k, ref empty);
                    }
                    postStore.Commit();
                }
                finally
                {
                    Marshal.ReleaseComObject(postStore);
                }
            }
            finally
            {
                DestroyWindow(hwnd);
                if (File.Exists(tmpIcon))
                {
                    File.Delete(tmpIcon);
                }
            }
        }

        private static void TestTaskbarIdentityWslgHelpers()
        {
            AssertEqual("claude-fix-sandbox", TaskbarIdentity.ResolveSandboxDistroName(null), "Null config default distro");
            AssertEqual("claude-fix-sandbox", TaskbarIdentity.ResolveSandboxDistroName(new ClaudeFixConfig()), "Null sandbox default distro");
            AssertEqual(
                "claude-fix-work",
                TaskbarIdentity.ResolveSandboxDistroName(new ClaudeFixConfig
                {
                    Sandbox = new SandboxConfig { WslDistroName = "  claude-fix-work  " }
                }),
                "Trimmed custom distro");

            AssertTrue(TaskbarIdentity.IsProfileOwnedAppUserModelId("ClaudeFix.Profile.work"), "Exact profile AUMID");
            AssertTrue(TaskbarIdentity.IsProfileOwnedAppUserModelId("claudefix.profile.wsl-1"), "Case-insensitive profile AUMID");
            AssertTrue(!TaskbarIdentity.IsProfileOwnedAppUserModelId("Microsoft.RemoteApp.AbCd123="), "WSLg RemoteApp AUMID is not profile-owned");
            AssertTrue(!TaskbarIdentity.IsProfileOwnedAppUserModelId("Claude_pzs8sxrjxfjjc!Claude"), "Official MSIX AUMID is not profile-owned");
            AssertTrue(!TaskbarIdentity.IsProfileOwnedAppUserModelId(null), "Null AUMID");
            AssertTrue(!TaskbarIdentity.IsProfileOwnedAppUserModelId(""), "Empty AUMID");

            AssertTrue(TaskbarIdentity.IsWslgClaudeWindowTitle("Claude (claude-fix-sandbox)", "claude-fix-sandbox"), "Exact WSLg Claude title");
            AssertTrue(TaskbarIdentity.IsWslgClaudeWindowTitle("Project Chat - Claude (claude-fix-sandbox)", "claude-fix-sandbox"), "Chat title containing Claude");
            AssertTrue(TaskbarIdentity.IsWslgClaudeWindowTitle("CLAUDE (CLAUDE-FIX-SANDBOX)", "claude-fix-sandbox"), "Case-insensitive match");
            AssertTrue(!TaskbarIdentity.IsWslgClaudeWindowTitle("Claude (Ubuntu-24.04)", "claude-fix-sandbox"), "Different WSL distro must be rejected");
            AssertTrue(!TaskbarIdentity.IsWslgClaudeWindowTitle("Zutty (claude-fix-sandbox)", "claude-fix-sandbox"), "Non-Claude app in same distro must be rejected");
            AssertTrue(!TaskbarIdentity.IsWslgClaudeWindowTitle("claude-fix Sandbox Sign-In (claude-fix-sandbox)", "claude-fix-sandbox"), "Fallback Zenity prompt must be rejected");
            AssertTrue(!TaskbarIdentity.IsWslgClaudeWindowTitle("Claude", "claude-fix-sandbox"), "Native window without distro suffix must be rejected");
            AssertTrue(!TaskbarIdentity.IsWslgClaudeWindowTitle("", "claude-fix-sandbox"), "Empty title");

            HashSet<IntPtr> snap = TaskbarIdentity.SnapshotWslgRailWindows();
            AssertTrue(snap != null, "SnapshotWslgRailWindows should always return non-null set");

            List<IntPtr> none = TaskbarIdentity.FindWslgWindowsForProfile(new ProfileConfig
            {
                Name = "NoSuchWslProfile",
                Slug = "no-such-wsl-profile-xyz",
                SandboxMode = "wsl2"
            });
            AssertEqual(0, none.Count, "Unmatched WSL profile should return empty list");
        }

        private static void TestPickerHelper()
        {
            string m1 = PickerHelper.BuildSingleInstanceMutexName(@"C:\Users\Alice\.claude-fix\");
            string m2 = PickerHelper.BuildSingleInstanceMutexName(@"c:/users/alice/.claude-fix");
            string m3 = PickerHelper.BuildSingleInstanceMutexName(@"C:\Users\Bob\.claude-fix");
            AssertEqual(m1, m2, "Mutex name should normalize slashes and casing");
            AssertTrue(m1 != m3, "Different install roots must produce different mutex names");
            AssertTrue(m1.StartsWith(@"Local\ClaudeFix.Picker.", StringComparison.Ordinal), "Mutex prefix mismatch");

            AssertEqual("No profiles configured", PickerHelper.FormatLaunchSubtitle(new List<ProfileRunningStatus>()), "Empty subtitle");

            ProfileConfig pWork = new ProfileConfig { Name = "Work", Slug = "work" };
            ProfileConfig pWsl = new ProfileConfig { Name = "Glass", Slug = "glass", SandboxMode = "wsl2" };

            List<ProfileRunningStatus> singleStopped = new List<ProfileRunningStatus>
            {
                new ProfileRunningStatus { Profile = pWork, IsRunning = false }
            };
            AssertEqual("1 profile (stopped)", PickerHelper.FormatLaunchSubtitle(singleStopped), "Single stopped subtitle");

            List<ProfileRunningStatus> twoOneRunning = new List<ProfileRunningStatus>
            {
                new ProfileRunningStatus { Profile = pWork, IsRunning = true },
                new ProfileRunningStatus { Profile = pWsl, IsRunning = false }
            };
            AssertEqual("2 profiles (1 running)", PickerHelper.FormatLaunchSubtitle(twoOneRunning), "2 profiles 1 running");

            AssertEqual("Open Profile", PickerHelper.ResolvePrimaryActionLabel(twoOneRunning[0], false), "OAuth label");
            AssertEqual("Focus Profile", PickerHelper.ResolvePrimaryActionLabel(twoOneRunning[0], true), "Running native launch label");
            AssertEqual("Launch Profile", PickerHelper.ResolvePrimaryActionLabel(twoOneRunning[1], true), "Stopped launch label");
            AssertEqual(
                "Focus Profile",
                PickerHelper.ResolvePrimaryActionLabel(new ProfileRunningStatus { Profile = pWsl, IsRunning = true }, true),
                "Running WSL2 focus label");

            string tmpRoot = Path.Combine(Path.GetTempPath(), "cf-picker-test-" + Guid.NewGuid().ToString("N"));
            string launchersDir = Path.Combine(tmpRoot, "launchers");
            string binDir = Path.Combine(tmpRoot, "bin");
            string outsideDir = Path.Combine(tmpRoot, "outside");
            Directory.CreateDirectory(launchersDir);
            Directory.CreateDirectory(binDir);
            Directory.CreateDirectory(outsideDir);

            try
            {
                string goodLauncher = Path.Combine(launchersDir, "claude-work.exe");
                string badExtLauncher = Path.Combine(launchersDir, "claude-work.cmd");
                string outsideLauncher = Path.Combine(outsideDir, "claude-work.exe");
                File.WriteAllText(goodLauncher, "");
                File.WriteAllText(badExtLauncher, "");
                File.WriteAllText(outsideLauncher, "");

                AssertTrue(PickerHelper.IsSafeManagedLauncherPath(tmpRoot, goodLauncher), "Managed launcher inside launchers\\ should pass");
                AssertTrue(!PickerHelper.IsSafeManagedLauncherPath(tmpRoot, badExtLauncher), "Non-exe launcher must fail");
                AssertTrue(!PickerHelper.IsSafeManagedLauncherPath(tmpRoot, outsideLauncher), "Launcher outside launchers\\ must fail");

                string goodShim = Path.Combine(binDir, "claude-work.cmd");
                File.WriteAllText(goodShim, "@echo off\r\n");

                ProfileConfig unpaired = new ProfileConfig { Name = "Work", Slug = "work", ClaudeConfigDir = null };
                ProfileConfig paired = new ProfileConfig { Name = "Work", Slug = "work", ClaudeConfigDir = @"C:\Users\Test\.claude-work" };
                ProfileConfig badSlug = new ProfileConfig { Name = "Bad", Slug = "../evil", ClaudeConfigDir = @"C:\Users\Test\.claude-bad" };

                AssertTrue(PickerHelper.ResolveSafePairedCliShim(tmpRoot, unpaired) == null, "Unpaired profile should return null shim");
                AssertEqual(goodShim, PickerHelper.ResolveSafePairedCliShim(tmpRoot, paired), "Paired profile should resolve managed cmd shim");
                AssertTrue(PickerHelper.ResolveSafePairedCliShim(tmpRoot, badSlug) == null, "Invalid slug must return null shim");

                ProfileConfig pairedWsl = new ProfileConfig
                {
                    Name = "WorkWsl",
                    Slug = "work",
                    SandboxMode = "wsl2",
                    ClaudeShimMode = "wsl2",
                    WslClaudeConfigDir = "/home/claude/.claude-profiles/work/claude-config"
                };
                ProfileConfig pairedWslHost = new ProfileConfig
                {
                    Name = "WorkWslHost",
                    Slug = "work",
                    SandboxMode = "wsl2",
                    ClaudeShimMode = "host",
                    ClaudeConfigDir = @"C:\Users\Test\.claude-work"
                };

                AssertEqual(goodShim, PickerHelper.ResolveSafePairedCliShim(tmpRoot, pairedWsl), "WSL2 paired profile should resolve managed cmd shim");
                AssertEqual("CLI (WSL2)", PickerHelper.FormatCliSublineTag(pairedWsl), "WSL2 CLI subline tag");
                AssertEqual("CLI (host)", PickerHelper.FormatCliSublineTag(pairedWslHost), "WSL2 host-opt-out CLI subline tag");
                AssertEqual("CLI", PickerHelper.FormatCliSublineTag(paired), "Native CLI subline tag");
                AssertTrue(PickerHelper.FormatCliMenuLabel(pairedWsl).IndexOf("WSL2 sandbox", StringComparison.Ordinal) >= 0, "WSL2 menu label");
                AssertTrue(PickerHelper.FormatCliMenuLabel(pairedWslHost).IndexOf("host", StringComparison.Ordinal) >= 0, "Host opt-out menu label");
            }
            finally
            {
                if (Directory.Exists(tmpRoot))
                {
                    Directory.Delete(tmpRoot, true);
                }
            }
        }

        private static void TestWslCliHelper()
        {
            AssertTrue(WslCliHelper.IsValidClaudeShimMode(null), "null shim mode valid");
            AssertTrue(WslCliHelper.IsValidClaudeShimMode("wsl2"), "wsl2 shim mode valid");
            AssertTrue(WslCliHelper.IsValidClaudeShimMode("host"), "host shim mode valid");
            AssertTrue(!WslCliHelper.IsValidClaudeShimMode("docker"), "invalid shim mode rejected");

            AssertTrue(WslCliHelper.IsValidWslLinuxPathUnderHome("/home/claude/.claude-profiles/work/claude-config", "claude", false), "default WSL config dir valid");
            AssertTrue(WslCliHelper.IsValidWslLinuxPathUnderHome("/home/claude/workspace/My Project", "claude", true), "guest cwd with spaces valid when allowSpaces=true");
            AssertTrue(!WslCliHelper.IsValidWslLinuxPathUnderHome("/home/claude/workspace/My Project", "claude", false), "spaces rejected when allowSpaces=false");
            AssertTrue(!WslCliHelper.IsValidWslLinuxPathUnderHome("/etc/passwd", "claude", false), "path outside HOME rejected");
            AssertTrue(!WslCliHelper.IsValidWslLinuxPathUnderHome("/home/claude/../root/.ssh", "claude", false), "traversal rejected");
            AssertTrue(!WslCliHelper.IsValidWslLinuxPathUnderHome("/home/claude/.cfg;id", "claude", false), "semicolon rejected");

            AssertEqual("/home/claude/.claude-profiles/work/claude-config", WslCliHelper.GetDefaultWslClaudeConfigDir("claude", "work"), "default WSL config dir");

            // Longest-prefix mount mapping & segment-boundary safety
            List<SandboxMountConfig> mounts = new List<SandboxMountConfig>
            {
                new SandboxMountConfig { Name = "repos", HostPath = @"C:\Projects", GuestPath = "/home/claude/workspace/repos", ReadOnly = false },
                new SandboxMountConfig { Name = "app", HostPath = @"C:\Projects\my-app", GuestPath = "/home/claude/workspace/app", ReadOnly = false }
            };
            WslMountMatch mDeep = WslCliHelper.MapHostCwdToSandboxMount(@"C:\Projects\my-app\src\ui", mounts);
            AssertTrue(mDeep.Matched, "deep path should match");
            AssertEqual("app", mDeep.Mount.Name, "longest prefix mount should win");
            AssertEqual("/home/claude/workspace/app/src/ui", mDeep.GuestCwd, "mapped guest CWD");

            WslMountMatch mBoundary = WslCliHelper.MapHostCwdToSandboxMount(@"C:\Projects-other\foo", mounts);
            AssertTrue(!mBoundary.Matched, "segment boundary must not false-match C:\\Projects-other");

            // Mount name sanitization & collision hash disambiguation
            AssertEqual("my-app", WslCliHelper.ComputeSafeMountName(@"C:\Projects\My App", null), "sanitized mount name");
            string sameHost = WslCliHelper.ComputeSafeMountName(@"C:\Projects\my-app", mounts);
            AssertEqual("my-app", sameHost, "non-colliding leaf name");
            List<SandboxMountConfig> collisionMounts = new List<SandboxMountConfig>
            {
                new SandboxMountConfig { Name = "my-app", HostPath = @"C:\Work\my-app", GuestPath = "/home/claude/workspace/my-app" }
            };
            string disambiguated = WslCliHelper.ComputeSafeMountName(@"C:\Personal\my-app", collisionMounts);
            AssertTrue(disambiguated.StartsWith("my-app-", StringComparison.Ordinal) && disambiguated.Length == "my-app-".Length + 6, "collision should append 6-char hash");

            // Safe host path & Git root detection
            AssertTrue(!WslCliHelper.IsSafeHostAutoMountPath(@"C:\", null, null), "drive root rejected");
            AssertTrue(!WslCliHelper.IsSafeHostAutoMountPath(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), null, null), "USERPROFILE rejected");
            AssertTrue(!WslCliHelper.IsSafeHostAutoMountPath(@"C:\Projects\..\Windows", null, null), "traversal rejected");
            AssertTrue(WslCliHelper.IsSafeHostAutoMountPath(@"C:\Projects\my-app", @"C:\Users\Test\.claude-fix", @"C:\Users\Test\AppData\Roaming\Claude-Profiles"), "normal project path accepted");

            string tmpRepo = Path.Combine(Path.GetTempPath(), "cf-git-test-" + Guid.NewGuid().ToString("N"));
            string subDir = Path.Combine(tmpRepo, "src\\nested");
            Directory.CreateDirectory(Path.Combine(tmpRepo, ".git"));
            Directory.CreateDirectory(subDir);
            try
            {
                AssertEqual(WslCliHelper.NormalizeWindowsPath(tmpRepo), WslCliHelper.FindGitRepoRoot(subDir), "FindGitRepoRoot should walk up to .git");
            }
            finally
            {
                if (Directory.Exists(tmpRepo)) { Directory.Delete(tmpRepo, true); }
            }

            // Direct-argv round-trip via Win32 CommandLineToArgvW
            string cliArgs = WslCliHelper.BuildWslCliArguments(
                "claude-fix-sandbox",
                "claude",
                "work",
                "/home/claude/.claude-profiles/work/claude-config",
                "/home/claude/workspace/my-app/sub dir",
                new string[] { "-p", "fix \"quotes\" & tests" });
            string[] parsedCli = Win32Argv.Parse("wsl.exe " + cliArgs);
            AssertEqual("--exec", parsedCli[5], "must use --exec");
            AssertEqual("/usr/local/bin/claude-fix-cli", parsedCli[6], "must invoke fixed root wrapper");
            AssertEqual("/home/claude/workspace/my-app/sub dir", parsedCli[12], "guest cwd with space round-trips");
            AssertEqual("--", parsedCli[13], "passthrough delimiter");
            AssertEqual("fix \"quotes\" & tests", parsedCli[15], "passthrough quoted arg round-trips");

            // Sideband URL relay FIFO validation & argv builders
            string generatedFifo = WslCliHelper.CreateWslUrlFifoPath("claude", "work");
            AssertTrue(WslCliHelper.IsValidWslUrlFifoPath(generatedFifo, "claude", "work"), "generated FIFO path should be valid");
            AssertTrue(!WslCliHelper.IsValidWslUrlFifoPath(generatedFifo, "claude", "other"), "mismatched slug must fail");
            AssertTrue(!WslCliHelper.IsValidWslUrlFifoPath("/home/claude/.claude-profiles/work/url-GGGGGGGGGGGGGGGG.fifo", "claude", "work"), "non-hex FIFO must fail");
            AssertTrue(!WslCliHelper.IsValidWslUrlFifoPath("/tmp/url-0123456789abcdef.fifo", "claude", "work"), "outside profile dir must fail");

            string relayArgs = WslCliHelper.BuildWslUrlRelayArguments("claude-fix-sandbox", "claude", "work", generatedFifo);
            AssertTrue(relayArgs.IndexOf("/usr/local/bin/claude-fix-url-relay \"" + generatedFifo + "\"", StringComparison.Ordinal) >= 0, "relay args mismatch");

            string cliArgsWithFifo = WslCliHelper.BuildWslCliArguments(
                "claude-fix-sandbox",
                "claude",
                "work",
                "/home/claude/.claude-profiles/work/claude-config",
                "/home/claude/workspace",
                new string[] { "--version" },
                generatedFifo);
            AssertTrue(cliArgsWithFifo.IndexOf("--url-fifo \"" + generatedFifo + "\"", StringComparison.Ordinal) >= 0, "CLI args should include --url-fifo");

            // 6-arg BuildWslSandboxArguments with --config-dir
            string desktopArgs = ProcessLauncher.BuildWslSandboxArguments(
                "claude-fix-sandbox",
                "claude",
                "work",
                null,
                true,
                "/home/claude/.claude-profiles/work/claude-config");
            AssertTrue(desktopArgs.IndexOf("--config-dir \"/home/claude/.claude-profiles/work/claude-config\"", StringComparison.Ordinal) >= 0, "Desktop WSL args should include --config-dir");

            // Prompt choice parsing
            AssertEqual(WslAutoMountChoice.SessionReadWrite, WslCliHelper.ParseAutoMountChoice("1").Value, "choice 1");
            AssertEqual(WslAutoMountChoice.SaveReadWrite, WslCliHelper.ParseAutoMountChoice("2").Value, "choice 2");
            AssertEqual(WslAutoMountChoice.SessionReadOnly, WslCliHelper.ParseAutoMountChoice("3").Value, "choice 3");
            AssertEqual(WslAutoMountChoice.NoMount, WslCliHelper.ParseAutoMountChoice("4").Value, "choice 4");
            AssertEqual(WslAutoMountChoice.Cancel, WslCliHelper.ParseAutoMountChoice("q").Value, "choice q");
            AssertTrue(!WslCliHelper.ParseAutoMountChoice("invalid").HasValue, "invalid choice returns null");

            // JsonStore round-trip of claudeShimMode and wslClaudeConfigDir
            string tmpCfgDir = Path.Combine(Path.GetTempPath(), "cf-wslcfg-test-" + Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(tmpCfgDir);
            try
            {
                string cfgPath = Path.Combine(tmpCfgDir, "config.json");
                ClaudeFixConfig cfg = new ClaudeFixConfig();
                cfg.Profiles.Add(new ProfileConfig
                {
                    Name = "WorkWsl",
                    Slug = "work-wsl",
                    UserDataDir = Path.Combine(tmpCfgDir, "work-wsl"),
                    SandboxMode = "wsl2",
                    WslUserDataDir = "/home/claude/.claude-profiles/work-wsl",
                    ClaudeShimMode = "wsl2",
                    WslClaudeConfigDir = "/home/claude/.claude-profiles/work-wsl/claude-config"
                });
                JsonStore.SaveConfigAtomic(cfgPath, cfg);
                ClaudeFixConfig loaded = JsonStore.LoadConfig(cfgPath);
                AssertEqual("wsl2", loaded.Profiles[0].ClaudeShimMode, "ClaudeShimMode round-trip");
                AssertEqual("/home/claude/.claude-profiles/work-wsl/claude-config", loaded.Profiles[0].WslClaudeConfigDir, "WslClaudeConfigDir round-trip");
                AssertTrue(loaded.Profiles[0].UsesWslCliShim, "UsesWslCliShim should be true");
            }
            finally
            {
                if (Directory.Exists(tmpCfgDir)) { Directory.Delete(tmpCfgDir, true); }
            }
        }

        private static void TestWslCliSecurityHardening()
        {
            // Hardened root mount bash script must prevent guest-to-root symlink/TOCTOU escalation
            string mountScript = WslCliHelper.BuildWslMountBashScript();
            AssertTrue(mountScript.IndexOf("mount --bind \"$ws_root\" \"$ws_root\"", StringComparison.Ordinal) >= 0, "Mount script must self-bind-mount ws_root");
            AssertTrue(mountScript.IndexOf("chown -h root:root \"$ws_root\"", StringComparison.Ordinal) >= 0, "Mount script must keep ws_root owned by root:root");
            AssertTrue(mountScript.IndexOf("chmod 0755 \"$ws_root\"", StringComparison.Ordinal) >= 0, "Mount script must keep ws_root mode 0755");
            AssertTrue(mountScript.IndexOf("chown \"$uid:$gid\" \"$ws_root\"", StringComparison.Ordinal) < 0, "Mount script must never transfer ws_root ownership to sandbox user");
            AssertTrue(mountScript.IndexOf("chown -h \"$uid:$gid\" \"$guest_path\"", StringComparison.Ordinal) >= 0, "Mount script must use chown -h on guest_path");
            AssertTrue(mountScript.IndexOf("realpath -- \"$ws_root\"", StringComparison.Ordinal) >= 0, "Mount script must verify ws_root canonical path");
            AssertTrue(mountScript.IndexOf("realpath -- \"$guest_path\"", StringComparison.Ordinal) >= 0, "Mount script must verify guest_path canonical path");
            AssertTrue(mountScript.IndexOf("mount -t drvfs -o \"$opts\" -- \"$host_path\" \"$guest_path\"", StringComparison.Ordinal) >= 0, "Mount script must pass -- before host_path");
            AssertTrue(mountScript.IndexOf("^[A-Za-z]:\\\\", StringComparison.Ordinal) >= 0, "Mount script must validate Windows drive-rooted host_path");

            // Hardened root unmount bash script must also verify symlinks and canonical paths
            string unmountScript = WslCliHelper.BuildWslUnmountBashScript();
            AssertTrue(unmountScript.IndexOf("Refusing symlink in sandbox unmount path", StringComparison.Ordinal) >= 0, "Unmount script must reject symlinks");
            AssertTrue(unmountScript.IndexOf("mount --bind \"$ws_root\" \"$ws_root\"", StringComparison.Ordinal) >= 0, "Unmount script must self-bind-mount ws_root");
            AssertTrue(unmountScript.IndexOf("realpath -- \"$guest_path\"", StringComparison.Ordinal) >= 0, "Unmount script must verify guest_path canonical path");
            AssertTrue(unmountScript.IndexOf("umount -- \"$guest_path\"", StringComparison.Ordinal) >= 0, "Unmount script must pass -- to umount");

            // Guest mount path validation
            AssertTrue(WslCliHelper.IsValidWslGuestMountPath("/home/claude/workspace/my-repo", "claude"), "Valid guest mount path");
            AssertTrue(!WslCliHelper.IsValidWslGuestMountPath("/home/claude/workspace/sub/dir", "claude"), "Nested guest mount path rejected");
            AssertTrue(!WslCliHelper.IsValidWslGuestMountPath("/home/claude/workspace/..", "claude"), "Traversal guest mount path rejected");
            AssertTrue(!WslCliHelper.IsValidWslGuestMountPath("/etc/cron.d", "claude"), "Outside workspace rejected");
            AssertTrue(!WslCliHelper.IsValidWslGuestMountPath("/home/claude/workspace/my-repo", "root"), "Root linux user rejected");

            // Forbidden host subtrees must be blocked by IsSafeHostAutoMountPath
            string userProfile = Environment.GetEnvironmentVariable("USERPROFILE");
            if (!string.IsNullOrWhiteSpace(userProfile))
            {
                AssertTrue(!WslCliHelper.IsSafeHostAutoMountPath(Path.Combine(userProfile, ".ssh"), null, null), ".ssh blocked");
                AssertTrue(!WslCliHelper.IsSafeHostAutoMountPath(Path.Combine(userProfile, ".ssh\\keys"), null, null), ".ssh subdir blocked");
                AssertTrue(!WslCliHelper.IsSafeHostAutoMountPath(Path.Combine(userProfile, ".aws"), null, null), ".aws blocked");
                AssertTrue(!WslCliHelper.IsSafeHostAutoMountPath(Path.Combine(userProfile, ".gnupg"), null, null), ".gnupg blocked");
                AssertTrue(!WslCliHelper.IsSafeHostAutoMountPath(Path.Combine(userProfile, ".claude"), null, null), ".claude blocked");
                AssertTrue(!WslCliHelper.IsSafeHostAutoMountPath(Path.Combine(userProfile, ".claude-fix"), null, null), ".claude-fix blocked");
            }
            string winDir = Environment.GetEnvironmentVariable("WINDIR");
            if (!string.IsNullOrWhiteSpace(winDir))
            {
                AssertTrue(!WslCliHelper.IsSafeHostAutoMountPath(Path.Combine(winDir, "System32"), null, null), "Windows\\System32 blocked");
            }
            string appData = Environment.GetEnvironmentVariable("APPDATA");
            if (!string.IsNullOrWhiteSpace(appData))
            {
                AssertTrue(!WslCliHelper.IsSafeHostAutoMountPath(Path.Combine(appData, "Claude\\Local Storage"), null, null), "AppData\\Claude subdir blocked");
            }
            string localAppData = Environment.GetEnvironmentVariable("LOCALAPPDATA");
            if (!string.IsNullOrWhiteSpace(localAppData))
            {
                AssertTrue(!WslCliHelper.IsSafeHostAutoMountPath(Path.Combine(localAppData, "AnthropicClaude\\app"), null, null), "LocalAppData\\AnthropicClaude subdir blocked");
            }

            // Bounded URL bridge line reader caps memory and discards overlong lines cleanly
            string sample = "line1\r\n" + new string('A', 64) + "\nline3";
            using (StringReader sr = new StringReader(sample))
            {
                AssertEqual("line1", ProcessLauncher.ReadLineBounded(sr, 32), "Normal CRLF line");
                AssertEqual(string.Empty, ProcessLauncher.ReadLineBounded(sr, 32), "Overlong line discarded as empty");
                AssertEqual("line3", ProcessLauncher.ReadLineBounded(sr, 32), "Subsequent line reads cleanly after overflow");
                AssertTrue(ProcessLauncher.ReadLineBounded(sr, 32) == null, "EOF returns null");
            }
        }
    }
}
