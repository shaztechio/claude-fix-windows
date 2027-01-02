# claude-fix-windows

[![CI](https://github.com/shaztechio/claude-fix-windows/actions/workflows/ci.yml/badge.svg)](https://github.com/shaztechio/claude-fix-windows/actions/workflows/ci.yml)
[![Release](https://github.com/shaztechio/claude-fix-windows/actions/workflows/release.yml/badge.svg)](https://github.com/shaztechio/claude-fix-windows/actions/workflows/release.yml)
[![GitHub Release](https://img.shields.io/github/v/release/shaztechio/claude-fix-windows)](https://github.com/shaztechio/claude-fix-windows/releases/latest)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)
[![Windows](https://img.shields.io/badge/Windows-supported-blue.svg)](#quick-start-30-seconds)

Run multiple isolated **Claude Desktop** accounts simultaneously on Windows (e.g., *Work*, *Personal*, *Client*).

- **Independent sessions:** Separate logins and OAuth/connector sessions (Gmail, Calendar, Slack, MCP) per profile.
- **Paired Claude Code CLI:** Optional per-profile `CLAUDE_CONFIG_DIR` (`claude-<slug>` CLI commands).
- **Non-invasive:** Never modifies the official Claude Desktop app.
- **Zero friction:** Windows 10/11, zero external dependencies, no administrator privileges required.

Inspired by [`sarhej/claude-fix`](https://github.com/sarhej/claude-fix) (macOS) · *Created with Google Gemini Neon*

---

## Key Features

- **Separate Windows Taskbar icons (Native & WSL2)**
  - Colored letter badge or any custom `.png` / `.ico` / `.jpg` image per profile.
  - Replaces WSLg's generic Linux penguin icon on WSL2 profiles.
  - Every profile stays separate on the taskbar and can be **pinned independently**.

- **Custom system tray icons & unified switcher**
  - Automatically updates each running profile's tray icon and **`Claude (<Name>)`** hover tooltip.
  - Optional unified tray menu (`claude-fix tray start`) to launch, focus, or quit profiles—and keep closed (`X`) profiles visible in the taskbar.

- **Interactive Profile Picker & `claude://` OAuth Chooser**
  - Open anytime via `claude-fix launch` or the **`Claude Profile Picker`** Start Menu / Desktop shortcut.
  - Supports `1`–`9` hotkeys, custom icons, live **Running / Stopped** status, `F5` refresh, and right-click actions (*Quit Profile*, *Open paired Claude Code CLI*).
  - Intercepts browser `claude://` sign-in and connector callbacks, routing automatically when only one profile is running.

- **[Optional WSL2 + WSLg sandbox ("The Glass Room")](#wsl2-sandboxing--privacy-the-glass-room)**
  - Runs official Linux Claude Desktop (and optionally Linux Claude Code CLI via `sandbox install-cli`) inside an isolated `claude-fix-sandbox` VM (free on **Windows 10/11 Home & Pro**).
  - Locked down by default (`automount=false`, `interop=false`, non-root user, NAT networking) with opt-in single-folder mounting and confirmation-gated interactive auto-mount for WSL2 CLI shims.
  - Native Windows windows, per-profile taskbar icons & pinning, persistent GNOME Keyring logins, and **seamless host-browser sign-in** (one-way `https://`-only bridge out for both WSLg Desktop and WSL2 CLI + `claude://` OAuth routing back in).

- **Claude Code CLI pairing & portable `.zip` backups**
  - Run multiple accounts side-by-side without modifying official Claude Desktop.
  - Pair each profile with its own `CLAUDE_CONFIG_DIR` (`claude-<slug>` shims — WSL2-native with per-profile `XDG_*` isolation by default on `--sandbox wsl2` profiles, or `--host` opt-out) and back up or restore profiles with `claude-fix export` / `import`.

![Claude Fix Profile Chooser for claude:// sign-in and connector callbacks](docs/images/profile-chooser.png)

---

## Quick Start (30 Seconds)

### Option 1 — One-Line PowerShell Install (Recommended)

Open **PowerShell** (no admin required) and run:

```powershell
irm https://github.com/shaztechio/claude-fix-windows/releases/latest/download/install-web.ps1 | iex
```

**What this does:**
- Verifies the release SHA256 checksum and installs into `%USERPROFILE%\.claude-fix`.
- Adds `claude-fix` to your user `PATH` immediately.
- Walks through a 3-question guided setup:
  1. Optionally copy your existing Claude Desktop account into a profile (leaving the original untouched).
  2. Create colored profile shortcuts in **Start Menu → Claude Fix**.
  3. Enable `claude://` OAuth & connector link routing across profiles.

### Option 2 — Double-Click Install (No Terminal Needed)

1. Download the latest `claude-fix-windows-v*.zip` from [GitHub Releases](https://github.com/shaztechio/claude-fix-windows/releases/latest).
2. Extract the zip and double-click **`setup.cmd`**.

- **Non-interactive install:** Run `.\install.ps1` from an extracted release folder, then run `claude-fix setup` (or `claude-fix create Work Personal` and `claude-fix oauth-router on`) whenever you're ready.

---

## Everyday Usage

### Profiles & Launching

```powershell
# Re-run the guided setup wizard anytime
claude-fix setup

# Create or import profiles
claude-fix create Work Client
claude-fix create Work --color "#4A90D9" --icon "C:\path\to\logo.png"
claude-fix import-default Personal

# Open the Profile Picker dialog, or launch a profile directly
claude-fix launch
claude-fix launch Work

# Rename a profile (updates shortcuts, launcher, shims, and data folder)
claude-fix rename Work Acme

# Inspect status or diagnose issues
claude-fix list
claude-fix status
claude-fix doctor
```

### Icons & System Tray

```powershell
# Update taskbar & shortcut icons anytime (live for native and WSL2 profiles)
claude-fix icon Work "C:\path\to\company-logo.png"
claude-fix icon Personal --default
claude-fix icon Personal --color "#2EA8A8" --label "P"

# Unified tray switcher (profile menu + keeps closed profiles in taskbar)
claude-fix tray start
claude-fix tray autostart on
```

### Backups (`export` / `import`)

```powershell
# Export a profile (or the default Claude Desktop profile) to a .zip backup
claude-fix export Work "C:\Backups\work.zip"
claude-fix export --default "C:\Backups\default.zip"

# Restore into a new profile or back to default Claude Desktop
claude-fix import "C:\Backups\default.zip" Personal
claude-fix import "C:\Backups\work.zip" --default --replace --backup
```

### WSL2 Sandbox ("The Glass Room")

```powershell
# First-time only if WSL2 isn't installed yet (Admin + reboot)
claude-fix sandbox install-wsl

# Guided WSL2 sandbox setup or manual init
claude-fix setup --sandbox
claude-fix sandbox init

# Create and manage sandboxed profiles
claude-fix create Work --sandbox
claude-fix sandbox list
claude-fix sandbox status --probe
claude-fix sandbox install-cli       # Install Linux Claude Code CLI inside the sandbox
claude-fix sandbox update
claude-fix sandbox reset-notice      # Re-enable the WSLg launch notice dialog

# Opt-in single-folder mounts
claude-fix sandbox mount "C:\Projects\my-app"
claude-fix sandbox unmount "C:\Projects\my-app"
```

> **Built-in help & full CLI reference:** Run `claude-fix <command> [subcommand] --help` for options and examples, `claude-fix help --all` for every command and flag at once, or see **[docs/CLI.md](docs/CLI.md)**.

---

## Using with Claude Code CLI (Multiple Accounts)

- By default, Claude Code CLI stores credentials, settings, and MCP config in a single `~/.claude` folder—requiring logout/login to switch accounts.
- Pairing a profile assigns a dedicated `CLAUDE_CONFIG_DIR`, creates a `claude-<slug>` command on `PATH`, and passes the same `CLAUDE_CONFIG_DIR` into that profile's Claude Desktop window.

### 1. Pair profiles with separate config directories

```powershell
# Pair when creating new profiles
claude-fix create Work --claude-config-dir "$env:USERPROFILE\.claude-work"
claude-fix create Personal --claude-config-dir "$env:USERPROFILE\.claude-personal"

# Or pair existing profiles later
claude-fix config-dir Work "$env:USERPROFILE\.claude-work"
claude-fix config-dir Personal "$env:USERPROFILE\.claude-personal"

# WSL2 sandboxed profiles (defaults to Linux `claude` inside `claude-fix-sandbox`)
claude-fix sandbox install-cli
claude-fix config-dir WorkWsl                                    # auto: /home/claude/.claude-profiles/workwsl/claude-config
claude-fix config-dir WorkWsl "$env:USERPROFILE\.claude-work" --host  # explicit host-side CLI opt-out
```

- **Command Prompt (`cmd.exe`):** Use `%USERPROFILE%\.claude-work` instead of `$env:USERPROFILE\.claude-work`.
- **Custom CLI location:** If `claude` is not auto-detected on `PATH`, pass `--cli-path "C:\path\to\claude.exe"`.
- **WSL2 sandboxed profiles:** Pairing a `--sandbox wsl2` profile defaults to a **WSL2-native** `claude-<slug>` shim (`claude-wsl-cli.exe` → `/usr/local/bin/claude-fix-cli`) that runs Linux `claude` inside `claude-fix-sandbox`, isolates both `CLAUDE_CONFIG_DIR` and `XDG_*` per profile, shares `CLAUDE_CONFIG_DIR` with WSL2 Claude Desktop, auto-opens your Windows browser for OAuth via a sideband `https://` URL bridge, and prompts interactively before mounting an unmounted host working directory. Pass `--host "$env:USERPROFILE\.claude-work"` to explicitly opt into a Windows host CLI shim instead.

### 2. Run Claude Code CLI per account

All flags and arguments are forwarded verbatim, and your default `claude` command stays untouched:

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

### 3. Back up, restore, or unpair

```powershell
# Export both the Work Desktop profile and its paired Claude Code config
claude-fix export Work "C:\Backups\work-full.zip" --include-claude-config

# Restore both later (or on another PC)
claude-fix import "C:\Backups\work-full.zip" Work --claude-config-dir "$env:USERPROFILE\.claude-work"

# Unpair and remove the `claude-work` shim (keeps your files intact)
claude-fix config-dir Work default
```

---

## WSL2 Sandboxing & Privacy ("The Glass Room")

- **Why sandbox?** Profile folders (`--user-data-dir`) isolate accounts from *each other*, not from your Windows PC—as shown by the late-2026 **Umber Finch** (`umber-finch.bin`) fingerprinting incident (removed in `v20.3155.2`).
- **Locked-down Linux VM:** Runs official Linux Claude Desktop inside an isolated **WSL2 + WSLg** VM (`automount=false`, `interop=false`, non-root user, NAT networking)—free on **Windows 10/11 Home & Pro**.
- **Native Windows feel:** Native Windows windows, per-profile taskbar icons & pinning (replacing WSLg's generic Linux penguin icon), and seamless host-browser sign-in.
- **Quick setup:**
  - **WSL2 already installed:** `claude-fix setup --sandbox`
  - **Need WSL2 installed:** `claude-fix sandbox install-wsl` (one-time Admin install + reboot)
  - **No WSL2 / no admin rights:** Standard native mode (`claude-fix setup`) works with zero admin privileges.

[![Claude-Fix Sunday Comics: The Glass Room — Part 1 of 4: The Nosy Roommate](docs/images/wsl2-comic/page-1-nosy-roommate.jpg)](docs/WSL2-SANDBOX-COMIC.md)

**[Read all 4 pages of the Sunday Funnies comic strip (28 panels) →](docs/WSL2-SANDBOX-COMIC.md)** | **[Read the technical deep-dive & WSL2 guide →](docs/WSL2-SANDBOX.md)**

---

## Good to Know

- **Where files are stored**
  - Launchers, shims, and configuration: `%USERPROFILE%\.claude-fix`
  - Isolated profile data: `%APPDATA%\Claude-Profiles`
  - Official Claude Desktop installation: **never modified**

- **Default Apps for `claude://` links**
  - If browser sign-in or connector links open the wrong window, run `claude-fix oauth-router on --open-default-apps`.
  - Select **Claude Fix Router** under **Choose defaults by link type → `claude`**.

- **How taskbar & tray separation works**
  - Each launcher assigns a unique Windows `AppUserModelID` (`ClaudeFix.Profile.<slug>`) and `RelaunchIconResource` for separate taskbar buttons, **Pin to taskbar**, and focus-on-relaunch (both native and WSL2/WSLg profiles).
  - Native profiles also update their system tray icon and **`Claude (<Name>)`** hover tooltip.
  - Change icons anytime with `claude-fix icon <Name> ...` (updates live on running WSL2 profiles without restarting).
  - Run `claude-fix tray start` for a unified profile switcher menu that keeps closed (`X`) profiles minimized in the taskbar.

- **Why WSL2 (WSLg) windows hide the `×` button & how to close them**
  - **Protecting running agents:** Native Windows Claude Desktop always hides to the system tray on `×`, keeping active **agents**, Cowork sessions, and background tasks alive. Official Linux Claude Desktop inside WSLg has no close-to-tray mode—closing the window quits immediately and stops any running agent without warning. To match Windows safety and prevent accidental clicks, WSLg title bars display **Minimize (`—`)** and **Maximize (`□`)** only (`:minimize,maximize`).
  - **Keep agents running:** Click **`—` (Minimize)**, click the taskbar icon, or press **`Win + Down`**.
  - **Intentionally close / quit a WSLg profile:** Right-click its **Windows Taskbar icon → Close window**, press **`Ctrl + Q`** or **`Alt + F4`**, **right-click the title bar → Close**, or choose **Quit Profile** in `claude-fix launch` / `claude-fix tray`.
  - **Launch notice dialog:** Launching a WSLg profile shows a quick notice explaining this behavior with a **Don't show this notice again** checkbox (stored globally in `state.json`). Re-enable it anytime with `claude-fix sandbox reset-notice`.

- **What `.zip` backups include (and skip)**
  - **Skipped by default** (keeps archives small and Explorer-compatible): lockfiles, regenerable Chromium caches (`Cache`, `Code Cache`, `GPUCache`, `logs`, etc.), and multi-GB auto-downloaded runtimes (`vm_bundles`, `claude-code`, `claude-code-vm`).
  - **Preserved:** settings, MCP configs (`claude_desktop_config.json`), sessions, and `claude-code-sessions/`.
  - **Optional flags:** `--include-cache` for a full dump; `--include-claude-config` to also bundle a paired `CLAUDE_CONFIG_DIR`.
  - **Moving across PCs:** Same Windows user & PC restores sign-in sessions and cookies intact; a different PC or Windows account transfers settings & MCP configs cleanly while DPAPI-encrypted cookies simply prompt to sign in again. Store `.zip` backups securely.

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

- **Standalone script:** Run [uninstall.ps1](uninstall.ps1) directly (`.\uninstall.ps1 -WhatIf` to preview changes first).
- **Clean restore:** Overwritten Windows registry settings are automatically restored, shortcuts and `PATH` entries are removed, and official Claude Desktop is left untouched.
- **Advanced options:** See [DEVELOPMENT.md](DEVELOPMENT.md#uninstall-internals) for extra `uninstall.ps1` flags and registry restore internals.

---

## Development & Security

- **[docs/CLI.md](docs/CLI.md)** — Complete CLI command reference.
- **[docs/MACOS-DIFFERENCES.md](docs/MACOS-DIFFERENCES.md)** — Feature-by-feature comparison with macOS `sarhej/claude-fix`.
- **[docs/WSL2-SANDBOX.md](docs/WSL2-SANDBOX.md)** — Umber Finch (`umber-finch.bin`) technical breakdown, sandboxing comparison, Mermaid architecture diagrams, and WSL2 sandbox guide.
- **[docs/WSL2-SANDBOX-COMIC.md](docs/WSL2-SANDBOX-COMIC.md)** — 4-page Sunday Funnies ELI5 comic strip (*The Glass Room*) explaining WSL2 sandboxing.
- **[docs/WSLG_CLOSE_BUTTON.md](docs/WSLG_CLOSE_BUTTON.md)** — Design proposal for a safe Win32 overlay close (`×`) button on WSLg profile windows.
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
