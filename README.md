# claude-fix-windows

Run multiple isolated **Claude Desktop** accounts simultaneously on Windows (e.g., Work, Personal, Client), each with independent OAuth/connector sessions (Gmail, Calendar, Slack, MCP) and paired **Claude Code** CLI configurations—without modifying the official Claude Desktop app.

Requires **Windows 10/11** with zero external dependencies and no administrator privileges. Inspired by [`sarhej/claude-fix`](https://github.com/sarhej/claude-fix) (macOS).

---

## Quick Start (30 Seconds)

### Option 1 — One-Line PowerShell Install (Recommended)

Open **PowerShell** (no admin required) and run:

```powershell
irm https://github.com/shaztechio/claude-fix-windows/releases/latest/download/install-web.ps1 | iex
```

This verifies the release SHA256 checksum, installs into `%USERPROFILE%\.claude-fix`, updates your `PATH` immediately, and starts a 3-question guided setup that:
1. Optionally copies your existing Claude Desktop account into a profile (leaving the original untouched),
2. Creates colored profile shortcuts in **Start Menu → Claude Fix**, and
3. Enables `claude://` OAuth & connector link routing across profiles.

### Option 2 — Double-Click Install (No Terminal Needed)

1. Download the latest `claude-fix-windows-v*.zip` from [GitHub Releases](https://github.com/shaztechio/claude-fix-windows/releases/latest).
2. Extract the zip and double-click **`setup.cmd`**.

> Prefer a non-interactive install? Run `.\install.ps1` from an extracted release folder, then run `claude-fix setup` (or `claude-fix create Work Personal` and `claude-fix oauth-router on`) whenever you're ready.

---

## Everyday Usage

```powershell
# Re-run the guided setup wizard anytime
claude-fix setup

# Create or import more profiles
claude-fix create Work Client
claude-fix create Work --color "#4A90D9" --icon "C:\path\to\logo.png"
claude-fix import-default Personal

# Launch a profile from the terminal (or from Start Menu -> Claude Fix)
claude-fix launch Work

# Export a profile (or the default Claude Desktop profile) to a .zip backup, and import it later
claude-fix export Work "C:\Backups\work.zip"
claude-fix export --default "C:\Backups\default.zip"
claude-fix import "C:\Backups\default.zip" Personal
claude-fix import "C:\Backups\work.zip" --default --replace --backup

# Change a profile's taskbar & shortcut icon anytime (custom .png/.ico, official Claude icon, or badge color/letter)
claude-fix icon Work "C:\path\to\company-logo.png"
claude-fix icon Personal --default
claude-fix icon Personal --color "#2EA8A8" --label "P"

# Optional unified system tray switcher (labeled profile menu + keeps closed profiles in taskbar)
claude-fix tray start
claude-fix tray autostart on

# See profiles, running state, and OAuth router status
claude-fix list
claude-fix status

# Pair a profile with its own Claude Code CLI config directory (creates `claude-work` command)
claude-fix config-dir Work "%USERPROFILE%\.claude-work"
claude-work

# Check your setup if something isn't working
claude-fix doctor
```

### CLI Command Reference

| Command | Description |
| :--- | :--- |
| `claude-fix setup` | Guided interactive setup (import/create profiles + enable `claude://` OAuth router) |
| `claude-fix create <Name...>` | Create isolated profile(s) with custom icons and Start Menu/Desktop shortcuts (`--color`, `--icon`, `--label`, `--claude-config-dir`, `--user-data-dir`, `--isolate-localappdata`, `--no-desktop`) |
| `claude-fix import-default <Name>` | Copy your existing default Claude Desktop profile into an isolated profile without altering the original (`--color`, `--icon`, `--label`, `--no-desktop`) |
| `claude-fix export <Profile\|--default> [ZipPath]` | Export a managed profile or the default Claude Desktop profile to a `.zip` archive, excluding regenerable caches by default (`--default`, `--include-cache`, `--include-claude-config`, `--source-dir`, `--force`, `--json`) |
| `claude-fix import <ZipPath> [Name\|--default]` | Import a `.zip` archive as a managed profile or restore it to the default Claude Desktop profile (`--default`, `--replace`, `--backup`, `--backup-path`, `--target-dir`, `--color`, `--icon`, `--label`, `--claude-config-dir`, `--user-data-dir`, `--isolate-localappdata`, `--no-desktop`, `--json`) |
| `claude-fix launch <Name>` | Launch a profile's isolated Claude Desktop window (alias: `open`) |
| `claude-fix icon <Name> [ImagePath]` | Change a profile's icon from any `.ico`/`.png`/`.jpg`/`.bmp`/`.exe`, use the official Claude icon (`--default`), or regenerate its colored badge (`--color`, `--label`, `--rebuild`, `--no-desktop`) |
| `claude-fix list [--json]` | List profiles, data paths, running state, last-used marker, and paired `CLAUDE_CONFIG_DIR` |
| `claude-fix status [--json]` | Show resolved Claude Desktop executable, `claude://` router status, and profile summary |
| `claude-fix config-dir <Profile> <Path\|default>` | Pair/unpair a Claude Code `CLAUDE_CONFIG_DIR` and generate/remove `claude-<slug>` commands |
| `claude-fix oauth-router <on\|off\|status>` | Enable, disable, or inspect `claude://` OAuth & connector link routing (`--open-default-apps`, `--force-restore`) |
| `claude-fix tray <start\|stop\|status\|autostart>` | Start/stop the unified `claude-fix` system tray switcher (`start`, `stop`, `status`, `autostart on\|off`, `--rebuild`, `--keep-in-taskbar`, `--no-keep-in-taskbar`, `--json`) |
| `claude-fix doctor [--json]` | Diagnose Claude Desktop discovery, `claude://` Default Apps settings, `PATH`, and Claude Code CLI setup |
| `claude-fix remove <Name> [--purge-data]` | Remove a profile's shortcuts, launcher, and shims (preserves profile data unless `--purge-data`) |
| `claude-fix clean [--purge-data]` | Uninstall `claude-fix`, remove shortcuts and `PATH`, and restore Windows registry settings |

---

## Good to Know

- **Default Apps for `claude://` links:** On Windows 10/11, if browser sign-in or connector links keep opening the wrong window, run `claude-fix oauth-router on --open-default-apps` and select **Claude Fix Router** under **Choose defaults by link type → `claude`**.
- **Separate taskbar buttons, custom tray icons & tray switcher:** Each profile launcher assigns a distinct Windows `AppUserModelID` (`ClaudeFix.Profile.<slug>`), `RelaunchIconResource`, and system tray icon + **`Claude (<Name>)`** hover tooltip so every profile gets its own taskbar button, tray icon, and **Pin to taskbar** support. Use `claude-fix icon <Name> ...` to change an icon anytime, or run `claude-fix tray start` for a unified labeled profile switcher tray menu that also keeps closed (`X`) profiles minimized in the taskbar.
- **Where files are stored:** Launchers, shims, and configuration live in `%USERPROFILE%\.claude-fix`, and isolated profile data lives in `%APPDATA%\Claude-Profiles`. Your official Claude Desktop installation is never modified.
- **Exporting & importing `.zip` backups:** `claude-fix export` skips lockfiles and regenerable Chromium caches (`Cache`, `Code Cache`, `GPUCache`, `logs`, etc.) by default—pass `--include-cache` for a full dump or `--include-claude-config` to also bundle a paired `CLAUDE_CONFIG_DIR`. On the same Windows user and PC, sign-in sessions and cookies restore intact; on a different PC or Windows account, settings and MCP configs (`claude_desktop_config.json`) transfer cleanly while Chromium DPAPI-encrypted cookies will simply require signing in again. Store `.zip` backups securely.

---

## Uninstalling

```powershell
# Remove claude-fix and restore Windows registry settings (keeps your profile data)
claude-fix clean

# Also delete all isolated profile data
claude-fix clean --purge-data
```

You can also run the standalone [uninstall.ps1](uninstall.ps1) script directly (`.\uninstall.ps1 -WhatIf` to preview changes first). Overwritten Windows registry settings are automatically restored, shortcuts and `PATH` entries are removed, and official Claude Desktop is left untouched.

For advanced `uninstall.ps1` flags and registry restore details, see [DEVELOPMENT.md](DEVELOPMENT.md#uninstall-internals).

---

## Development & Security

- **[DEVELOPMENT.md](DEVELOPMENT.md)** — Architecture, macOS vs. Windows comparison, Windows-specific challenges, testing, diagnostic spike, release smoke-test checklist, and roadmap.
- **[PLAN.md](PLAN.md)** — Phased implementation plan and CLI design contract.
- **[SECURITY.md](SECURITY.md)** — Security model, threat review, and vulnerability reporting.
- **[AGENTS.md](AGENTS.md)** — Contributor and coding-agent guidelines.

---

## Credits

Inspired by [`sarhej/claude-fix`](https://github.com/sarhej/claude-fix) for the original macOS multi-profile architecture and `claude://` OAuth router concept.

---

## License

Licensed under the [MIT License](LICENSE). Copyright (c) 2026 Shazron Abdullah (shaztechio).
