// Copyright (c) 2026 Shazron Abdullah (shaztechio)
// SPDX-License-Identifier: MIT

using System;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Globalization;
using System.IO;
using System.Reflection;
using System.Windows.Forms;
using ClaudeFix.Shared;

namespace ClaudeFix.SharedUi
{
    internal sealed class PickerFormOptions
    {
        public string Title { get; set; }
        public string Heading { get; set; }
        public string Subtitle { get; set; }
        public bool SubtitleMonospace { get; set; }
        public bool IsLaunchMode { get; set; }
        public Func<IList<ProfileRunningStatus>> RefreshStatuses { get; set; }
        public Func<ProfileConfig, bool> OnQuitProfile { get; set; }
        public Func<ProfileConfig, string> ResolveCliShimPath { get; set; }
        public Func<ProfileConfig, string, bool> OnOpenCli { get; set; }
    }

    internal sealed class PickerForm : Form
    {
        private readonly PickerFormOptions _options;
        private readonly string _lastUsedSlug;
        private readonly Label _subtitleLabel;
        private readonly ListBox _listBox;
        private readonly Button _openButton;
        private readonly Button _cancelButton;
        private readonly Button _refreshButton;
        private readonly ContextMenuStrip _rowContextMenu;
        private readonly Dictionary<string, Bitmap> _iconCache = new Dictionary<string, Bitmap>(StringComparer.OrdinalIgnoreCase);

        private IList<ProfileRunningStatus> _statuses;
        private Icon _ownedWindowIcon;
        private Font _boldMenuFont;

        public ProfileConfig SelectedProfile { get; private set; }
        public ProfileRunningStatus SelectedStatus { get; private set; }

        public PickerForm(IList<ProfileRunningStatus> statuses, string lastUsedSlug, string safeUriSummary)
            : this(statuses, lastUsedSlug, CreateOAuthOptions(safeUriSummary))
        {
        }

        public PickerForm(IList<ProfileRunningStatus> statuses, string lastUsedSlug, PickerFormOptions options)
        {
            _statuses = statuses ?? new List<ProfileRunningStatus>();
            _lastUsedSlug = lastUsedSlug ?? string.Empty;
            _options = options ?? CreateOAuthOptions(null);

            Text = !string.IsNullOrWhiteSpace(_options.Title)
                ? _options.Title
                : (_options.IsLaunchMode ? PickerHelper.LaunchWindowTitle : PickerHelper.OAuthWindowTitle);
            FormBorderStyle = FormBorderStyle.FixedDialog;
            MaximizeBox = false;
            MinimizeBox = false;
            ShowInTaskbar = true;
            StartPosition = FormStartPosition.CenterScreen;
            TopMost = true;
            KeyPreview = true;
            AutoScaleMode = AutoScaleMode.Dpi;
            Font = new Font("Segoe UI", 9.5f, FontStyle.Regular, GraphicsUnit.Point);
            BackColor = Color.FromArgb(250, 250, 250);
            ClientSize = new Size(460, 360);

            TryApplyExecutableIcon();

            Label titleLabel = new Label();
            titleLabel.Text = !string.IsNullOrWhiteSpace(_options.Heading)
                ? _options.Heading
                : (_options.IsLaunchMode ? "Launch a Claude Desktop profile:" : "Route link to Claude Desktop profile:");
            titleLabel.Font = new Font("Segoe UI", 11f, FontStyle.Bold, GraphicsUnit.Point);
            titleLabel.ForeColor = Color.FromArgb(30, 30, 32);
            titleLabel.AutoSize = true;
            titleLabel.Location = new Point(18, 16);

            _subtitleLabel = new Label();
            _subtitleLabel.Text = ResolveSubtitleText();
            _subtitleLabel.Font = _options.SubtitleMonospace
                ? new Font("Consolas", 9f, FontStyle.Regular, GraphicsUnit.Point)
                : new Font("Segoe UI", 9f, FontStyle.Regular, GraphicsUnit.Point);
            _subtitleLabel.ForeColor = Color.FromArgb(95, 99, 104);
            _subtitleLabel.AutoEllipsis = true;
            _subtitleLabel.Size = new Size(424, 20);
            _subtitleLabel.Location = new Point(18, 42);

            _listBox = new ListBox();
            _listBox.Location = new Point(18, 70);
            _listBox.Size = new Size(424, 208);
            _listBox.DrawMode = DrawMode.OwnerDrawFixed;
            _listBox.ItemHeight = 46;
            _listBox.BorderStyle = BorderStyle.FixedSingle;
            _listBox.BackColor = Color.White;
            _listBox.IntegralHeight = false;
            _listBox.DrawItem += OnListBoxDrawItem;
            _listBox.DoubleClick += OnListBoxDoubleClick;
            _listBox.SelectedIndexChanged += OnSelectedIndexChanged;

            if (_options.IsLaunchMode)
            {
                _rowContextMenu = new ContextMenuStrip();
                _rowContextMenu.Opening += OnContextMenuOpening;
                _boldMenuFont = new Font(_rowContextMenu.Font, FontStyle.Bold);
                _listBox.ContextMenuStrip = _rowContextMenu;
                _listBox.MouseDown += OnListBoxMouseDown;
            }

            Label hintLabel = new Label();
            hintLabel.Text = _options.IsLaunchMode
                ? "Tip: Press 1-9 to launch, Enter to open, F5 to refresh, or right-click for actions."
                : "Tip: Press 1-9 for instant selection, Enter to open, or Esc to cancel.";
            hintLabel.Font = new Font("Segoe UI", 8.25f, FontStyle.Regular, GraphicsUnit.Point);
            hintLabel.ForeColor = Color.FromArgb(110, 114, 119);
            hintLabel.AutoSize = true;
            hintLabel.Location = new Point(18, 286);

            if (_options.IsLaunchMode && _options.RefreshStatuses != null)
            {
                _refreshButton = new Button();
                _refreshButton.Text = "Refresh";
                _refreshButton.Size = new Size(84, 32);
                _refreshButton.Location = new Point(18, 312);
                _refreshButton.FlatStyle = FlatStyle.System;
                _refreshButton.Click += OnRefreshClicked;
                Controls.Add(_refreshButton);
            }

            _openButton = new Button();
            _openButton.Text = "Open Profile";
            _openButton.Size = new Size(118, 32);
            _openButton.Location = new Point(220, 312);
            _openButton.FlatStyle = FlatStyle.System;
            _openButton.Click += OnOpenClicked;

            _cancelButton = new Button();
            _cancelButton.Text = "Cancel";
            _cancelButton.Size = new Size(96, 32);
            _cancelButton.Location = new Point(346, 312);
            _cancelButton.FlatStyle = FlatStyle.System;
            _cancelButton.DialogResult = DialogResult.Cancel;

            AcceptButton = _openButton;
            CancelButton = _cancelButton;

            Controls.Add(titleLabel);
            Controls.Add(_subtitleLabel);
            Controls.Add(_listBox);
            Controls.Add(hintLabel);
            Controls.Add(_openButton);
            Controls.Add(_cancelButton);

            PopulateList(_lastUsedSlug, true);

            KeyDown += OnFormKeyDown;
            Shown += OnFormShown;
        }

        private static PickerFormOptions CreateOAuthOptions(string safeUriSummary)
        {
            return new PickerFormOptions
            {
                Title = PickerHelper.OAuthWindowTitle,
                Heading = "Route link to Claude Desktop profile:",
                Subtitle = string.IsNullOrWhiteSpace(safeUriSummary) ? "claude://" : safeUriSummary,
                SubtitleMonospace = true,
                IsLaunchMode = false
            };
        }

        private void TryApplyExecutableIcon()
        {
            try
            {
                string exePath = Assembly.GetExecutingAssembly().Location;
                if (!string.IsNullOrEmpty(exePath) && File.Exists(exePath))
                {
                    Icon assoc = Icon.ExtractAssociatedIcon(exePath);
                    if (assoc != null)
                    {
                        _ownedWindowIcon = assoc;
                        Icon = _ownedWindowIcon;
                    }
                }
            }
            catch
            {
            }
        }

        private string ResolveSubtitleText()
        {
            if (_options.IsLaunchMode && string.IsNullOrWhiteSpace(_options.Subtitle))
            {
                return PickerHelper.FormatLaunchSubtitle(_statuses);
            }
            return string.IsNullOrWhiteSpace(_options.Subtitle) ? string.Empty : _options.Subtitle;
        }

        private void PopulateList(string preferredSlug, bool useDefaultPickerHeuristic)
        {
            _listBox.BeginUpdate();
            try
            {
                _listBox.Items.Clear();
                for (int i = 0; i < _statuses.Count; i++)
                {
                    _listBox.Items.Add(_statuses[i]);
                }

                int targetIndex = -1;
                if (!useDefaultPickerHeuristic && !string.IsNullOrWhiteSpace(preferredSlug))
                {
                    for (int i = 0; i < _statuses.Count; i++)
                    {
                        ProfileRunningStatus st = _statuses[i];
                        if (st != null && st.Profile != null &&
                            string.Equals(st.Profile.Slug, preferredSlug, StringComparison.OrdinalIgnoreCase))
                        {
                            targetIndex = i;
                            break;
                        }
                    }
                }

                if (targetIndex < 0)
                {
                    targetIndex = ProfileDetector.GetDefaultPickerIndex(_statuses, _lastUsedSlug);
                }

                if (targetIndex >= 0 && targetIndex < _listBox.Items.Count)
                {
                    _listBox.SelectedIndex = targetIndex;
                }
            }
            finally
            {
                _listBox.EndUpdate();
            }

            _subtitleLabel.Text = ResolveSubtitleText();
            UpdatePrimaryButtonState();
        }

        private void RefreshStatusList()
        {
            if (_options.RefreshStatuses == null)
            {
                return;
            }

            string currentSlug = null;
            ProfileRunningStatus current = GetSelectedStatusItem();
            if (current != null && current.Profile != null)
            {
                currentSlug = current.Profile.Slug;
            }

            try
            {
                Cursor = Cursors.WaitCursor;
                IList<ProfileRunningStatus> updated = _options.RefreshStatuses();
                if (updated != null)
                {
                    _statuses = updated;
                    DisposeIconCache();
                    PopulateList(currentSlug, false);
                }
            }
            catch
            {
            }
            finally
            {
                Cursor = Cursors.Default;
            }
        }

        private ProfileRunningStatus GetSelectedStatusItem()
        {
            if (_listBox.SelectedIndex < 0 || _listBox.SelectedIndex >= _statuses.Count)
            {
                return null;
            }
            return _statuses[_listBox.SelectedIndex];
        }

        private void UpdatePrimaryButtonState()
        {
            ProfileRunningStatus current = GetSelectedStatusItem();
            _openButton.Enabled = (current != null && current.Profile != null);
            _openButton.Text = PickerHelper.ResolvePrimaryActionLabel(current, _options.IsLaunchMode);
        }

        private void OnFormShown(object sender, EventArgs e)
        {
            Activate();
            _listBox.Focus();
        }

        private void OnSelectedIndexChanged(object sender, EventArgs e)
        {
            UpdatePrimaryButtonState();
        }

        private void OnRefreshClicked(object sender, EventArgs e)
        {
            RefreshStatusList();
            _listBox.Focus();
        }

        private void OnListBoxMouseDown(object sender, MouseEventArgs e)
        {
            if (e.Button != MouseButtons.Right)
            {
                return;
            }
            int idx = _listBox.IndexFromPoint(e.Location);
            if (idx >= 0 && idx < _listBox.Items.Count)
            {
                _listBox.SelectedIndex = idx;
            }
        }

        private void OnContextMenuOpening(object sender, System.ComponentModel.CancelEventArgs e)
        {
            if (_rowContextMenu == null)
            {
                return;
            }

            _rowContextMenu.Items.Clear();
            ProfileRunningStatus item = GetSelectedStatusItem();
            ProfileConfig profile = item != null ? item.Profile : null;

            if (profile != null)
            {
                string primaryText = PickerHelper.ResolvePrimaryActionLabel(item, true);
                ToolStripMenuItem openItem = new ToolStripMenuItem(primaryText);
                if (_boldMenuFont != null)
                {
                    openItem.Font = _boldMenuFont;
                }
                openItem.Click += delegate { ConfirmSelection(); };
                _rowContextMenu.Items.Add(openItem);

                string shimPath = _options.ResolveCliShimPath != null ? _options.ResolveCliShimPath(profile) : null;
                if (!string.IsNullOrEmpty(shimPath) && _options.OnOpenCli != null)
                {
                    ProfileConfig capturedProf = profile;
                    string capturedShim = shimPath;
                    ToolStripMenuItem cliItem = new ToolStripMenuItem(PickerHelper.FormatCliMenuLabel(profile));
                    cliItem.Click += delegate
                    {
                        if (_options.OnOpenCli(capturedProf, capturedShim))
                        {
                            DialogResult = DialogResult.Cancel;
                            Close();
                        }
                    };
                    _rowContextMenu.Items.Add(cliItem);
                }

                _rowContextMenu.Items.Add(new ToolStripSeparator());

                if (_options.OnQuitProfile != null)
                {
                    ProfileConfig capturedProf = profile;
                    ToolStripMenuItem quitItem = new ToolStripMenuItem("Quit Profile");
                    quitItem.Enabled = item.IsRunning;
                    quitItem.Click += delegate
                    {
                        try
                        {
                            Cursor = Cursors.WaitCursor;
                            _options.OnQuitProfile(capturedProf);
                        }
                        finally
                        {
                            Cursor = Cursors.Default;
                        }
                        RefreshStatusList();
                    };
                    _rowContextMenu.Items.Add(quitItem);
                }
            }

            if (_options.RefreshStatuses != null)
            {
                if (_rowContextMenu.Items.Count > 0)
                {
                    _rowContextMenu.Items.Add(new ToolStripSeparator());
                }
                ToolStripMenuItem refreshItem = new ToolStripMenuItem("Refresh Status (F5)");
                refreshItem.Click += delegate { RefreshStatusList(); };
                _rowContextMenu.Items.Add(refreshItem);
            }

            if (_rowContextMenu.Items.Count == 0)
            {
                e.Cancel = true;
            }
        }

        private void OnFormKeyDown(object sender, KeyEventArgs e)
        {
            if (_options.IsLaunchMode && e.KeyCode == Keys.F5)
            {
                RefreshStatusList();
                e.Handled = true;
                e.SuppressKeyPress = true;
                return;
            }

            int digitIndex = -1;
            if (e.KeyCode >= Keys.D1 && e.KeyCode <= Keys.D9)
            {
                digitIndex = (int)(e.KeyCode - Keys.D1);
            }
            else if (e.KeyCode >= Keys.NumPad1 && e.KeyCode <= Keys.NumPad9)
            {
                digitIndex = (int)(e.KeyCode - Keys.NumPad1);
            }

            if (digitIndex >= 0 && digitIndex < _statuses.Count)
            {
                _listBox.SelectedIndex = digitIndex;
                ConfirmSelection();
                e.Handled = true;
                e.SuppressKeyPress = true;
            }
        }

        private void OnListBoxDoubleClick(object sender, EventArgs e)
        {
            ConfirmSelection();
        }

        private void OnOpenClicked(object sender, EventArgs e)
        {
            ConfirmSelection();
        }

        private void ConfirmSelection()
        {
            ProfileRunningStatus item = GetSelectedStatusItem();
            if (item != null && item.Profile != null)
            {
                SelectedStatus = item;
                SelectedProfile = item.Profile;
                DialogResult = DialogResult.OK;
                Close();
            }
        }

        private Bitmap GetCachedProfileIcon(ProfileConfig profile)
        {
            if (profile == null || string.IsNullOrWhiteSpace(profile.IconPath))
            {
                return null;
            }

            string path = profile.IconPath;
            Bitmap cached;
            if (_iconCache.TryGetValue(path, out cached))
            {
                return cached;
            }

            Bitmap loadedBmp = null;
            try
            {
                if (TaskbarIdentity.IsSafeLocalIconPath(path))
                {
                    byte[] bytes = File.ReadAllBytes(Path.GetFullPath(path));
                    using (MemoryStream ms = new MemoryStream(bytes))
                    using (Icon ico = new Icon(ms, 32, 32))
                    {
                        loadedBmp = ico.ToBitmap();
                    }
                }
            }
            catch
            {
                loadedBmp = null;
            }

            _iconCache[path] = loadedBmp;
            return loadedBmp;
        }

        private void DisposeIconCache()
        {
            foreach (KeyValuePair<string, Bitmap> kvp in _iconCache)
            {
                if (kvp.Value != null)
                {
                    try { kvp.Value.Dispose(); } catch { }
                }
            }
            _iconCache.Clear();
        }

        private void OnListBoxDrawItem(object sender, DrawItemEventArgs e)
        {
            if (e.Index < 0 || e.Index >= _statuses.Count)
            {
                return;
            }

            ProfileRunningStatus item = _statuses[e.Index];
            ProfileConfig profile = item.Profile;
            bool isSelected = (e.State & DrawItemState.Selected) == DrawItemState.Selected;

            Graphics g = e.Graphics;
            g.SmoothingMode = SmoothingMode.AntiAlias;
            g.InterpolationMode = InterpolationMode.HighQualityBicubic;

            Color bgColor = isSelected ? Color.FromArgb(232, 242, 254) : Color.White;
            using (SolidBrush bgBrush = new SolidBrush(bgColor))
            {
                g.FillRectangle(bgBrush, e.Bounds);
            }

            // Keyboard shortcut badge (1-9)
            string keyLabel = e.Index < 9 ? (e.Index + 1).ToString(CultureInfo.InvariantCulture) : " ";
            using (Font keyFont = new Font("Segoe UI", 8.5f, FontStyle.Bold, GraphicsUnit.Point))
            using (SolidBrush keyBrush = new SolidBrush(Color.FromArgb(120, 125, 130)))
            {
                g.DrawString(keyLabel, keyFont, keyBrush, e.Bounds.Left + 10, e.Bounds.Top + 15);
            }

            // Profile icon: prefer configured .ico, fall back to colored circle badge
            Rectangle badgeRect = new Rectangle(e.Bounds.Left + 30, e.Bounds.Top + 9, 28, 28);
            Bitmap customIcon = GetCachedProfileIcon(profile);
            if (customIcon != null)
            {
                g.DrawImage(customIcon, badgeRect);
            }
            else
            {
                Color badgeColor = ParseHexColor(profile != null ? profile.Color : null);
                using (SolidBrush badgeBrush = new SolidBrush(badgeColor))
                {
                    g.FillEllipse(badgeBrush, badgeRect);
                }

                string glyph = GetBadgeGlyph(profile != null ? profile.Name : "C");
                using (Font glyphFont = new Font("Segoe UI", 10f, FontStyle.Bold, GraphicsUnit.Point))
                using (SolidBrush glyphBrush = new SolidBrush(Color.White))
                using (StringFormat sf = new StringFormat())
                {
                    sf.Alignment = StringAlignment.Center;
                    sf.LineAlignment = StringAlignment.Center;
                    g.DrawString(glyph, glyphFont, glyphBrush, badgeRect, sf);
                }
            }

            // Profile name
            string displayName = (profile != null && !string.IsNullOrWhiteSpace(profile.Name)) ? profile.Name : "(unnamed)";
            bool isLastUsed = profile != null &&
                              !string.IsNullOrWhiteSpace(_lastUsedSlug) &&
                              string.Equals(profile.Slug, _lastUsedSlug, StringComparison.OrdinalIgnoreCase);

            int textRightLimit = e.Bounds.Right - 92;
            int textWidth = Math.Max(60, textRightLimit - (e.Bounds.Left + 68));

            using (Font nameFont = new Font("Segoe UI", 10f, FontStyle.Bold, GraphicsUnit.Point))
            using (SolidBrush nameBrush = new SolidBrush(Color.FromArgb(28, 28, 30)))
            using (StringFormat sf = new StringFormat(StringFormatFlags.NoWrap))
            {
                sf.Trimming = StringTrimming.EllipsisCharacter;
                RectangleF nameRect = new RectangleF(e.Bounds.Left + 68, e.Bounds.Top + 6, textWidth, 20);
                g.DrawString(displayName, nameFont, nameBrush, nameRect, sf);
            }

            // Subline: slug + sandbox badge + CLI tag + last-used
            string subText = profile != null ? profile.Slug : string.Empty;
            if (profile != null && profile.IsWslSandbox)
            {
                subText = subText + "  \u2022  WSL2 sandbox";
            }
            string cliTag = (_options.IsLaunchMode && profile != null) ? PickerHelper.FormatCliSublineTag(profile) : null;
            if (!string.IsNullOrEmpty(cliTag))
            {
                subText = subText + "  \u2022  " + cliTag;
            }
            if (isLastUsed)
            {
                subText = subText + "  \u2022  last used";
            }
            using (Font subFont = new Font("Segoe UI", 8f, FontStyle.Regular, GraphicsUnit.Point))
            using (SolidBrush subBrush = new SolidBrush(Color.FromArgb(105, 110, 116)))
            using (StringFormat sf = new StringFormat(StringFormatFlags.NoWrap))
            {
                sf.Trimming = StringTrimming.EllipsisCharacter;
                RectangleF subRect = new RectangleF(e.Bounds.Left + 68, e.Bounds.Top + 25, textWidth, 16);
                g.DrawString(subText, subFont, subBrush, subRect, sf);
            }

            // Running / Stopped status pill on the right
            string statusText = item.IsRunning ? "Running" : "Stopped";
            Color pillBg = item.IsRunning ? Color.FromArgb(223, 245, 230) : Color.FromArgb(240, 241, 243);
            Color pillFg = item.IsRunning ? Color.FromArgb(22, 121, 61) : Color.FromArgb(110, 114, 119);
            Rectangle pillRect = new Rectangle(e.Bounds.Right - 82, e.Bounds.Top + 13, 68, 20);

            using (SolidBrush pillBrush = new SolidBrush(pillBg))
            {
                g.FillRectangle(pillBrush, pillRect);
            }
            using (Font pillFont = new Font("Segoe UI", 8f, FontStyle.Bold, GraphicsUnit.Point))
            using (SolidBrush pillFgBrush = new SolidBrush(pillFg))
            using (StringFormat sf = new StringFormat())
            {
                sf.Alignment = StringAlignment.Center;
                sf.LineAlignment = StringAlignment.Center;
                g.DrawString(statusText, pillFont, pillFgBrush, pillRect, sf);
            }

            // Subtle bottom divider
            using (Pen sepPen = new Pen(Color.FromArgb(236, 238, 240)))
            {
                g.DrawLine(sepPen, e.Bounds.Left, e.Bounds.Bottom - 1, e.Bounds.Right, e.Bounds.Bottom - 1);
            }

            if (isSelected)
            {
                e.DrawFocusRectangle();
            }
        }

        protected override void Dispose(bool disposing)
        {
            if (disposing)
            {
                DisposeIconCache();
                if (_rowContextMenu != null)
                {
                    try { _rowContextMenu.Dispose(); } catch { }
                }
                if (_boldMenuFont != null)
                {
                    try { _boldMenuFont.Dispose(); } catch { }
                    _boldMenuFont = null;
                }
                if (_ownedWindowIcon != null)
                {
                    try { _ownedWindowIcon.Dispose(); } catch { }
                    _ownedWindowIcon = null;
                }
            }
            base.Dispose(disposing);
        }

        private static Color ParseHexColor(string hex)
        {
            if (!string.IsNullOrWhiteSpace(hex))
            {
                string trimmed = hex.Trim();
                if (trimmed.Length == 7 && trimmed[0] == '#')
                {
                    int r, g, b;
                    if (int.TryParse(trimmed.Substring(1, 2), NumberStyles.HexNumber, CultureInfo.InvariantCulture, out r) &&
                        int.TryParse(trimmed.Substring(3, 2), NumberStyles.HexNumber, CultureInfo.InvariantCulture, out g) &&
                        int.TryParse(trimmed.Substring(5, 2), NumberStyles.HexNumber, CultureInfo.InvariantCulture, out b))
                    {
                        return Color.FromArgb(255, r, g, b);
                    }
                }
            }
            return Color.FromArgb(255, 217, 119, 87);
        }

        private static string GetBadgeGlyph(string label)
        {
            if (!string.IsNullOrWhiteSpace(label))
            {
                string trimmed = label.Trim();
                for (int i = 0; i < trimmed.Length; i++)
                {
                    if (char.IsLetterOrDigit(trimmed[i]))
                    {
                        return char.ToUpperInvariant(trimmed[i]).ToString();
                    }
                }
            }
            return "C";
        }
    }
}
