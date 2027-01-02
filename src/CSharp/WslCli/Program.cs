// Copyright (c) 2026 Shazron Abdullah (shaztechio)
// SPDX-License-Identifier: MIT

using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Reflection;
using System.Text;
using System.Threading;
using ClaudeFix.Shared;

namespace ClaudeFix.WslCli
{
    internal static class Program
    {
        private static int Main(string[] args)
        {
            string profileSlug = null;
            string installRoot = null;
            bool noMount = false;
            List<string> passthrough = new List<string>();

            if (args != null)
            {
                bool afterDelimiter = false;
                for (int i = 0; i < args.Length; i++)
                {
                    string arg = args[i];
                    if (afterDelimiter)
                    {
                        passthrough.Add(arg);
                        continue;
                    }
                    if (string.Equals(arg, "--", StringComparison.Ordinal))
                    {
                        afterDelimiter = true;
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
                    else if (string.Equals(arg, "--no-mount", StringComparison.OrdinalIgnoreCase))
                    {
                        noMount = true;
                    }
                    else
                    {
                        passthrough.Add(arg);
                    }
                }
            }

            if (string.IsNullOrWhiteSpace(profileSlug) || !JsonStore.IsValidSlug(profileSlug))
            {
                Console.Error.WriteLine("claude-wsl-cli: missing or invalid --profile <slug>.");
                return 2;
            }

            if (string.IsNullOrWhiteSpace(installRoot))
            {
                installRoot = ResolveInstallRootFromExecutable(Assembly.GetExecutingAssembly().Location);
            }

            string configPath = Path.Combine(installRoot, "config.json");
            ClaudeFixConfig config = JsonStore.LoadConfig(configPath);
            if (config == null)
            {
                Console.Error.WriteLine("claude-wsl-cli: could not load config at '" + configPath + "'.");
                return 1;
            }

            ProfileConfig profile = JsonStore.FindProfile(config, profileSlug);
            if (profile == null)
            {
                Console.Error.WriteLine("claude-wsl-cli: profile '" + profileSlug + "' was not found in '" + configPath + "'.");
                return 1;
            }
            if (!profile.IsWslSandbox)
            {
                Console.Error.WriteLine("claude-wsl-cli: profile '" + profile.Slug + "' is not a WSL2 sandbox profile.");
                return 1;
            }

            string distro = (config.Sandbox != null && !string.IsNullOrWhiteSpace(config.Sandbox.WslDistroName))
                ? config.Sandbox.WslDistroName.Trim()
                : "claude-fix-sandbox";
            string linuxUser = (config.Sandbox != null && !string.IsNullOrWhiteSpace(config.Sandbox.WslUser))
                ? config.Sandbox.WslUser.Trim()
                : "claude";

            if (!JsonStore.IsValidSandboxDistroName(distro) || !JsonStore.IsValidLinuxUserName(linuxUser))
            {
                Console.Error.WriteLine("claude-wsl-cli: invalid WSL2 sandbox distro or Linux username in config.json.");
                return 1;
            }

            string wslConfigDir = !string.IsNullOrWhiteSpace(profile.WslClaudeConfigDir)
                ? profile.WslClaudeConfigDir.Trim()
                : WslCliHelper.GetDefaultWslClaudeConfigDir(linuxUser, profile.Slug);

            if (!WslCliHelper.IsValidWslLinuxPathUnderHome(wslConfigDir, linuxUser, false))
            {
                Console.Error.WriteLine("claude-wsl-cli: invalid wslClaudeConfigDir '" + wslConfigDir + "'.");
                return 1;
            }

            string wslExe = ProcessLauncher.ResolveWslExecutable();
            if (string.IsNullOrEmpty(wslExe))
            {
                Console.Error.WriteLine("claude-wsl-cli: wsl.exe was not found in System32. Install WSL2 first.");
                return 1;
            }

            string profilesRoot = !string.IsNullOrWhiteSpace(config.ProfilesRoot)
                ? config.ProfilesRoot
                : Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "Claude-Profiles");

            string defaultGuestWorkspace = "/home/" + linuxUser + "/workspace";
            string guestCwd = defaultGuestWorkspace;
            string sessionMountGuestPath = null;

            List<SandboxMountConfig> mounts = (config.Sandbox != null && config.Sandbox.Mounts != null)
                ? config.Sandbox.Mounts
                : new List<SandboxMountConfig>();

            string hostCwd = Environment.CurrentDirectory;
            WslMountMatch match = WslCliHelper.MapHostCwdToSandboxMount(hostCwd, mounts);

            if (match.Matched && match.Mount != null)
            {
                if (!WslCliHelper.IsSafeHostAutoMountPath(match.Mount.HostPath, installRoot, profilesRoot) ||
                    !WslCliHelper.IsValidWslGuestMountPath(match.Mount.GuestPath, linuxUser))
                {
                    Console.Error.WriteLine("[claude-fix] Warning: refusing unsafe or symlinked saved mount '" + match.Mount.HostPath + "' -> '" + match.Mount.GuestPath + "'. Starting in " + defaultGuestWorkspace + ".");
                    guestCwd = defaultGuestWorkspace;
                }
                else
                {
                    // Ensure the saved mount is active in the current WSL2 kernel (handles VM restarts cleanly).
                    if (!RunWslRootMount(wslExe, distro, linuxUser, match.Mount.HostPath, match.Mount.GuestPath, match.Mount.ReadOnly))
                    {
                        Console.Error.WriteLine("[claude-fix] Warning: could not verify/remount '" + match.Mount.HostPath + "' at '" + match.Mount.GuestPath + "'.");
                    }
                    guestCwd = match.GuestCwd;
                }
            }
            else if (noMount || IsUserProfileDirectory(hostCwd))
            {
                guestCwd = defaultGuestWorkspace;
            }
            else if (!WslCliHelper.IsSafeHostAutoMountPath(hostCwd, installRoot, profilesRoot))
            {
                Console.Error.WriteLine("[claude-fix] Current folder '" + hostCwd + "' is protected and cannot be auto-mounted. Starting in " + defaultGuestWorkspace + ".");
                guestCwd = defaultGuestWorkspace;
            }
            else if (Console.IsInputRedirected || Console.IsErrorRedirected)
            {
                Console.Error.WriteLine("[claude-fix] Current folder '" + hostCwd + "' is not mounted in WSL2 sandbox '" + distro + "'.");
                Console.Error.WriteLine("[claude-fix] Run 'claude-fix sandbox mount .' first, or re-run with --no-mount.");
                return 2;
            }
            else
            {
                string mountHostTarget = WslCliHelper.NormalizeWindowsPath(hostCwd);
                string relPosix = string.Empty;
                string gitRoot = WslCliHelper.FindGitRepoRoot(hostCwd);
                if (!string.IsNullOrWhiteSpace(gitRoot) &&
                    !string.Equals(gitRoot, mountHostTarget, StringComparison.OrdinalIgnoreCase) &&
                    WslCliHelper.IsSafeHostAutoMountPath(gitRoot, installRoot, profilesRoot))
                {
                    relPosix = mountHostTarget.Substring(gitRoot.Length).TrimStart('\\').Replace('\\', '/');
                    mountHostTarget = gitRoot;
                }

                string mountName = WslCliHelper.ComputeSafeMountName(mountHostTarget, mounts);
                string candidateGuestBase = "/home/" + linuxUser + "/workspace/" + mountName;
                string candidateGuestCwd = relPosix.Length > 0 ? (candidateGuestBase + "/" + relPosix) : candidateGuestBase;

                WslAutoMountChoice choice = PromptForAutoMount(distro, mountHostTarget, candidateGuestBase);
                if (choice == WslAutoMountChoice.Cancel)
                {
                    return 0;
                }
                if (choice == WslAutoMountChoice.NoMount)
                {
                    guestCwd = defaultGuestWorkspace;
                }
                else
                {
                    bool readOnly = (choice == WslAutoMountChoice.SessionReadOnly);
                    if (!RunWslRootMount(wslExe, distro, linuxUser, mountHostTarget, candidateGuestBase, readOnly))
                    {
                        Console.Error.WriteLine("[claude-fix] Failed to mount '" + mountHostTarget + "' into '" + candidateGuestBase + "'.");
                        return 1;
                    }

                    guestCwd = candidateGuestCwd;
                    if (choice == WslAutoMountChoice.SaveReadWrite)
                    {
                        SavePersistentMount(configPath, config, mountName, mountHostTarget, candidateGuestBase, false);
                    }
                    else
                    {
                        sessionMountGuestPath = candidateGuestBase;
                    }
                }
            }

            bool useUrlBridge = (config.Sandbox == null ||
                                 string.IsNullOrWhiteSpace(config.Sandbox.OAuthBrowserMode) ||
                                 string.Equals(config.Sandbox.OAuthBrowserMode.Trim(), "host", StringComparison.OrdinalIgnoreCase));

            Process relayProc = null;
            Thread relayThread = null;
            ManualResetEvent relayReady = null;
            string activeUrlFifo = null;

            if (useUrlBridge)
            {
                try
                {
                    string candidateFifo = WslCliHelper.CreateWslUrlFifoPath(linuxUser, profile.Slug);
                    string relayArgs = WslCliHelper.BuildWslUrlRelayArguments(distro, linuxUser, profile.Slug, candidateFifo);

                    ProcessStartInfo relayPsi = new ProcessStartInfo();
                    relayPsi.FileName = wslExe;
                    relayPsi.Arguments = relayArgs;
                    relayPsi.UseShellExecute = false;
                    relayPsi.CreateNoWindow = true;
                    relayPsi.RedirectStandardInput = true;
                    relayPsi.RedirectStandardOutput = true;
                    relayPsi.RedirectStandardError = true;
                    relayPsi.StandardOutputEncoding = new UTF8Encoding(false);
                    relayPsi.EnvironmentVariables["WSL_UTF8"] = "1";

                    relayReady = new ManualResetEvent(false);
                    relayProc = new Process();
                    relayProc.StartInfo = relayPsi;
                    relayProc.ErrorDataReceived += delegate(object sender, DataReceivedEventArgs e) { };
                    if (relayProc.Start())
                    {
                        relayProc.BeginErrorReadLine();
                        Process capturedRelay = relayProc;
                        ManualResetEvent capturedReady = relayReady;
                        relayThread = new Thread(delegate()
                        {
                            RunSidebandHttpsUrlBridgeLoop(capturedRelay, capturedReady);
                        });
                        relayThread.IsBackground = true;
                        relayThread.Start();

                        if (relayReady.WaitOne(3000) && !relayProc.HasExited)
                        {
                            activeUrlFifo = candidateFifo;
                        }
                    }
                    else
                    {
                        try { relayProc.Dispose(); } catch { }
                        relayProc = null;
                    }
                }
                catch
                {
                    activeUrlFifo = null;
                }
            }

            string wslArgs;
            try
            {
                wslArgs = WslCliHelper.BuildWslCliArguments(
                    distro,
                    linuxUser,
                    profile.Slug,
                    wslConfigDir,
                    guestCwd,
                    passthrough.ToArray(),
                    activeUrlFifo);
            }
            catch (Exception ex)
            {
                StopSidebandRelay(relayProc, relayThread, relayReady);
                Console.Error.WriteLine("claude-wsl-cli: " + ex.Message);
                return 2;
            }

            ConsoleCancelEventHandler cancelHandler = delegate(object sender, ConsoleCancelEventArgs e)
            {
                e.Cancel = true;
            };
            Console.CancelKeyPress += cancelHandler;

            try
            {
                ProcessStartInfo psi = new ProcessStartInfo();
                psi.FileName = wslExe;
                psi.Arguments = wslArgs;
                psi.UseShellExecute = false;
                psi.CreateNoWindow = false;
                psi.EnvironmentVariables["WSL_UTF8"] = "1";

                using (Process proc = Process.Start(psi))
                {
                    if (proc == null)
                    {
                        Console.Error.WriteLine("claude-wsl-cli: failed to start wsl.exe.");
                        return 1;
                    }
                    proc.WaitForExit();
                    return proc.ExitCode;
                }
            }
            catch (Exception ex)
            {
                Console.Error.WriteLine("claude-wsl-cli: failed to run WSL2 Claude Code CLI: " + ex.Message);
                return 1;
            }
            finally
            {
                Console.CancelKeyPress -= cancelHandler;
                StopSidebandRelay(relayProc, relayThread, relayReady);
                if (!string.IsNullOrEmpty(sessionMountGuestPath))
                {
                    RunWslRootUnmount(wslExe, distro, linuxUser, sessionMountGuestPath);
                }
            }
        }

        private static void RunSidebandHttpsUrlBridgeLoop(Process relayProc, ManualResetEvent readySignal)
        {
            const long MinIntervalMs = 1000;
            Stopwatch rateWatch = Stopwatch.StartNew();
            long lastOpenMs = -MinIntervalMs;

            try
            {
                string line;
                while ((line = ProcessLauncher.ReadLineBounded(relayProc.StandardOutput, ProcessLauncher.MaxBridgeLineLength)) != null)
                {
                    string trimmed = line.Replace("\0", string.Empty).Replace("\uFEFF", string.Empty).Trim();
                    if (string.Equals(trimmed, WslCliHelper.WslUrlRelayReadyMarker, StringComparison.Ordinal))
                    {
                        try { readySignal.Set(); } catch { }
                        continue;
                    }

                    string url = ProcessLauncher.TryExtractOpenUrlFromBridgeLine(trimmed);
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
                try { readySignal.Set(); } catch { }
            }
        }

        private static void StopSidebandRelay(Process relayProc, Thread relayThread, ManualResetEvent relayReady)
        {
            if (relayProc != null)
            {
                try { relayProc.StandardInput.Close(); } catch { }
                try
                {
                    if (!relayProc.WaitForExit(1500))
                    {
                        try { relayProc.Kill(); } catch { }
                    }
                }
                catch
                {
                }
                try { relayProc.Dispose(); } catch { }
            }
            if (relayThread != null)
            {
                try { relayThread.Join(1000); } catch { }
            }
            if (relayReady != null)
            {
                try { relayReady.Dispose(); } catch { }
            }
        }

        private static WslAutoMountChoice PromptForAutoMount(string distro, string hostTarget, string guestTarget)
        {
            Console.Error.WriteLine("Folder is not mounted in the WSL2 sandbox (" + distro + "):");
            Console.Error.WriteLine("  " + hostTarget);
            Console.Error.WriteLine();
            Console.Error.WriteLine("Mount this folder into " + guestTarget + "?");
            Console.Error.WriteLine("  [1] Yes, mount read-write for this session (unmount on exit)");
            Console.Error.WriteLine("  [2] Yes, mount read-write and remember (saved in sandbox.mounts)");
            Console.Error.WriteLine("  [3] Yes, mount read-only for this session");
            Console.Error.WriteLine("  [4] No, start in workspace without mounting");
            Console.Error.WriteLine("  [q] Cancel");

            while (true)
            {
                Console.Error.Write("Choose [1/2/3/4/q]: ");
                string line = Console.In.ReadLine();
                WslAutoMountChoice? parsed = WslCliHelper.ParseAutoMountChoice(line);
                if (parsed.HasValue)
                {
                    return parsed.Value;
                }
                Console.Error.WriteLine("Please enter 1, 2, 3, 4, or q.");
            }
        }

        private static bool RunWslRootMount(string wslExe, string distro, string linuxUser, string hostPath, string guestPath, bool readOnly)
        {
            string script = WslCliHelper.BuildWslMountBashScript();
            string roFlag = readOnly ? "1" : "0";
            string wslArgs = "-d " + ProcessLauncher.EscapeCommandLineArgument(distro, false) +
                             " -u root --exec /bin/bash -s -- " +
                             ProcessLauncher.EscapeCommandLineArgument(hostPath, true) + " " +
                             ProcessLauncher.EscapeCommandLineArgument(guestPath, true) + " " +
                             roFlag + " " +
                             ProcessLauncher.EscapeCommandLineArgument(linuxUser, false);
            return RunWslScriptWithStdin(wslExe, wslArgs, script, 30000);
        }

        private static void RunWslRootUnmount(string wslExe, string distro, string linuxUser, string guestPath)
        {
            string script = WslCliHelper.BuildWslUnmountBashScript();
            string wslArgs = "-d " + ProcessLauncher.EscapeCommandLineArgument(distro, false) +
                             " -u root --exec /bin/bash -s -- " +
                             ProcessLauncher.EscapeCommandLineArgument(guestPath, true) + " " +
                             ProcessLauncher.EscapeCommandLineArgument(linuxUser, false);
            RunWslScriptWithStdin(wslExe, wslArgs, script, 15000);
        }

        private static bool RunWslScriptWithStdin(string wslExe, string wslArgs, string stdinScript, int timeoutMs)
        {
            try
            {
                ProcessStartInfo psi = new ProcessStartInfo();
                psi.FileName = wslExe;
                psi.Arguments = wslArgs;
                psi.UseShellExecute = false;
                psi.CreateNoWindow = true;
                psi.RedirectStandardInput = true;
                psi.RedirectStandardOutput = true;
                psi.RedirectStandardError = true;
                psi.EnvironmentVariables["WSL_UTF8"] = "1";

                using (Process proc = new Process())
                {
                    proc.StartInfo = psi;
                    proc.OutputDataReceived += delegate(object sender, DataReceivedEventArgs e) { };
                    proc.ErrorDataReceived += delegate(object sender, DataReceivedEventArgs e) { };
                    if (!proc.Start())
                    {
                        return false;
                    }
                    proc.BeginOutputReadLine();
                    proc.BeginErrorReadLine();
                    using (StreamWriter sw = new StreamWriter(proc.StandardInput.BaseStream, new UTF8Encoding(false)))
                    {
                        sw.Write(stdinScript);
                    }
                    if (!proc.WaitForExit(timeoutMs))
                    {
                        try { proc.Kill(); } catch { }
                        return false;
                    }
                    proc.WaitForExit();
                    return proc.ExitCode == 0;
                }
            }
            catch
            {
                return false;
            }
        }

        private static void SavePersistentMount(string configPath, ClaudeFixConfig config, string mountName, string hostPath, string guestPath, bool readOnly)
        {
            try
            {
                if (config.Sandbox == null)
                {
                    config.Sandbox = new SandboxConfig();
                }
                if (config.Sandbox.Mounts == null)
                {
                    config.Sandbox.Mounts = new List<SandboxMountConfig>();
                }
                for (int i = config.Sandbox.Mounts.Count - 1; i >= 0; i--)
                {
                    SandboxMountConfig existing = config.Sandbox.Mounts[i];
                    if (existing != null && string.Equals(existing.GuestPath, guestPath, StringComparison.OrdinalIgnoreCase))
                    {
                        config.Sandbox.Mounts.RemoveAt(i);
                    }
                }
                config.Sandbox.Mounts.Add(new SandboxMountConfig
                {
                    Name = mountName,
                    HostPath = hostPath,
                    GuestPath = guestPath,
                    ReadOnly = readOnly
                });
                JsonStore.SaveConfigAtomic(configPath, config);
            }
            catch (Exception ex)
            {
                Console.Error.WriteLine("[claude-fix] Warning: mounted folder but could not save to config.json: " + ex.Message);
            }
        }

        private static bool IsUserProfileDirectory(string hostCwd)
        {
            try
            {
                string userHome = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
                if (string.IsNullOrWhiteSpace(userHome))
                {
                    return false;
                }
                return string.Equals(
                    WslCliHelper.NormalizeWindowsPath(hostCwd),
                    WslCliHelper.NormalizeWindowsPath(userHome),
                    StringComparison.OrdinalIgnoreCase);
            }
            catch
            {
                return false;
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
    }
}
