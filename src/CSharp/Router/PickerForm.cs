// Copyright (c) 2026 Shazron Abdullah (shaztechio)
// SPDX-License-Identifier: MIT

using System;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Globalization;
using System.Windows.Forms;
using ClaudeFix.Shared;

namespace ClaudeFix.Router
{
    internal sealed class PickerForm : Form
    {
        private readonly IList<ProfileRunningStatus> _statuses;
        private readonly string _lastUsedSlug;
        private readonly ListBox _listBox;
        private readonly Button _openButton;
        private readonly Button _cancelButton;

        public ProfileConfig SelectedProfile { get; private set; }

        public PickerForm(IList<ProfileRunningStatus> statuses, string lastUsedSlug, string safeUriSummary)
        {
            _statuses = statuses ?? new List<ProfileRunningStatus>();
            _lastUsedSlug = lastUsedSlug ?? string.Empty;

            Text = "Claude Fix — Choose Profile";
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
            ClientSize = new Size(440, 350);

            Label titleLabel = new Label();
            titleLabel.Text = "Route link to Claude Desktop profile:";
            titleLabel.Font = new Font("Segoe UI", 11f, FontStyle.Bold, GraphicsUnit.Point);
            titleLabel.ForeColor = Color.FromArgb(30, 30, 32);
            titleLabel.AutoSize = true;
            titleLabel.Location = new Point(18, 16);

            Label uriLabel = new Label();
            uriLabel.Text = string.IsNullOrWhiteSpace(safeUriSummary) ? "claude://" : safeUriSummary;
            uriLabel.Font = new Font("Consolas", 9f, FontStyle.Regular, GraphicsUnit.Point);
            uriLabel.ForeColor = Color.FromArgb(95, 99, 104);
            uriLabel.AutoEllipsis = true;
            uriLabel.Size = new Size(404, 20);
            uriLabel.Location = new Point(18, 42);

            _listBox = new ListBox();
            _listBox.Location = new Point(18, 70);
            _listBox.Size = new Size(404, 202);
            _listBox.DrawMode = DrawMode.OwnerDrawFixed;
            _listBox.ItemHeight = 44;
            _listBox.BorderStyle = BorderStyle.FixedSingle;
            _listBox.BackColor = Color.White;
            _listBox.IntegralHeight = false;
            _listBox.DrawItem += OnListBoxDrawItem;
            _listBox.DoubleClick += OnListBoxDoubleClick;

            for (int i = 0; i < _statuses.Count; i++)
            {
                _listBox.Items.Add(_statuses[i]);
            }

            int defaultIdx = ProfileDetector.GetDefaultPickerIndex(_statuses, _lastUsedSlug);
            if (defaultIdx >= 0 && defaultIdx < _listBox.Items.Count)
            {
                _listBox.SelectedIndex = defaultIdx;
            }

            Label hintLabel = new Label();
            hintLabel.Text = "Tip: Press 1-9 for instant selection, Enter to open, or Esc to cancel.";
            hintLabel.Font = new Font("Segoe UI", 8.5f, FontStyle.Regular, GraphicsUnit.Point);
            hintLabel.ForeColor = Color.FromArgb(110, 114, 119);
            hintLabel.AutoSize = true;
            hintLabel.Location = new Point(18, 280);

            _openButton = new Button();
            _openButton.Text = "Open Profile";
            _openButton.Size = new Size(112, 32);
            _openButton.Location = new Point(206, 304);
            _openButton.FlatStyle = FlatStyle.System;
            _openButton.Click += OnOpenClicked;

            _cancelButton = new Button();
            _cancelButton.Text = "Cancel";
            _cancelButton.Size = new Size(96, 32);
            _cancelButton.Location = new Point(326, 304);
            _cancelButton.FlatStyle = FlatStyle.System;
            _cancelButton.DialogResult = DialogResult.Cancel;

            AcceptButton = _openButton;
            CancelButton = _cancelButton;

            Controls.Add(titleLabel);
            Controls.Add(uriLabel);
            Controls.Add(_listBox);
            Controls.Add(hintLabel);
            Controls.Add(_openButton);
            Controls.Add(_cancelButton);

            KeyDown += OnFormKeyDown;
            Shown += OnFormShown;
        }

        private void OnFormShown(object sender, EventArgs e)
        {
            Activate();
            _listBox.Focus();
        }

        private void OnFormKeyDown(object sender, KeyEventArgs e)
        {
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
            if (_listBox.SelectedIndex < 0 || _listBox.SelectedIndex >= _statuses.Count)
            {
                return;
            }
            ProfileRunningStatus item = _statuses[_listBox.SelectedIndex];
            if (item != null && item.Profile != null)
            {
                SelectedProfile = item.Profile;
                DialogResult = DialogResult.OK;
                Close();
            }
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
                g.DrawString(keyLabel, keyFont, keyBrush, e.Bounds.Left + 10, e.Bounds.Top + 14);
            }

            // Profile color badge circle with initial
            Color badgeColor = ParseHexColor(profile != null ? profile.Color : null);
            Rectangle badgeRect = new Rectangle(e.Bounds.Left + 30, e.Bounds.Top + 9, 26, 26);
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

            // Profile name
            string displayName = (profile != null && !string.IsNullOrWhiteSpace(profile.Name)) ? profile.Name : "(unnamed)";
            bool isLastUsed = profile != null &&
                              !string.IsNullOrWhiteSpace(_lastUsedSlug) &&
                              string.Equals(profile.Slug, _lastUsedSlug, StringComparison.OrdinalIgnoreCase);

            using (Font nameFont = new Font("Segoe UI", 10f, FontStyle.Bold, GraphicsUnit.Point))
            using (SolidBrush nameBrush = new SolidBrush(Color.FromArgb(28, 28, 30)))
            {
                g.DrawString(displayName, nameFont, nameBrush, e.Bounds.Left + 66, e.Bounds.Top + 6);
            }

            // Subline: slug + sandbox badge + last-used
            string subText = profile != null ? profile.Slug : string.Empty;
            if (profile != null && profile.IsWslSandbox)
            {
                subText = subText + "  •  WSL2 sandbox";
            }
            if (isLastUsed)
            {
                subText = subText + "  •  last used";
            }
            using (Font subFont = new Font("Segoe UI", 8f, FontStyle.Regular, GraphicsUnit.Point))
            using (SolidBrush subBrush = new SolidBrush(Color.FromArgb(105, 110, 116)))
            {
                g.DrawString(subText, subFont, subBrush, e.Bounds.Left + 66, e.Bounds.Top + 24);
            }

            // Running / Stopped status pill on the right
            string statusText = item.IsRunning ? "Running" : "Stopped";
            Color pillBg = item.IsRunning ? Color.FromArgb(223, 245, 230) : Color.FromArgb(240, 241, 243);
            Color pillFg = item.IsRunning ? Color.FromArgb(22, 121, 61) : Color.FromArgb(110, 114, 119);
            Rectangle pillRect = new Rectangle(e.Bounds.Right - 82, e.Bounds.Top + 12, 68, 20);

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
