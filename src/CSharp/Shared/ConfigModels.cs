// Copyright (c) 2026 Shazron Abdullah (shaztechio)
// SPDX-License-Identifier: MIT

using System;
using System.Collections.Generic;
using System.IO;
using System.Runtime.Serialization;
using System.Runtime.Serialization.Json;
using System.Text;
using System.Text.RegularExpressions;
using System.Xml;

namespace ClaudeFix.Shared
{
    [DataContract]
    public sealed class ClaudeFixConfig
    {
        [DataMember(Name = "schemaVersion", Order = 1)]
        public int SchemaVersion { get; set; }

        [DataMember(Name = "claudeExePath", Order = 2)]
        public string ClaudeExePath { get; set; }

        [DataMember(Name = "profilesRoot", Order = 3)]
        public string ProfilesRoot { get; set; }

        [DataMember(Name = "profiles", Order = 4)]
        public List<ProfileConfig> Profiles { get; set; }

        [DataMember(Name = "sandbox", Order = 5, EmitDefaultValue = false)]
        public SandboxConfig Sandbox { get; set; }

        public ClaudeFixConfig()
        {
            SchemaVersion = 1;
            Profiles = new List<ProfileConfig>();
        }
    }

    [DataContract]
    public sealed class SandboxMountConfig
    {
        [DataMember(Name = "name", Order = 1)]
        public string Name { get; set; }

        [DataMember(Name = "hostPath", Order = 2)]
        public string HostPath { get; set; }

        [DataMember(Name = "guestPath", Order = 3)]
        public string GuestPath { get; set; }

        [DataMember(Name = "readOnly", Order = 4)]
        public bool ReadOnly { get; set; }
    }

    [DataContract]
    public sealed class SandboxConfig
    {
        [DataMember(Name = "wslDistroName", Order = 1)]
        public string WslDistroName { get; set; }

        [DataMember(Name = "wslUser", Order = 2)]
        public string WslUser { get; set; }

        [DataMember(Name = "baseDistro", Order = 3)]
        public string BaseDistro { get; set; }

        [DataMember(Name = "oauthBrowserMode", Order = 4)]
        public string OAuthBrowserMode { get; set; }

        [DataMember(Name = "mounts", Order = 5)]
        public List<SandboxMountConfig> Mounts { get; set; }

        public SandboxConfig()
        {
            WslDistroName = "claude-fix-sandbox";
            WslUser = "claude";
            BaseDistro = "Ubuntu-24.04";
            OAuthBrowserMode = "host";
            Mounts = new List<SandboxMountConfig>();
        }
    }

    [DataContract]
    public sealed class ProfileConfig
    {
        [DataMember(Name = "name", Order = 1)]
        public string Name { get; set; }

        [DataMember(Name = "slug", Order = 2)]
        public string Slug { get; set; }

        [DataMember(Name = "userDataDir", Order = 3)]
        public string UserDataDir { get; set; }

        [DataMember(Name = "localAppDataDir", Order = 4)]
        public string LocalAppDataDir { get; set; }

        [DataMember(Name = "isolateLocalAppData", Order = 5)]
        public bool IsolateLocalAppData { get; set; }

        [DataMember(Name = "claudeConfigDir", Order = 6)]
        public string ClaudeConfigDir { get; set; }

        [DataMember(Name = "color", Order = 7)]
        public string Color { get; set; }

        [DataMember(Name = "launcherExePath", Order = 8)]
        public string LauncherExePath { get; set; }

        [DataMember(Name = "iconPath", Order = 9)]
        public string IconPath { get; set; }

        [DataMember(Name = "createdAt", Order = 10)]
        public string CreatedAt { get; set; }

        [DataMember(Name = "sandboxMode", Order = 11, EmitDefaultValue = false)]
        public string SandboxMode { get; set; }

        [DataMember(Name = "wslUserDataDir", Order = 12, EmitDefaultValue = false)]
        public string WslUserDataDir { get; set; }

        [DataMember(Name = "claudeShimMode", Order = 13, EmitDefaultValue = false)]
        public string ClaudeShimMode { get; set; }

        [DataMember(Name = "wslClaudeConfigDir", Order = 14, EmitDefaultValue = false)]
        public string WslClaudeConfigDir { get; set; }

        public bool IsWslSandbox
        {
            get
            {
                return !string.IsNullOrWhiteSpace(SandboxMode) &&
                       string.Equals(SandboxMode.Trim(), "wsl2", StringComparison.OrdinalIgnoreCase);
            }
        }

        public bool HasPairedCli
        {
            get
            {
                return !string.IsNullOrWhiteSpace(ClaudeConfigDir) ||
                       !string.IsNullOrWhiteSpace(WslClaudeConfigDir);
            }
        }

        public string EffectiveClaudeShimMode
        {
            get
            {
                if (IsWslSandbox)
                {
                    if (!string.IsNullOrWhiteSpace(ClaudeShimMode) &&
                        string.Equals(ClaudeShimMode.Trim(), "host", StringComparison.OrdinalIgnoreCase))
                    {
                        return "host";
                    }
                    return "wsl2";
                }
                return "host";
            }
        }

        public bool UsesWslCliShim
        {
            get
            {
                return IsWslSandbox &&
                       string.Equals(EffectiveClaudeShimMode, "wsl2", StringComparison.OrdinalIgnoreCase) &&
                       !string.IsNullOrWhiteSpace(WslClaudeConfigDir);
            }
        }
    }

    [DataContract]
    public sealed class ClaudeFixState
    {
        [DataMember(Name = "schemaVersion", Order = 1)]
        public int SchemaVersion { get; set; }

        [DataMember(Name = "lastUsedProfile", Order = 2)]
        public string LastUsedProfile { get; set; }

        [DataMember(Name = "lastUpdatedAt", Order = 3)]
        public string LastUpdatedAt { get; set; }

        [DataMember(Name = "dismissedWslgCloseNotice", Order = 4, EmitDefaultValue = false)]
        public bool DismissedWslgCloseNotice { get; set; }

        public ClaudeFixState()
        {
            SchemaVersion = 1;
        }
    }

    public static class JsonStore
    {
        private static readonly Regex SlugPattern = new Regex("^[a-z0-9][a-z0-9-]{0,62}$", RegexOptions.CultureInvariant);
        private static readonly Regex SandboxDistroPattern = new Regex("^claude-fix-[a-z0-9][a-z0-9_-]{0,50}$", RegexOptions.CultureInvariant);
        private static readonly Regex LinuxUserPattern = new Regex("^[a-z_][a-z0-9_-]{0,31}$", RegexOptions.CultureInvariant);
        private static readonly Encoding Utf8NoBom = new UTF8Encoding(false);

        public static bool IsValidSlug(string slug)
        {
            if (string.IsNullOrWhiteSpace(slug))
            {
                return false;
            }
            return SlugPattern.IsMatch(slug);
        }

        public static bool IsValidSandboxDistroName(string name)
        {
            if (string.IsNullOrWhiteSpace(name))
            {
                return false;
            }
            return SandboxDistroPattern.IsMatch(name);
        }

        public static bool IsValidLinuxUserName(string userName)
        {
            if (string.IsNullOrWhiteSpace(userName))
            {
                return false;
            }
            if (string.Equals(userName, "root", StringComparison.OrdinalIgnoreCase))
            {
                return false;
            }
            return LinuxUserPattern.IsMatch(userName);
        }

        public static string GetDefaultInstallRoot()
        {
            string userProfile = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
            return Path.Combine(userProfile, ".claude-fix");
        }

        public static ClaudeFixConfig LoadConfig(string configPath)
        {
            if (string.IsNullOrWhiteSpace(configPath) || !File.Exists(configPath))
            {
                return new ClaudeFixConfig();
            }

            byte[] bytes = File.ReadAllBytes(configPath);
            if (bytes.Length == 0)
            {
                return new ClaudeFixConfig();
            }

            DataContractJsonSerializer serializer = new DataContractJsonSerializer(typeof(ClaudeFixConfig));
            using (MemoryStream ms = new MemoryStream(bytes))
            {
                ClaudeFixConfig cfg = serializer.ReadObject(ms) as ClaudeFixConfig;
                if (cfg == null)
                {
                    return new ClaudeFixConfig();
                }
                if (cfg.Profiles == null)
                {
                    cfg.Profiles = new List<ProfileConfig>();
                }
                return cfg;
            }
        }

        public static void SaveConfigAtomic(string configPath, ClaudeFixConfig config)
        {
            if (config == null)
            {
                throw new ArgumentNullException("config");
            }
            WriteJsonAtomic(configPath, config, typeof(ClaudeFixConfig));
        }

        public static ClaudeFixState LoadState(string statePath)
        {
            if (string.IsNullOrWhiteSpace(statePath) || !File.Exists(statePath))
            {
                return new ClaudeFixState();
            }

            byte[] bytes = File.ReadAllBytes(statePath);
            if (bytes.Length == 0)
            {
                return new ClaudeFixState();
            }

            DataContractJsonSerializer serializer = new DataContractJsonSerializer(typeof(ClaudeFixState));
            using (MemoryStream ms = new MemoryStream(bytes))
            {
                ClaudeFixState state = serializer.ReadObject(ms) as ClaudeFixState;
                return state ?? new ClaudeFixState();
            }
        }

        public static void SaveStateAtomic(string statePath, ClaudeFixState state)
        {
            if (state == null)
            {
                throw new ArgumentNullException("state");
            }
            WriteJsonAtomic(statePath, state, typeof(ClaudeFixState));
        }

        public static ClaudeFixState UpdateLastUsedProfile(string statePath, string slug)
        {
            if (!IsValidSlug(slug))
            {
                throw new ArgumentException("Invalid profile slug: " + slug, "slug");
            }

            ClaudeFixState state = LoadState(statePath);
            state.SchemaVersion = 1;
            state.LastUsedProfile = slug;
            state.LastUpdatedAt = DateTime.UtcNow.ToString("o");
            SaveStateAtomic(statePath, state);
            return state;
        }

        public static ClaudeFixState SetWslgCloseNoticeDismissed(string statePath, bool dismissed)
        {
            ClaudeFixState state = LoadState(statePath);
            state.SchemaVersion = 1;
            state.DismissedWslgCloseNotice = dismissed;
            state.LastUpdatedAt = DateTime.UtcNow.ToString("o");
            SaveStateAtomic(statePath, state);
            return state;
        }

        public static ProfileConfig FindProfile(ClaudeFixConfig config, string slugOrName)
        {
            if (config == null || config.Profiles == null || string.IsNullOrWhiteSpace(slugOrName))
            {
                return null;
            }

            string needle = slugOrName.Trim();
            for (int i = 0; i < config.Profiles.Count; i++)
            {
                ProfileConfig p = config.Profiles[i];
                if (p == null)
                {
                    continue;
                }
                if (string.Equals(p.Slug, needle, StringComparison.OrdinalIgnoreCase) ||
                    string.Equals(p.Name, needle, StringComparison.OrdinalIgnoreCase))
                {
                    return p;
                }
            }
            return null;
        }

        private static void WriteJsonAtomic(string targetPath, object value, Type targetType)
        {
            string fullPath = Path.GetFullPath(targetPath);
            string parentDir = Path.GetDirectoryName(fullPath);
            if (!string.IsNullOrEmpty(parentDir) && !Directory.Exists(parentDir))
            {
                Directory.CreateDirectory(parentDir);
            }

            string json;
            using (MemoryStream ms = new MemoryStream())
            {
                using (XmlDictionaryWriter writer = JsonReaderWriterFactory.CreateJsonWriter(ms, Utf8NoBom, true, true, "  "))
                {
                    DataContractJsonSerializer serializer = new DataContractJsonSerializer(targetType);
                    serializer.WriteObject(writer, value);
                    writer.Flush();
                }
                json = Utf8NoBom.GetString(ms.ToArray()) + Environment.NewLine;
            }

            string tmpPath = fullPath + "." + Guid.NewGuid().ToString("N") + ".tmp";
            try
            {
                File.WriteAllText(tmpPath, json, Utf8NoBom);
                if (File.Exists(fullPath))
                {
                    File.Replace(tmpPath, fullPath, null);
                }
                else
                {
                    File.Move(tmpPath, fullPath);
                }
            }
            finally
            {
                if (File.Exists(tmpPath))
                {
                    try { File.Delete(tmpPath); } catch { }
                }
            }
        }
    }

    public static class ClaudePathResolver
    {
        public static string ResolveExecutable(ClaudeFixConfig config)
        {
            string localAppData = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
            string windowsAppsDir = Path.Combine(localAppData, "Microsoft\\WindowsApps");
            string legacyRoot = Path.Combine(localAppData, "AnthropicClaude");
            string programFiles = Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles);
            string programFilesWindowsApps = Path.Combine(programFiles, "WindowsApps");

            return ResolveExecutable(config, windowsAppsDir, legacyRoot, programFilesWindowsApps);
        }

        public static string ResolveExecutable(
            ClaudeFixConfig config,
            string windowsAppsDir,
            string legacyRoot,
            string programFilesWindowsApps)
        {
            // 1. Manual override in config.json
            if (config != null && !string.IsNullOrWhiteSpace(config.ClaudeExePath))
            {
                string overridePath = Environment.ExpandEnvironmentVariables(config.ClaudeExePath.Trim());
                if (File.Exists(overridePath))
                {
                    return overridePath;
                }
            }

            // 2. MSIX App Execution Alias (claude-desktop.exe preferred, Claude.exe fallback)
            if (!string.IsNullOrWhiteSpace(windowsAppsDir))
            {
                string[] aliasNames = new string[] { "claude-desktop.exe", "Claude.exe" };
                for (int i = 0; i < aliasNames.Length; i++)
                {
                    string candidate = Path.Combine(windowsAppsDir, aliasNames[i]);
                    if (File.Exists(candidate))
                    {
                        return candidate;
                    }
                }
            }

            // 3. Direct MSIX package scan (highest version)
            string msixDirect = FindHighestVersionMsixExe(programFilesWindowsApps);
            if (!string.IsNullOrEmpty(msixDirect))
            {
                return msixDirect;
            }

            // 4. Legacy / standalone installer (%LOCALAPPDATA%\AnthropicClaude\app-*\Claude.exe)
            string legacy = FindHighestVersionLegacyExe(legacyRoot);
            if (!string.IsNullOrEmpty(legacy))
            {
                return legacy;
            }

            return null;
        }

        private static string FindHighestVersionMsixExe(string programFilesWindowsApps)
        {
            if (string.IsNullOrWhiteSpace(programFilesWindowsApps) || !Directory.Exists(programFilesWindowsApps))
            {
                return null;
            }

            try
            {
                string[] dirs = Directory.GetDirectories(programFilesWindowsApps, "Claude_*");
                Version bestVersion = new Version(0, 0, 0, 0);
                string bestExe = null;

                for (int i = 0; i < dirs.Length; i++)
                {
                    string exePath = Path.Combine(dirs[i], "app\\Claude.exe");
                    if (!File.Exists(exePath))
                    {
                        continue;
                    }

                    string folderName = Path.GetFileName(dirs[i]);
                    Version parsed = ExtractVersionFromMsixFolder(folderName);
                    if (bestExe == null || parsed > bestVersion)
                    {
                        bestVersion = parsed;
                        bestExe = exePath;
                    }
                }
                return bestExe;
            }
            catch
            {
                // C:\Program Files\WindowsApps may deny directory listing on some machines.
                return null;
            }
        }

        private static string FindHighestVersionLegacyExe(string legacyRoot)
        {
            if (string.IsNullOrWhiteSpace(legacyRoot) || !Directory.Exists(legacyRoot))
            {
                return null;
            }

            try
            {
                string[] dirs = Directory.GetDirectories(legacyRoot, "app-*");
                Version bestVersion = new Version(0, 0, 0, 0);
                string bestExe = null;

                for (int i = 0; i < dirs.Length; i++)
                {
                    string exePath = Path.Combine(dirs[i], "Claude.exe");
                    if (!File.Exists(exePath))
                    {
                        continue;
                    }

                    string folderName = Path.GetFileName(dirs[i]);
                    string verPart = folderName.Length > 4 ? folderName.Substring(4) : string.Empty;
                    Version parsed = ParseVersionSafe(verPart);
                    if (bestExe == null || parsed > bestVersion)
                    {
                        bestVersion = parsed;
                        bestExe = exePath;
                    }
                }
                return bestExe;
            }
            catch
            {
                return null;
            }
        }

        private static Version ExtractVersionFromMsixFolder(string folderName)
        {
            if (string.IsNullOrEmpty(folderName))
            {
                return new Version(0, 0, 0, 0);
            }
            string[] parts = folderName.Split('_');
            if (parts.Length >= 2)
            {
                return ParseVersionSafe(parts[1]);
            }
            return new Version(0, 0, 0, 0);
        }

        private static Version ParseVersionSafe(string text)
        {
            if (string.IsNullOrWhiteSpace(text))
            {
                return new Version(0, 0, 0, 0);
            }
            Version v;
            if (Version.TryParse(text, out v))
            {
                return v;
            }
            return new Version(0, 0, 0, 0);
        }
    }
}
