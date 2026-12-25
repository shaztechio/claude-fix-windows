# claude-fix-windows

Isolated multi-profile switcher, Claude Code pairing, and `claude://` OAuth/connector link router for Claude Desktop on Windows.

Inspired by [`sarhej/claude-fix`](https://github.com/sarhej/claude-fix) (macOS).

> **Status:** v1.0 implemented — zero-dependency PowerShell + inbox `.NET Framework 4.x` C# WinExe launchers, DPI-aware `claude://` OAuth router, Claude Code CLI shims, installer, and uninstaller. See [PLAN.md](PLAN.md) for architecture details and [SECURITY.md](SECURITY.md) for security controls.

## Overview

`claude-fix-windows` lets you run multiple isolated **Claude Desktop** accounts simultaneously on Windows (for example: Work, Personal, and Client profiles), each with independent OAuth/MCP/connector sessions (Gmail, Calendar, Slack, MCP) and paired **Claude Code** configurations—without modifying or re-signing the official Claude Desktop binary.

It uses only native Windows components (**PowerShell 5.1 / 7+** + lightweight **`.NET Framework 4.x` C# WinExe** helpers compiled locally via built-in `csc.exe`) with **zero external dependencies**.

---

## Quick Start

### 1. Install (Per-User, No Admin)

Clone or download a release archive, then run [install.ps1](install.ps1) from PowerShell:

```powershell
# Install to %USERPROFILE%\.claude-fix and add %USERPROFILE%\.claude-fix\bin to User PATH
.\install.ps1

# Preview without modifying anything
.\install.ps1 -WhatIf

# Optional: also compile & register claude-router.exe immediately
.\install.ps1 -EnableOAuthRouter -OpenDefaultApps
```

Open a new terminal so the updated `PATH` takes effect, then verify your environment:

```powershell
claude-fix doctor
```

### 2. Create or Import Profiles

```powershell
# Preserve your existing signed-in Claude Desktop profile (close Claude Desktop first)
claude-fix import-default Personal

# Create new isolated profiles (custom .ico badges + silent WinExe launchers + shortcuts)
claude-fix create Work Client --no-desktop

# Create a single profile with custom badge color and paired Claude Code CLI directory
claude-fix create Work --color "#4A90D9" --claude-config-dir "%USERPROFILE%\.claude-work"
```

### 3. Enable the `claude://` OAuth & Connector Router

```powershell
# Compile & register claude-router.exe (snapshots existing registry settings first)
claude-fix oauth-router on

# If Windows Default Apps (UserChoice) is locked to Claude Desktop, open Settings to select "Claude Fix Router" once
claude-fix oauth-router on --open-default-apps

# Check router status or disable & restore registry
claude-fix oauth-router status
claude-fix oauth-router off
```

### 4. Pair Claude Code CLI (`CLAUDE_CONFIG_DIR`)

```powershell
# Pair a profile and generate claude-work.cmd / claude-work.ps1 shims in %USERPROFILE%\.claude-fix\bin
claude-fix config-dir Work "%USERPROFILE%\.claude-work"

# Launch Claude Code scoped to Work's config directory (bypasses WindowsApps alias shadowing)
claude-work

# Clear pairing and remove shims
claude-fix config-dir Work default
```

### CLI Command Reference

| Command | Description |
| :--- | :--- |
| `claude-fix create <Name...>` | Create isolated profile(s), custom `.ico`, WinExe launcher, Start Menu/Desktop `.lnk` shortcuts (`--color`, `--claude-config-dir`, `--user-data-dir`, `--isolate-localappdata`, `--no-desktop`) |
| `claude-fix import-default <Name>` | Copy existing default Claude Desktop profile (`Claude-Data` / MSIX `LocalCache` / `%APPDATA%\Claude`) into an isolated profile without altering the original |
| `claude-fix list [--json]` | List profiles, data paths, running state (via `lockfile`), last-used marker, and paired `CLAUDE_CONFIG_DIR` |
| `claude-fix status [--json]` | Show resolved Claude Desktop executable, `claude://` router status, and profile summary |
| `claude-fix config-dir <Profile> <Path\|default>` | Pair/unpair `CLAUDE_CONFIG_DIR` and generate/remove `claude-<slug>.cmd` & `.ps1` shims |
| `claude-fix oauth-router <on\|off\|status>` | Compile & register/unregister `claude-router.exe` with verbatim registry backup/restore (`--open-default-apps`, `--force-restore`) |
| `claude-fix doctor [--json]` | Diagnose Claude Desktop discovery, `csc.exe`, `claude://` / `UserChoice`, User `PATH`, Claude Code CLI shadowing, and profile ACLs |
| `claude-fix remove <Name> [--purge-data]` | Remove a profile's launcher, icon, shortcuts, shims, and config entry (preserves profile data unless `--purge-data`) |
| `claude-fix clean [--purge-data]` | Remove all `claude-fix` artifacts, shortcuts, User `PATH`, and restore registry via `uninstall.ps1` |

---

## Feature Mapping: macOS (`sarhej/claude-fix`) vs. Windows

| Feature | macOS (`claude-fix`) | Windows Equivalent |
| :--- | :--- | :--- |
| **Profile isolation** | `open -n -a Claude --args --user-data-dir=...` | `Claude.exe --user-data-dir="..."` (plus optional per-profile `LOCALAPPDATA` isolation where MSIX `Claude-Data` migration enforces a shared lock) |
| **Launchers & icons** | AppleScript `.app` bundles in `~/Applications` | Start Menu / Desktop `.lnk` shortcuts with custom `.ico` files pointing to compiled C# WinExe launcher shims |
| **Claude Code pairing** | Shell wrappers setting `CLAUDE_CONFIG_DIR` | `.cmd` / `.ps1` shims in `%USERPROFILE%\.claude-fix\bin` setting `CLAUDE_CONFIG_DIR` and invoking the Claude Code CLI directly (avoiding WindowsApps alias shadowing) |
| **OAuth / `claude://` router** | Helper `.app` registered via Launch Services | Compiled `claude-router.exe` registered via a custom ProgID (`Capabilities\URLAssociations` + `RegisteredApplications`) for Windows Default Apps, plus `HKCU\Software\Classes\claude\shell\open\command` fallback (no admin required) |
| **Profile picker dialog** | `osascript` dialog | Native WinForms picker compiled into `claude-router.exe` via inbox `.NET Framework 4.x` `csc.exe` |
| **Clean uninstall** | Built-in launcher/handler removal | Standalone `uninstall.ps1` (supports `-WhatIf`, `-PurgeData`, `-RemoveSpike`, `-OpenDefaultApps`, `-ForceRestore`) restoring overwritten registry settings from `registry-backup.json`, removing shims/shortcuts/PATH entry, and leaving official Claude binaries untouched |

---

## Architecture: `claude://` OAuth & Connector Router

When signing in or connecting an integration (Gmail, Calendar, Slack, MCP), the browser redirects to a `claude://...` deep link. The Windows router intercepts and forwards it to the intended profile in three steps:

### 1. Intercept `claude://` (Per-User, No Admin)
Register the router under `HKEY_CURRENT_USER`:
- A named ProgID under `HKCU\Software\Classes` exposed to **Settings → Apps → Default apps → Choose defaults by link type (`claude`)** via `Capabilities\URLAssociations` and `HKCU\Software\RegisteredApplications` (the durable mechanism on Windows 10/11).
- Fallback direct protocol association at `HKCU\Software\Classes\claude`:
  - `(Default)` = `"URL:Claude Protocol"`
  - `URL Protocol` (String Value) = `""`
  - `shell\open\command` `(Default)` = `"%USERPROFILE%\.claude-fix\claude-router.exe" "%1"`

### 2. Detect & Select the Target Profile
When invoked with the callback URL as `%1`, `claude-router.exe`:
- Inspects active profiles using main Electron browser processes (excluding `--type=renderer`/`gpu-process`/etc.), per-profile Electron `lockfile` probes, or launcher-held named mutexes—avoiding slow WMI scans across child processes.
- Auto-routes immediately if exactly one profile is running.
- Displays a native WinForms picker dialog if multiple profiles are active, preselecting the last-used profile from `state.json`.

### 3. Forward to the Running Electron Window
The router launches Claude Desktop with the target profile's `--user-data-dir` (and isolated `LOCALAPPDATA` if enabled for that profile) plus the callback URL:

```cmd
"C:\Path\To\claude-desktop.exe" --user-data-dir="%APPDATA%\Claude-Profiles\Work" -- "claude://oauth/callback?..."
```

Arguments are passed from C# using strict Win32 command-line escaping (never through `.cmd`/`.bat` parsing). Because Electron's `requestSingleInstanceLock()` is keyed to the user data directory, the brief secondary process hands the `claude://` URL to that specific profile window via Electron's `second-instance` event and exits. Other running profiles remain untouched.

---

## Windows-Specific Challenges & Mitigations

### 1. Locating & Launching `Claude.exe` (MSIX vs. Standalone/Legacy)
Modern Claude Desktop on Windows ships as an **MSIX / Microsoft Store package** (required for Cowork), stored inside `C:\Program Files\WindowsApps\`. Discovery should follow this priority order rather than hardcoding paths:

1. **MSIX App Execution Alias** (preferred for preserving MSIX package identity and Cowork while forwarding arguments):
   `%LOCALAPPDATA%\Microsoft\WindowsApps\claude-desktop.exe` (current MSIX builds; falls back to `Claude.exe` on older builds, or aliases declared in `AppxManifest.xml`)
2. **MSIX package lookup** (sorted by version descending; note `C:\Program Files\WindowsApps` ACLs and potential loss of MSIX package identity if invoked directly):
   ```powershell
   $pkg = Get-AppxPackage *Claude* | Sort-Object Version -Descending | Select-Object -First 1
   $claudeExe = Join-Path $pkg.InstallLocation "app\Claude.exe"
   ```
3. **Legacy / standalone installer fallback** (sorted by version descending):
   `%LOCALAPPDATA%\AnthropicClaude\app-*\Claude.exe`
4. **Manual path override** in `config.json`.

> **Note on `Claude-Data` migration:** Earlier MSIX builds (`v2.42304.x` / `v3.1623.0`) redirected storage to `%LOCALAPPDATA%\Claude-Data\<package-family>`. Phase 0 testing on current MSIX builds (`v19.56994.1.0`) confirmed that passing `--user-data-dir` via `claude-desktop.exe` stays in the chosen folder (`stay_chosen_folder`) with Cowork active and no `LOCALAPPDATA` override needed; per-profile `--isolate-localappdata` remains available as an opt-in fallback for older builds.

### 2. `claude://` Protocol Ownership & Windows `UserChoice`
Electron calls `app.setAsDefaultProtocolClient('claude')` on startup, and the MSIX manifest also declares `claude://`. On Windows 10/11, once `HKCU\Software\Microsoft\Windows\Shell\Associations\UrlAssociations\claude\UserChoice` is set (protected by a cryptographic hash and `UCPD.sys` on Windows 11 24H2+), rewriting `HKCU\Software\Classes\claude` alone has no effect.

- **Mitigation:** Register a proper ProgID + `RegisteredApplications` entry so the user can select `claude-router.exe` once in **Settings → Apps → Default apps → Choose defaults by link type (`claude`)** as the primary durable mechanism. As a secondary safeguard for non-`UserChoice` installs, launchers can re-assert `HKCU\Software\Classes\claude` after startup.

### 3. Silent Execution, Compiler Compatibility & Security
Raw `.bat` or `.ps1` wrappers flash a console window on every launch and expose `%1` callback URLs to `cmd.exe` metacharacter injection risks.

- **Mitigation:** Compile tiny C# WinExe helpers using inbox `.NET Framework 4.x`:
  ```cmd
  %WINDIR%\Microsoft.NET\Framework64\v4.0.30319\csc.exe /target:winexe ...
  ```
  This avoids PowerShell's `Add-Type -OutputAssembly`, which was removed in PowerShell 7+.
- **Argument escaping:** `.NET Framework 4.8` lacks `ProcessStartInfo.ArgumentList`, so `claude-router.exe` must implement strict Win32 command-line escaping for forwarded `claude://` URLs and paths.
- **AV / EDR note:** Locally compiled unsigned executables may trigger Windows Defender or enterprise EDR heuristics; builds should remain small, transparent, and reproducible, with optional code signing.

### 4. Running-Profile Detection
Scanning every `Claude.exe` process via WMI on each deep link is slow and cluttered by Electron helper processes (`--type=renderer`, `--type=gpu-process`, `--type=utility`, etc.) as well as bundled Claude Code subprocesses (`claude-code\...\claude.exe`) and standalone Claude Code CLI processes (`claude.exe`).

- **Mitigation:** Probe per-profile Electron `<userDataDir>\lockfile` (exclusively locked by the running profile on Windows) as the fast, deterministic primary check, and filter any process inspection by `ExecutablePath` to exclude `claude-code` / CLI binaries.

### 5. Taskbar Grouping (`AppUserModelID`)
Separate Start Menu and Desktop shortcuts with custom `.ico` icons work out of the box, but Electron/MSIX may override shortcut `AppUserModelID` values at runtime and group all windows under one taskbar button.

- **Mitigation:** Disabling taskbar combining in Windows Taskbar Settings is the most reliable way to keep profile windows visually separate.

### 6. Claude Code CLI vs. MSIX App Execution Alias
Claude Desktop's MSIX App Execution Alias (`%LOCALAPPDATA%\Microsoft\WindowsApps\Claude.exe`) can shadow the standalone `claude` CLI on `PATH`.

- **Mitigation:** Generated Claude Code profile shims should resolve and invoke the actual Claude Code CLI binary/script rather than bare `claude`, or guide users to disable the Desktop App Execution Alias if needed (**Settings → Apps → Advanced app settings → App execution aliases**).

---

## Planned Layout

```text
%USERPROFILE%\.claude-fix\
├── claude-router.exe        # C# WinExe OAuth/connector router + WinForms picker
├── launchers\               # Per-profile C# WinExe launchers + custom .ico files
├── bin\                     # Paired Claude Code .cmd / .ps1 shims (CLAUDE_CONFIG_DIR)
├── config.json              # Profile definitions and optional executable overrides
├── registry-backup.json     # Snapshot of pre-existing registry keys/values for clean restore on uninstall
└── state.json               # Last-used profile state

%APPDATA%\Claude-Profiles\
└── <profile-name>\          # Isolated --user-data-dir (and optional LocalAppData/)
```

---

## Phase 0 Diagnostic Spike

Before finalizing profile isolation defaults, run [scripts/spike-isolation.ps1](scripts/spike-isolation.ps1) on a Windows 10/11 machine with Claude Desktop installed. It safely inspects your environment without modifying your real profile and tests two throwaway profiles inside `%TEMP%\claude-fix-spike`:

```powershell
# 1. Read-only environment, discovery, and claude:// registry inspection
.\scripts\spike-isolation.ps1 -Mode Inspect

# 2. Test two throwaway profiles with --user-data-dir only
.\scripts\spike-isolation.ps1 -Mode LaunchTest

# 3. Close the spike window(s), then test per-profile LOCALAPPDATA + claude:// second-instance forwarding
.\scripts\spike-isolation.ps1 -Mode LaunchTest -IsolateLocalAppData -TestSecondInstance

# 4. After closing both spike windows, remove temporary files
.\scripts\spike-isolation.ps1 -Mode Cleanup
```

- Use `-Target Alias`, `-Target MsixDirect`, or `-Target Legacy` to compare launch targets explicitly (defaults to `Auto`).
- Each `Inspect` / `LaunchTest` run writes a Markdown summary to `%TEMP%\claude-fix-spike\report.md`.

---

## Uninstalling

Run the standalone zero-dependency [uninstall.ps1](uninstall.ps1) script from Windows PowerShell 5.1 or PowerShell 7+:

```powershell
# Preview all actions without modifying anything
.\uninstall.ps1 -WhatIf

# Uninstall and restore overwritten registry settings (keeps profile data)
.\uninstall.ps1

# Also delete profile data and the Phase 0 spike directory, and open Default Apps if needed
.\uninstall.ps1 -PurgeData -RemoveSpike -OpenDefaultApps
```

### Flags

| Flag | Description |
| :--- | :--- |
| `-WhatIf` | Preview registry, shortcut, `PATH`, and folder changes without applying them |
| `-PurgeData` | Delete `%APPDATA%\Claude-Profiles` and any custom `userDataDir` / `localAppDataDir` recorded in `config.json` (preserved by default) |
| `-RemoveSpike` | Remove `%TEMP%\claude-fix-spike` if present |
| `-OpenDefaultApps` | Open `ms-settings:defaultapps` when Windows `UserChoice` / `UserChoiceLatest` still points to `ClaudeFix.Router` |
| `-ForceRestore` | Restore backed-up `Classes\claude` entries even if another application overwrote `Classes\claude\shell\open\command` after install |
| `-Force` | Proceed with directory deletion even if running-process enumeration via CIM/WMI fails (by default, deletion fails closed) |
| `-SkipRegistry` | Skip registry unregister and restore steps |
| `-SkipShortcuts` | Skip removing Start Menu / Desktop shortcuts |
| `-SkipUserPath` | Skip removing `%USERPROFILE%\.claude-fix\bin` from User `PATH` |

### Safety & Registry Restore Behavior

- **Verbatim restore:** Reads `%USERPROFILE%\.claude-fix\registry-backup.json` and `config.json` **before** removing `%USERPROFILE%\.claude-fix`. Restores pre-existing overwritten keys/values verbatim, deletes unbacked-up values added after install, and removes keys marked `existed: false`.
- **Third-party handler protection:** If `HKCU\Software\Classes\claude\shell\open\command` now points to another app (not `claude-router.exe`), `uninstall.ps1` leaves it untouched unless `-ForceRestore` is passed. If no backup file exists, it only removes `HKCU\Software\Classes\claude` when it points to `claude-router.exe`.
- **ProgID & Windows Default Apps:** Always removes exclusively owned `HKCU\Software\Classes\ClaudeFix.Router` and `HKCU\Software\ClaudeFix` keys (and removes `RegisteredApplications\ClaudeFix` if not backed up as pre-existing). Because Windows protects `UserChoice` / `UserChoiceLatest` hashes, it warns if `ClaudeFix.Router` is still selected in Default Apps and prints steps to re-select Claude Desktop (or opens `ms-settings:defaultapps` with `-OpenDefaultApps`).
- **Scoped cleanup & lock guards:** Removes only Start Menu / Desktop `.lnk` shortcuts targeting `%USERPROFILE%\.claude-fix`, cleans `%USERPROFILE%\.claude-fix\bin` from User `PATH`, preserves profile data unless `-PurgeData` is passed, and skips deleting any directory still referenced by a running `Claude.exe` or `claude-router.exe` process.

---

## Development & Testing

All commits and PRs are validated on `windows-latest` via [.github/workflows/ci.yml](.github/workflows/ci.yml) (inbox `csc.exe` check, `PSScriptAnalyzer`, PowerShell 5.1 & 7+ syntax parsing, and Pester v5 tests).

Run the same checks locally on Windows:

```powershell
# Lint PowerShell scripts and modules
Invoke-ScriptAnalyzer -Path . -Recurse -Settings ./PSScriptAnalyzerSettings.psd1

# Run Pester v5 tests (uses isolated temp directories and a temporary HKCU subkey)
Invoke-Pester -Path ./tests/PowerShell
```

See [AGENTS.md](AGENTS.md) for contributor and coding-agent rules—all changes go through a **Pull Request** using [Conventional Commits](https://www.conventionalcommits.org/) for commit and PR titles.

---

## Windows Manual Smoke-Test Checklist

Before cutting a release tag (`v*`), verify these end-to-end checks on a Windows 10/11 machine with Claude Desktop installed:

1. **Install & Doctor:** Run `.\install.ps1`, open a new terminal, and verify `claude-fix doctor` passes (`MsixAlias` / `claude-desktop.exe`, `csc.exe`, User `PATH`, Claude Code CLI).
2. **Simultaneous Profiles:** Run `claude-fix create Work Personal`, launch both from Start Menu shortcuts, sign in with different accounts, and verify `claude-fix list` reports both `[running]`.
3. **OAuth / Connector Routing:** Run `claude-fix oauth-router on` (selecting **Claude Fix Router** in Default Apps if prompted). Trigger a `claude://` sign-in or connector link with 1 profile running (auto-routes silently) and with 2 profiles running (DPI-aware picker dialog opens; `1–9`/`Enter`/`Esc` work).
4. **Claude Code Pairing:** Run `claude-fix config-dir Work C:\Users\<you>\.claude-work`, then run `claude-work --version` from both `cmd.exe` and PowerShell to verify `CLAUDE_CONFIG_DIR` isolation without `WindowsApps` shadowing.
5. **Clean Uninstall:** Run `claude-fix clean` (or `.\uninstall.ps1 -WhatIf` then `.\uninstall.ps1`) and confirm `HKCU\Software\Classes\claude` is restored verbatim, shortcuts/PATH are removed, and profile data is preserved unless `--purge-data` is passed.

---

## Roadmap

See [PLAN.md](PLAN.md) for detailed architecture, CLI commands, and phase breakdown.

- [x] Add standalone zero-dependency uninstaller (`uninstall.ps1`) with registry backup/restore and Pester tests
- [x] Verify `--user-data-dir` + `LOCALAPPDATA` isolation, `claude-desktop.exe` alias, `lockfile`, `-- "claude://..."` forwarding, and Cowork compatibility on Windows 11 MSIX (`19.56994.1.0`)
- [x] Build `csc.exe`-compiled C# WinExe profile launcher & `claude-router.exe` with WinForms picker and safe Win32 argument escaping
- [x] Implement per-user ProgID / Default Apps registration and clean uninstall/restore
- [x] Add Start Menu / Desktop shortcut + custom `.ico` generation
- [x] Add paired Claude Code `.cmd` / `.ps1` shims (`CLAUDE_CONFIG_DIR`)
- [x] Support migrating/preserving an existing default profile (`import-default`)
- [x] Add per-user installer (`install.ps1`) and tagged GitHub Release workflow (`.github/workflows/release.yml`)

---

## Credits

Inspired by [`sarhej/claude-fix`](https://github.com/sarhej/claude-fix) for the original macOS multi-profile architecture and `claude://` OAuth router concept.

---

## License

Licensed under the [MIT License](LICENSE). Copyright (c) 2026 Shazron Abdullah (shaztechio).
