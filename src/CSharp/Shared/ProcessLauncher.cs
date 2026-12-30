// Copyright (c) 2026 Shazron Abdullah (shaztechio)
// SPDX-License-Identifier: MIT

using System;
using System.Diagnostics;
using System.IO;
using System.Text;

namespace ClaudeFix.Shared
{
    public static class ProcessLauncher
    {
        /// <summary>
        /// Escapes a single argument according to Win32 CommandLineToArgvW rules.
        /// Rejects NUL, CR, and LF control characters to prevent argument/command injection.
        /// </summary>
        public static string EscapeCommandLineArgument(string argument, bool alwaysQuote)
        {
            if (argument == null)
            {
                return "\"\"";
            }

            for (int i = 0; i < argument.Length; i++)
            {
                char c = argument[i];
                if (c == '\0' || c == '\r' || c == '\n')
                {
                    throw new ArgumentException("Command-line argument contains disallowed control characters (NUL, CR, or LF).", "argument");
                }
            }

            if (argument.Length == 0)
            {
                return "\"\"";
            }

            bool needsQuoting = alwaysQuote;
            if (!needsQuoting)
            {
                for (int i = 0; i < argument.Length; i++)
                {
                    char c = argument[i];
                    if (char.IsWhiteSpace(c) || c == '"')
                    {
                        needsQuoting = true;
                        break;
                    }
                }
            }

            if (!needsQuoting)
            {
                return argument;
            }

            StringBuilder sb = new StringBuilder(argument.Length + 8);
            sb.Append('"');
            int backslashes = 0;

            for (int i = 0; i < argument.Length; i++)
            {
                char c = argument[i];
                if (c == '\\')
                {
                    backslashes++;
                }
                else if (c == '"')
                {
                    sb.Append('\\', (backslashes * 2) + 1);
                    sb.Append('"');
                    backslashes = 0;
                }
                else
                {
                    if (backslashes > 0)
                    {
                        sb.Append('\\', backslashes);
                        backslashes = 0;
                    }
                    sb.Append(c);
                }
            }

            if (backslashes > 0)
            {
                sb.Append('\\', backslashes * 2);
            }

            sb.Append('"');
            return sb.ToString();
        }

        public const int MaxClaudeUriLength = 16384;

        /// <summary>
        /// Strictly validates a claude:// deep-link URI (SEC-W1, SEC-16).
        /// Rejects control chars (C0/DEL/C1), whitespace, double quotes, oversized strings,
        /// non-claude schemes, and malformed URIs.
        /// </summary>
        public static bool IsValidClaudeUri(string candidate)
        {
            if (string.IsNullOrEmpty(candidate) || candidate.Length > MaxClaudeUriLength)
            {
                return false;
            }

            if (!candidate.StartsWith("claude://", StringComparison.OrdinalIgnoreCase))
            {
                return false;
            }

            for (int i = 0; i < candidate.Length; i++)
            {
                char c = candidate[i];
                if (c <= 0x1F || (c >= 0x7F && c <= 0x9F) || c == '"' || char.IsWhiteSpace(c))
                {
                    return false;
                }
            }

            Uri parsed;
            if (!Uri.TryCreate(candidate, UriKind.Absolute, out parsed))
            {
                return false;
            }

            return string.Equals(parsed.Scheme, "claude", StringComparison.OrdinalIgnoreCase);
        }

        /// <summary>
        /// Builds the Chromium/Electron command-line arguments shared identically by
        /// per-profile launchers and claude-router.exe (Invariant #1 &amp; SEC-W1).
        /// </summary>
        public static string BuildClaudeArguments(string userDataDir, string claudeUri)
        {
            if (string.IsNullOrWhiteSpace(userDataDir))
            {
                throw new ArgumentException("userDataDir must not be empty.", "userDataDir");
            }

            string quotedDir = EscapeCommandLineArgument(userDataDir, true);
            string baseArgs = "--user-data-dir=" + quotedDir;

            if (string.IsNullOrEmpty(claudeUri))
            {
                return baseArgs;
            }

            if (!IsValidClaudeUri(claudeUri))
            {
                throw new ArgumentException("Invalid or unsafe claude:// URI.", "claudeUri");
            }

            string quotedUri = EscapeCommandLineArgument(claudeUri, true);
            return baseArgs + " -- " + quotedUri;
        }

        /// <summary>
        /// Creates a ProcessStartInfo with identical --user-data-dir, LOCALAPPDATA,
        /// and CLAUDE_CONFIG_DIR semantics for both Launcher and Router.
        /// </summary>
        public static ProcessStartInfo CreateStartInfo(string executablePath, ProfileConfig profile, string claudeUri)
        {
            if (string.IsNullOrWhiteSpace(executablePath))
            {
                throw new ArgumentException("executablePath must not be empty.", "executablePath");
            }
            if (profile == null)
            {
                throw new ArgumentNullException("profile");
            }
            if (string.IsNullOrWhiteSpace(profile.UserDataDir))
            {
                throw new ArgumentException("Profile userDataDir must not be empty.", "profile");
            }

            ProcessStartInfo psi = new ProcessStartInfo();
            psi.FileName = executablePath;
            psi.Arguments = BuildClaudeArguments(profile.UserDataDir, claudeUri);
            psi.UseShellExecute = false;

            if (!string.IsNullOrWhiteSpace(profile.ClaudeConfigDir))
            {
                psi.EnvironmentVariables["CLAUDE_CONFIG_DIR"] = profile.ClaudeConfigDir;
            }

            if (profile.IsolateLocalAppData && !string.IsNullOrWhiteSpace(profile.LocalAppDataDir))
            {
                psi.EnvironmentVariables["LOCALAPPDATA"] = profile.LocalAppDataDir;
            }

            return psi;
        }

        /// <summary>
        /// Resolves wsl.exe from %WINDIR%\System32\wsl.exe (preferred) to avoid PATH hijacking.
        /// </summary>
        public static string ResolveWslExecutable()
        {
            string winDir = Environment.GetFolderPath(Environment.SpecialFolder.Windows);
            if (!string.IsNullOrWhiteSpace(winDir))
            {
                string sys32Wsl = Path.Combine(winDir, "System32\\wsl.exe");
                if (File.Exists(sys32Wsl))
                {
                    return sys32Wsl;
                }
            }
            return null;
        }

        /// <summary>
        /// Builds direct-argv wsl.exe --exec arguments for launching a WSL2-sandboxed profile
        /// with zero shell interpolation (Invariant #1 &amp; SEC-W1).
        /// </summary>
        public static string BuildWslSandboxArguments(string distroName, string linuxUser, string profileSlug, string claudeUri)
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

            string baseArgs = "-d " + EscapeCommandLineArgument(effectiveDistro, false) +
                              " -u " + EscapeCommandLineArgument(effectiveUser, false) +
                              " --exec /usr/local/bin/claude-fix-launch " + EscapeCommandLineArgument(profileSlug, false);

            if (string.IsNullOrEmpty(claudeUri))
            {
                return baseArgs;
            }

            if (!IsValidClaudeUri(claudeUri))
            {
                throw new ArgumentException("Invalid or unsafe claude:// URI.", "claudeUri");
            }

            return baseArgs + " -- " + EscapeCommandLineArgument(claudeUri, true);
        }

        /// <summary>
        /// Creates a ProcessStartInfo for launching a WSL2-sandboxed profile via wsl.exe --exec.
        /// </summary>
        public static ProcessStartInfo CreateWslStartInfo(string wslExePath, ClaudeFixConfig config, ProfileConfig profile, string claudeUri)
        {
            if (string.IsNullOrWhiteSpace(wslExePath))
            {
                throw new ArgumentException("wslExePath must not be empty.", "wslExePath");
            }
            if (profile == null)
            {
                throw new ArgumentNullException("profile");
            }

            string distro = (config != null && config.Sandbox != null && !string.IsNullOrWhiteSpace(config.Sandbox.WslDistroName))
                ? config.Sandbox.WslDistroName
                : "claude-fix-sandbox";
            string linuxUser = (config != null && config.Sandbox != null && !string.IsNullOrWhiteSpace(config.Sandbox.WslUser))
                ? config.Sandbox.WslUser
                : "claude";

            ProcessStartInfo psi = new ProcessStartInfo();
            psi.FileName = wslExePath;
            psi.Arguments = BuildWslSandboxArguments(distro, linuxUser, profile.Slug, claudeUri);
            psi.UseShellExecute = false;
            psi.CreateNoWindow = true;
            psi.EnvironmentVariables["WSL_UTF8"] = "1";
            return psi;
        }

        /// <summary>
        /// Ensures required profile directories exist and spawns Claude Desktop (native or WSL2 sandbox).
        /// </summary>
        public static Process LaunchProfile(ClaudeFixConfig config, string executablePath, ProfileConfig profile, string claudeUri)
        {
            if (profile == null)
            {
                throw new ArgumentNullException("profile");
            }

            if (profile.IsWslSandbox)
            {
                string wslExe = ResolveWslExecutable();
                if (string.IsNullOrEmpty(wslExe))
                {
                    throw new InvalidOperationException("wsl.exe was not found in System32. Install WSL2 before launching a WSL2-sandboxed profile.");
                }
                ProcessStartInfo wslPsi = CreateWslStartInfo(wslExe, config, profile, claudeUri);
                return Process.Start(wslPsi);
            }

            return LaunchProfile(executablePath, profile, claudeUri);
        }

        /// <summary>
        /// Ensures required profile directories exist and spawns native Windows Claude Desktop.
        /// </summary>
        public static Process LaunchProfile(string executablePath, ProfileConfig profile, string claudeUri)
        {
            if (profile == null)
            {
                throw new ArgumentNullException("profile");
            }

            if (!Directory.Exists(profile.UserDataDir))
            {
                Directory.CreateDirectory(profile.UserDataDir);
            }

            if (profile.IsolateLocalAppData && !string.IsNullOrWhiteSpace(profile.LocalAppDataDir) && !Directory.Exists(profile.LocalAppDataDir))
            {
                Directory.CreateDirectory(profile.LocalAppDataDir);
            }

            ProcessStartInfo psi = CreateStartInfo(executablePath, profile, claudeUri);
            return Process.Start(psi);
        }
    }
}
