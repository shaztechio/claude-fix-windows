// Copyright (c) 2026 Shazron Abdullah (shaztechio)
// SPDX-License-Identifier: MIT

using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Security.Cryptography;
using System.Text;

namespace ClaudeFix.Shared
{
    public static class PickerHelper
    {
        public const string OAuthWindowTitle = "Claude Fix \u2014 Choose Profile";
        public const string LaunchWindowTitle = "Claude Fix \u2014 Launch Profile";

        public static string ComputeShortHash(string value)
        {
            using (SHA256 sha = SHA256.Create())
            {
                byte[] bytes = sha.ComputeHash(Encoding.UTF8.GetBytes(value ?? string.Empty));
                StringBuilder sb = new StringBuilder(16);
                for (int i = 0; i < 8 && i < bytes.Length; i++)
                {
                    sb.Append(bytes[i].ToString("x2", CultureInfo.InvariantCulture));
                }
                return sb.ToString();
            }
        }

        public static string BuildSingleInstanceMutexName(string installRoot)
        {
            string normRoot = TaskbarIdentity.NormalizeUserDataDir(
                string.IsNullOrWhiteSpace(installRoot) ? JsonStore.GetDefaultInstallRoot() : installRoot);
            return @"Local\ClaudeFix.Picker." + ComputeShortHash(normRoot.ToLowerInvariant());
        }

        public static string FormatLaunchSubtitle(IList<ProfileRunningStatus> statuses)
        {
            int total = statuses != null ? statuses.Count : 0;
            if (total == 0)
            {
                return "No profiles configured";
            }

            int running = 0;
            for (int i = 0; i < total; i++)
            {
                if (statuses[i] != null && statuses[i].IsRunning)
                {
                    running++;
                }
            }

            string noun = total == 1 ? "profile" : "profiles";
            if (running == 0)
            {
                return total == 1
                    ? "1 profile (stopped)"
                    : string.Format(CultureInfo.InvariantCulture, "{0} {1} (all stopped)", total, noun);
            }

            return string.Format(CultureInfo.InvariantCulture, "{0} {1} ({2} running)", total, noun, running);
        }

        public static string ResolvePrimaryActionLabel(ProfileRunningStatus status, bool isLaunchMode)
        {
            if (!isLaunchMode)
            {
                return "Open Profile";
            }
            if (status != null && status.IsRunning && status.Profile != null)
            {
                return "Focus Profile";
            }
            return "Launch Profile";
        }

        public static bool IsSafeManagedLauncherPath(string installRoot, string launcherPath)
        {
            if (string.IsNullOrWhiteSpace(installRoot) || string.IsNullOrWhiteSpace(launcherPath) || !File.Exists(launcherPath))
            {
                return false;
            }
            try
            {
                string normLaunchers = TaskbarIdentity.NormalizeUserDataDir(Path.Combine(installRoot, "launchers"));
                string normCandidate = TaskbarIdentity.NormalizeUserDataDir(launcherPath);
                if (!normCandidate.StartsWith(normLaunchers + "\\", StringComparison.OrdinalIgnoreCase))
                {
                    return false;
                }
                if (!normCandidate.EndsWith(".exe", StringComparison.OrdinalIgnoreCase))
                {
                    return false;
                }
                FileAttributes attrs = File.GetAttributes(normCandidate);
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

        public static string FormatCliSublineTag(ProfileConfig profile)
        {
            if (profile == null || !profile.HasPairedCli)
            {
                return null;
            }
            if (profile.UsesWslCliShim)
            {
                return "CLI (WSL2)";
            }
            if (profile.IsWslSandbox)
            {
                return "CLI (host)";
            }
            return "CLI";
        }

        public static string FormatCliMenuLabel(ProfileConfig profile)
        {
            if (profile == null || string.IsNullOrWhiteSpace(profile.Slug))
            {
                return "Open Claude Code CLI";
            }
            if (profile.UsesWslCliShim)
            {
                return "Open Claude Code CLI (claude-" + profile.Slug + " \u2022 WSL2 sandbox)";
            }
            if (profile.IsWslSandbox && profile.HasPairedCli)
            {
                return "Open Claude Code CLI (claude-" + profile.Slug + " \u2022 host)";
            }
            return "Open Claude Code CLI (claude-" + profile.Slug + ")";
        }

        public static string ResolveSafePairedCliShim(string installRoot, ProfileConfig profile)
        {
            if (string.IsNullOrWhiteSpace(installRoot) || profile == null)
            {
                return null;
            }
            if (!JsonStore.IsValidSlug(profile.Slug) || !profile.HasPairedCli)
            {
                return null;
            }

            try
            {
                string binDir = TaskbarIdentity.NormalizeUserDataDir(Path.Combine(installRoot, "bin"));
                string candidate = TaskbarIdentity.NormalizeUserDataDir(Path.Combine(binDir, "claude-" + profile.Slug + ".cmd"));
                if (!candidate.StartsWith(binDir + "\\", StringComparison.OrdinalIgnoreCase))
                {
                    return null;
                }
                if (!File.Exists(candidate))
                {
                    return null;
                }
                FileAttributes attrs = File.GetAttributes(candidate);
                if ((attrs & FileAttributes.ReparsePoint) != 0)
                {
                    return null;
                }
                return candidate;
            }
            catch
            {
                return null;
            }
        }

        public static bool QuitWslProfileBestEffort(ClaudeFixConfig config, ProfileConfig profile)
        {
            if (profile == null || !profile.IsWslSandbox || !JsonStore.IsValidSlug(profile.Slug))
            {
                return false;
            }
            try
            {
                string wslExe = ProcessLauncher.ResolveWslExecutable();
                if (string.IsNullOrEmpty(wslExe))
                {
                    return false;
                }
                string distro = (config != null && config.Sandbox != null && !string.IsNullOrWhiteSpace(config.Sandbox.WslDistroName))
                    ? config.Sandbox.WslDistroName.Trim()
                    : "claude-fix-sandbox";
                string linuxUser = (config != null && config.Sandbox != null && !string.IsNullOrWhiteSpace(config.Sandbox.WslUser))
                    ? config.Sandbox.WslUser.Trim()
                    : "claude";
                if (!JsonStore.IsValidSandboxDistroName(distro) || !JsonStore.IsValidLinuxUserName(linuxUser))
                {
                    return false;
                }
                string pattern = "user-data-dir=/home/" + linuxUser + "/\\.claude-profiles/" + profile.Slug + "([[:space:]]|$)";
                ProcessStartInfo psi = new ProcessStartInfo();
                psi.FileName = wslExe;
                psi.Arguments = "-d " + ProcessLauncher.EscapeCommandLineArgument(distro, false) +
                                " -u " + ProcessLauncher.EscapeCommandLineArgument(linuxUser, false) +
                                " --exec pkill -f -- " + ProcessLauncher.EscapeCommandLineArgument(pattern, true);
                psi.UseShellExecute = false;
                psi.CreateNoWindow = true;
                psi.EnvironmentVariables["WSL_UTF8"] = "1";
                using (Process proc = Process.Start(psi))
                {
                    if (proc != null)
                    {
                        proc.WaitForExit(4000);
                    }
                }
                return true;
            }
            catch
            {
                return false;
            }
        }
    }
}
