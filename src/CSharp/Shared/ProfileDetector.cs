// Copyright (c) 2026 Shazron Abdullah (shaztechio)
// SPDX-License-Identifier: MIT

using System;
using System.Collections.Generic;
using System.IO;

namespace ClaudeFix.Shared
{
    public sealed class ProfileRunningStatus
    {
        public ProfileConfig Profile { get; set; }
        public bool IsRunning { get; set; }
        public bool LockfileExists { get; set; }
    }

    public static class ProfileDetector
    {
        /// <summary>
        /// Fast, zero-WMI check of whether a profile is currently running by attempting
        /// a non-destructive exclusive open of Electron's &lt;userDataDir&gt;\lockfile.
        /// Verified deterministic on Windows 10/11 Electron/MSIX builds without scanning
        /// renderer or bundled claude-code subprocesses.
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

        public static List<ProfileRunningStatus> GetProfileStatuses(ClaudeFixConfig config)
        {
            List<ProfileRunningStatus> result = new List<ProfileRunningStatus>();
            if (config == null || config.Profiles == null)
            {
                return result;
            }

            for (int i = 0; i < config.Profiles.Count; i++)
            {
                ProfileConfig profile = config.Profiles[i];
                if (profile == null)
                {
                    continue;
                }

                bool exists;
                bool running = IsProfileRunning(profile.UserDataDir, out exists);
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
