// Copyright (c) 2026 Shazron Abdullah (shaztechio)
// SPDX-License-Identifier: MIT

using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Threading;
using System.Windows.Forms;
using Microsoft.Win32;
using ClaudeFix.Shared;

namespace ClaudeFix.Launcher
{
    internal static class Program
    {
        private const string WslgCloseNoticeMutexName = @"Local\ClaudeFix.WslgCloseNotice";

        [DllImport("user32.dll")]
        private static extern bool SetProcessDPIAware();

        [STAThread]
        private static int Main(string[] args)
        {
            bool silentErrors = false;
            try
            {
                string installRoot = null;
                string profileSlug = null;
                string claudeUri = null;
                bool skipReassert = false;

                if (args != null)
                {
                    for (int i = 0; i < args.Length; i++)
                    {
                        string arg = args[i];
                        if (string.IsNullOrEmpty(arg))
                        {
                            continue;
                        }

                        if (string.Equals(arg, "--profile", StringComparison.OrdinalIgnoreCase) && i + 1 < args.Length)
                        {
                            profileSlug = args[++i];
                        }
                        else if (string.Equals(arg, "--install-root", StringComparison.OrdinalIgnoreCase) && i + 1 < args.Length)
                        {
                            installRoot = args[++i];
                        }
                        else if (string.Equals(arg, "--no-reassert", StringComparison.OrdinalIgnoreCase))
                        {
                            skipReassert = true;
                        }
                        else if (string.Equals(arg, "--silent", StringComparison.OrdinalIgnoreCase))
                        {
                            silentErrors = true;
                        }
                        else if (string.Equals(arg, "--", StringComparison.Ordinal) && i + 1 < args.Length)
                        {
                            string next = args[++i];
                            if (ProcessLauncher.IsValidClaudeUri(next))
                            {
                                claudeUri = next;
                            }
                        }
                        else if (ProcessLauncher.IsValidClaudeUri(arg))
                        {
                            claudeUri = arg;
                        }
                    }
                }

                string exeLocation = Assembly.GetExecutingAssembly().Location;
                if (string.IsNullOrWhiteSpace(installRoot))
                {
                    installRoot = ResolveInstallRootFromExecutable(exeLocation);
                }

                if (string.IsNullOrWhiteSpace(profileSlug))
                {
                    profileSlug = ExtractSlugFromExecutableName(exeLocation);
                }

                if (!JsonStore.IsValidSlug(profileSlug))
                {
                    ShowError(
                        "Could not determine a valid profile slug from launcher filename '" + Path.GetFileName(exeLocation) + "'.",
                        silentErrors);
                    return 2;
                }

                string configPath = Path.Combine(installRoot, "config.json");
                string statePath = Path.Combine(installRoot, "state.json");
                ClaudeFixConfig config = JsonStore.LoadConfig(configPath);
                ProfileConfig profile = JsonStore.FindProfile(config, profileSlug);

                if (profile == null)
                {
                    ShowError(
                        "Profile '" + profileSlug + "' was not found in '" + configPath + "'.",
                        silentErrors);
                    return 3;
                }

                string claudeExe = null;
                if (!profile.IsWslSandbox)
                {
                    claudeExe = ClaudePathResolver.ResolveExecutable(config);
                    if (string.IsNullOrEmpty(claudeExe))
                    {
                        ShowError(
                            "Could not locate Claude Desktop (checked config override, WindowsApps aliases, MSIX, and legacy paths). Run 'claude-fix doctor' for details.",
                            silentErrors);
                        return 4;
                    }
                }

                // Update state.json best-effort so OAuth router knows the most recently launched profile.
                ClaudeFixState currentState = null;
                try
                {
                    currentState = JsonStore.UpdateLastUsedProfile(statePath, profile.Slug);
                }
                catch
                {
                    // Never block launching Claude on a transient state.json lock.
                    try { currentState = JsonStore.LoadState(statePath); } catch { }
                }

                Stopwatch postLaunchWatch = Stopwatch.StartNew();
                bool useWslUrlBridge = profile.IsWslSandbox && string.IsNullOrEmpty(claudeUri);
                bool shouldShowWslgNotice = useWslUrlBridge &&
                    !silentErrors &&
                    (currentState == null || !currentState.DismissedWslgCloseNotice);

                // If this WSL2 profile already has a stamped WSLg window, focus it directly
                // instead of spawning a redundant wsl.exe / URL-bridge launcher process.
                if (useWslUrlBridge && TaskbarIdentity.FocusRunningProfile(profile, exeLocation))
                {
                    return 0;
                }

                HashSet<IntPtr> preLaunchRailWindows = profile.IsWslSandbox
                    ? TaskbarIdentity.SnapshotWslgRailWindows()
                    : null;

                Process proc = ProcessLauncher.LaunchProfile(config, claudeExe, profile, claudeUri, useWslUrlBridge);
                if (proc == null)
                {
                    ShowError(
                        profile.IsWslSandbox
                            ? "Failed to start WSL2-sandboxed Claude Desktop via wsl.exe."
                            : "Failed to start Claude Desktop at '" + claudeExe + "'.",
                        silentErrors);
                    return 5;
                }

                if (useWslUrlBridge)
                {
                    // Stamp and maintain per-profile AppUserModelID + RelaunchIconResource + WM_SETICON
                    // on the WSLg RAIL_WINDOW while keeping the one-way https:// URL bridge attached.
                    using (ManualResetEvent stopIdentityWatch = new ManualResetEvent(false))
                    {
                        Thread identityThread = new Thread(delegate()
                        {
                            try
                            {
                                TaskbarIdentity.MaintainWslgWindowIdentity(
                                    proc,
                                    preLaunchRailWindows,
                                    configPath,
                                    config,
                                    profile,
                                    exeLocation,
                                    stopIdentityWatch);
                            }
                            catch
                            {
                            }
                        });
                        identityThread.IsBackground = true;
                        identityThread.SetApartmentState(ApartmentState.STA);
                        identityThread.Start();

                        try
                        {
                            if (shouldShowWslgNotice)
                            {
                                // Run the URL bridge in a background thread so sign-in links work
                                // immediately while the informational WSLg notice dialog is open.
                                Thread bridgeThread = new Thread(delegate()
                                {
                                    RunWslHttpsUrlBridgeLoop(proc);
                                });
                                bridgeThread.IsBackground = false;
                                bridgeThread.Start();

                                ShowWslgLaunchNoticeIfNeeded(statePath, profile, exeLocation);
                                bridgeThread.Join();
                            }
                            else
                            {
                                // Stay attached quietly to wsl.exe stdout while Claude Desktop is open,
                                // opening strictly validated https:// URLs in the Windows default browser
                                // while keeping WSL2 interop=false completely locked.
                                RunWslHttpsUrlBridgeLoop(proc);
                            }
                        }
                        finally
                        {
                            stopIdentityWatch.Set();
                            try { identityThread.Join(1000); } catch { }
                        }
                    }
                    return 0;
                }

                if (profile.IsWslSandbox)
                {
                    TaskbarIdentity.WaitAndApplyToWslgWindow(proc, preLaunchRailWindows, config, profile, exeLocation, 20000, null);
                }
                else
                {
                    // Assign per-profile AppUserModelID + RelaunchIconResource so Windows Taskbar
                    // renders a separate taskbar button with this profile's custom icon.
                    TaskbarIdentity.WaitAndApplyToProcess(proc, profile, exeLocation, 15000);
                }

                if (!skipReassert)
                {
                    TryReassertProtocolFallbackIfNeeded(installRoot, postLaunchWatch.ElapsedMilliseconds);
                }

                return 0;
            }
            catch (Exception ex)
            {
                ShowError("Unexpected launcher error: " + ex.Message, silentErrors);
                return 1;
            }
        }

        private static string ResolveInstallRootFromExecutable(string exeLocation)
        {
            try
            {
                string exeDir = Path.GetDirectoryName(Path.GetFullPath(exeLocation));
                if (!string.IsNullOrEmpty(exeDir))
                {
                    string folderName = Path.GetFileName(exeDir);
                    if (string.Equals(folderName, "launchers", StringComparison.OrdinalIgnoreCase))
                    {
                        string parent = Path.GetDirectoryName(exeDir);
                        if (!string.IsNullOrEmpty(parent))
                        {
                            return parent;
                        }
                    }
                }
            }
            catch
            {
            }
            return JsonStore.GetDefaultInstallRoot();
        }

        private static string ExtractSlugFromExecutableName(string exeLocation)
        {
            string baseName = Path.GetFileNameWithoutExtension(exeLocation);
            if (string.IsNullOrEmpty(baseName))
            {
                return null;
            }
            if (baseName.StartsWith("claude-", StringComparison.OrdinalIgnoreCase) && baseName.Length > 7)
            {
                return baseName.Substring(7).ToLowerInvariant();
            }
            return baseName.ToLowerInvariant();
        }

        /// <summary>
        /// When claude-router.exe is installed AND no Windows UserChoice / UserChoiceLatest
        /// entry exists, wait briefly for Electron's startup app.setAsDefaultProtocolClient()
        /// and re-assert HKCU\Software\Classes\claude\shell\open\command if overwritten.
        /// </summary>
        private static void TryReassertProtocolFallbackIfNeeded(string installRoot, long alreadyElapsedMs)
        {
            try
            {
                string routerPath = Path.Combine(installRoot, "claude-router.exe");
                if (!File.Exists(routerPath))
                {
                    return;
                }

                // Only re-assert if ClaudeFix.Router ProgID is actively registered for this router binary and no UserChoice lock exists.
                if (!IsRouterProgIdRegistered(routerPath) || HasUserChoiceForClaude())
                {
                    return;
                }

                int remainingWait = (int)(4000 - alreadyElapsedMs);
                if (remainingWait > 0)
                {
                    Thread.Sleep(remainingWait);
                }

                if (HasUserChoiceForClaude())
                {
                    return;
                }

                string expectedCmd = "\"" + routerPath + "\" -- \"%1\"";
                using (RegistryKey cmdKey = Registry.CurrentUser.OpenSubKey("Software\\Classes\\claude\\shell\\open\\command", true))
                {
                    if (cmdKey == null)
                    {
                        return;
                    }
                    string current = cmdKey.GetValue(string.Empty) as string;
                    if (!string.Equals(current, expectedCmd, StringComparison.OrdinalIgnoreCase))
                    {
                        cmdKey.SetValue(string.Empty, expectedCmd, RegistryValueKind.String);
                    }
                }
            }
            catch
            {
                // Best-effort safeguard; never fail a profile launch.
            }
        }

        private static bool IsRouterProgIdRegistered(string expectedRouterPath)
        {
            using (RegistryKey key = Registry.CurrentUser.OpenSubKey("Software\\Classes\\ClaudeFix.Router\\shell\\open\\command", false))
            {
                if (key == null)
                {
                    return false;
                }
                string val = key.GetValue(string.Empty) as string;
                if (string.IsNullOrWhiteSpace(val))
                {
                    return false;
                }
                string trimmed = val.Trim();
                string argv0;
                if (trimmed.StartsWith("\"", StringComparison.Ordinal))
                {
                    int endQuote = trimmed.IndexOf('"', 1);
                    if (endQuote <= 1)
                    {
                        return false;
                    }
                    argv0 = trimmed.Substring(1, endQuote - 1);
                }
                else
                {
                    int spaceIdx = trimmed.IndexOf(' ');
                    argv0 = spaceIdx > 0 ? trimmed.Substring(0, spaceIdx) : trimmed;
                }
                string normActual = TaskbarIdentity.NormalizeUserDataDir(Environment.ExpandEnvironmentVariables(argv0));
                string normExpected = TaskbarIdentity.NormalizeUserDataDir(Environment.ExpandEnvironmentVariables(expectedRouterPath));
                return string.Equals(normActual, normExpected, StringComparison.OrdinalIgnoreCase);
            }
        }

        private static bool HasUserChoiceForClaude()
        {
            string[] paths = new string[]
            {
                "Software\\Microsoft\\Windows\\Shell\\Associations\\UrlAssociations\\claude\\UserChoice",
                "Software\\Microsoft\\Windows\\Shell\\Associations\\UrlAssociations\\claude\\UserChoiceLatest\\ProgId"
            };

            for (int i = 0; i < paths.Length; i++)
            {
                using (RegistryKey key = Registry.CurrentUser.OpenSubKey(paths[i], false))
                {
                    if (key != null)
                    {
                        string progId = key.GetValue("ProgId") as string;
                        if (!string.IsNullOrWhiteSpace(progId))
                        {
                            return true;
                        }
                    }
                }
            }
            return false;
        }

        /// <summary>
        /// Reads strictly validated https:// URL directives emitted by /usr/local/bin/claude-fix-launch
        /// and opens them in the Windows default browser (rate-limited to 1 open/sec).
        /// </summary>
        private static void RunWslHttpsUrlBridgeLoop(Process wslProcess)
        {
            const long MinIntervalMs = 1000;
            Stopwatch rateWatch = Stopwatch.StartNew();
            long lastOpenMs = -MinIntervalMs;

            try
            {
                string line;
                while ((line = ProcessLauncher.ReadLineBounded(wslProcess.StandardOutput, ProcessLauncher.MaxBridgeLineLength)) != null)
                {
                    string url = ProcessLauncher.TryExtractOpenUrlFromBridgeLine(line);
                    if (string.IsNullOrEmpty(url))
                    {
                        continue;
                    }

                    long nowMs = rateWatch.ElapsedMilliseconds;
                    if ((nowMs - lastOpenMs) < MinIntervalMs)
                    {
                        continue;
                    }
                    lastOpenMs = nowMs;

                    try
                    {
                        ProcessStartInfo openPsi = new ProcessStartInfo(url);
                        openPsi.UseShellExecute = true;
                        Process.Start(openPsi);
                    }
                    catch
                    {
                    }
                }
            }
            catch
            {
            }
            finally
            {
                try { wslProcess.Dispose(); } catch { }
            }
        }

        private static void ShowWslgLaunchNoticeIfNeeded(string statePath, ProfileConfig profile, string exeLocation)
        {
            Mutex noticeMutex = null;
            bool acquired = false;
            try
            {
                noticeMutex = new Mutex(false, WslgCloseNoticeMutexName);
                try
                {
                    acquired = noticeMutex.WaitOne(0);
                }
                catch (AbandonedMutexException)
                {
                    acquired = true;
                }

                if (!acquired)
                {
                    return;
                }

                try
                {
                    ClaudeFixState latest = JsonStore.LoadState(statePath);
                    if (latest != null && latest.DismissedWslgCloseNotice)
                    {
                        return;
                    }
                }
                catch
                {
                }

                try { SetProcessDPIAware(); } catch { }
                try
                {
                    Application.EnableVisualStyles();
                    Application.SetCompatibleTextRenderingDefault(false);
                }
                catch
                {
                }

                using (WslgLaunchNoticeForm form = new WslgLaunchNoticeForm(profile, exeLocation))
                {
                    form.ShowDialog();
                    if (form.DontShowAgainChecked)
                    {
                        try
                        {
                            JsonStore.SetWslgCloseNoticeDismissed(statePath, true);
                        }
                        catch
                        {
                        }
                    }
                }
            }
            catch
            {
            }
            finally
            {
                if (acquired && noticeMutex != null)
                {
                    try { noticeMutex.ReleaseMutex(); } catch { }
                }
                if (noticeMutex != null)
                {
                    try { noticeMutex.Close(); } catch { }
                }
            }
        }

        private static void ShowError(string message, bool silent)
        {
            if (silent)
            {
                return;
            }
            try
            {
                MessageBox.Show(message, "claude-fix-windows", MessageBoxButtons.OK, MessageBoxIcon.Error);
            }
            catch
            {
            }
        }
    }

    internal sealed class WslgLaunchNoticeForm : Form
    {
        private readonly CheckBox _dontShowCheckBox;
        private readonly List<Font> _ownedFonts = new List<Font>();
        private Icon _ownedIcon;
        private Bitmap _ownedHeaderBitmap;

        public bool DontShowAgainChecked
        {
            get { return _dontShowCheckBox != null && _dontShowCheckBox.Checked; }
        }

        public WslgLaunchNoticeForm(ProfileConfig profile, string exeLocation)
        {
            string displayName = (profile != null && !string.IsNullOrWhiteSpace(profile.Name))
                ? profile.Name.Trim()
                : ((profile != null && !string.IsNullOrWhiteSpace(profile.Slug)) ? profile.Slug.Trim() : "Profile");

            float scale = 1.0f;
            try
            {
                using (Graphics g = CreateGraphics())
                {
                    if (g != null && g.DpiX > 96.0f)
                    {
                        scale = g.DpiX / 96.0f;
                    }
                }
            }
            catch
            {
            }

            int pad = (int)Math.Round(18 * scale);
            int contentWidth = (int)Math.Round(470 * scale);
            int iconPx = (int)Math.Round(32 * scale);

            Font baseFont = TrackFont(new Font("Segoe UI", 9.25f, FontStyle.Regular, GraphicsUnit.Point));
            Font headingFont = TrackFont(new Font("Segoe UI", 11.25f, FontStyle.Bold, GraphicsUnit.Point));
            Font sectionFont = TrackFont(new Font("Segoe UI", 9.5f, FontStyle.Bold, GraphicsUnit.Point));
            Font hintFont = TrackFont(new Font("Segoe UI", 8.25f, FontStyle.Regular, GraphicsUnit.Point));

            Text = "WSLg Sandbox Notice — Claude (" + displayName + ")";
            FormBorderStyle = FormBorderStyle.FixedDialog;
            MaximizeBox = false;
            MinimizeBox = false;
            ShowInTaskbar = true;
            StartPosition = FormStartPosition.CenterScreen;
            TopMost = true;
            AutoScaleMode = AutoScaleMode.Dpi;
            AutoSize = true;
            AutoSizeMode = AutoSizeMode.GrowAndShrink;
            Font = baseFont;
            BackColor = Color.FromArgb(250, 250, 250);
            Padding = new Padding(pad);

            TryLoadIcons(profile, exeLocation, iconPx);

            TableLayoutPanel root = new TableLayoutPanel();
            root.ColumnCount = 1;
            root.AutoSize = true;
            root.AutoSizeMode = AutoSizeMode.GrowAndShrink;
            root.Dock = DockStyle.Fill;
            root.Margin = new Padding(0);
            root.Padding = new Padding(0);

            // Header row (icon + title)
            TableLayoutPanel headerPanel = new TableLayoutPanel();
            headerPanel.ColumnCount = _ownedHeaderBitmap != null ? 2 : 1;
            headerPanel.AutoSize = true;
            headerPanel.AutoSizeMode = AutoSizeMode.GrowAndShrink;
            headerPanel.Margin = new Padding(0, 0, 0, (int)Math.Round(12 * scale));

            if (_ownedHeaderBitmap != null)
            {
                PictureBox pic = new PictureBox();
                pic.Image = _ownedHeaderBitmap;
                pic.SizeMode = PictureBoxSizeMode.StretchImage;
                pic.Size = new Size(iconPx, iconPx);
                pic.Margin = new Padding(0, 0, (int)Math.Round(10 * scale), 0);
                headerPanel.Controls.Add(pic, 0, 0);
            }

            Label headingLabel = new Label();
            headingLabel.Text = "Launching Claude (" + displayName + ") in WSL2 Sandbox";
            headingLabel.Font = headingFont;
            headingLabel.ForeColor = Color.FromArgb(24, 24, 27);
            headingLabel.AutoSize = true;
            headingLabel.MaximumSize = new Size(_ownedHeaderBitmap != null ? (contentWidth - iconPx - (int)Math.Round(10 * scale)) : contentWidth, 0);
            headingLabel.Anchor = AnchorStyles.Left;
            headingLabel.Margin = new Padding(0);
            headerPanel.Controls.Add(headingLabel, _ownedHeaderBitmap != null ? 1 : 0, 0);
            root.Controls.Add(headerPanel);

            // Section 1: Why WSLg ("The Glass Room")
            root.Controls.Add(CreateSectionTitle("Why this profile runs in WSLg (\"The Glass Room\")", sectionFont, contentWidth, scale, 0));
            root.Controls.Add(CreateBodyLabel(
                "This profile runs official Linux Claude Desktop inside an isolated WSL2 VM (automount=false, interop=false, NAT networking) so it cannot access your Windows drives, Registry, hardware IDs, or local ports.",
                baseFont,
                contentWidth,
                scale));

            // Section 2: Why there is no close button
            root.Controls.Add(CreateSectionTitle("Why there is no '×' Close button on the title bar", sectionFont, contentWidth, scale, 10));
            root.Controls.Add(CreateBodyLabel(
                "On native Windows, clicking '×' always hides Claude Desktop to the system tray so active agents, Cowork sessions, and background tasks keep running. Official Linux Claude Desktop inside WSLg has no close-to-tray mode—closing the window exits immediately and stops active agents without warning. To protect running agents from accidental clicks, only Minimize (—) and Maximize (□) are shown on the title bar.",
                baseFont,
                contentWidth,
                scale));

            // Section 3: How to minimize vs. close
            root.Controls.Add(CreateSectionTitle("How to minimize vs. close this window", sectionFont, contentWidth, scale, 10));
            root.Controls.Add(CreateBodyLabel(
                "\u2022 Keep agents running: Click Minimize (—), click its Windows Taskbar icon, or press Win + Down.\r\n" +
                "\u2022 Close / quit intentionally:\r\n" +
                "    1. Right-click its Windows Taskbar icon \u2192 Close window\r\n" +
                "    2. Press Ctrl + Q or Alt + F4 while the window is focused\r\n" +
                "    3. Right-click the window title bar \u2192 Close\r\n" +
                "    4. Choose \"Quit Profile\" in claude-fix launch or claude-fix tray",
                baseFont,
                contentWidth,
                scale));

            // Divider line
            Panel divider = new Panel();
            divider.Height = 1;
            divider.Width = contentWidth;
            divider.BackColor = Color.FromArgb(224, 226, 230);
            divider.Margin = new Padding(0, (int)Math.Round(14 * scale), 0, (int)Math.Round(12 * scale));
            root.Controls.Add(divider);

            // Footer row: checkbox + reset hint on left, Got it button on right
            TableLayoutPanel footer = new TableLayoutPanel();
            footer.ColumnCount = 2;
            footer.AutoSize = true;
            footer.AutoSizeMode = AutoSizeMode.GrowAndShrink;
            footer.Width = contentWidth;
            footer.MinimumSize = new Size(contentWidth, 0);
            footer.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100f));
            footer.ColumnStyles.Add(new ColumnStyle(SizeType.AutoSize));
            footer.Margin = new Padding(0);

            TableLayoutPanel leftFooter = new TableLayoutPanel();
            leftFooter.ColumnCount = 1;
            leftFooter.AutoSize = true;
            leftFooter.AutoSizeMode = AutoSizeMode.GrowAndShrink;
            leftFooter.Margin = new Padding(0);

            _dontShowCheckBox = new CheckBox();
            _dontShowCheckBox.Text = "Don't show this notice again";
            _dontShowCheckBox.AutoSize = true;
            _dontShowCheckBox.ForeColor = Color.FromArgb(30, 30, 32);
            _dontShowCheckBox.Margin = new Padding(0, 0, 0, (int)Math.Round(2 * scale));
            leftFooter.Controls.Add(_dontShowCheckBox);

            Label resetHint = new Label();
            resetHint.Text = "Re-enable anytime: claude-fix sandbox reset-notice";
            resetHint.Font = hintFont;
            resetHint.ForeColor = Color.FromArgb(110, 114, 119);
            resetHint.AutoSize = true;
            resetHint.Margin = new Padding((int)Math.Round(18 * scale), 0, 0, 0);
            leftFooter.Controls.Add(resetHint);

            Button gotItButton = new Button();
            gotItButton.Text = "Got it";
            gotItButton.AutoSize = true;
            gotItButton.MinimumSize = new Size((int)Math.Round(96 * scale), (int)Math.Round(32 * scale));
            gotItButton.FlatStyle = FlatStyle.System;
            gotItButton.DialogResult = DialogResult.OK;
            gotItButton.Anchor = AnchorStyles.Right | AnchorStyles.Bottom;
            gotItButton.Margin = new Padding((int)Math.Round(12 * scale), 0, 0, 0);

            footer.Controls.Add(leftFooter, 0, 0);
            footer.Controls.Add(gotItButton, 1, 0);
            root.Controls.Add(footer);

            AcceptButton = gotItButton;
            CancelButton = gotItButton;
            Controls.Add(root);
        }

        private Font TrackFont(Font font)
        {
            if (font != null)
            {
                _ownedFonts.Add(font);
            }
            return font;
        }

        private static Label CreateSectionTitle(string text, Font font, int contentWidth, float scale, int topMarginUnscaled)
        {
            Label lbl = new Label();
            lbl.Text = text;
            lbl.Font = font;
            lbl.ForeColor = Color.FromArgb(30, 30, 32);
            lbl.AutoSize = true;
            lbl.MaximumSize = new Size(contentWidth, 0);
            lbl.Margin = new Padding(0, (int)Math.Round(topMarginUnscaled * scale), 0, (int)Math.Round(3 * scale));
            return lbl;
        }

        private static Label CreateBodyLabel(string text, Font font, int contentWidth, float scale)
        {
            Label lbl = new Label();
            lbl.Text = text;
            lbl.Font = font;
            lbl.ForeColor = Color.FromArgb(65, 69, 75);
            lbl.AutoSize = true;
            lbl.MaximumSize = new Size(contentWidth, 0);
            lbl.Margin = new Padding(0, 0, 0, (int)Math.Round(2 * scale));
            return lbl;
        }

        private void TryLoadIcons(ProfileConfig profile, string exeLocation, int iconPx)
        {
            try
            {
                if (profile != null && TaskbarIdentity.IsSafeLocalIconPath(profile.IconPath))
                {
                    using (Icon loaded = new Icon(Path.GetFullPath(profile.IconPath), iconPx, iconPx))
                    {
                        _ownedIcon = (Icon)loaded.Clone();
                        _ownedHeaderBitmap = loaded.ToBitmap();
                        Icon = _ownedIcon;
                        return;
                    }
                }
            }
            catch
            {
            }

            try
            {
                if (!string.IsNullOrWhiteSpace(exeLocation) && File.Exists(exeLocation))
                {
                    Icon assoc = Icon.ExtractAssociatedIcon(exeLocation);
                    if (assoc != null)
                    {
                        _ownedIcon = assoc;
                        _ownedHeaderBitmap = assoc.ToBitmap();
                        Icon = _ownedIcon;
                    }
                }
            }
            catch
            {
            }
        }

        protected override void Dispose(bool disposing)
        {
            if (disposing)
            {
                if (_ownedHeaderBitmap != null)
                {
                    try { _ownedHeaderBitmap.Dispose(); } catch { }
                    _ownedHeaderBitmap = null;
                }
                if (_ownedIcon != null)
                {
                    try { _ownedIcon.Dispose(); } catch { }
                    _ownedIcon = null;
                }
                for (int i = 0; i < _ownedFonts.Count; i++)
                {
                    try { _ownedFonts[i].Dispose(); } catch { }
                }
                _ownedFonts.Clear();
            }
            base.Dispose(disposing);
        }
    }
}
