# Development & Architecture

Technical specification, Windows internals, local testing, and release verification for `claude-fix-windows`.

- Looking to install and use `claude-fix`? See [README.md](README.md).
- Looking for WSL2 sandboxing & Umber Finch isolation details? See [docs/WSL2-SANDBOX.md](docs/WSL2-SANDBOX.md).
- See [PLAN.md](PLAN.md) for the phased implementation plan and CLI contract.
- See [SECURITY.md](SECURITY.md) for security controls and hardening notes.
- See [AGENTS.md](AGENTS.md) for contributor and coding-agent rules.

---

## System Architecture

```mermaid
flowchart TD
    subgraph Entry["1. User Entry Points (Windows 10/11 — No Admin)"]
        LNK["Start Menu / Desktop Shortcuts (.lnk + AppUserModelID)"]
        Browser["Browser OAuth / Connector Link (claude://...)"]
        SysTray["Windows System Tray (Switcher Menu & Labeled Icons)"]
        Terminal["PowerShell / cmd.exe (claude-fix & claude-slug)"]
    end

    subgraph Control["2. claude-fix Runtime & Control Plane (.claude-fix)"]
        Launcher["Per-Profile Launcher WinExe (launchers/claude-slug.exe + .ico + https:// URL Bridge)"]
        Router["OAuth Router WinExe (claude-router.exe + WinForms PickerForm)"]
        TrayExe["Unified Tray Switcher (claude-tray.exe)"]
        PsCli["PowerShell Control Plane (claude-fix.ps1 + 13 .psm1 modules)"]
        Shims["Claude Code CLI Shims (bin/claude-slug.cmd & .ps1)"]
    end

    subgraph Core["3. Shared C# Core, State & HKCU Registry"]
        SharedCS["Shared C# Core (ProcessLauncher, ProfileDetector, TaskbarIdentity, ConfigModels)"]
        State["Config & State JSON (config.json, state.json, registry-backup.json)"]
        Registry["HKCU Registry (ProgID ClaudeFix.Router, Classes/claude, Run, User PATH)"]
    end

    subgraph Targets["4. Official Apps (Unmodified), Isolated Storage & Optional WSL2 Sandbox"]
        ClaudeDesktop["Official Claude Desktop (MSIX claude-desktop.exe / Legacy)"]
        Profiles["Isolated Profiles (%APPDATA%/Claude-Profiles/slug — lockfile, DPAPI, MCP)"]
        WslSandbox["Optional WSL2 Sandbox (claude-fix-sandbox: Linux Claude, GNOME Keyring, Private FIFO, WSLg)"]
        ClaudeCode["Paired Claude Code CLI (Resolved claude.exe + CLAUDE_CONFIG_DIR)"]
    end

    LNK --> Launcher
    Browser -->|"claude:// %1"| Registry
    Registry --> Router
    SysTray --> TrayExe
    Terminal --> PsCli
    Terminal --> Shims

    PsCli -.->|"csc.exe compile"| Launcher
    PsCli -.->|"csc.exe compile"| Router
    PsCli -.->|"csc.exe compile"| TrayExe
    PsCli --> State
    PsCli --> Registry
    PsCli -.->|"export / import .zip"| Profiles
    PsCli -.->|"sandbox init / update / mount"| WslSandbox

    Launcher --> SharedCS
    Router --> SharedCS
    TrayExe --> SharedCS
    Router -.->|"lastUsedProfile"| State
    TrayExe -.->|"poll & settings"| State

    SharedCS -->|"Win32 args + AUMID + tray icon"| ClaudeDesktop
    SharedCS -.->|"lockfile probe"| Profiles
    SharedCS -->|"wsl.exe --exec (--url-bridge / claude://)"| WslSandbox
    WslSandbox -.->|"Validated https:// only (FIFO -> stdout)"| Launcher
    Launcher -.->|"Default Windows Browser"| Browser
    ClaudeDesktop -->|"--user-data-dir & second-instance"| Profiles
    Shims -->|"CLAUDE_CONFIG_DIR"| ClaudeCode
```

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

## Architecture: WSL2 Sandbox & One-Way `https://` Host Browser Bridge

For users who want OS-level isolation on Windows 10/11 (Home, Pro, Enterprise, and Education), `claude-fix-windows` provisions a dedicated `claude-fix-sandbox` WSL2 Linux distro (`src/PowerShell/SandboxWsl.psm1`) with `/etc/wsl.conf` hardened to `automount=false`, `interop=false`, `appendWindowsPath=false`, `systemd=true`, and non-root `default=claude`, running Anthropic's official Linux `claude-desktop` via WSLg.

- **Direct-argv invocation (`wsl.exe --exec`):** Both `Launcher/Program.cs` and `Router/Program.cs` invoke `/usr/local/bin/claude-fix-launch` via `ProcessLauncher.BuildWslSandboxArguments` (zero shell interpolation, strict slug & `claude://` validation).
- **One-way `https://`-only Host Browser Bridge (keeps `interop=false` locked):**
  - Primary profile launches pass `--url-bridge`, creating a per-PID `chmod 600` FIFO (`/run/user/<uid>/claude-fix-url-$$.fifo`) held read-write on fd `3` and relayed to `wsl.exe` stdout while `claude-desktop`'s stdout/stderr go to `/dev/null` (and fd `3` is closed in `claude-desktop`).
  - `/usr/local/bin/xdg-open` writes `__CLAUDE_FIX_OPEN_URL__:<https-url>` to `CLAUDE_FIX_URL_FIFO` (falling back to `wl-copy`/`xclip` + Zenity if launched outside `claude-<slug>.exe`).
  - `Launcher/Program.cs` (`RunWslHttpsUrlBridgeLoop`) reads stdout silently while Claude is open, validates each line with `ProcessLauncher.TryExtractOpenUrlFromBridgeLine` / `IsValidExternalHttpsUrl` (strictly `https://` only, max 4 KB, rejecting `http://`, `file://`, `ms-*`, UNC paths, quotes, angle brackets, backticks, whitespace, and control chars), rate-limits opens to 1/sec, and launches the Windows default browser (`UseShellExecute = true`).
  - When sign-in finishes in the Windows browser, `claude-router.exe` forwards the `claude://` callback one-way back into WSL2 (`--url-bridge` omitted).
- **Headless GNOME Keyring & Wayland rendering:** `claude-fix-launch` checks `busctl` for an already-unlocked `org.freedesktop.secrets` collection before setting per-profile `XDG_*` dirs, unlocks `gnome-keyring-daemon` non-interactively via `~/.claude-profiles/.keyring-pass` (`chmod 600`) when locked/stopped, and launches with `--password-store=gnome-libsecret` and `--ozone-platform=wayland`.
- **Zero-cold-boot running detection:** `ProfileDetector.GetWslRunningProfileMap` checks `wsl.exe --list --running --quiet` before issuing a single batched `/usr/local/bin/claude-fix-status` probe, avoiding waking a stopped WSL2 VM during `list`, `tray`, or `claude-router.exe` runs.

See [docs/WSL2-SANDBOX.md](docs/WSL2-SANDBOX.md) for the full threat model, sequence diagram, and everyday commands.

---

## Windows-Specific Challenges & Mitigations

### 1. Locating & Launching `Claude.exe` (MSIX vs. Standalone/Legacy)
Modern Claude Desktop on Windows ships as an **MSIX / Microsoft Store package** (required for Cowork), stored inside `C:\Program Files\WindowsApps\`. Discovery follows this priority order rather than hardcoding paths:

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
- **Argument escaping:** `.NET Framework 4.8` lacks `ProcessStartInfo.ArgumentList`, so `claude-router.exe` and launchers implement strict Win32 command-line escaping (`src/CSharp/Shared/ProcessLauncher.cs`) for forwarded `claude://` URLs and paths.
- **AV / EDR note:** Locally compiled unsigned executables may trigger Windows Defender or enterprise EDR heuristics; builds remain small, transparent, and reproducible, with optional code signing.

### 4. Running-Profile Detection
Scanning every `Claude.exe` process via WMI on each deep link is slow and cluttered by Electron helper processes (`--type=renderer`, `--type=gpu-process`, `--type=utility`, etc.) as well as bundled Claude Code subprocesses (`claude-code\...\claude.exe`) and standalone Claude Code CLI processes (`claude.exe`).

- **Mitigation:** Probe per-profile Electron `<userDataDir>\lockfile` (exclusively locked by the running profile on Windows) as the fast, deterministic primary check, and filter any process inspection by `ExecutablePath` to exclude `claude-code` / CLI binaries.

### 5. Taskbar Grouping (`AppUserModelID`) & Custom Taskbar Icons
By default, multiple Claude Desktop windows share the same MSIX `AppUserModelID` (`Claude_pzs8sxrjxfjjc!Claude`), causing Windows to collapse all profiles under one taskbar icon.

- **Mitigation:** Implemented in `src/CSharp/Shared/TaskbarIdentity.cs` (compiled into per-profile launchers, `claude-router.exe`, `claude-picker.exe`, and `claude-tray.exe`).
  - **Native profiles:** Right after launching Claude Desktop, the launcher locates the profile's visible top-level `HWND` and sets `System.AppUserModel.ID` (`ClaudeFix.Profile.<slug>`), `RelaunchCommand`, `RelaunchIconResource` (`claude-<slug>.ico,0`), and `RelaunchDisplayNameResource` (`Claude (<Name>)`) via `SHGetPropertyStoreForWindow` (using a 24-byte x64-safe `PROPVARIANT`) plus `WM_SETICON`. Verified on Windows 11 Build 26300 with MSIX `19.56994.1.0`: each profile appears as its own separate taskbar button with its custom colored badge (or `.png`/`.ico` converted via `IconGenerator.psm1`) and supports Pin to Taskbar.
  - **WSL2 sandbox profiles:** Linux `claude-desktop` hardcodes its Wayland/X11 `app_id` to `com.anthropic.Claude` (ignoring `--class` and `CHROME_DESKTOP`), causing WSLg to fall back to the generic Linux penguin icon, stamp `System.AppUserModel.PreventPinning = TRUE` on the `RAIL_WINDOW`, and group all WSL2 profiles together. Instead of modifying the Linux binary, the per-profile launcher snapshots existing `msrdc.exe` `RAIL_WINDOW` HWNDs before launch, claims the newly created `Claude (<distro>)` `RAIL_WINDOW` under a local mutex, clears `PreventPinning`, writes `Relaunch*` properties before `AppUserModelID`, refreshes the taskbar tab once via `ITaskbarList::DeleteTab`/`AddTab` (re-enabling **Pin to taskbar** on the running window), applies `WM_SETICON`, and maintains them (including live `claude-fix icon` updates) alongside the `https://` URL bridge loop. `Compiler.psm1` also stages compiled binaries and retires locked `.exe` files to `*.old` so running WSL2 launchers can be rebuilt seamlessly.

### 6. Claude Code CLI vs. MSIX App Execution Alias
Claude Desktop's MSIX App Execution Alias (`%LOCALAPPDATA%\Microsoft\WindowsApps\Claude.exe`) can shadow the standalone `claude` CLI on `PATH`.

- **Mitigation:** Generated Claude Code profile shims resolve and invoke the actual Claude Code CLI binary/script rather than bare `claude`, or guide users to disable the Desktop App Execution Alias if needed (**Settings → Apps → Advanced app settings → App execution aliases**).

### 7. Profile `.zip` Export & Import Portability (DPAPI & Safety)
`src/PowerShell/ProfileArchive.psm1` packages and restores profiles using inbox `.NET Framework 4.x` `System.IO.Compression.ZipArchive` (zero external dependencies, no 2 GB PowerShell 5.1 `Compress-Archive` ceiling):

- **Structured format & raw ZIP support:** Exports write `claude-fix-export.json` plus `user-data/` (and optional `local-appdata/`, `icon.ico`, and `claude-config/`). `claude-fix import` accepts both structured archives and plain zipped Claude profile directories (auto-stripping a single wrapper folder when present).
- **Cache & lock exclusion:** Lockfiles (`lockfile`, `Singleton*`) and NTFS reparse points are always skipped. Regenerable Chromium caches (`Cache`, `Code Cache`, `GPUCache`, `Dawn*Cache`, `GrShaderCache`, `ShaderCache`, `Crashpad`, `CacheStorage`, `ScriptCache`, `blob_storage`, `logs`) are excluded by default unless `--include-cache` is passed.
- **Safety controls:** Exports refuse to run while the target profile's `lockfile` is locked and write atomically via a temporary file. Imports validate every ZIP entry against Zip Slip path traversal and reparse-point escapes before extraction, stage into a temporary directory first, require `--replace` before overwriting an existing profile or non-empty default profile directory (optionally exporting a pre-replace backup `.zip` via `--backup` / `--backup-path`), and perform rollback-protected replacement on failure.
- **Windows DPAPI boundary:** Because Chromium encrypts `Cookies` and `safeStorage` tokens with Windows DPAPI (`os_crypt.encrypted_key` in `Local State`), importing onto the same Windows user + machine preserves active logins, whereas importing onto a different PC or Windows user preserves settings, extensions, and `claude_desktop_config.json` (MCP servers) while prompting for fresh sign-in.

---

## Runtime File Layout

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

## Uninstall Internals

The standalone zero-dependency [uninstall.ps1](uninstall.ps1) script works on both Windows PowerShell 5.1 and PowerShell 7+:

```powershell
# Preview all actions without modifying anything
.\uninstall.ps1 -WhatIf

# Uninstall and restore overwritten registry settings (keeps profile data)
.\uninstall.ps1

# Also delete profile data and the Phase 0 spike directory, and open Default Apps if needed
.\uninstall.ps1 -PurgeData -RemoveSpike -OpenDefaultApps
```

### Advanced Flags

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

All commits and PRs are validated on `windows-latest` via [.github/workflows/ci.yml](.github/workflows/ci.yml) (inbox `csc.exe` check, `PSScriptAnalyzer`, PowerShell 5.1 & 7+ syntax parsing, C# unit tests, and Pester v5 tests).

Run the checks locally on Windows:

```powershell
# Lint PowerShell scripts and modules
Invoke-ScriptAnalyzer -Path . -Recurse -Settings ./PSScriptAnalyzerSettings.psd1

# Run Pester v5 tests (uses isolated temp directories and a temporary HKCU subkey)
Invoke-Pester -Path ./tests/PowerShell
```

See [AGENTS.md](AGENTS.md) for contributor and coding-agent rules—all changes go through a **Pull Request** using [Conventional Commits](https://www.conventionalcommits.org/) for commit and PR titles.

### Publishing to WinGet (`microsoft/winget-pkgs`)

Each tagged GitHub Release (`v*`) compiles `claude-fix.exe` (`src/CSharp/Cli/Program.cs`), bundles it at the root of `claude-fix-windows-<tag>.zip`, and runs [`scripts/New-WingetManifest.ps1`](scripts/New-WingetManifest.ps1) to generate WinGet 1.10.0 portable ZIP manifests (`winget-manifests` CI artifact) with `NestedInstallerType: portable`, `RelativeFilePath: claude-fix.exe`, `ArchiveBinariesDependOnPath: true`, and the release SHA256.

To generate manifests locally for a release:

```powershell
.\scripts\New-WingetManifest.ps1 -Version 1.0.1 -InstallerSha256 <SHA256_OF_RELEASE_ZIP>
```

Then validate and submit to `microsoft/winget-pkgs` (e.g., `winget validate --manifest .\winget-manifests\manifests\s\shaztechio\ClaudeFix\1.0.1` and `wingetcreate submit`).

---

## Phase 0 Diagnostic Spike

To test profile isolation behavior on new Claude Desktop / Windows builds without touching real profiles, run [scripts/spike-isolation.ps1](scripts/spike-isolation.ps1) on a Windows 10/11 machine. It safely inspects your environment and tests two throwaway profiles inside `%TEMP%\claude-fix-spike`:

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

## Windows Manual Smoke-Test Checklist

Before cutting a release tag (`v*`), verify these end-to-end checks on a Windows 10/11 machine with Claude Desktop installed:

1. **Install & Doctor:** Run `.\install.ps1`, open a new terminal, and verify `claude-fix doctor` passes (`MsixAlias` / `claude-desktop.exe`, `csc.exe`, User `PATH`, Claude Code CLI).
2. **Simultaneous Profiles & Separate Taskbar Icons:** Run `claude-fix create Work Personal`, launch both via `claude-fix launch Work` / `claude-fix launch Personal` (or Start Menu shortcuts), verify each gets its own taskbar button with its colored badge icon, sign in with different accounts, and verify `claude-fix list` reports both `[running]`. Optionally test `claude-fix icon Work --color "#2EA8A8"` or a custom `.png` file.
3. **OAuth / Connector Routing:** Run `claude-fix oauth-router on` (selecting **Claude Fix Router** in Default Apps if prompted). Trigger a `claude://` sign-in or connector link with 1 profile running (auto-routes silently) and with 2 profiles running (DPI-aware picker dialog opens; `1–9`/`Enter`/`Esc` work).
4. **Claude Code Pairing:** Run `claude-fix config-dir Work C:\Users\<you>\.claude-work`, then run `claude-work --version` from both `cmd.exe` and PowerShell to verify `CLAUDE_CONFIG_DIR` isolation without `WindowsApps` shadowing.
5. **Clean Uninstall:** Run `claude-fix clean` (or `.\uninstall.ps1 -WhatIf` then `.\uninstall.ps1`) and confirm `HKCU\Software\Classes\claude` is restored verbatim, shortcuts/PATH are removed, and profile data is preserved unless `--purge-data` is passed.

---

## Roadmap

See [PLAN.md](PLAN.md) for the full phase breakdown and architectural invariants.

- [x] Add standalone zero-dependency uninstaller (`uninstall.ps1`) with registry backup/restore and Pester tests
- [x] Verify `--user-data-dir` + `LOCALAPPDATA` isolation, `claude-desktop.exe` alias, `lockfile`, `-- "claude://..."` forwarding, and Cowork compatibility on Windows 11 MSIX (`19.56994.1.0`)
- [x] Build `csc.exe`-compiled C# WinExe profile launcher & `claude-router.exe` with WinForms picker and safe Win32 argument escaping
- [x] Implement per-user ProgID / Default Apps registration and clean uninstall/restore
- [x] Add Start Menu / Desktop shortcut + custom `.ico` generation
- [x] Add paired Claude Code `.cmd` / `.ps1` shims (`CLAUDE_CONFIG_DIR`)
- [x] Support migrating/preserving an existing default profile (`import-default`)
- [x] Support exporting and importing profile `.zip` archives for both managed profiles and the default Claude Desktop profile (`export` / `import`)
- [x] Add per-user installer (`install.ps1`) and tagged GitHub Release workflow (`.github/workflows/release.yml`)
