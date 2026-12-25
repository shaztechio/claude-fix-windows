// Copyright (c) 2026 Shazron Abdullah (shaztechio)
// SPDX-License-Identifier: MIT

using System;
using System.Collections.Generic;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using Microsoft.Win32.SafeHandles;

namespace ClaudeFix.Shared
{
    public static class CliHelper
    {
        private const uint FILE_SHARE_READ = 0x00000001;
        private const uint FILE_SHARE_WRITE = 0x00000002;
        private const uint FILE_SHARE_DELETE = 0x00000004;
        private const uint OPEN_EXISTING = 3;
        private const uint FILE_FLAG_NORMAL = 0x00000080;
        private const uint VOLUME_NAME_DOS = 0x0;

        [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
        private static extern SafeFileHandle CreateFile(
            string lpFileName,
            uint dwDesiredAccess,
            uint dwShareMode,
            IntPtr lpSecurityAttributes,
            uint dwCreationDisposition,
            uint dwFlagsAndAttributes,
            IntPtr hTemplateFile);

        [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
        private static extern uint GetFinalPathNameByHandle(
            SafeFileHandle hFile,
            StringBuilder lpszFilePath,
            uint cchFilePath,
            uint dwFlags);

        /// <summary>
        /// Resolves symlinks and NTFS reparse points (such as WinGet\Links\claude-fix.exe)
        /// to their final target path on disk. Falls back to Path.GetFullPath when unavailable.
        /// </summary>
        public static string ResolveRealFilePath(string path)
        {
            if (string.IsNullOrWhiteSpace(path))
            {
                return path;
            }

            string fullPath;
            try
            {
                fullPath = Path.GetFullPath(path);
            }
            catch
            {
                return path;
            }

            try
            {
                using (SafeFileHandle handle = CreateFile(
                    fullPath,
                    0,
                    FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
                    IntPtr.Zero,
                    OPEN_EXISTING,
                    FILE_FLAG_NORMAL,
                    IntPtr.Zero))
                {
                    if (handle == null || handle.IsInvalid)
                    {
                        return fullPath;
                    }

                    StringBuilder sb = new StringBuilder(512);
                    uint len = GetFinalPathNameByHandle(handle, sb, (uint)sb.Capacity, VOLUME_NAME_DOS);
                    if (len > (uint)sb.Capacity)
                    {
                        sb = new StringBuilder((int)len + 2);
                        len = GetFinalPathNameByHandle(handle, sb, (uint)sb.Capacity, VOLUME_NAME_DOS);
                    }

                    if (len == 0 || len >= (uint)sb.Capacity)
                    {
                        return fullPath;
                    }

                    return StripExtendedPathPrefix(sb.ToString());
                }
            }
            catch
            {
                return fullPath;
            }
        }

        public static string StripExtendedPathPrefix(string path)
        {
            if (string.IsNullOrEmpty(path))
            {
                return path;
            }

            if (path.StartsWith(@"\\?\UNC\", StringComparison.OrdinalIgnoreCase))
            {
                return @"\\" + path.Substring(8);
            }

            if (path.StartsWith(@"\\?\", StringComparison.Ordinal))
            {
                return path.Substring(4);
            }

            return path;
        }

        /// <summary>
        /// Resolves the sibling claude-fix.ps1 entrypoint for claude-fix.exe, supporting:
        /// 1. WinGet symlinked package directories (via ResolveRealFilePath)
        /// 2. Direct extracted release ZIP / repository root
        /// 3. %USERPROFILE%\.claude-fix\bin\claude-fix.exe -> ..\app\claude-fix.ps1
        /// </summary>
        public static string ResolveEntryScriptPath(string exePath)
        {
            if (string.IsNullOrWhiteSpace(exePath))
            {
                return null;
            }

            List<string> candidates = new List<string>();
            string realExe = ResolveRealFilePath(exePath);
            AddCandidateScripts(candidates, realExe);

            string fullExe = null;
            try
            {
                fullExe = Path.GetFullPath(exePath);
            }
            catch
            {
            }

            if (!string.IsNullOrEmpty(fullExe) &&
                !string.Equals(fullExe, realExe, StringComparison.OrdinalIgnoreCase))
            {
                AddCandidateScripts(candidates, fullExe);
            }

            for (int i = 0; i < candidates.Count; i++)
            {
                if (File.Exists(candidates[i]))
                {
                    return candidates[i];
                }
            }

            return null;
        }

        private static void AddCandidateScripts(List<string> candidates, string exePath)
        {
            if (string.IsNullOrWhiteSpace(exePath))
            {
                return;
            }

            string dir = Path.GetDirectoryName(exePath);
            if (string.IsNullOrWhiteSpace(dir))
            {
                return;
            }

            AddUnique(candidates, Path.Combine(dir, "claude-fix.ps1"));
            AddUnique(candidates, Path.Combine(Path.Combine(dir, "app"), "claude-fix.ps1"));

            string parent = Path.GetDirectoryName(dir);
            if (!string.IsNullOrWhiteSpace(parent))
            {
                AddUnique(candidates, Path.Combine(Path.Combine(parent, "app"), "claude-fix.ps1"));
            }
        }

        private static void AddUnique(List<string> list, string value)
        {
            for (int i = 0; i < list.Count; i++)
            {
                if (string.Equals(list[i], value, StringComparison.OrdinalIgnoreCase))
                {
                    return;
                }
            }
            list.Add(value);
        }

        /// <summary>
        /// Builds safely escaped PowerShell arguments to invoke claude-fix.ps1 with verbatim user arguments.
        /// </summary>
        public static string BuildPowerShellArguments(string entryScriptPath, string[] args)
        {
            if (string.IsNullOrWhiteSpace(entryScriptPath))
            {
                throw new ArgumentException("entryScriptPath must not be empty.", "entryScriptPath");
            }

            StringBuilder sb = new StringBuilder();
            sb.Append("-NoProfile -ExecutionPolicy Bypass -File ");
            sb.Append(ProcessLauncher.EscapeCommandLineArgument(entryScriptPath, true));

            if (args != null)
            {
                for (int i = 0; i < args.Length; i++)
                {
                    sb.Append(' ');
                    sb.Append(ProcessLauncher.EscapeCommandLineArgument(args[i], false));
                }
            }

            return sb.ToString();
        }

        /// <summary>
        /// Returns the full path to the inbox Windows PowerShell 5.1 executable in System32.
        /// </summary>
        public static string ResolvePowerShellExecutable()
        {
            string sysDir = Environment.GetFolderPath(Environment.SpecialFolder.System);
            if (!string.IsNullOrWhiteSpace(sysDir))
            {
                string candidate = Path.Combine(sysDir, @"WindowsPowerShell\v1.0\powershell.exe");
                if (File.Exists(candidate))
                {
                    return candidate;
                }
            }

            string sysRoot = Environment.GetEnvironmentVariable("SystemRoot");
            if (!string.IsNullOrWhiteSpace(sysRoot))
            {
                return Path.Combine(sysRoot, @"System32\WindowsPowerShell\v1.0\powershell.exe");
            }

            return @"C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe";
        }
    }
}
