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
        WslCliExe["WSL2 CLI Proxy (claude-wsl-cli.exe + Sideband https:// Bridge)"]
        PsCli["PowerShell Control Plane (claude-fix.ps1 + 13 .psm1 modules)"]
        Shims["Claude Code CLI Shims (bin/claude-slug.cmd & .ps1)"]
    end

    subgraph Core["3. Shared C# Core, State & HKCU Registry"]
        SharedCS["Shared C# Core (ProcessLauncher, ProfileDetector, TaskbarIdentity, WslCliHelper, ConfigModels)"]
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
    PsCli -.->|"csc.exe compile"| WslCliExe
    PsCli --> State
    PsCli --> Registry
    PsCli -.->|"export / import .zip"| Profiles
    PsCli -.->|"sandbox init / update / mount"| WslSandbox

    Launcher --> SharedCS
    Router --> SharedCS
    TrayExe --> SharedCS
    WslCliExe --> SharedCS
    Router -.->|"lastUsedProfile"| State
    TrayExe -.->|"poll & settings"| State

    SharedCS -->|"Win32 args + AUMID + tray icon"| ClaudeDesktop
    SharedCS -.->|"lockfile probe"| Profiles
    SharedCS -->|"wsl.exe --exec (--url-bridge / claude:// / claude-fix-cli)"| WslSandbox
    WslSandbox -.->|"Validated https:// only (FIFO -> stdout)"| Launcher
    WslSandbox -.->|"Sideband https:// FIFO (claude-fix-url-relay)"| WslCliExe
    Launcher -.->|"Default Windows Browser"| Browser
    WslCliExe -.->|"Default Windows Browser"| Browser
    ClaudeDesktop -->|"--user-data-dir & second-instance"| Profiles
    Shims -->|"CLAUDE_CONFIG_DIR (native / --host)"| ClaudeCode
    Shims -->|"--profile slug (WSL2 default)"| WslCliExe
```

---

## Feature Mapping: macOS (`sarhej/claude-fix`) vs. Windows

| Feature | macOS (`claude-fix`) | Windows Equivalent |
| :--- | :--- | :--- |
| **Profile isolation** | `open -n -a Claude --args --user-data-dir=...` | `claude-desktop.exe --user-data-dir="..."` (plus optional per-profile `LOCALAPPDATA` isolation for older MSIX builds) |
| **Launchers & icons** | AppleScript `.app` bundles in `~/Applications` | Start Menu / Desktop `.lnk` shortcuts + custom `.ico` files pointing to compiled C# WinExe launchers |
| **Claude Code pairing** | Shell wrappers setting `CLAUDE_CONFIG_DIR` | `.cmd` / `.ps1` shims in `%USERPROFILE%\.claude-fix\bin` invoking the resolved Claude Code CLI directly |
| **OAuth / `claude://` router** | Helper `.app` registered via Launch Services | `claude-router.exe` via custom ProgID (`Capabilities\URLAssociations` + `RegisteredApplications`) + `HKCU\Software\Classes\claude` fallback |
| **Profile picker dialog** | `osascript` dialog | Native WinForms picker compiled into `claude-router.exe` via inbox `.NET Framework 4.x` `csc.exe` |
| **Clean uninstall** | Built-in launcher/handler removal | Standalone `uninstall.ps1` (`-WhatIf`, `-PurgeData`, `-RemoveSpike`, `-OpenDefaultApps`, `-ForceRestore`) with verbatim `registry-backup.json` restore |

---

## Architecture: `claude://` OAuth & Connector Router

When signing in or connecting an integration (Gmail, Calendar, Slack, MCP), the browser redirects to a `claude://...` deep link. The Windows router handles it in three steps:

### 1. Intercept `claude://` (Per-User, No Admin)
Register the router under `HKEY_CURRENT_USER`:
- **Windows Default Apps ProgID (durable on Windows 10/11):** Named ProgID under `HKCU\Software\Classes` exposed to **Settings → Apps → Default apps → Choose defaults by link type (`claude`)** via `Capabilities\URLAssociations` and `HKCU\Software\RegisteredApplications`.
- **Fallback direct protocol association (`HKCU\Software\Classes\claude`):**
  - `(Default)` = `"URL:Claude Protocol"`
  - `URL Protocol` (String Value) = `""`
  - `shell\open\command` `(Default)` = `"%USERPROFILE%\.claude-fix\claude-router.exe" "%1"`

### 2. Detect & Select the Target Profile
When invoked with the callback URL as `%1`, `claude-router.exe`:
- Inspects active profiles via Electron `lockfile` probes, main browser processes (excluding `--type=renderer`/`gpu-process`/etc.), or launcher-held named mutexes—avoiding slow WMI scans across child processes.
- Auto-routes immediately when exactly one profile is running.
- Displays a native WinForms picker dialog when multiple profiles are active, preselecting the last-used profile from `state.json`.

### 3. Forward to the Running Electron Window
The router launches Claude Desktop with the target profile's `--user-data-dir` (and isolated `LOCALAPPDATA` if enabled) plus the callback URL:

```cmd
"C:\Path\To\claude-desktop.exe" --user-data-dir="%APPDATA%\Claude-Profiles\Work" -- "claude://oauth/callback?..."
```

- **Strict escaping:** Arguments are passed from C# using Win32 `CommandLineToArgvW` escaping (never `.cmd`/`.bat` parsing).
- **Single-instance handoff:** Electron keys `requestSingleInstanceLock()` to `--user-data-dir`, so the brief secondary process hands the `claude://` URL to that specific window via `second-instance` and exits.
- **No collateral impact:** Other running profiles remain untouched.

---

## Architecture: WSL2 Sandbox & One-Way `https://` Host Browser Bridge

Provides OS-level isolation on **Windows 10/11 (Home, Pro, Enterprise, Education)** via a dedicated `claude-fix-sandbox` WSL2 distro (`src/PowerShell/SandboxWsl.psm1`) running Anthropic's official Linux `claude-desktop` over WSLg.

- **Hardened `/etc/wsl.conf`:** `automount=false`, `interop=false`, `appendWindowsPath=false`, `systemd=true`, non-root `default=claude`.
- **Direct-argv invocation (`wsl.exe --exec`):**
  - `Launcher/Program.cs` and `Router/Program.cs` invoke `/usr/local/bin/claude-fix-launch` via `ProcessLauncher.BuildWslSandboxArguments`.
  - Zero shell interpolation; strict profile slug and `claude://` URI validation.
- **One-way `https://`-only Host Browser Bridge (keeps `interop=false` locked):**
  - Primary launches pass `--url-bridge`, creating a per-PID `chmod 600` FIFO (`/run/user/<uid>/claude-fix-url-$$.fifo`) held read-write on fd `3` and relayed to `wsl.exe` stdout.
  - `claude-desktop`'s stdout/stderr go to `/dev/null` and fd `3` is closed inside `claude-desktop` so app logs never mix with bridge directives.
  - `/usr/local/bin/xdg-open` writes `__CLAUDE_FIX_OPEN_URL__:<https-url>` to `CLAUDE_FIX_URL_FIFO` (falling back to `wl-copy`/`xclip` + Zenity if launched outside `claude-<slug>.exe`).
  - `Launcher/Program.cs` (`RunWslHttpsUrlBridgeLoop`) reads stdout silently, validates lines via `TryExtractOpenUrlFromBridgeLine` / `IsValidExternalHttpsUrl` (`https://` only, max 4 KB, rejecting `http://`, `file://`, `ms-*`, UNC paths, quotes, angle brackets, backticks, whitespace, and control chars), rate-limits to 1 open/sec, and opens the Windows default browser (`UseShellExecute = true`).
  - When sign-in completes, `claude-router.exe` forwards the `claude://` callback one-way back into WSL2 (`--url-bridge` omitted).
- **Headless GNOME Keyring & Wayland rendering:**
  - Checks `busctl` for an already-unlocked `org.freedesktop.secrets` collection before applying per-profile `XDG_*` paths.
  - Unlocks `gnome-keyring-daemon` non-interactively via `~/.claude-profiles/.keyring-pass` (`chmod 600`) when locked/stopped.
  - Launches with `--password-store=gnome-libsecret` and `--ozone-platform=wayland`.
- **Zero-cold-boot running detection:**
  - `ProfileDetector.GetWslRunningProfileMap` checks `wsl.exe --list --running --quiet` before issuing a single batched `/usr/local/bin/claude-fix-status` probe.
  - Avoids waking a stopped WSL2 VM during `list`, `tray`, or `claude-router.exe` runs.
- **WSL2-Native Claude Code CLI Shims (`WslCli/Program.cs` + `WslCliHelper.cs`):**
  - WSL2 profiles paired via `claude-fix config-dir <Profile>` default to `claudeShimMode: "wsl2"` with `wslClaudeConfigDir` (`/home/<user>/.claude-profiles/<slug>/claude-config`), compiling `claude-wsl-cli.exe` and delegating `bin\claude-<slug>.cmd`/`.ps1` to it.
  - `claude-fix-launch` accepts `--config-dir` so Linux Claude Desktop and Linux Claude Code CLI share the same per-profile `CLAUDE_CONFIG_DIR`, while `/usr/local/bin/claude-fix-cli` also isolates `XDG_CONFIG_HOME`, `XDG_CACHE_HOME`, and `XDG_DATA_HOME` under `/home/<user>/.claude-profiles/<slug>/xdg/`.
  - Runs a quiet background sideband relay (`/usr/local/bin/claude-fix-url-relay` over a per-session `0600` FIFO) so `xdg-open` auto-opens your Windows browser for OAuth while keeping `claude`'s interactive ConPTY TTY completely unredirected.
  - Supports longest-prefix mapping of saved `sandbox.mounts` (auto-remounting after VM restart) and interactive confirmation-gated auto-mounting (session RW/RO with non-lazy `EBUSY`-safe unmount on exit, or persistent save) with host-side safety checks (`IsSafeHostAutoMountPath`) and `.git` repo-root detection.

See [docs/WSL2-SANDBOX.md](docs/WSL2-SANDBOX.md) for the full threat model, sequence diagram, and everyday commands.

---

## Windows-Specific Challenges & Mitigations

### 1. Locating & Launching `Claude.exe` (MSIX vs. Standalone/Legacy)
Modern Claude Desktop ships as an **MSIX / Microsoft Store package** (required for Cowork) inside `C:\Program Files\WindowsApps\`. Discovery uses a priority chain instead of hardcoded paths:

1. **MSIX App Execution Alias (preferred — preserves MSIX identity & Cowork):**
   `%LOCALAPPDATA%\Microsoft\WindowsApps\claude-desktop.exe` (falls back to `Claude.exe` on older builds or aliases declared in `AppxManifest.xml`).
2. **MSIX package lookup (sorted by version descending; subject to `WindowsApps` ACLs and potential loss of MSIX identity):**
   ```powershell
   $pkg = Get-AppxPackage *Claude* | Sort-Object Version -Descending | Select-Object -First 1
   $claudeExe = Join-Path $pkg.InstallLocation "app\Claude.exe"
   ```
3. **Legacy / standalone installer fallback (sorted by version descending):**
   `%LOCALAPPDATA%\AnthropicClaude\app-*\Claude.exe`
4. **Manual path override** in `config.json`.

**Note on `Claude-Data` migration:**
- Earlier MSIX builds (`v2.42304.x` / `v3.1623.0`) redirected storage to `%LOCALAPPDATA%\Claude-Data\<package-family>`.
- Phase 0 testing on current MSIX builds (`v19.56994.1.0`) confirmed `--user-data-dir` via `claude-desktop.exe` stays in the chosen folder (`stay_chosen_folder`) with Cowork active and no `LOCALAPPDATA` override needed.
- Per-profile `--isolate-localappdata` remains available as an opt-in fallback for older builds.

### 2. `claude://` Protocol Ownership & Windows `UserChoice`
- **Problem:**
  - Electron calls `app.setAsDefaultProtocolClient('claude')` on startup, and the MSIX manifest also declares `claude://`.
  - Once Windows sets `HKCU\Software\Microsoft\Windows\Shell\Associations\UrlAssociations\claude\UserChoice` (protected by a hash and `UCPD.sys` on Windows 11 24H2+), rewriting `HKCU\Software\Classes\claude` alone has no effect.
- **Mitigation:**
  - Register a proper ProgID + `RegisteredApplications` entry so users select `claude-router.exe` once in **Settings → Apps → Default apps → Choose defaults by link type (`claude`)**.
  - On non-`UserChoice` installs, launchers can re-assert `HKCU\Software\Classes\claude` after startup as a secondary safeguard.

### 3. Silent Execution, Compiler Compatibility & Security
- **Problem:** Raw `.bat`/`.ps1` wrappers flash a console window on every launch and expose `%1` callback URLs to `cmd.exe` metacharacter injection.
- **Mitigation:**
  - Compile tiny C# WinExe helpers directly with inbox `.NET Framework 4.x`:
    ```cmd
    %WINDIR%\Microsoft.NET\Framework64\v4.0.30319\csc.exe /target:winexe ...
    ```
  - Avoids PowerShell's `Add-Type -OutputAssembly` (removed in PowerShell 7+).
  - Implement strict Win32 command-line escaping (`src/CSharp/Shared/ProcessLauncher.cs`) since `.NET Framework 4.8` lacks `ProcessStartInfo.ArgumentList`.
  - Locally compiled unsigned executables stay small, transparent, and reproducible (optional code signing if Defender/EDR heuristics alert).

### 4. Running-Profile Detection
- **Problem:** WMI scans across `Claude.exe` are slow and cluttered by Electron helper processes (`--type=renderer`, `--type=gpu-process`, `--type=utility`) plus bundled `claude-code\...\claude.exe` and standalone Claude Code CLI processes.
- **Mitigation:**
  - Probe each profile's Electron `<userDataDir>\lockfile` (exclusively locked while running on Windows) as the fast, deterministic primary check.
  - Filter any fallback process inspection by `ExecutablePath` to exclude `claude-code` / CLI binaries.

### 5. Taskbar Grouping (`AppUserModelID`) & Custom Taskbar Icons
- **Problem:** Multiple Claude Desktop windows share the same MSIX `AppUserModelID` (`Claude_pzs8sxrjxfjjc!Claude`), collapsing all profiles under one taskbar icon.
- **Mitigation (`src/CSharp/Shared/TaskbarIdentity.cs` — compiled into launchers, `claude-router.exe`, `claude-picker.exe`, and `claude-tray.exe`):**
  - **Native profiles** *(verified on Windows 11 Build 26300, MSIX `19.56994.1.0`)*:
    - Locates the profile's visible top-level `HWND` right after launch.
    - Sets `System.AppUserModel.ID` (`ClaudeFix.Profile.<slug>`), `RelaunchCommand`, `RelaunchIconResource` (`claude-<slug>.ico,0`), and `RelaunchDisplayNameResource` (`Claude (<Name>)`) via `SHGetPropertyStoreForWindow` (using a 24-byte x64-safe `PROPVARIANT`) plus `WM_SETICON`.
    - Gives each profile a separate taskbar button, custom badge/image icon (`IconGenerator.psm1`), and **Pin to taskbar** support.
  - **WSL2 sandbox profiles:**
    - Linux `claude-desktop` hardcodes its Wayland/X11 `app_id` to `com.anthropic.Claude` (ignoring `--class` and `CHROME_DESKTOP`), causing WSLg to fall back to the Linux penguin icon, stamp `System.AppUserModel.PreventPinning = TRUE` on `RAIL_WINDOW`, and group all WSL2 profiles together.
    - Without modifying the Linux binary, the per-profile launcher snapshots existing `msrdc.exe` `RAIL_WINDOW` HWNDs before launch and claims the newly created `Claude (<distro>)` window under a local mutex.
    - Clears `PreventPinning`, writes `Relaunch*` properties before `AppUserModelID`, refreshes the taskbar tab once via `ITaskbarList::DeleteTab` / `AddTab` (re-enabling **Pin to taskbar**), and applies `WM_SETICON`.
    - Maintains window identity (including live `claude-fix icon` updates) alongside the `https://` URL bridge loop.
    - `Compiler.psm1` stages compiled binaries and retires locked `.exe` files to `*.old` so running WSL2 launchers rebuild cleanly.

### 6. Claude Code CLI vs. MSIX App Execution Alias
- **Problem:** Claude Desktop's MSIX App Execution Alias (`%LOCALAPPDATA%\Microsoft\WindowsApps\Claude.exe`) can shadow the standalone `claude` CLI on `PATH`.
- **Mitigation:**
  - Generated `claude-<slug>` shims resolve and invoke the actual Claude Code CLI binary/script directly instead of bare `claude`.
  - Users can also disable the Desktop alias in **Settings → Apps → Advanced app settings → App execution aliases**.

### 7. Profile `.zip` Export & Import Portability (DPAPI & Safety)
`src/PowerShell/ProfileArchive.psm1` uses inbox `.NET Framework 4.x` `System.IO.Compression.ZipArchive` (zero external dependencies, no 2 GB PowerShell 5.1 `Compress-Archive` limit):

- **Structured format & raw ZIP support**
  - Exports write `claude-fix-export.json` plus `user-data/` (and optional `local-appdata/`, `icon.ico`, `claude-config/`).
  - `claude-fix import` accepts both structured archives and plain zipped Claude profile directories (auto-stripping a single wrapper folder when present).
- **Cache & lock exclusion**
  - Lockfiles (`lockfile`, `Singleton*`) and NTFS reparse points are always skipped.
  - Regenerable Chromium caches (`Cache`, `Code Cache`, `GPUCache`, `Dawn*Cache`, `GrShaderCache`, `ShaderCache`, `Crashpad`, `CacheStorage`, `ScriptCache`, `blob_storage`, `logs`) are skipped by default unless `--include-cache` is passed.
- **Safety controls**
  - Exports refuse to run while the target `lockfile` is locked and write atomically via a temporary file.
  - Imports validate every entry against Zip Slip traversal and reparse-point escapes, stage to a temp directory first, require `--replace` before overwriting (optional `--backup` / `--backup-path`), and roll back on failure.
- **Windows DPAPI boundary**
  - Chromium encrypts `Cookies` and `safeStorage` tokens with Windows DPAPI (`os_crypt.encrypted_key` in `Local State`).
  - **Same Windows user + PC:** Active logins restore intact.
  - **Different PC or Windows user:** Settings, extensions, and `claude_desktop_config.json` (MCP servers) transfer cleanly; logins simply prompt to sign in again.

---

## Runtime File Layout

```text
%USERPROFILE%\.claude-fix\
├── claude-router.exe        # C# WinExe OAuth/connector router + WinForms picker
├── claude-picker.exe        # C# WinExe interactive Profile Picker dialog
├── claude-tray.exe          # C# WinExe unified system tray switcher
├── claude-wsl-cli.exe       # C# console proxy for WSL2-native Claude Code CLI shims
├── launchers\               # Per-profile C# WinExe launchers + custom .ico files
├── bin\                     # Paired Claude Code .cmd / .ps1 shims (native or WSL2)
├── sandbox\                 # Optional WSL2 sandbox distro rootfs & cache
├── config.json              # Profile definitions, sandbox mounts, and overrides
├── registry-backup.json     # Snapshot of pre-existing registry keys/values for clean restore on uninstall
└── state.json               # Last-used profile and WSLg notice state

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

- **Verbatim restore**
  - Reads `%USERPROFILE%\.claude-fix\registry-backup.json` and `config.json` **before** removing `%USERPROFILE%\.claude-fix`.
  - Restores pre-existing overwritten keys/values verbatim, deletes unbacked-up values added after install, and removes keys marked `existed: false`.
- **Third-party handler protection**
  - Leaves `HKCU\Software\Classes\claude\shell\open\command` untouched if it now points to another app (unless `-ForceRestore` is passed).
  - Without a backup file, removes `HKCU\Software\Classes\claude` only when it still points to `claude-router.exe`.
- **ProgID & Windows Default Apps**
  - Always removes exclusively owned `HKCU\Software\Classes\ClaudeFix.Router` and `HKCU\Software\ClaudeFix` keys (plus `RegisteredApplications\ClaudeFix` unless backed up as pre-existing).
  - Warns if protected `UserChoice` / `UserChoiceLatest` still points to `ClaudeFix.Router`, printing steps to re-select Claude Desktop (or opening `ms-settings:defaultapps` with `-OpenDefaultApps`).
- **Scoped cleanup & lock guards**
  - Removes only Start Menu / Desktop `.lnk` shortcuts targeting `%USERPROFILE%\.claude-fix`.
  - Removes `%USERPROFILE%\.claude-fix\bin` from User `PATH` and preserves profile data unless `-PurgeData` is passed.
  - Skips deleting any directory referenced by a running `Claude.exe` or `claude-router.exe` process.

---

## Development & Testing

- **CI checks ([.github/workflows/ci.yml](.github/workflows/ci.yml)):** Runs on `windows-latest` covering inbox `csc.exe`, `PSScriptAnalyzer`, PowerShell 5.1 & 7+ syntax checks, C# unit tests, and Pester v5 tests.
- **Contributor rules:** See [AGENTS.md](AGENTS.md)—all changes go through a **Pull Request** using [Conventional Commits](https://www.conventionalcommits.org/).

Run the checks locally on Windows:

```powershell
# Lint PowerShell scripts and modules
Invoke-ScriptAnalyzer -Path . -Recurse -Settings ./PSScriptAnalyzerSettings.psd1

# Run Pester v5 tests (uses isolated temp directories and a temporary HKCU subkey)
Invoke-Pester -Path ./tests/PowerShell
```

### Publishing to WinGet (`microsoft/winget-pkgs`)

- Each tagged GitHub Release (`v*`) compiles `claude-fix.exe` (`src/CSharp/Cli/Program.cs`) and bundles it at the root of `claude-fix-windows-<tag>.zip`.
- [`scripts/New-WingetManifest.ps1`](scripts/New-WingetManifest.ps1) generates WinGet 1.28.0 portable ZIP manifests (`winget-manifests` CI artifact) with `NestedInstallerType: portable`, `RelativeFilePath: claude-fix.exe`, `ArchiveBinariesDependOnPath: true`, and the release SHA256.

Generate manifests locally for a release:

```powershell
.\scripts\New-WingetManifest.ps1 -Version 1.0.1 -InstallerSha256 <SHA256_OF_RELEASE_ZIP>
```

Validate and submit to `microsoft/winget-pkgs` with `winget validate --manifest .\winget-manifests\manifests\s\shaztechio\ClaudeFix\1.0.1` and `wingetcreate submit`.

---

## Phase 0 Diagnostic Spike

Run [scripts/spike-isolation.ps1](scripts/spike-isolation.ps1) on a Windows 10/11 machine to test isolation on new Claude Desktop / Windows builds using throwaway profiles in `%TEMP%\claude-fix-spike`:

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

- Pass `-Target Alias`, `-Target MsixDirect`, or `-Target Legacy` to compare launch targets explicitly (defaults to `Auto`).
- Each `Inspect` / `LaunchTest` run writes a Markdown summary to `%TEMP%\claude-fix-spike\report.md`.

---

## Windows Manual Smoke-Test Checklist

Before cutting a release tag (`v*`), verify on a Windows 10/11 machine with Claude Desktop installed:

1. **Install & Doctor**
   - Run `.\install.ps1` and open a new terminal.
   - Verify `claude-fix doctor` passes (`MsixAlias` / `claude-desktop.exe`, `csc.exe`, User `PATH`, Claude Code CLI).
2. **Simultaneous Profiles & Separate Taskbar Icons**
   - Run `claude-fix create Work Personal` and launch both via `claude-fix launch` or Start Menu shortcuts.
   - Verify each gets its own taskbar button + colored badge icon, sign in with different accounts, and confirm `claude-fix list` shows both `[running]`.
   - Optionally test `claude-fix icon Work --color "#2EA8A8"` or a custom `.png` file.
3. **OAuth / Connector Routing**
   - Run `claude-fix oauth-router on` (selecting **Claude Fix Router** in Default Apps if prompted).
   - Trigger a `claude://` link with 1 profile running (auto-routes silently) and with 2 profiles running (DPI-aware picker dialog opens; `1–9` / `Enter` / `Esc` work).
4. **Claude Code Pairing**
   - Run `claude-fix config-dir Work C:\Users\<you>\.claude-work`.
   - Run `claude-work --version` from both `cmd.exe` and PowerShell to confirm `CLAUDE_CONFIG_DIR` isolation without `WindowsApps` shadowing.
5. **Clean Uninstall**
   - Run `claude-fix clean` (or `.\uninstall.ps1 -WhatIf` then `.\uninstall.ps1`).
   - Confirm `HKCU\Software\Classes\claude` is restored verbatim, shortcuts/PATH are removed, and profile data is preserved unless `--purge-data` is passed.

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
