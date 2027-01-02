// Copyright (c) 2026 Shazron Abdullah (shaztechio)
// SPDX-License-Identifier: MIT

using System;
using System.Diagnostics;
using System.IO;
using System.Net;
using System.Net.Sockets;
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
        public const int MaxExternalHttpsUrlLength = 4096;
        public const int MaxBridgeLineLength = 8192;
        public const string WslOpenUrlPrefix = "__CLAUDE_FIX_OPEN_URL__:";

        /// <summary>
        /// Reads a single line from a TextReader while bounding buffered characters to maxChars.
        /// If a line exceeds maxChars, remaining characters up to the next newline (or EOF) are
        /// drained without buffering and an empty string is returned so callers ignore overlong lines.
        /// Returns null on EOF.
        /// </summary>
        public static string ReadLineBounded(TextReader reader, int maxChars)
        {
            if (reader == null)
            {
                return null;
            }
            if (maxChars <= 0)
            {
                maxChars = MaxBridgeLineLength;
            }

            StringBuilder sb = new StringBuilder(Math.Min(maxChars, 256));
            bool sawAnyChar = false;
            bool overflowed = false;

            while (true)
            {
                int ch = reader.Read();
                if (ch < 0)
                {
                    if (!sawAnyChar)
                    {
                        return null;
                    }
                    return overflowed ? string.Empty : sb.ToString();
                }

                sawAnyChar = true;
                if (ch == '\n')
                {
                    if (overflowed)
                    {
                        return string.Empty;
                    }
                    if (sb.Length > 0 && sb[sb.Length - 1] == '\r')
                    {
                        sb.Length = sb.Length - 1;
                    }
                    return sb.ToString();
                }

                if (!overflowed)
                {
                    if (sb.Length < maxChars)
                    {
                        sb.Append((char)ch);
                    }
                    else
                    {
                        overflowed = true;
                        sb.Length = 0;
                    }
                }
            }
        }

        /// <summary>
        /// Strictly validates an external https:// URL sent from the WSL2 sandbox URL bridge.
        /// Only well-formed https:// URLs without whitespace, quotes, angle brackets, backticks,
        /// or control characters are permitted (never file://, http://, ms-*, or local paths).
        /// </summary>
        public static bool IsValidExternalHttpsUrl(string candidate)
        {
            if (string.IsNullOrEmpty(candidate) || candidate.Length > MaxExternalHttpsUrlLength)
            {
                return false;
            }

            if (!candidate.StartsWith("https://", StringComparison.OrdinalIgnoreCase))
            {
                return false;
            }

            for (int i = 0; i < candidate.Length; i++)
            {
                char c = candidate[i];
                if (c <= 0x1F || (c >= 0x7F && c <= 0x9F) ||
                    c == '"' || c == '\'' || c == '<' || c == '>' || c == '`' || c == '\\' ||
                    char.IsWhiteSpace(c))
                {
                    return false;
                }
            }

            Uri parsed;
            if (!Uri.TryCreate(candidate, UriKind.Absolute, out parsed))
            {
                return false;
            }

            if (!string.Equals(parsed.Scheme, "https", StringComparison.OrdinalIgnoreCase))
            {
                return false;
            }

            if (!string.IsNullOrEmpty(parsed.UserInfo))
            {
                return false;
            }

            if (string.IsNullOrWhiteSpace(parsed.Host) || parsed.HostNameType == UriHostNameType.Unknown)
            {
                return false;
            }

            if (parsed.IsLoopback)
            {
                return false;
            }

            string host = parsed.DnsSafeHost;
            if (string.IsNullOrWhiteSpace(host))
            {
                return false;
            }
            string normalizedHost = host.Trim().TrimEnd('.');
            if (string.IsNullOrWhiteSpace(normalizedHost) ||
                string.Equals(normalizedHost, "localhost", StringComparison.OrdinalIgnoreCase) ||
                normalizedHost.EndsWith(".localhost", StringComparison.OrdinalIgnoreCase) ||
                string.Equals(normalizedHost, "localhost.localdomain", StringComparison.OrdinalIgnoreCase) ||
                normalizedHost.EndsWith(".localhost.localdomain", StringComparison.OrdinalIgnoreCase) ||
                string.Equals(normalizedHost, "ip6-localhost", StringComparison.OrdinalIgnoreCase) ||
                string.Equals(normalizedHost, "ip6-loopback", StringComparison.OrdinalIgnoreCase) ||
                normalizedHost.EndsWith(".local", StringComparison.OrdinalIgnoreCase))
            {
                return false;
            }

            IPAddress ip;
            if (IPAddress.TryParse(normalizedHost, out ip) && IsNonPublicAddress(ip))
            {
                return false;
            }

            return true;
        }

        private static bool IsNonPublicIpv4Bytes(byte b0, byte b1)
        {
            // 0.0.0.0/8 (unspecified), 10.0.0.0/8 (RFC 1918), 127.0.0.0/8 (loopback)
            if (b0 == 0 || b0 == 10 || b0 == 127)
            {
                return true;
            }
            // 100.64.0.0/10 (CGNAT / RFC 6598)
            if (b0 == 100 && (b1 & 0xC0) == 64)
            {
                return true;
            }
            // 169.254.0.0/16 (link-local / cloud metadata)
            if (b0 == 169 && b1 == 254)
            {
                return true;
            }
            // 172.16.0.0/12 (RFC 1918, including WSL2 NAT host vEthernet adapter)
            if (b0 == 172 && b1 >= 16 && b1 <= 31)
            {
                return true;
            }
            // 192.168.0.0/16 (RFC 1918)
            if (b0 == 192 && b1 == 168)
            {
                return true;
            }
            // 224.0.0.0/4 (multicast) and 240.0.0.0/4 (reserved / broadcast)
            if (b0 >= 224)
            {
                return true;
            }
            return false;
        }

        private static bool IsNonPublicAddress(IPAddress ip)
        {
            if (ip == null)
            {
                return true;
            }
            if (IPAddress.IsLoopback(ip) || IPAddress.Any.Equals(ip) || IPAddress.IPv6Any.Equals(ip))
            {
                return true;
            }

            if (ip.AddressFamily == AddressFamily.InterNetwork)
            {
                byte[] b = ip.GetAddressBytes();
                if (b.Length == 4)
                {
                    return IsNonPublicIpv4Bytes(b[0], b[1]);
                }
                return true;
            }

            if (ip.AddressFamily == AddressFamily.InterNetworkV6)
            {
                if (ip.IsIPv6LinkLocal || ip.IsIPv6SiteLocal || ip.IsIPv6Multicast)
                {
                    return true;
                }
                byte[] b = ip.GetAddressBytes();
                if (b.Length == 16)
                {
                    // Unique Local Addresses (fc00::/7) and multicast (ff00::/8)
                    if ((b[0] & 0xFE) == 0xFC || b[0] == 0xFF)
                    {
                        return true;
                    }
                    bool firstTenZero = true;
                    for (int i = 0; i < 10; i++)
                    {
                        if (b[i] != 0)
                        {
                            firstTenZero = false;
                            break;
                        }
                    }
                    if (firstTenZero)
                    {
                        // IPv4-mapped (::ffff:0:0/96) and deprecated IPv4-compatible (::0:0/96)
                        bool isIpv4Mapped = (b[10] == 0xFF && b[11] == 0xFF);
                        bool isIpv4Compat = (b[10] == 0x00 && b[11] == 0x00);
                        if (isIpv4Mapped || isIpv4Compat)
                        {
                            return IsNonPublicIpv4Bytes(b[12], b[13]);
                        }
                    }
                }
            }

            return false;
        }

        /// <summary>
        /// Extracts and validates an external https:// URL from a bridge stdout line.
        /// Returns null if the line is not a bridge directive or fails validation.
        /// </summary>
        public static string TryExtractOpenUrlFromBridgeLine(string line)
        {
            if (string.IsNullOrEmpty(line))
            {
                return null;
            }

            string cleaned = line.Replace("\0", string.Empty).Replace("\uFEFF", string.Empty).Trim();
            if (!cleaned.StartsWith(WslOpenUrlPrefix, StringComparison.Ordinal))
            {
                return null;
            }

            string url = cleaned.Substring(WslOpenUrlPrefix.Length).Trim();
            return IsValidExternalHttpsUrl(url) ? url : null;
        }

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
            return BuildWslSandboxArguments(distroName, linuxUser, profileSlug, claudeUri, false);
        }

        /// <summary>
        /// Builds direct-argv wsl.exe --exec arguments for launching a WSL2-sandboxed profile,
        /// optionally enabling the one-way https:// host browser URL bridge (--url-bridge).
        /// </summary>
        public static string BuildWslSandboxArguments(string distroName, string linuxUser, string profileSlug, string claudeUri, bool enableUrlBridge)
        {
            return BuildWslSandboxArguments(distroName, linuxUser, profileSlug, claudeUri, enableUrlBridge, null);
        }

        /// <summary>
        /// Builds direct-argv wsl.exe --exec arguments for launching a WSL2-sandboxed profile,
        /// optionally enabling the one-way https:// host browser URL bridge (--url-bridge)
        /// and forwarding a paired Linux CLAUDE_CONFIG_DIR (--config-dir).
        /// </summary>
        public static string BuildWslSandboxArguments(string distroName, string linuxUser, string profileSlug, string claudeUri, bool enableUrlBridge, string wslClaudeConfigDir)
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

            string bridgeFlag = enableUrlBridge ? "--url-bridge " : string.Empty;
            string configDirFlag = string.Empty;
            if (!string.IsNullOrWhiteSpace(wslClaudeConfigDir))
            {
                string trimmedCfg = wslClaudeConfigDir.Trim();
                if (!WslCliHelper.IsValidWslLinuxPathUnderHome(trimmedCfg, effectiveUser, false))
                {
                    throw new ArgumentException("Invalid WSL CLAUDE_CONFIG_DIR path: " + trimmedCfg, "wslClaudeConfigDir");
                }
                configDirFlag = "--config-dir " + EscapeCommandLineArgument(trimmedCfg, true) + " ";
            }

            string baseArgs = "-d " + EscapeCommandLineArgument(effectiveDistro, false) +
                              " -u " + EscapeCommandLineArgument(effectiveUser, false) +
                              " --exec /usr/local/bin/claude-fix-launch " + bridgeFlag + configDirFlag + EscapeCommandLineArgument(profileSlug, false);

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
            return CreateWslStartInfo(wslExePath, config, profile, claudeUri, false);
        }

        /// <summary>
        /// Creates a ProcessStartInfo for launching a WSL2-sandboxed profile via wsl.exe --exec,
        /// optionally enabling stdout redirection for the one-way https:// URL opener bridge.
        /// </summary>
        public static ProcessStartInfo CreateWslStartInfo(string wslExePath, ClaudeFixConfig config, ProfileConfig profile, string claudeUri, bool enableUrlBridge)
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
            string wslCfgDir = profile.UsesWslCliShim ? profile.WslClaudeConfigDir : null;

            ProcessStartInfo psi = new ProcessStartInfo();
            psi.FileName = wslExePath;
            psi.Arguments = BuildWslSandboxArguments(distro, linuxUser, profile.Slug, claudeUri, enableUrlBridge, wslCfgDir);
            psi.UseShellExecute = false;
            psi.CreateNoWindow = true;
            psi.EnvironmentVariables["WSL_UTF8"] = "1";
            if (enableUrlBridge)
            {
                psi.RedirectStandardOutput = true;
                psi.StandardOutputEncoding = new UTF8Encoding(false);
            }
            return psi;
        }

        /// <summary>
        /// Ensures required profile directories exist and spawns Claude Desktop (native or WSL2 sandbox).
        /// </summary>
        public static Process LaunchProfile(ClaudeFixConfig config, string executablePath, ProfileConfig profile, string claudeUri)
        {
            return LaunchProfile(config, executablePath, profile, claudeUri, false);
        }

        /// <summary>
        /// Ensures required profile directories exist and spawns Claude Desktop (native or WSL2 sandbox),
        /// optionally attaching the one-way https:// host browser URL bridge for WSL2 profiles.
        /// </summary>
        public static Process LaunchProfile(ClaudeFixConfig config, string executablePath, ProfileConfig profile, string claudeUri, bool enableWslUrlBridge)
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
                ProcessStartInfo wslPsi = CreateWslStartInfo(wslExe, config, profile, claudeUri, enableWslUrlBridge);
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
