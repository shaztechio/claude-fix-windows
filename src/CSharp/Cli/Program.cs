// Copyright (c) 2026 Shazron Abdullah (shaztechio)
// SPDX-License-Identifier: MIT

using System;
using System.Diagnostics;
using System.IO;
using System.Reflection;
using ClaudeFix.Shared;

namespace ClaudeFix.Cli
{
    internal static class Program
    {
        private static int Main(string[] args)
        {
            string exePath = Assembly.GetExecutingAssembly().Location;
            string entryScript = CliHelper.ResolveEntryScriptPath(exePath);

            if (string.IsNullOrEmpty(entryScript) || !File.Exists(entryScript))
            {
                Console.Error.WriteLine("claude-fix: could not locate claude-fix.ps1 next to '" + exePath + "'.");
                return 1;
            }

            string psExe = CliHelper.ResolvePowerShellExecutable();
            if (!File.Exists(psExe))
            {
                Console.Error.WriteLine("claude-fix: Windows PowerShell executable not found at '" + psExe + "'.");
                return 1;
            }

            string psArgs;
            try
            {
                psArgs = CliHelper.BuildPowerShellArguments(entryScript, args);
            }
            catch (Exception ex)
            {
                Console.Error.WriteLine("claude-fix: invalid arguments: " + ex.Message);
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
                psi.FileName = psExe;
                psi.Arguments = psArgs;
                psi.UseShellExecute = false;
                psi.CreateNoWindow = false;

                using (Process proc = Process.Start(psi))
                {
                    if (proc == null)
                    {
                        Console.Error.WriteLine("claude-fix: failed to start PowerShell host.");
                        return 1;
                    }

                    proc.WaitForExit();
                    return proc.ExitCode;
                }
            }
            catch (Exception ex)
            {
                Console.Error.WriteLine("claude-fix: failed to execute claude-fix.ps1: " + ex.Message);
                return 1;
            }
            finally
            {
                Console.CancelKeyPress -= cancelHandler;
            }
        }
    }
}
