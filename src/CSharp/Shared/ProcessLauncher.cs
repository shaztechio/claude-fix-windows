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

        /// <summary>
        /// Strictly validates a claude:// deep-link URI (SEC-W1).
        /// Rejects control chars, whitespace, non-claude schemes, and malformed URIs.
        /// </summary>
        public static bool IsValidClaudeUri(string candidate)
        {
            if (string.IsNullOrEmpty(candidate))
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
                if (c <= 0x1F || c == 0x7F || char.IsWhiteSpace(c))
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
        /// Ensures required profile directories exist and spawns Claude Desktop.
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
