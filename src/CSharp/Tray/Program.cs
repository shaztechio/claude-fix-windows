// Copyright (c) 2026 Shazron Abdullah (shaztechio)
// SPDX-License-Identifier: MIT

using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Runtime.Serialization;
using System.Runtime.Serialization.Json;
using System.Security.Cryptography;
using System.Text;
using System.Threading;
using System.Windows.Forms;
using Microsoft.Win32;
using ClaudeFix.Shared;

namespace ClaudeFix.Tray
{
    [DataContract]
    internal sealed class TraySettings
    {
        [DataMember(Name = "keepClosedInTaskbar", EmitDefaultValue = true)]
        public bool KeepClosedInTaskbar { get; set; }

        public TraySettings()
        {
            KeepClosedInTaskbar = true;
        }
    }

    internal static class NativeTrayHelpers
    {
        [DllImport("user32.dll")]
        public static extern bool SetProcessDPIAware();

        [DllImport("user32.dll")]
        public static extern bool SetForegroundWindow(IntPtr hWnd);
    }

    internal sealed class TrayApplicationContext : ApplicationContext
    {
        private readonly string _installRoot;
        private readonly string _configPath;
        private readonly string _statePath;
        private readonly string _settingsPath;
        private readonly EventWaitHandle _stopEvent;
        private readonly NotifyIcon _notifyIcon;
        private readonly ContextMenuStrip _menu;
        private readonly Form _hostForm;
        private readonly System.Windows.Forms.Timer _pollTimer;
        private readonly List<Image> _menuImages = new List<Image>();
        private readonly Dictionary<string, int> _knownBrowserPids = new Dictionary<string, int>(StringComparer.OrdinalIgnoreCase);
        private Font _boldMenuFont;

        private bool _keepClosedInTaskbar;
        private int _pollTickCount;
        private bool _disposed;
        private volatile bool _stopWatcherExit;
        private Thread _stopWatcherThread;

        public TrayApplicationContext(string installRoot, EventWaitHandle stopEvent, bool? keepInTaskbarOverride)
        {
            _installRoot = Path.GetFullPath(installRoot);
            _configPath = Path.Combine(_installRoot, "config.json");
            _statePath = Path.Combine(_installRoot, "state.json");
            _settingsPath = Path.Combine(_installRoot, "tray-settings.json");
            _stopEvent = stopEvent;

            TraySettings settings = LoadSettings();
            if (keepInTaskbarOverride.HasValue)
            {
                settings.KeepClosedInTaskbar = keepInTaskbarOverride.Value;
                SaveSettings(settings);
            }
            _keepClosedInTaskbar = settings.KeepClosedInTaskbar;

            _hostForm = new Form();
            _hostForm.ShowInTaskbar = false;
            _hostForm.FormBorderStyle = FormBorderStyle.FixedToolWindow;
            _hostForm.StartPosition = FormStartPosition.Manual;
            _hostForm.Location = new Point(-32000, -32000);
            _hostForm.Size = new Size(1, 1);
            // Force handle creation so BeginInvoke and SetForegroundWindow always have a valid HWND.
            IntPtr unusedHandle = _hostForm.Handle;
            if (unusedHandle == IntPtr.Zero)
            {
                throw new InvalidOperationException("Failed to create tray host window.");
            }

            _menu = new ContextMenuStrip();
            _menu.ShowImageMargin = true;
            _menu.Opening += OnMenuOpening;
            _boldMenuFont = new Font(_menu.Font, FontStyle.Bold);

            _notifyIcon = new NotifyIcon();
            _notifyIcon.Text = "claude-fix Profiles";
            _notifyIcon.Icon = LoadTrayAppIcon();
            _notifyIcon.ContextMenuStrip = _menu;
            _notifyIcon.MouseUp += OnNotifyIconMouseUp;
            _notifyIcon.Visible = true;

            SystemEvents.UserPreferenceChanged += OnUserPreferenceChanged;

            _pollTimer = new System.Windows.Forms.Timer();
            _pollTimer.Interval = 2500;
            _pollTimer.Tick += OnPollTimerTick;
            _pollTimer.Start();

            // Perform an initial sweep right away on startup.
            SweepRunningProfiles(true);

            _stopWatcherThread = new Thread(WatchStopEventLoop);
            _stopWatcherThread.IsBackground = true;
            _stopWatcherThread.Start();
        }

        private Icon LoadTrayAppIcon()
        {
            try
            {
                string trayIcoPath = Path.Combine(_installRoot, "claude-tray.ico");
                if (File.Exists(trayIcoPath))
                {
                    using (Icon loaded = new Icon(trayIcoPath, 32, 32))
                    {
                        return (Icon)loaded.Clone();
                    }
                }
            }
            catch
            {
            }

            try
            {
                string exePath = Assembly.GetExecutingAssembly().Location;
                if (!string.IsNullOrEmpty(exePath) && File.Exists(exePath))
                {
                    Icon assoc = Icon.ExtractAssociatedIcon(exePath);
                    if (assoc != null)
                    {
                        return assoc;
                    }
                }
            }
            catch
            {
            }

            return (Icon)SystemIcons.Application.Clone();
        }

        private TraySettings LoadSettings()
        {
            try
            {
                if (File.Exists(_settingsPath))
                {
                    byte[] bytes = File.ReadAllBytes(_settingsPath);
                    using (MemoryStream ms = new MemoryStream(bytes))
                    {
                        DataContractJsonSerializer serializer = new DataContractJsonSerializer(typeof(TraySettings));
                        TraySettings parsed = serializer.ReadObject(ms) as TraySettings;
                        if (parsed != null)
                        {
                            return parsed;
                        }
                    }
                }
            }
            catch
            {
            }
            return new TraySettings();
        }

        private void SaveSettings(TraySettings settings)
        {
            string tempPath = null;
            try
            {
                string dir = Path.GetDirectoryName(_settingsPath);
                if (!string.IsNullOrEmpty(dir) && !Directory.Exists(dir))
                {
                    Directory.CreateDirectory(dir);
                }

                tempPath = _settingsPath + "." + Guid.NewGuid().ToString("N") + ".tmp";
                using (MemoryStream ms = new MemoryStream())
                {
                    DataContractJsonSerializer serializer = new DataContractJsonSerializer(typeof(TraySettings));
                    serializer.WriteObject(ms, settings);
                    File.WriteAllBytes(tempPath, ms.ToArray());
                }

                if (File.Exists(_settingsPath))
                {
                    File.Replace(tempPath, _settingsPath, null);
                }
                else
                {
                    File.Move(tempPath, _settingsPath);
                }
            }
            catch
            {
            }
            finally
            {
                if (!string.IsNullOrEmpty(tempPath) && File.Exists(tempPath))
                {
                    try { File.Delete(tempPath); } catch { }
                }
            }
        }

        private void WatchStopEventLoop()
        {
            while (!_stopWatcherExit)
            {
                try
                {
                    if (_stopEvent.WaitOne(500))
                    {
                        if (!_disposed && _hostForm.IsHandleCreated)
                        {
                            _hostForm.BeginInvoke(new MethodInvoker(ExitGracefully));
                        }
                        return;
                    }
                }
                catch
                {
                    return;
                }
            }
        }

        private void OnNotifyIconMouseUp(object sender, MouseEventArgs e)
        {
            if (e.Button == MouseButtons.Left)
            {
                try
                {
                    NativeTrayHelpers.SetForegroundWindow(_hostForm.Handle);
                    _menu.Show(Cursor.Position);
                }
                catch
                {
                }
            }
        }

        private void OnUserPreferenceChanged(object sender, UserPreferenceChangedEventArgs e)
        {
            if (_disposed)
            {
                return;
            }
            if (e.Category == UserPreferenceCategory.General ||
                e.Category == UserPreferenceCategory.Color ||
                e.Category == UserPreferenceCategory.VisualStyle)
            {
                try
                {
                    if (_hostForm.IsHandleCreated)
                    {
                        _hostForm.BeginInvoke(new MethodInvoker(delegate { SweepRunningProfiles(true); }));
                    }
                }
                catch
                {
                }
            }
        }

        private void OnPollTimerTick(object sender, EventArgs e)
        {
            if (_disposed)
            {
                return;
            }
            _pollTickCount++;
            // Force a gentle full refresh every ~15s (6 ticks * 2.5s) in addition to immediate new-PID detection.
            bool forceRefresh = (_pollTickCount % 6) == 0;
            SweepRunningProfiles(forceRefresh);
        }

        private void SweepRunningProfiles(bool forceRefresh)
        {
            try
            {
                ClaudeFixConfig config = JsonStore.LoadConfig(_configPath);
                if (config == null || config.Profiles == null)
                {
                    return;
                }

                for (int i = 0; i < config.Profiles.Count; i++)
                {
                    ProfileConfig profile = config.Profiles[i];
                    if (profile == null || string.IsNullOrWhiteSpace(profile.Slug))
                    {
                        continue;
                    }

                    if (profile.IsWslSandbox)
                    {
                        if (forceRefresh)
                        {
                            TaskbarIdentity.ApplyAllToRunningProfile(profile, profile.LauncherExePath);
                        }
                        continue;
                    }

                    int pid = TaskbarIdentity.FindBrowserPidForUserDataDir(profile.UserDataDir);
                    int prevPid;
                    bool hadPrev = _knownBrowserPids.TryGetValue(profile.Slug, out prevPid);

                    if (pid > 0)
                    {
                        _knownBrowserPids[profile.Slug] = pid;
                        if (!hadPrev || prevPid != pid || forceRefresh)
                        {
                            TaskbarIdentity.ApplyAllToRunningProfile(profile, profile.LauncherExePath);
                        }
                        if (_keepClosedInTaskbar)
                        {
                            TaskbarIdentity.EnsureClosedWindowInTaskbar(profile, profile.LauncherExePath);
                        }
                    }
                    else if (hadPrev)
                    {
                        _knownBrowserPids.Remove(profile.Slug);
                    }
                }
            }
            catch
            {
            }
        }

        private void OnMenuOpening(object sender, System.ComponentModel.CancelEventArgs e)
        {
            RebuildMenu();
        }

        private void DisposeMenuImages()
        {
            for (int i = 0; i < _menuImages.Count; i++)
            {
                try { _menuImages[i].Dispose(); } catch { }
            }
            _menuImages.Clear();
        }

        private Image LoadMenuIcon(ProfileConfig profile)
        {
            if (profile == null || string.IsNullOrWhiteSpace(profile.IconPath) || !File.Exists(profile.IconPath))
            {
                return null;
            }

            try
            {
                using (Icon ico = new Icon(profile.IconPath, 16, 16))
                {
                    Bitmap bmp = ico.ToBitmap();
                    _menuImages.Add(bmp);
                    return bmp;
                }
            }
            catch
            {
                return null;
            }
        }

        private void RebuildMenu()
        {
            _menu.SuspendLayout();
            try
            {
                _menu.Items.Clear();
                DisposeMenuImages();

                ToolStripMenuItem header = new ToolStripMenuItem("claude-fix Profiles");
                header.Enabled = false;
                header.Font = _boldMenuFont;
                _menu.Items.Add(header);
                _menu.Items.Add(new ToolStripSeparator());

                ClaudeFixConfig config = JsonStore.LoadConfig(_configPath);
                List<ProfileRunningStatus> statuses = ProfileDetector.GetProfileStatuses(config);

                if (statuses.Count == 0)
                {
                    ToolStripMenuItem emptyItem = new ToolStripMenuItem("(No profiles configured)");
                    emptyItem.Enabled = false;
                    _menu.Items.Add(emptyItem);
                }
                else
                {
                    for (int i = 0; i < statuses.Count; i++)
                    {
                        ProfileRunningStatus status = statuses[i];
                        ProfileConfig prof = status.Profile;
                        if (prof == null)
                        {
                            continue;
                        }

                        int browserPid = prof.IsWslSandbox ? 0 : TaskbarIdentity.FindBrowserPidForUserDataDir(prof.UserDataDir);
                        bool hasWslWindow = prof.IsWslSandbox && (TaskbarIdentity.FindWslgWindowsForProfile(prof).Count > 0);
                        bool isRunning = status.IsRunning || browserPid > 0 || hasWslWindow;
                        string displayName = string.IsNullOrWhiteSpace(prof.Name) ? prof.Slug : prof.Name.Trim();
                        string sandboxTag = prof.IsWslSandbox ? " [WSL2]" : string.Empty;
                        string label = isRunning
                            ? (displayName + sandboxTag + "   \u25CF Running")
                            : (displayName + sandboxTag + "   (Stopped)");

                        ToolStripMenuItem profItem = new ToolStripMenuItem(label);
                        Image img = LoadMenuIcon(prof);
                        if (img != null)
                        {
                            profItem.Image = img;
                        }
                        if (isRunning)
                        {
                            profItem.Font = _boldMenuFont;
                        }

                        ProfileConfig capturedProf = prof;
                        bool capturedRunning = isRunning;

                        profItem.Click += delegate
                        {
                            OpenOrFocusProfileAsync(capturedProf, capturedRunning);
                        };

                        ToolStripMenuItem openSub = new ToolStripMenuItem(isRunning ? "Focus Window" : "Launch Profile");
                        openSub.Click += delegate
                        {
                            OpenOrFocusProfileAsync(capturedProf, capturedRunning);
                        };
                        profItem.DropDownItems.Add(openSub);

                        ToolStripMenuItem refreshSub = new ToolStripMenuItem("Refresh Icon && Tooltip");
                        refreshSub.Enabled = isRunning;
                        refreshSub.Click += delegate
                        {
                            TaskbarIdentity.ApplyAllToRunningProfile(capturedProf, capturedProf.LauncherExePath);
                        };
                        profItem.DropDownItems.Add(refreshSub);

                        ClaudeFixConfig capturedConfig = config;
                        ToolStripMenuItem quitSub = new ToolStripMenuItem("Quit Profile");
                        quitSub.Enabled = isRunning;
                        quitSub.Click += delegate
                        {
                            if (capturedProf.IsWslSandbox)
                            {
                                QuitWslProfileBestEffort(capturedConfig, capturedProf);
                            }
                            else
                            {
                                TaskbarIdentity.QuitRunningProfile(capturedProf);
                                _knownBrowserPids.Remove(capturedProf.Slug);
                            }
                        };
                        profItem.DropDownItems.Add(quitSub);

                        _menu.Items.Add(profItem);
                    }
                }

                _menu.Items.Add(new ToolStripSeparator());

                ToolStripMenuItem refreshAllItem = new ToolStripMenuItem("Refresh All Profile Icons");
                refreshAllItem.Click += delegate
                {
                    SweepRunningProfiles(true);
                };
                _menu.Items.Add(refreshAllItem);

                ToolStripMenuItem keepTaskbarItem = new ToolStripMenuItem("Keep closed profiles in taskbar");
                keepTaskbarItem.Checked = _keepClosedInTaskbar;
                keepTaskbarItem.CheckOnClick = true;
                keepTaskbarItem.Click += delegate
                {
                    _keepClosedInTaskbar = keepTaskbarItem.Checked;
                    SaveSettings(new TraySettings { KeepClosedInTaskbar = _keepClosedInTaskbar });
                    if (_keepClosedInTaskbar)
                    {
                        SweepRunningProfiles(true);
                    }
                };
                _menu.Items.Add(keepTaskbarItem);

                _menu.Items.Add(new ToolStripSeparator());

                ToolStripMenuItem exitItem = new ToolStripMenuItem("Exit claude-fix Tray");
                exitItem.Click += delegate
                {
                    ExitGracefully();
                };
                _menu.Items.Add(exitItem);
            }
            catch
            {
            }
            finally
            {
                _menu.ResumeLayout();
            }
        }

        private void OpenOrFocusProfileAsync(ProfileConfig profile, bool wasRunning)
        {
            ThreadPool.QueueUserWorkItem(delegate
            {
                try
                {
                    try
                    {
                        JsonStore.UpdateLastUsedProfile(_statePath, profile.Slug);
                    }
                    catch
                    {
                    }

                    if (wasRunning && TaskbarIdentity.FocusRunningProfile(profile, profile.LauncherExePath))
                    {
                        return;
                    }

                    if (IsSafeManagedLauncherPath(profile.LauncherExePath))
                    {
                        ProcessStartInfo psi = new ProcessStartInfo();
                        psi.FileName = Path.GetFullPath(profile.LauncherExePath);
                        psi.UseShellExecute = false;
                        Process.Start(psi);
                        return;
                    }

                    ClaudeFixConfig cfg = JsonStore.LoadConfig(_configPath);
                    if (profile.IsWslSandbox)
                    {
                        HashSet<IntPtr> preLaunchRailWindows = TaskbarIdentity.SnapshotWslgRailWindows();
                        Process wslProc = ProcessLauncher.LaunchProfile(cfg, null, profile, null);
                        if (wslProc != null)
                        {
                            TaskbarIdentity.WaitAndApplyToWslgWindow(wslProc, preLaunchRailWindows, cfg, profile, profile.LauncherExePath, 20000, null);
                        }
                        return;
                    }
                    string claudeExe = ClaudePathResolver.ResolveExecutable(cfg);
                    if (!string.IsNullOrEmpty(claudeExe))
                    {
                        Process proc = ProcessLauncher.LaunchProfile(cfg, claudeExe, profile, null);
                        if (proc != null)
                        {
                            TaskbarIdentity.WaitAndApplyToProcess(proc, profile, profile.LauncherExePath, 15000);
                        }
                    }
                }
                catch
                {
                }
            });
        }

        private static void QuitWslProfileBestEffort(ClaudeFixConfig config, ProfileConfig profile)
        {
            if (profile == null || !profile.IsWslSandbox || !JsonStore.IsValidSlug(profile.Slug))
            {
                return;
            }
            try
            {
                string wslExe = ProcessLauncher.ResolveWslExecutable();
                if (string.IsNullOrEmpty(wslExe))
                {
                    return;
                }
                string distro = (config != null && config.Sandbox != null && !string.IsNullOrWhiteSpace(config.Sandbox.WslDistroName))
                    ? config.Sandbox.WslDistroName.Trim()
                    : "claude-fix-sandbox";
                string linuxUser = (config != null && config.Sandbox != null && !string.IsNullOrWhiteSpace(config.Sandbox.WslUser))
                    ? config.Sandbox.WslUser.Trim()
                    : "claude";
                if (!JsonStore.IsValidSandboxDistroName(distro) || !JsonStore.IsValidLinuxUserName(linuxUser))
                {
                    return;
                }
                string pattern = "user-data-dir=/home/" + linuxUser + "/.claude-profiles/" + profile.Slug;
                ProcessStartInfo psi = new ProcessStartInfo();
                psi.FileName = wslExe;
                psi.Arguments = "-d " + ProcessLauncher.EscapeCommandLineArgument(distro, false) +
                                " -u " + ProcessLauncher.EscapeCommandLineArgument(linuxUser, false) +
                                " --exec pkill -f " + ProcessLauncher.EscapeCommandLineArgument(pattern, true);
                psi.UseShellExecute = false;
                psi.CreateNoWindow = true;
                psi.EnvironmentVariables["WSL_UTF8"] = "1";
                Process.Start(psi);
            }
            catch
            {
            }
        }

        private bool IsSafeManagedLauncherPath(string launcherPath)
        {
            if (string.IsNullOrWhiteSpace(launcherPath) || !File.Exists(launcherPath))
            {
                return false;
            }
            try
            {
                string normLaunchers = TaskbarIdentity.NormalizeUserDataDir(Path.Combine(_installRoot, "launchers"));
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

        private void ExitGracefully()
        {
            if (_disposed)
            {
                return;
            }
            _disposed = true;
            _stopWatcherExit = true;

            try { SystemEvents.UserPreferenceChanged -= OnUserPreferenceChanged; } catch { }
            try { _pollTimer.Stop(); _pollTimer.Dispose(); } catch { }
            try { _notifyIcon.Visible = false; _notifyIcon.Dispose(); } catch { }
            try { DisposeMenuImages(); _menu.Dispose(); } catch { }
            try { if (_boldMenuFont != null) { _boldMenuFont.Dispose(); _boldMenuFont = null; } } catch { }
            try { TaskbarIdentity.ClearCachedWindowIcons(); } catch { }
            try { _hostForm.Dispose(); } catch { }

            ExitThread();
        }

        protected override void Dispose(bool disposing)
        {
            if (disposing && !_disposed)
            {
                ExitGracefully();
            }
            base.Dispose(disposing);
        }
    }

    internal static class Program
    {
        [STAThread]
        private static int Main(string[] args)
        {
            try
            {
                NativeTrayHelpers.SetProcessDPIAware();
            }
            catch
            {
            }

            string installRoot = null;
            bool stopRequested = false;
            bool? keepInTaskbarOverride = null;

            if (args != null)
            {
                for (int i = 0; i < args.Length; i++)
                {
                    string arg = args[i];
                    if (string.IsNullOrEmpty(arg))
                    {
                        continue;
                    }
                    if (string.Equals(arg, "--install-root", StringComparison.OrdinalIgnoreCase) && i + 1 < args.Length)
                    {
                        installRoot = args[++i];
                    }
                    else if (string.Equals(arg, "--stop", StringComparison.OrdinalIgnoreCase))
                    {
                        stopRequested = true;
                    }
                    else if (string.Equals(arg, "--keep-in-taskbar", StringComparison.OrdinalIgnoreCase))
                    {
                        keepInTaskbarOverride = true;
                    }
                    else if (string.Equals(arg, "--no-keep-in-taskbar", StringComparison.OrdinalIgnoreCase))
                    {
                        keepInTaskbarOverride = false;
                    }
                }
            }

            if (string.IsNullOrWhiteSpace(installRoot))
            {
                installRoot = ResolveInstallRootFromExecutable(Assembly.GetExecutingAssembly().Location);
            }

            string normRoot = TaskbarIdentity.NormalizeUserDataDir(installRoot);
            string hash = ComputeShortHash(normRoot.ToLowerInvariant());
            string mutexName = @"Local\ClaudeFix.Tray." + hash;
            string stopEventName = @"Local\ClaudeFix.Tray.Stop." + hash;

            if (stopRequested)
            {
                try
                {
                    EventWaitHandle existingStop = EventWaitHandle.OpenExisting(stopEventName);
                    using (existingStop)
                    {
                        existingStop.Set();
                    }
                    return 0;
                }
                catch (WaitHandleCannotBeOpenedException)
                {
                    return 0;
                }
                catch
                {
                    return 1;
                }
            }

            bool createdNew;
            using (Mutex instanceMutex = new Mutex(true, mutexName, out createdNew))
            {
                if (!createdNew)
                {
                    // Already running for this install root.
                    return 0;
                }

                using (EventWaitHandle stopEvent = new EventWaitHandle(false, EventResetMode.ManualReset, stopEventName))
                {
                    stopEvent.Reset();
                    Application.EnableVisualStyles();
                    Application.SetCompatibleTextRenderingDefault(false);

                    using (TrayApplicationContext ctx = new TrayApplicationContext(normRoot, stopEvent, keepInTaskbarOverride))
                    {
                        Application.Run(ctx);
                    }
                }
            }

            return 0;
        }

        private static string ResolveInstallRootFromExecutable(string exeLocation)
        {
            try
            {
                if (!string.IsNullOrEmpty(exeLocation))
                {
                    string exeDir = Path.GetDirectoryName(Path.GetFullPath(exeLocation));
                    if (!string.IsNullOrEmpty(exeDir))
                    {
                        return exeDir;
                    }
                }
            }
            catch
            {
            }
            return JsonStore.GetDefaultInstallRoot();
        }

        private static string ComputeShortHash(string value)
        {
            using (SHA256 sha = SHA256.Create())
            {
                byte[] bytes = sha.ComputeHash(Encoding.UTF8.GetBytes(value ?? string.Empty));
                StringBuilder sb = new StringBuilder(16);
                for (int i = 0; i < 8 && i < bytes.Length; i++)
                {
                    sb.Append(bytes[i].ToString("x2"));
                }
                return sb.ToString();
            }
        }
    }
}
