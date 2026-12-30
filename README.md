# claude-fix-windows

Run multiple isolated **Claude Desktop** accounts simultaneously on Windows (e.g., Work, Personal, Client), each with independent OAuth/connector sessions (Gmail, Calendar, Slack, MCP) and paired **Claude Code** CLI configurations—without modifying the official Claude Desktop app.

Requires **Windows 10/11** with zero external dependencies and no administrator privileges. Inspired by [`sarhej/claude-fix`](https://github.com/sarhej/claude-fix) (macOS).

---

## Key Features

- **Separate Windows Taskbar icons per profile:** Each profile gets its own colored letter badge (or any custom `.png`/`.ico`/`.jpg` image) and distinct Windows taskbar identity, so Work, Personal, and Client never collapse into a single generic button—and every profile can be **pinned to the taskbar** independently.
- **Custom system tray icons & unified tray switcher:** Running profiles automatically update their system tray icon and **`Claude (<Name>)`** hover tooltip so you can tell accounts apart in the notification area at a glance. Run `claude-fix tray start` for an optional unified profile switcher menu (launch, focus, or quit any profile) that also keeps closed (`X`) profiles visible in the taskbar.
- **Profile Chooser for browser OAuth & connector sign-in:** When you log in to Claude or connect an integration (Gmail, Calendar, Slack, MCP) in your browser, `claude-fix` intercepts the `claude://` callback and opens a Profile Chooser showing live **Running / Stopped** status, last-used preselection, and `1`–`9` instant keyboard shortcuts (or routes automatically when only one profile is running):

  ![Claude Fix Profile Chooser for claude:// sign-in and connector callbacks](docs/images/profile-chooser.png)
- **Optional WSL2 + WSLg sandbox ("The Glass Room") with seamless host-browser auth:** Run official Linux Claude Desktop inside an isolated `claude-fix-sandbox` VM (free on **Windows 10/11 Home & Pro**; `automount=false`, `interop=false`, non-root user, NAT networking) with native Windows windows, persistent GNOME Keyring logins, opt-in single-folder mounting, and **seamless authentication via your host Windows web browser** (one-way `https://`-only URL bridge out + `claude://` OAuth routing back in—even with `interop=false`).
- **Full isolation, Claude Code pairing & portable backups:** Run multiple accounts side-by-side without modifying official Claude Desktop, pair each profile with its own `CLAUDE_CONFIG_DIR` (`claude-<slug>` CLI shims), and back up or restore profiles with `claude-fix export` / `import`.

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

# Optional WSL2 + WSLg sandbox ("The Glass Room" — Windows 10/11 Home & Pro)
claude-fix setup --sandbox wsl2
claude-fix sandbox init
claude-fix create Work --sandbox wsl2
claude-fix sandbox status --probe
claude-fix sandbox update
claude-fix sandbox mount "C:\Projects\my-app"
claude-fix sandbox unmount "C:\Projects\my-app"

# Launch a profile from the terminal (or from Start Menu -> Claude Fix)
claude-fix launch Work

# Rename an existing profile (updates shortcuts, launcher, CLI shims, and default data folder)
claude-fix rename Work Acme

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
claude-fix config-dir Work "$env:USERPROFILE\.claude-work"
claude-work

# Check your setup if something isn't working
claude-fix doctor
```

### Using with Claude Code CLI (Multiple Accounts)

By default, the Claude Code CLI stores credentials, settings, and MCP config in a single folder (`~/.claude`), so switching accounts requires logging out and back in. Pairing each profile with its own `CLAUDE_CONFIG_DIR` creates dedicated `claude-<slug>` commands on your `PATH` (and passes the same `CLAUDE_CONFIG_DIR` into that profile's Claude Desktop window).

**1. Pair profiles with separate config directories** (at creation time or on existing profiles):

```powershell
# Pair when creating new profiles
claude-fix create Work --claude-config-dir "$env:USERPROFILE\.claude-work"
claude-fix create Personal --claude-config-dir "$env:USERPROFILE\.claude-personal"

# Or pair existing profiles later
claude-fix config-dir Work "$env:USERPROFILE\.claude-work"
claude-fix config-dir Personal "$env:USERPROFILE\.claude-personal"
```

> In Command Prompt (`cmd.exe`), use `%USERPROFILE%\.claude-work` instead of `$env:USERPROFILE\.claude-work`. If `claude` is not auto-detected on `PATH`, pass `--cli-path "C:\path\to\claude.exe"`.

**2. Run Claude Code CLI per account** (all flags and arguments are forwarded verbatim, and your default `claude` command stays untouched):

```powershell
# First time in each command, sign in with the matching account:
cd C:\Projects\company-app
claude-work            # uses %USERPROFILE%\.claude-work (Work account)

# In another terminal tab at the same time:
cd C:\Projects\side-project
claude-personal        # uses %USERPROFILE%\.claude-personal (Personal account)

# Regular Claude Code CLI flags work identically:
claude-work -p "Summarize the git diff"
claude-personal --resume
```

**3. Back up, restore, or unpair:**

```powershell
# Export both the Work Desktop profile and its paired Claude Code config
claude-fix export Work "C:\Backups\work-full.zip" --include-claude-config

# Restore both later (or on another PC)
claude-fix import "C:\Backups\work-full.zip" Work --claude-config-dir "$env:USERPROFILE\.claude-work"

# Unpair and remove the `claude-work` shim (keeps your files intact)
claude-fix config-dir Work default
```

### CLI Command Reference

See **[docs/CLI.md](docs/CLI.md)** for the full list of commands, subcommands, and flags.

---

## WSL2 Sandboxing & Privacy ("The Glass Room")

> **Why OS-level sandboxing matters:** In late December 2026, researchers discovered **Umber Finch** (`umber-finch.bin`), an encrypted device-fingerprinting module inside Claude Desktop that—when unlocked remotely by Anthropic's servers—ran 150+ native host queries (Windows Registry, WMI, TPM/SMBIOS hardware IDs, Windows Defender/BitLocker status, and listening ports) and uploaded an encrypted report. Although Anthropic disabled and removed `umber-finch.bin` in `v20.3155.2`, the incident proved that profile folders (`--user-data-dir`) and MSIX alone cannot prevent a full-trust Windows desktop app from inspecting your host PC.
>
> `claude-fix-windows` now includes an optional **WSL2 + WSLg sandbox** (free on **Windows 10/11 Home & Pro**): run `claude-fix setup --sandbox wsl2` (or `claude-fix sandbox init` + `claude-fix create Work --sandbox wsl2`) to run official Linux Claude Desktop inside a locked-down `claude-fix-sandbox` VM (`automount=false`, `interop=false`, non-root user, NAT networking) while keeping native Windows windows and 1-click `claude://` OAuth routing. Read **[docs/WSL2-SANDBOX.md](docs/WSL2-SANDBOX.md)** for the full technical deep-dive and architecture diagrams.

[![Claude-Fix Sunday Comics: The Glass Room — Part 1 of 4: The Nosy Roommate](docs/images/wsl2-comic/page-1-nosy-roommate.jpg)](docs/WSL2-SANDBOX-COMIC.md)

**[Read all 4 pages of the Sunday Funnies comic strip (28 panels) →](docs/WSL2-SANDBOX-COMIC.md)** | **[Read the technical deep-dive & WSL2 guide →](docs/WSL2-SANDBOX.md)**

---

## Good to Know

- **Default Apps for `claude://` links:** On Windows 10/11, if browser sign-in or connector links keep opening the wrong window, run `claude-fix oauth-router on --open-default-apps` and select **Claude Fix Router** under **Choose defaults by link type → `claude`**.
- **Separate taskbar buttons, custom tray icons & tray switcher:** Each profile launcher assigns a distinct Windows `AppUserModelID` (`ClaudeFix.Profile.<slug>`), `RelaunchIconResource`, and system tray icon + **`Claude (<Name>)`** hover tooltip so every profile gets its own taskbar button, tray icon, and **Pin to taskbar** support. Use `claude-fix icon <Name> ...` to change an icon anytime, or run `claude-fix tray start` for a unified labeled profile switcher tray menu that also keeps closed (`X`) profiles minimized in the taskbar.
- **Where files are stored:** Launchers, shims, and configuration live in `%USERPROFILE%\.claude-fix`, and isolated profile data lives in `%APPDATA%\Claude-Profiles`. Your official Claude Desktop installation is never modified.
- **Exporting & importing `.zip` backups:** `claude-fix export` skips lockfiles, regenerable Chromium caches (`Cache`, `Code Cache`, `GPUCache`, `logs`, etc.), and multi-GB auto-downloaded Cowork VM / bundled CLI runtimes (`vm_bundles`, `claude-code`, `claude-code-vm`) by default—keeping archives small and compatible with Windows Explorer (while preserving `claude-code-sessions/`). Pass `--include-cache` for a full dump or `--include-claude-config` to also bundle a paired `CLAUDE_CONFIG_DIR`. On the same Windows user and PC, sign-in sessions and cookies restore intact; on a different PC or Windows account, settings and MCP configs (`claude_desktop_config.json`) transfer cleanly while Chromium DPAPI-encrypted cookies will simply require signing in again. Store `.zip` backups securely.

---

## Differences vs. macOS `claude-fix`

See **[docs/MACOS-DIFFERENCES.md](docs/MACOS-DIFFERENCES.md)** for a feature-by-feature comparison with [`sarhej/claude-fix`](https://github.com/sarhej/claude-fix), and **[DEVELOPMENT.md](DEVELOPMENT.md)** for low-level Windows architectural details.

---

## Uninstalling

```powershell
# Remove claude-fix and restore Windows registry settings (keeps your profile data)
claude-fix clean

# Also delete all isolated profile data (and optionally unregister the WSL2 sandbox distro)
claude-fix clean --purge-data
claude-fix clean --purge-data --purge-sandbox
```

You can also run the standalone [uninstall.ps1](uninstall.ps1) script directly (`.\uninstall.ps1 -WhatIf` to preview changes first). Overwritten Windows registry settings are automatically restored, shortcuts and `PATH` entries are removed, and official Claude Desktop is left untouched.

For advanced `uninstall.ps1` flags and registry restore details, see [DEVELOPMENT.md](DEVELOPMENT.md#uninstall-internals).

---

## Development & Security

- **[docs/CLI.md](docs/CLI.md)** — Complete CLI command reference.
- **[docs/MACOS-DIFFERENCES.md](docs/MACOS-DIFFERENCES.md)** — Feature-by-feature comparison with macOS `sarhej/claude-fix`.
- **[docs/WSL2-SANDBOX.md](docs/WSL2-SANDBOX.md)** — Umber Finch (`umber-finch.bin`) technical breakdown, sandboxing comparison, Mermaid architecture diagrams, and WSL2 sandbox guide.
- **[docs/WSL2-SANDBOX-COMIC.md](docs/WSL2-SANDBOX-COMIC.md)** — 4-page Sunday Funnies ELI5 comic strip (*The Glass Room*) explaining WSL2 sandboxing.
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
