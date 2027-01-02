// Copyright (c) 2026 Shazron Abdullah (shaztechio)
// SPDX-License-Identifier: MIT

using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Security.Cryptography;
using System.Text;
using System.Text.RegularExpressions;

namespace ClaudeFix.Shared
{
    public enum WslAutoMountChoice
    {
        SessionReadWrite = 1,
        SaveReadWrite = 2,
        SessionReadOnly = 3,
        NoMount = 4,
        Cancel = 5
    }

    public sealed class WslMountMatch
    {
        public bool Matched { get; set; }
        public SandboxMountConfig Mount { get; set; }
        public string GuestCwd { get; set; }
        public string RelativePosixPath { get; set; }
    }

    public static class WslCliHelper
    {
        public const int MaxWslLinuxPathLength = 1024;
        public const string WslUrlRelayReadyMarker = "__CLAUDE_FIX_RELAY_READY__";
        private static readonly Regex DriveRootedPattern = new Regex("^[A-Za-z]:[\\\\/]", RegexOptions.CultureInvariant);
        private static readonly Regex MountUnsafeCharsPattern = new Regex("[^a-z0-9._-]+", RegexOptions.CultureInvariant);
        private static readonly Regex MultiDashPattern = new Regex("-{2,}", RegexOptions.CultureInvariant);
        private static readonly Regex SafeMountNamePattern = new Regex("^[A-Za-z0-9_][A-Za-z0-9._-]{0,62}$", RegexOptions.CultureInvariant);

        public static bool IsValidWslGuestMountPath(string guestPath, string linuxUser)
        {
            if (string.IsNullOrWhiteSpace(guestPath) || !JsonStore.IsValidLinuxUserName(linuxUser))
            {
                return false;
            }

            string trimmed = guestPath.Trim();
            string prefix = "/home/" + linuxUser.Trim() + "/workspace/";
            if (!trimmed.StartsWith(prefix, StringComparison.Ordinal))
            {
                return false;
            }

            string mountName = trimmed.Substring(prefix.Length);
            if (mountName.Length == 0 || mountName.IndexOf('/') >= 0)
            {
                return false;
            }

            return SafeMountNamePattern.IsMatch(mountName);
        }

        public static bool IsValidClaudeShimMode(string mode)
        {
            if (string.IsNullOrWhiteSpace(mode))
            {
                return true;
            }
            string trimmed = mode.Trim();
            return string.Equals(trimmed, "wsl2", StringComparison.OrdinalIgnoreCase) ||
                   string.Equals(trimmed, "host", StringComparison.OrdinalIgnoreCase);
        }

        public static bool IsValidWslLinuxPathUnderHome(string linuxPath, string linuxUser, bool allowSpaces)
        {
            if (string.IsNullOrWhiteSpace(linuxPath) || !JsonStore.IsValidLinuxUserName(linuxUser))
            {
                return false;
            }

            string trimmed = linuxPath.Trim();
            if (trimmed.Length == 0 || trimmed.Length > MaxWslLinuxPathLength)
            {
                return false;
            }

            for (int i = 0; i < trimmed.Length; i++)
            {
                char c = trimmed[i];
                if (c <= 0x1F || (c >= 0x7F && c <= 0x9F))
                {
                    return false;
                }
                if (c == '\\' || c == ';' || c == '"' || c == '\'' || c == '`' || c == '$')
                {
                    return false;
                }
                if (!allowSpaces && char.IsWhiteSpace(c))
                {
                    return false;
                }
            }

            string homePrefix = "/home/" + linuxUser.Trim();
            string normalized = trimmed;
            if (normalized.Length > homePrefix.Length && normalized.EndsWith("/", StringComparison.Ordinal))
            {
                normalized = normalized.TrimEnd('/');
            }

            bool isExactHome = string.Equals(normalized, homePrefix, StringComparison.Ordinal);
            bool isUnderHome = normalized.StartsWith(homePrefix + "/", StringComparison.Ordinal);
            if (!isExactHome && !isUnderHome)
            {
                return false;
            }

            string[] segments = normalized.Split('/');
            for (int i = 0; i < segments.Length; i++)
            {
                string seg = segments[i];
                if (seg == "." || seg == "..")
                {
                    return false;
                }
            }

            return true;
        }

        public static string GetDefaultWslClaudeConfigDir(string linuxUser, string slug)
        {
            string effectiveUser = string.IsNullOrWhiteSpace(linuxUser) ? "claude" : linuxUser.Trim();
            if (!JsonStore.IsValidLinuxUserName(effectiveUser))
            {
                throw new ArgumentException("Invalid sandbox Linux username: " + effectiveUser, "linuxUser");
            }
            if (!JsonStore.IsValidSlug(slug))
            {
                throw new ArgumentException("Invalid profile slug: " + slug, "slug");
            }
            return "/home/" + effectiveUser + "/.claude-profiles/" + slug + "/claude-config";
        }

        public static string NormalizeWindowsPath(string path)
        {
            if (string.IsNullOrWhiteSpace(path))
            {
                return string.Empty;
            }
            string full = Path.GetFullPath(path.Trim());
            if (full.Length == 3 && full[1] == ':' && (full[2] == '\\' || full[2] == '/'))
            {
                return full.Substring(0, 2) + "\\";
            }
            return full.Replace('/', '\\').TrimEnd('\\');
        }

        public static WslMountMatch MapHostCwdToSandboxMount(string hostCwd, IList<SandboxMountConfig> mounts)
        {
            WslMountMatch none = new WslMountMatch
            {
                Matched = false,
                Mount = null,
                GuestCwd = null,
                RelativePosixPath = string.Empty
            };

            if (string.IsNullOrWhiteSpace(hostCwd) || mounts == null || mounts.Count == 0)
            {
                return none;
            }

            string normCwd;
            try
            {
                normCwd = NormalizeWindowsPath(hostCwd);
            }
            catch
            {
                return none;
            }

            SandboxMountConfig bestMount = null;
            string bestNormHost = null;

            for (int i = 0; i < mounts.Count; i++)
            {
                SandboxMountConfig m = mounts[i];
                if (m == null || string.IsNullOrWhiteSpace(m.HostPath) || string.IsNullOrWhiteSpace(m.GuestPath))
                {
                    continue;
                }

                string normHost;
                try
                {
                    normHost = NormalizeWindowsPath(m.HostPath);
                }
                catch
                {
                    continue;
                }

                bool isExact = string.Equals(normCwd, normHost, StringComparison.OrdinalIgnoreCase);
                string prefix = normHost.EndsWith("\\", StringComparison.Ordinal) ? normHost : (normHost + "\\");
                bool isChild = !isExact && normCwd.StartsWith(prefix, StringComparison.OrdinalIgnoreCase);

                if (isExact || isChild)
                {
                    if (bestNormHost == null || normHost.Length > bestNormHost.Length)
                    {
                        bestNormHost = normHost;
                        bestMount = m;
                    }
                }
            }

            if (bestMount == null)
            {
                return none;
            }

            string rel = string.Empty;
            if (normCwd.Length > bestNormHost.Length)
            {
                rel = normCwd.Substring(bestNormHost.Length).TrimStart('\\').Replace('\\', '/');
            }

            string guestBase = bestMount.GuestPath.Trim().TrimEnd('/');
            string guestCwd = rel.Length > 0 ? (guestBase + "/" + rel) : guestBase;

            return new WslMountMatch
            {
                Matched = true,
                Mount = bestMount,
                GuestCwd = guestCwd,
                RelativePosixPath = rel
            };
        }

        public static string FindGitRepoRoot(string hostCwd)
        {
            if (string.IsNullOrWhiteSpace(hostCwd))
            {
                return null;
            }

            try
            {
                string current = NormalizeWindowsPath(hostCwd);
                if (!Directory.Exists(current))
                {
                    return null;
                }

                DirectoryInfo dir = new DirectoryInfo(current);
                while (dir != null)
                {
                    string gitMarker = Path.Combine(dir.FullName, ".git");
                    if (Directory.Exists(gitMarker) || File.Exists(gitMarker))
                    {
                        return NormalizeWindowsPath(dir.FullName);
                    }
                    dir = dir.Parent;
                }
            }
            catch
            {
            }

            return null;
        }

        public static bool HasReparsePointAncestor(string fullPath)
        {
            if (string.IsNullOrWhiteSpace(fullPath))
            {
                return false;
            }

            try
            {
                string current = NormalizeWindowsPath(fullPath);
                while (!string.IsNullOrWhiteSpace(current))
                {
                    if (Directory.Exists(current))
                    {
                        FileAttributes attrs = File.GetAttributes(current);
                        if ((attrs & FileAttributes.ReparsePoint) != 0)
                        {
                            return true;
                        }
                    }

                    DirectoryInfo parent = Directory.GetParent(current);
                    if (parent == null)
                    {
                        break;
                    }
                    string parentPath = NormalizeWindowsPath(parent.FullName);
                    if (string.Equals(parentPath, current, StringComparison.OrdinalIgnoreCase))
                    {
                        break;
                    }
                    current = parentPath;
                }
            }
            catch
            {
                return true;
            }

            return false;
        }

        public static bool IsSafeHostAutoMountPath(string hostPath, string installRoot, string profilesRoot)
        {
            if (string.IsNullOrWhiteSpace(hostPath))
            {
                return false;
            }

            string trimmed = hostPath.Trim();
            if (!DriveRootedPattern.IsMatch(trimmed))
            {
                return false;
            }

            for (int i = 0; i < trimmed.Length; i++)
            {
                char c = trimmed[i];
                if (c == ';' || c <= 0x1F || c == 0x7F)
                {
                    return false;
                }
            }

            string[] rawSegments = trimmed.Split(new char[] { '\\', '/' }, StringSplitOptions.RemoveEmptyEntries);
            for (int i = 0; i < rawSegments.Length; i++)
            {
                if (rawSegments[i] == "..")
                {
                    return false;
                }
            }

            string normFull;
            string normRoot;
            try
            {
                string full = Path.GetFullPath(trimmed);
                string root = Path.GetPathRoot(full);
                if (string.IsNullOrWhiteSpace(full) || string.IsNullOrWhiteSpace(root))
                {
                    return false;
                }
                normFull = NormalizeWindowsPath(full);
                normRoot = NormalizeWindowsPath(root);
            }
            catch
            {
                return false;
            }

            if (string.Equals(normFull, normRoot, StringComparison.OrdinalIgnoreCase))
            {
                return false;
            }

            string remainder = normFull.Substring(normRoot.Length).Trim('\\', '/');
            string[] segments = remainder.Split(new char[] { '\\', '/' }, StringSplitOptions.RemoveEmptyEntries);
            if (segments.Length < 2)
            {
                return false;
            }

            List<string> protectedPaths = new List<string>();
            string[] envVars = new string[]
            {
                "WINDIR", "SystemRoot", "ProgramFiles", "ProgramFiles(x86)",
                "ProgramW6432", "ProgramData", "USERPROFILE", "APPDATA",
                "LOCALAPPDATA", "TEMP", "TMP"
            };
            for (int i = 0; i < envVars.Length; i++)
            {
                string v = Environment.GetEnvironmentVariable(envVars[i]);
                if (!string.IsNullOrWhiteSpace(v))
                {
                    protectedPaths.Add(v);
                }
            }

            Environment.SpecialFolder[] specialFolders = new Environment.SpecialFolder[]
            {
                Environment.SpecialFolder.Desktop,
                Environment.SpecialFolder.MyDocuments,
                Environment.SpecialFolder.Programs,
                Environment.SpecialFolder.StartMenu,
                Environment.SpecialFolder.Startup
            };
            for (int i = 0; i < specialFolders.Length; i++)
            {
                try
                {
                    string sf = Environment.GetFolderPath(specialFolders[i]);
                    if (!string.IsNullOrWhiteSpace(sf))
                    {
                        protectedPaths.Add(sf);
                    }
                }
                catch
                {
                }
            }

            string appData = Environment.GetEnvironmentVariable("APPDATA");
            if (!string.IsNullOrWhiteSpace(appData))
            {
                protectedPaths.Add(Path.Combine(appData, "Claude"));
            }
            if (!string.IsNullOrWhiteSpace(installRoot))
            {
                protectedPaths.Add(installRoot);
            }
            if (!string.IsNullOrWhiteSpace(profilesRoot))
            {
                protectedPaths.Add(profilesRoot);
            }

            string normFullPrefix = normFull + "\\";
            for (int i = 0; i < protectedPaths.Count; i++)
            {
                try
                {
                    string normProt = NormalizeWindowsPath(protectedPaths[i]);
                    if (string.IsNullOrWhiteSpace(normProt))
                    {
                        continue;
                    }
                    if (string.Equals(normFull, normProt, StringComparison.OrdinalIgnoreCase))
                    {
                        return false;
                    }
                    if (normProt.StartsWith(normFullPrefix, StringComparison.OrdinalIgnoreCase))
                    {
                        return false;
                    }
                }
                catch
                {
                }
            }

            // Block mounting Windows/ProgramFiles/ProgramData trees, credential directories,
            // and host Claude/claude-fix trees (including any subdirectories beneath them).
            List<string> forbiddenTrees = new List<string>();
            string[] forbiddenEnvDirs = new string[]
            {
                "WINDIR", "SystemRoot", "ProgramFiles", "ProgramFiles(x86)", "ProgramW6432", "ProgramData"
            };
            for (int i = 0; i < forbiddenEnvDirs.Length; i++)
            {
                string sysDir = Environment.GetEnvironmentVariable(forbiddenEnvDirs[i]);
                if (!string.IsNullOrWhiteSpace(sysDir))
                {
                    forbiddenTrees.Add(sysDir);
                }
            }
            string userProfile = Environment.GetEnvironmentVariable("USERPROFILE");
            if (string.IsNullOrWhiteSpace(userProfile))
            {
                try { userProfile = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile); } catch { userProfile = null; }
            }
            if (!string.IsNullOrWhiteSpace(userProfile))
            {
                forbiddenTrees.Add(Path.Combine(userProfile, ".claude-fix"));
                forbiddenTrees.Add(Path.Combine(userProfile, ".claude"));
                forbiddenTrees.Add(Path.Combine(userProfile, ".ssh"));
                forbiddenTrees.Add(Path.Combine(userProfile, ".aws"));
                forbiddenTrees.Add(Path.Combine(userProfile, ".gnupg"));
            }
            if (!string.IsNullOrWhiteSpace(appData))
            {
                forbiddenTrees.Add(Path.Combine(appData, "Claude"));
                forbiddenTrees.Add(Path.Combine(appData, "Claude-Profiles"));
            }
            string localAppData = Environment.GetEnvironmentVariable("LOCALAPPDATA");
            if (!string.IsNullOrWhiteSpace(localAppData))
            {
                forbiddenTrees.Add(Path.Combine(localAppData, "Claude"));
                forbiddenTrees.Add(Path.Combine(localAppData, "Claude-Data"));
                forbiddenTrees.Add(Path.Combine(localAppData, "AnthropicClaude"));
            }
            if (!string.IsNullOrWhiteSpace(installRoot))
            {
                forbiddenTrees.Add(installRoot);
            }
            if (!string.IsNullOrWhiteSpace(profilesRoot))
            {
                forbiddenTrees.Add(profilesRoot);
            }

            for (int i = 0; i < forbiddenTrees.Count; i++)
            {
                try
                {
                    string normTree = NormalizeWindowsPath(forbiddenTrees[i]);
                    if (string.IsNullOrWhiteSpace(normTree))
                    {
                        continue;
                    }
                    if (string.Equals(normFull, normTree, StringComparison.OrdinalIgnoreCase) ||
                        normFull.StartsWith(normTree + "\\", StringComparison.OrdinalIgnoreCase) ||
                        normTree.StartsWith(normFullPrefix, StringComparison.OrdinalIgnoreCase))
                    {
                        return false;
                    }
                }
                catch
                {
                }
            }

            if (HasReparsePointAncestor(normFull))
            {
                return false;
            }

            return true;
        }

        public static string ComputeSafeMountName(string hostPath, IList<SandboxMountConfig> existingMounts)
        {
            if (string.IsNullOrWhiteSpace(hostPath))
            {
                throw new ArgumentException("hostPath must not be empty.", "hostPath");
            }

            string normHost = NormalizeWindowsPath(hostPath);
            string leaf = Path.GetFileName(normHost);
            if (string.IsNullOrWhiteSpace(leaf))
            {
                leaf = "folder";
            }

            string cleaned = leaf.Trim().ToLowerInvariant();
            cleaned = MountUnsafeCharsPattern.Replace(cleaned, "-");
            cleaned = MultiDashPattern.Replace(cleaned, "-");
            cleaned = cleaned.Trim('.', '-');
            if (string.IsNullOrWhiteSpace(cleaned))
            {
                cleaned = "folder";
            }
            if (!char.IsLetterOrDigit(cleaned[0]) && cleaned[0] != '_')
            {
                cleaned = "m-" + cleaned;
            }
            if (cleaned.Length > 63)
            {
                cleaned = cleaned.Substring(0, 63).TrimEnd('.', '-');
            }
            if (string.IsNullOrWhiteSpace(cleaned))
            {
                cleaned = "folder";
            }

            if (existingMounts != null)
            {
                bool collision = false;
                for (int i = 0; i < existingMounts.Count; i++)
                {
                    SandboxMountConfig m = existingMounts[i];
                    if (m == null || string.IsNullOrWhiteSpace(m.Name))
                    {
                        continue;
                    }
                    if (string.Equals(m.Name.Trim(), cleaned, StringComparison.OrdinalIgnoreCase))
                    {
                        string existingNorm = string.Empty;
                        try
                        {
                            existingNorm = NormalizeWindowsPath(m.HostPath);
                        }
                        catch
                        {
                        }
                        if (!string.Equals(existingNorm, normHost, StringComparison.OrdinalIgnoreCase))
                        {
                            collision = true;
                            break;
                        }
                    }
                }

                if (collision)
                {
                    string hash6 = ComputeShortHexHash(normHost.ToLowerInvariant(), 6);
                    int maxBase = 63 - 1 - hash6.Length;
                    string basePart = cleaned.Length > maxBase ? cleaned.Substring(0, maxBase).TrimEnd('.', '-') : cleaned;
                    if (string.IsNullOrWhiteSpace(basePart))
                    {
                        basePart = "folder";
                    }
                    cleaned = basePart + "-" + hash6;
                }
            }

            return cleaned;
        }

        private static string ComputeShortHexHash(string value, int hexLength)
        {
            using (SHA256 sha = SHA256.Create())
            {
                byte[] bytes = sha.ComputeHash(Encoding.UTF8.GetBytes(value ?? string.Empty));
                StringBuilder sb = new StringBuilder(bytes.Length * 2);
                for (int i = 0; i < bytes.Length && sb.Length < hexLength; i++)
                {
                    sb.Append(bytes[i].ToString("x2", CultureInfo.InvariantCulture));
                }
                string hex = sb.ToString();
                return hex.Length > hexLength ? hex.Substring(0, hexLength) : hex;
            }
        }

        public static bool IsValidWslUrlFifoPath(string fifoPath, string linuxUser, string slug)
        {
            if (string.IsNullOrWhiteSpace(fifoPath) ||
                !JsonStore.IsValidLinuxUserName(linuxUser) ||
                !JsonStore.IsValidSlug(slug))
            {
                return false;
            }

            string prefix = "/home/" + linuxUser.Trim() + "/.claude-profiles/" + slug + "/url-";
            const string suffix = ".fifo";
            string trimmed = fifoPath.Trim();

            if (trimmed.Length != prefix.Length + 16 + suffix.Length)
            {
                return false;
            }
            if (!trimmed.StartsWith(prefix, StringComparison.Ordinal) ||
                !trimmed.EndsWith(suffix, StringComparison.Ordinal))
            {
                return false;
            }

            for (int i = 0; i < 16; i++)
            {
                char c = trimmed[prefix.Length + i];
                bool isLowerHex = (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f');
                if (!isLowerHex)
                {
                    return false;
                }
            }

            return true;
        }

        public static string CreateWslUrlFifoPath(string linuxUser, string slug)
        {
            string effectiveUser = string.IsNullOrWhiteSpace(linuxUser) ? "claude" : linuxUser.Trim();
            if (!JsonStore.IsValidLinuxUserName(effectiveUser))
            {
                throw new ArgumentException("Invalid sandbox Linux username: " + effectiveUser, "linuxUser");
            }
            if (!JsonStore.IsValidSlug(slug))
            {
                throw new ArgumentException("Invalid profile slug: " + slug, "slug");
            }

            byte[] rand = new byte[8];
            using (RNGCryptoServiceProvider rng = new RNGCryptoServiceProvider())
            {
                rng.GetBytes(rand);
            }
            StringBuilder hex = new StringBuilder(16);
            for (int i = 0; i < rand.Length; i++)
            {
                hex.Append(rand[i].ToString("x2", CultureInfo.InvariantCulture));
            }
            return "/home/" + effectiveUser + "/.claude-profiles/" + slug + "/url-" + hex.ToString() + ".fifo";
        }

        public static string BuildWslUrlRelayArguments(string distroName, string linuxUser, string slug, string fifoPath)
        {
            string effectiveDistro = string.IsNullOrWhiteSpace(distroName) ? "claude-fix-sandbox" : distroName.Trim();
            string effectiveUser = string.IsNullOrWhiteSpace(linuxUser) ? "claude" : linuxUser.Trim();

            if (!JsonStore.IsValidSandboxDistroName(effectiveDistro))
            {
                throw new ArgumentException("Invalid or non-claude-fix sandbox distro name: " + effectiveDistro, "distroName");
            }
            if (!JsonStore.IsValidLinuxUserName(effectiveUser))
            {
                throw new ArgumentException("Invalid sandbox Linux username: " + effectiveUser, "linuxUser");
            }
            if (!IsValidWslUrlFifoPath(fifoPath, effectiveUser, slug))
            {
                throw new ArgumentException("Invalid WSL URL relay FIFO path: " + fifoPath, "fifoPath");
            }

            return "-d " + ProcessLauncher.EscapeCommandLineArgument(effectiveDistro, false) +
                   " -u " + ProcessLauncher.EscapeCommandLineArgument(effectiveUser, false) +
                   " --exec /usr/local/bin/claude-fix-url-relay " +
                   ProcessLauncher.EscapeCommandLineArgument(fifoPath.Trim(), true);
        }

        public static string BuildWslCliArguments(
            string distroName,
            string linuxUser,
            string profileSlug,
            string wslConfigDir,
            string guestCwd,
            string[] passthroughArgs)
        {
            return BuildWslCliArguments(distroName, linuxUser, profileSlug, wslConfigDir, guestCwd, passthroughArgs, null);
        }

        public static string BuildWslCliArguments(
            string distroName,
            string linuxUser,
            string profileSlug,
            string wslConfigDir,
            string guestCwd,
            string[] passthroughArgs,
            string urlFifoPath)
        {
            string effectiveDistro = string.IsNullOrWhiteSpace(distroName) ? "claude-fix-sandbox" : distroName.Trim();
            string effectiveUser = string.IsNullOrWhiteSpace(linuxUser) ? "claude" : linuxUser.Trim();

            if (!JsonStore.IsValidSandboxDistroName(effectiveDistro))
            {
                throw new ArgumentException("Invalid or non-claude-fix sandbox distro name: " + effectiveDistro, "distroName");
            }
            if (!JsonStore.IsValidLinuxUserName(effectiveUser))
            {
                throw new ArgumentException("Invalid sandbox Linux username: " + effectiveUser, "linuxUser");
            }
            if (!JsonStore.IsValidSlug(profileSlug))
            {
                throw new ArgumentException("Invalid profile slug: " + profileSlug, "profileSlug");
            }
            if (!IsValidWslLinuxPathUnderHome(wslConfigDir, effectiveUser, false))
            {
                throw new ArgumentException("Invalid WSL CLAUDE_CONFIG_DIR path: " + wslConfigDir, "wslConfigDir");
            }

            string effectiveCwd = string.IsNullOrWhiteSpace(guestCwd)
                ? ("/home/" + effectiveUser + "/workspace")
                : guestCwd.Trim();
            if (!IsValidWslLinuxPathUnderHome(effectiveCwd, effectiveUser, true))
            {
                throw new ArgumentException("Invalid WSL guest working directory: " + effectiveCwd, "guestCwd");
            }

            string effectiveFifo = null;
            if (!string.IsNullOrWhiteSpace(urlFifoPath))
            {
                if (!IsValidWslUrlFifoPath(urlFifoPath, effectiveUser, profileSlug))
                {
                    throw new ArgumentException("Invalid WSL URL relay FIFO path: " + urlFifoPath, "urlFifoPath");
                }
                effectiveFifo = urlFifoPath.Trim();
            }

            StringBuilder sb = new StringBuilder();
            sb.Append("-d ").Append(ProcessLauncher.EscapeCommandLineArgument(effectiveDistro, false));
            sb.Append(" -u ").Append(ProcessLauncher.EscapeCommandLineArgument(effectiveUser, false));
            sb.Append(" --exec /usr/local/bin/claude-fix-cli");
            sb.Append(" --slug ").Append(ProcessLauncher.EscapeCommandLineArgument(profileSlug, false));
            sb.Append(" --config-dir ").Append(ProcessLauncher.EscapeCommandLineArgument(wslConfigDir.Trim(), true));
            sb.Append(" --cwd ").Append(ProcessLauncher.EscapeCommandLineArgument(effectiveCwd, true));
            if (effectiveFifo != null)
            {
                sb.Append(" --url-fifo ").Append(ProcessLauncher.EscapeCommandLineArgument(effectiveFifo, true));
            }

            if (passthroughArgs != null && passthroughArgs.Length > 0)
            {
                sb.Append(" --");
                for (int i = 0; i < passthroughArgs.Length; i++)
                {
                    sb.Append(' ').Append(ProcessLauncher.EscapeCommandLineArgument(passthroughArgs[i], false));
                }
            }

            return sb.ToString();
        }

        public static string BuildWslMountBashScript()
        {
            string[] lines = new string[]
            {
                "set -euo pipefail",
                "host_path=\"$1\"",
                "guest_path=\"$2\"",
                "ro_flag=\"$3\"",
                "linux_user=\"$4\"",
                "if [[ ! \"$linux_user\" =~ ^[a-z_][a-z0-9_-]{0,31}$ || \"$linux_user\" == \"root\" ]]; then",
                "  echo \"Invalid sandbox user\" >&2",
                "  exit 2",
                "fi",
                "if [[ ! \"$host_path\" =~ ^[A-Za-z]:\\\\ ]]; then",
                "  echo \"Invalid host mount path\" >&2",
                "  exit 2",
                "fi",
                "if [[ ! \"$guest_path\" =~ ^/home/${linux_user}/workspace/[A-Za-z0-9_][A-Za-z0-9._-]{0,62}$ ]]; then",
                "  echo \"Invalid guest mount path\" >&2",
                "  exit 2",
                "fi",
                "home_dir=\"/home/${linux_user}\"",
                "ws_root=\"${home_dir}/workspace\"",
                "if [[ -L /home || -L \"$home_dir\" || ! -d \"$home_dir\" ]]; then",
                "  echo \"Refusing symlinked or missing sandbox home directory: $home_dir\" >&2",
                "  exit 1",
                "fi",
                "if [[ -L \"$ws_root\" ]]; then",
                "  echo \"Refusing symlinked sandbox workspace directory: $ws_root\" >&2",
                "  exit 1",
                "fi",
                "uid=\"$(id -u \"$linux_user\")\"",
                "gid=\"$(id -g \"$linux_user\")\"",
                "if [[ ! -d \"$ws_root\" ]]; then",
                "  mkdir -m 0755 \"$ws_root\"",
                "fi",
                "if [[ -L \"$ws_root\" || ! -d \"$ws_root\" ]]; then",
                "  echo \"Refusing symlinked sandbox workspace directory: $ws_root\" >&2",
                "  exit 1",
                "fi",
                "if ! mountpoint -q \"$ws_root\"; then",
                "  mount --bind \"$ws_root\" \"$ws_root\"",
                "fi",
                "if [[ -L /home || -L \"$home_dir\" || -L \"$ws_root\" || ! -d \"$ws_root\" ]]; then",
                "  echo \"Refusing symlinked sandbox workspace directory: $ws_root\" >&2",
                "  exit 1",
                "fi",
                "resolved_ws=\"$(realpath -- \"$ws_root\")\"",
                "if [[ \"$resolved_ws\" != \"$ws_root\" ]]; then",
                "  echo \"Refusing canonical path mismatch for sandbox workspace directory: $resolved_ws\" >&2",
                "  exit 1",
                "fi",
                "chown -h root:root \"$ws_root\"",
                "chmod 0755 \"$ws_root\"",
                "if [[ -L \"$guest_path\" ]]; then",
                "  echo \"Refusing symlinked sandbox mount target: $guest_path\" >&2",
                "  exit 1",
                "fi",
                "if mountpoint -q \"$guest_path\"; then",
                "  resolved_existing=\"$(realpath -- \"$guest_path\")\"",
                "  if [[ \"$resolved_existing\" != \"$guest_path\" ]]; then",
                "    echo \"Refusing canonical path mismatch on existing mount: $resolved_existing\" >&2",
                "    exit 1",
                "  fi",
                "  exit 0",
                "fi",
                "if [[ ! -d \"$guest_path\" ]]; then",
                "  mkdir -m 0755 \"$guest_path\"",
                "fi",
                "if [[ -L \"$ws_root\" || -L \"$guest_path\" || ! -d \"$guest_path\" ]]; then",
                "  echo \"Refusing invalid sandbox mount target: $guest_path\" >&2",
                "  exit 1",
                "fi",
                "resolved_guest=\"$(realpath -- \"$guest_path\")\"",
                "if [[ \"$resolved_guest\" != \"$guest_path\" ]]; then",
                "  echo \"Refusing canonical path mismatch for sandbox mount target: $resolved_guest\" >&2",
                "  exit 1",
                "fi",
                "chown -h \"$uid:$gid\" \"$guest_path\"",
                "opts=\"metadata,uid=${uid},gid=${gid},umask=022\"",
                "if [[ \"$ro_flag\" == \"1\" ]]; then",
                "  opts=\"${opts},ro\"",
                "fi",
                "mount -t drvfs -o \"$opts\" -- \"$host_path\" \"$guest_path\"",
                ""
            };
            return string.Join("\n", lines);
        }

        public static string BuildWslUnmountBashScript()
        {
            string[] lines = new string[]
            {
                "set -euo pipefail",
                "guest_path=\"$1\"",
                "linux_user=\"$2\"",
                "if [[ ! \"$linux_user\" =~ ^[a-z_][a-z0-9_-]{0,31}$ || \"$linux_user\" == \"root\" ]]; then",
                "  exit 2",
                "fi",
                "if [[ ! \"$guest_path\" =~ ^/home/${linux_user}/workspace/[A-Za-z0-9_][A-Za-z0-9._-]{0,62}$ ]]; then",
                "  exit 2",
                "fi",
                "home_dir=\"/home/${linux_user}\"",
                "ws_root=\"${home_dir}/workspace\"",
                "if [[ -L /home || -L \"$home_dir\" || -L \"$ws_root\" ]]; then",
                "  echo \"Refusing symlink in sandbox unmount path: $guest_path\" >&2",
                "  exit 1",
                "fi",
                "if [[ -d \"$ws_root\" ]]; then",
                "  if ! mountpoint -q \"$ws_root\"; then",
                "    mount --bind \"$ws_root\" \"$ws_root\"",
                "  fi",
                "  if [[ -L /home || -L \"$home_dir\" || -L \"$ws_root\" || ! -d \"$ws_root\" ]]; then",
                "    echo \"Refusing symlink in sandbox unmount path: $guest_path\" >&2",
                "    exit 1",
                "  fi",
                "  resolved_ws=\"$(realpath -- \"$ws_root\")\"",
                "  if [[ \"$resolved_ws\" != \"$ws_root\" ]]; then",
                "    echo \"Refusing canonical path mismatch for sandbox workspace directory: $resolved_ws\" >&2",
                "    exit 1",
                "  fi",
                "  chown -h root:root \"$ws_root\"",
                "  chmod 0755 \"$ws_root\"",
                "fi",
                "if [[ -L \"$guest_path\" ]]; then",
                "  echo \"Refusing symlink in sandbox unmount path: $guest_path\" >&2",
                "  exit 1",
                "fi",
                "if [[ -e \"$guest_path\" ]]; then",
                "  resolved_gp=\"$(realpath -- \"$guest_path\")\"",
                "  if [[ \"$resolved_gp\" != \"$guest_path\" ]]; then",
                "    echo \"Refusing canonical path mismatch in sandbox unmount path: $resolved_gp\" >&2",
                "    exit 1",
                "  fi",
                "  if mountpoint -q \"$guest_path\"; then",
                "    umount -- \"$guest_path\" 2>/dev/null || exit 0",
                "  fi",
                "  if [[ ! -L \"$guest_path\" && -d \"$guest_path\" ]] && ! mountpoint -q \"$guest_path\"; then",
                "    resolved_after=\"$(realpath -- \"$guest_path\")\"",
                "    if [[ \"$resolved_after\" == \"$guest_path\" ]]; then",
                "      rmdir -- \"$guest_path\" 2>/dev/null || true",
                "    fi",
                "  fi",
                "fi",
                ""
            };
            return string.Join("\n", lines);
        }

        public static WslAutoMountChoice? ParseAutoMountChoice(string input)
        {
            if (input == null)
            {
                return WslAutoMountChoice.Cancel;
            }
            string trimmed = input.Trim().ToLowerInvariant();
            if (trimmed == "1")
            {
                return WslAutoMountChoice.SessionReadWrite;
            }
            if (trimmed == "2")
            {
                return WslAutoMountChoice.SaveReadWrite;
            }
            if (trimmed == "3")
            {
                return WslAutoMountChoice.SessionReadOnly;
            }
            if (trimmed == "4")
            {
                return WslAutoMountChoice.NoMount;
            }
            if (trimmed == "q" || trimmed == "quit" || trimmed == "cancel")
            {
                return WslAutoMountChoice.Cancel;
            }
            return null;
        }
    }
}
