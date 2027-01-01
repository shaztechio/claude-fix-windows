// Copyright (c) 2026 Shazron Abdullah (shaztechio)
// SPDX-License-Identifier: MIT

using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Text;

namespace ClaudeFix.Shared
{
    public sealed class ProfileRunningStatus
    {
        public ProfileConfig Profile { get; set; }
        public bool IsRunning { get; set; }
        public bool LockfileExists { get; set; }
    }

    public sealed class WslProfileProbeState
    {
        public bool IsRunning { get; set; }
        public bool LockfileExists { get; set; }
    }

    public static class ProfileDetector
    {
        /// <summary>
        /// Fast, zero-WMI check of whether a native Windows profile is currently running by attempting
        /// a non-destructive exclusive open of Electron's &lt;userDataDir&gt;\lockfile.
        /// </summary>
        public static bool IsProfileRunning(string userDataDir, out bool lockfileExists)
        {
            lockfileExists = false;
            if (string.IsNullOrWhiteSpace(userDataDir))
            {
                return false;
            }

            string lockfilePath = Path.Combine(userDataDir, "lockfile");
            if (!File.Exists(lockfilePath))
            {
                return false;
            }

            lockfileExists = true;
            try
            {
                using (FileStream fs = new FileStream(lockfilePath, FileMode.Open, FileAccess.ReadWrite, FileShare.None))
                {
                    return false;
                }
            }
            catch (IOException)
            {
                return true;
            }
            catch (UnauthorizedAccessException)
            {
                return false;
            }
        }

        /// <summary>
        /// Parses output lines from /usr/local/bin/claude-fix-status (&lt;slug&gt;=&lt;running&gt;:&lt;lock_exists&gt;).
        /// </summary>
        public static Dictionary<string, WslProfileProbeState> ParseWslStatusOutput(string rawOutput)
        {
            Dictionary<string, WslProfileProbeState> map = new Dictionary<string, WslProfileProbeState>(StringComparer.OrdinalIgnoreCase);
            if (string.IsNullOrEmpty(rawOutput))
            {
                return map;
            }

            string cleaned = rawOutput.Replace("\0", string.Empty).Replace("\uFEFF", string.Empty).Replace("\r\n", "\n").Replace('\r', '\n');
            string[] lines = cleaned.Split('\n');
            for (int i = 0; i < lines.Length; i++)
            {
                string line = lines[i].Trim();
                if (string.IsNullOrEmpty(line))
                {
                    continue;
                }
                int eq = line.IndexOf('=');
                if (eq <= 0 || eq >= line.Length - 1)
                {
                    continue;
                }
                string slug = line.Substring(0, eq).Trim();
                string val = line.Substring(eq + 1).Trim();
                if (!JsonStore.IsValidSlug(slug))
                {
                    continue;
                }
                string[] parts = val.Split(':');
                bool running = parts.Length >= 1 && string.Equals(parts[0].Trim(), "1", StringComparison.Ordinal);
                bool lockExists = parts.Length >= 2 && string.Equals(parts[1].Trim(), "1", StringComparison.Ordinal);
                map[slug] = new WslProfileProbeState
                {
                    IsRunning = running,
                    LockfileExists = lockExists
                };
            }
            return map;
        }

        private static string RunWslCaptureQuick(string wslExe, string arguments, int timeoutMs)
        {
            const int MaxCapturedChars = 65536;
            ProcessStartInfo psi = new ProcessStartInfo();
            psi.FileName = wslExe;
            psi.Arguments = arguments;
            psi.UseShellExecute = false;
            psi.CreateNoWindow = true;
            psi.RedirectStandardOutput = true;
            psi.RedirectStandardError = true;
            psi.EnvironmentVariables["WSL_UTF8"] = "1";

            using (Process proc = new Process())
            {
                object syncRoot = new object();
                StringBuilder stdoutBuf = new StringBuilder();
                proc.StartInfo = psi;
                proc.OutputDataReceived += delegate(object sender, DataReceivedEventArgs e)
                {
                    if (e.Data == null)
                    {
                        return;
                    }
                    lock (syncRoot)
                    {
                        if (stdoutBuf.Length < MaxCapturedChars)
                        {
                            int remaining = MaxCapturedChars - stdoutBuf.Length;
                            if (e.Data.Length + 1 <= remaining)
                            {
                                stdoutBuf.Append(e.Data).Append('\n');
                            }
                            else
                            {
                                stdoutBuf.Append(e.Data.Substring(0, remaining));
                            }
                        }
                    }
                };
                proc.ErrorDataReceived += delegate(object sender, DataReceivedEventArgs e)
                {
                    // Drain stderr to prevent pipe-buffer deadlocks without retaining output.
                };

                if (!proc.Start())
                {
                    return null;
                }
                proc.BeginOutputReadLine();
                proc.BeginErrorReadLine();

                if (!proc.WaitForExit(timeoutMs))
                {
                    try { proc.Kill(); } catch { }
                    return null;
                }
                // Flush pending asynchronous OutputDataReceived callbacks after process exit.
                proc.WaitForExit();
                if (proc.ExitCode != 0)
                {
                    return null;
                }
                lock (syncRoot)
                {
                    return stdoutBuf.ToString();
                }
            }
        }

        /// <summary>
        /// Checks running state for all WSL2 profiles in a single batched probe,
        /// without cold-booting a stopped WSL2 VM (fast-paths via wsl --list --running).
        /// </summary>
        public static Dictionary<string, WslProfileProbeState> GetWslRunningProfileMap(ClaudeFixConfig config, IList<ProfileConfig> wslProfiles)
        {
            Dictionary<string, WslProfileProbeState> empty = new Dictionary<string, WslProfileProbeState>(StringComparer.OrdinalIgnoreCase);
            if (wslProfiles == null || wslProfiles.Count == 0)
            {
                return empty;
            }

            try
            {
                string wslExe = ProcessLauncher.ResolveWslExecutable();
                if (string.IsNullOrEmpty(wslExe))
                {
                    return empty;
                }

                string distro = (config != null && config.Sandbox != null && !string.IsNullOrWhiteSpace(config.Sandbox.WslDistroName))
                    ? config.Sandbox.WslDistroName.Trim()
                    : "claude-fix-sandbox";
                string linuxUser = (config != null && config.Sandbox != null && !string.IsNullOrWhiteSpace(config.Sandbox.WslUser))
                    ? config.Sandbox.WslUser.Trim()
                    : "claude";

                if (!JsonStore.IsValidSandboxDistroName(distro) || !JsonStore.IsValidLinuxUserName(linuxUser))
                {
                    return empty;
                }

                // Never cold-boot a stopped WSL2 distro just to query profile status.
                string runningRaw = RunWslCaptureQuick(wslExe, "--list --running --quiet", 3000);
                if (string.IsNullOrWhiteSpace(runningRaw))
                {
                    return empty;
                }

                bool distroRunning = false;
                string cleanedList = runningRaw.Replace("\0", string.Empty).Replace("\uFEFF", string.Empty).Replace("\r\n", "\n").Replace('\r', '\n');
                string[] runningDistros = cleanedList.Split('\n');
                for (int i = 0; i < runningDistros.Length; i++)
                {
                    if (string.Equals(runningDistros[i].Trim(), distro, StringComparison.OrdinalIgnoreCase))
                    {
                        distroRunning = true;
                        break;
                    }
                }
                if (!distroRunning)
                {
                    return empty;
                }

                StringBuilder sb = new StringBuilder();
                sb.Append("-d ");
                sb.Append(ProcessLauncher.EscapeCommandLineArgument(distro, false));
                sb.Append(" -u ");
                sb.Append(ProcessLauncher.EscapeCommandLineArgument(linuxUser, false));
                sb.Append(" --exec /usr/local/bin/claude-fix-status");

                int validCount = 0;
                for (int i = 0; i < wslProfiles.Count; i++)
                {
                    ProfileConfig p = wslProfiles[i];
                    if (p != null && JsonStore.IsValidSlug(p.Slug))
                    {
                        sb.Append(' ');
                        sb.Append(ProcessLauncher.EscapeCommandLineArgument(p.Slug, false));
                        validCount++;
                    }
                }
                if (validCount == 0)
                {
                    return empty;
                }

                string statusOut = RunWslCaptureQuick(wslExe, sb.ToString(), 4000);
                return ParseWslStatusOutput(statusOut);
            }
            catch
            {
                return empty;
            }
        }

        public static List<ProfileRunningStatus> GetProfileStatuses(ClaudeFixConfig config)
        {
            List<ProfileRunningStatus> result = new List<ProfileRunningStatus>();
            if (config == null || config.Profiles == null)
            {
                return result;
            }

            List<ProfileConfig> wslProfiles = new List<ProfileConfig>();
            for (int i = 0; i < config.Profiles.Count; i++)
            {
                ProfileConfig p = config.Profiles[i];
                if (p != null && p.IsWslSandbox)
                {
                    wslProfiles.Add(p);
                }
            }

            Dictionary<string, WslProfileProbeState> wslMap = GetWslRunningProfileMap(config, wslProfiles);

            for (int i = 0; i < config.Profiles.Count; i++)
            {
                ProfileConfig profile = config.Profiles[i];
                if (profile == null)
                {
                    continue;
                }

                bool exists = false;
                bool running = false;
                if (profile.IsWslSandbox)
                {
                    WslProfileProbeState st;
                    if (!string.IsNullOrEmpty(profile.Slug) && wslMap.TryGetValue(profile.Slug, out st) && st != null)
                    {
                        running = st.IsRunning;
                        exists = st.LockfileExists;
                    }
                }
                else
                {
                    running = IsProfileRunning(profile.UserDataDir, out exists);
                }

                result.Add(new ProfileRunningStatus
                {
                    Profile = profile,
                    IsRunning = running,
                    LockfileExists = exists
                });
            }

            return result;
        }

        /// <summary>
        /// Auto-routes only when exactly one profile is actively running.
        /// Returns null when 0 or >=2 profiles are running so the picker dialog is shown.
        /// </summary>
        public static ProfileConfig SelectAutoRouteProfile(IList<ProfileRunningStatus> statuses)
        {
            if (statuses == null || statuses.Count == 0)
            {
                return null;
            }

            ProfileConfig match = null;
            int runningCount = 0;

            for (int i = 0; i < statuses.Count; i++)
            {
                ProfileRunningStatus item = statuses[i];
                if (item != null && item.IsRunning && item.Profile != null)
                {
                    runningCount++;
                    match = item.Profile;
                    if (runningCount > 1)
                    {
                        return null;
                    }
                }
            }

            return runningCount == 1 ? match : null;
        }

        /// <summary>
        /// Picks the default highlighted index for the profile picker dialog:
        /// 1. Last-used profile (if running)
        /// 2. Last-used profile (even if stopped)
        /// 3. First running profile
        /// 4. Index 0
        /// </summary>
        public static int GetDefaultPickerIndex(IList<ProfileRunningStatus> statuses, string lastUsedSlug)
        {
            if (statuses == null || statuses.Count == 0)
            {
                return -1;
            }

            if (!string.IsNullOrWhiteSpace(lastUsedSlug))
            {
                string target = lastUsedSlug.Trim();
                int anyMatchIndex = -1;
                for (int i = 0; i < statuses.Count; i++)
                {
                    ProfileRunningStatus item = statuses[i];
                    if (item == null || item.Profile == null)
                    {
                        continue;
                    }
                    if (string.Equals(item.Profile.Slug, target, StringComparison.OrdinalIgnoreCase))
                    {
                        if (item.IsRunning)
                        {
                            return i;
                        }
                        if (anyMatchIndex < 0)
                        {
                            anyMatchIndex = i;
                        }
                    }
                }
                if (anyMatchIndex >= 0)
                {
                    return anyMatchIndex;
                }
            }

            for (int i = 0; i < statuses.Count; i++)
            {
                if (statuses[i] != null && statuses[i].IsRunning)
                {
                    return i;
                }
            }

            return 0;
        }

        /// <summary>
        /// Returns a display-safe summary of a claude:// URI (scheme + host + path)
        /// with query strings and fragments stripped so OAuth codes/tokens are never displayed.
        /// </summary>
        public static string FormatSafeUriSummary(string claudeUri)
        {
            if (string.IsNullOrWhiteSpace(claudeUri))
            {
                return "claude://";
            }

            Uri parsed;
            if (!Uri.TryCreate(claudeUri, UriKind.Absolute, out parsed))
            {
                return "claude://";
            }

            string authority = parsed.Authority ?? string.Empty;
            string path = parsed.AbsolutePath ?? string.Empty;
            if (string.Equals(path, "/", StringComparison.Ordinal))
            {
                path = string.Empty;
            }

            string summary = "claude://" + authority + path;
            if (summary.Length > 64)
            {
                summary = summary.Substring(0, 61) + "...";
            }
            return summary;
        }
    }
}
