# Implementation Plan: claude-fix-windows

Phased implementation plan for `claude-fix-windows`, modeled after [`sarhej/claude-fix`](https://github.com/sarhej/claude-fix)'s CLI ergonomics while accounting for Windows MSIX, `UserChoice`, and `.NET Framework 4.x` constraints. See [DEVELOPMENT.md](DEVELOPMENT.md) for the architecture overview and Windows-specific challenges.

---

## 1. CLI UX (Parity with `sarhej/claude-fix`)

Expose a single PowerShell entrypoint (`claude-fix`, shimmed in `%USERPROFILE%\.claude-fix\bin`):

- `claude-fix create <Name...> [--claude-config-dir <Path>] [--color <#Hex>] [--isolate-localappdata] [--no-desktop]`
  Creates isolated profile directory, generates a color-badged `.ico`, compiles a silent WinExe launcher, creates Start Menu (and optional Desktop) `.lnk` shortcuts, and optionally pairs a Claude Code CLI shim.
- `claude-fix list` / `claude-fix status`
  Lists profiles, data paths, running state, paired `CLAUDE_CONFIG_DIR`, resolved `Claude.exe`, and `claude://` handler status.
- `claude-fix config-dir <Profile> <Path|default>`
  Pairs/unpairs a profile's `CLAUDE_CONFIG_DIR` and updates its `claude-<slug>.cmd` / `.ps1` shims.
- `claude-fix oauth-router <on|off|status>`
  Compiles and registers/unregisters `claude-router.exe`, detects Windows `UserChoice` locks, and optionally opens `ms-settings:defaultapps` when one-time user selection is required.
- `claude-fix import-default <Name>`
  Copies or registers the user's existing default Claude Desktop profile so nothing is lost on adoption.
- `claude-fix export <Profile|--default> [ZipPath]` / `claude-fix import <ZipPath> [Name|--default]`
  Exports any managed profile or the default Claude Desktop profile to a `.zip` archive (excluding regenerable caches by default) and imports/restores `.zip` archives into either a managed profile or back over the default Claude Desktop profile.
- `claude-fix doctor`
  Diagnoses `Claude.exe` type (MSIX vs. legacy), `csc.exe` availability, `UserChoice` vs. `HKCU\Software\Classes\claude`, `%USERPROFILE%\.claude-fix\bin` on `PATH`, and `WindowsApps\Claude.exe` shadowing of the `claude` CLI.
- `claude-fix remove <Name> [--purge-data]` / `claude-fix clean [--purge-data]` / `uninstall.ps1`
  Removes launchers, shortcuts, shims, and registry entries (restoring any backed-up registry settings from `registry-backup.json`) while preserving profile data unless `--purge-data` / `-PurgeData` is passed.

---

## 2. Planned Repository Layout

```text
claude-fix-windows/
├── LICENSE                            # MIT License
├── SECURITY.md                        # Security policy, review findings & Phase 1-4 watchpoints
├── claude-fix.ps1                     # Main CLI dispatcher
├── install.ps1                        # Per-user installer (sets up ~/.claude-fix & PATH)
├── uninstall.ps1                      # Standalone zero-dependency uninstaller (with registry backup restore)
├── PSScriptAnalyzerSettings.psd1      # PSScriptAnalyzer rules for CI & local linting
├── scripts/
│   └── spike-isolation.ps1            # Phase 0 diagnostic script for real Windows MSIX testing
├── src/
│   ├── PowerShell/
│   │   ├── Config.psm1                # config.json / state.json schema & migration
│   │   ├── ClaudeDiscovery.psm1       # Priority discovery: Alias -> MSIX -> Legacy -> override
│   │   ├── Compiler.psm1              # Inbox .NET 4.x csc.exe wrapper (PS 5.1 & PS 7 compatible)
│   │   ├── IconGenerator.psm1         # Zero-dependency System.Drawing multi-size .ico generator
│   │   ├── Profiles.psm1              # Managed profile lifecycle (create, remove, import-default, icon, launch)
│   │   ├── ProfileArchive.psm1        # Zero-dependency ZIP profile export/import (managed & default profiles)
│   │   ├── Shortcuts.psm1             # WScript.Shell .lnk creation (Start Menu / Desktop)
│   │   ├── Registry.psm1              # ProgID, Capabilities, RegisteredApplications, HKCU fallback, UserChoice check
│   │   ├── Shims.psm1                 # claude-<slug>.cmd/.ps1 shims (avoiding WindowsApps alias)
│   │   └── Doctor.psm1                # Environment & registration diagnostics
│   └── CSharp/
│       ├── Shared/
│       │   ├── ConfigModels.cs        # DataContractJsonSerializer DTOs (no NuGet deps)
│       │   ├── ProcessLauncher.cs     # Shared launcher + strict Win32 CommandLineToArgvW escaping
│       │   └── ProfileDetector.cs     # Fast active-profile detection (lockfile / main-process filter)
│       ├── Launcher/
│       │   └── Program.cs             # Per-profile WinExe (updates state.json, sets env, spawns Claude)
│       └── Router/
│           ├── Program.cs             # claude-router.exe entrypoint + claude:// URI validation
│           └── PickerForm.cs          # DPI-aware WinForms profile picker dialog
├── tests/
│   ├── PowerShell/                    # Pester unit tests (discovery, config, registry, shims)
│   └── CSharp/                        # Lightweight csc.exe-compiled test runner (escaping, URI validation, DTOs)
└── .github/
    └── workflows/
        ├── ci.yml                     # windows-latest CI: PSScriptAnalyzer + csc.exe compile + Pester + C# tests
        └── release.yml                # Tagged GitHub Release workflow: pre-built WinExe binaries + SHA256 checksums
```

---

## 3. Critical Architectural Invariants

1. **Shared launch semantics between Launcher & Router:** Both `Launcher/Program.cs` and `Router/Program.cs` compile against `Shared/ProcessLauncher.cs`. Whatever `--user-data-dir` and `LOCALAPPDATA` isolation mode a profile was launched with **must** be reproduced identically when `claude-router.exe` spawns the secondary process, or Electron's `requestSingleInstanceLock()` will not route `second-instance` to the existing window.
2. **Safe Win32 argument escaping on .NET Framework 4.8:** Since `.NET Framework 4.8` lacks `ProcessStartInfo.ArgumentList`, `ProcessLauncher.cs` implements `CommandLineToArgvW`-compliant quoting/escaping and `Router/Program.cs` validates that `%1` begins with `claude://` before forwarding.
3. **Fast, accurate running-profile detection:** `ProfileDetector.cs` avoids WMI polling across renderer children. Primary check: non-destructive lock probe on each profile's Electron `lockfile` (or launcher-held named mutex / Win32 process check filtered to processes without `--type=`).
4. **Durable `claude://` ownership & reversible registration:** Register `ClaudeFix.Router` ProgID + `Capabilities\URLAssociations\claude` + `HKCU\Software\RegisteredApplications` so Windows 10/11 **Default apps** recognizes it cleanly even under `UserChoice` hash / `UCPD.sys` protection, with `HKCU\Software\Classes\claude` maintained as fallback for non-`UserChoice` setups. Snapshot any pre-existing overwritten registry keys/values once into `%USERPROFILE%\.claude-fix\registry-backup.json` and restore them verbatim on unregister/uninstall (without clobbering a newer third-party handler unless `-ForceRestore` is passed).
5. **Cross-shell compilation:** Always invoke `%WINDIR%\Microsoft.NET\Framework64\v4.0.30319\csc.exe /target:winexe` directly so builds work identically on Windows PowerShell 5.1 and PowerShell 7+.

---

## 4. Phased Implementation Plan

### Phase 0 — Repo Setup, CI & Windows MSIX Isolation Spike
- Add `.gitattributes` (enforce CRLF for `.cmd`/`.ps1` where appropriate, LF for `.md`/`.yml`) and `.gitignore`.
- Create `scripts/spike-isolation.ps1`: a standalone diagnostic script to run on a Windows 10/11 machine with Claude Desktop installed to confirm:
  1. Which launch target works with arguments (`%LOCALAPPDATA%\Microsoft\WindowsApps\claude-desktop.exe` / `Claude.exe` vs. `InstallLocation\app\Claude.exe` vs. legacy `%LOCALAPPDATA%\AnthropicClaude\app-*\Claude.exe`).
  2. Whether `--user-data-dir` alone isolates two windows on the user's installed Claude Desktop version, or whether per-profile `LOCALAPPDATA` override is required (and whether Cowork stays functional).
  3. Whether forwarding a `claude://` URL via a secondary process (`-- "claude://..."`) triggers `second-instance` in the target window.
- Set up `.github/workflows/ci.yml` on `windows-latest` so every commit is validated with real `csc.exe`, Pester, and PSScriptAnalyzer even when developing from macOS.

### Phase 1 — Core PowerShell Engine & CLI Skeleton
- Implement `Config.psm1` (`%USERPROFILE%\.claude-fix\config.json` and `state.json`), `ClaudeDiscovery.psm1` (priority resolution + version sorting + manual override), `Compiler.psm1` (`csc.exe` discovery & invocation), `Doctor.psm1`, and `claude-fix.ps1`.
- Add Pester unit tests for config CRUD, path discovery priority, and `doctor` checks.

### Phase 2 — C# WinExe Launchers, Icons & Shortcuts
- Implement `Shared/ConfigModels.cs` and `Shared/ProcessLauncher.cs` (with unit tests for Win32 argument escaping, spaces/quotes/backslashes, and `&`/`^`/`%` in OAuth query strings).
- Implement `Launcher/Program.cs` (silent WinExe, updates `state.json`, sets `CLAUDE_CONFIG_DIR` / optional `LOCALAPPDATA`, spawns Claude, optional delayed `HKCU\Software\Classes\claude` re-assert when no `UserChoice` exists).
- Implement `IconGenerator.psm1` (colored rounded badge with profile initial, multi-resolution `.ico`) and `Shortcuts.psm1` (Start Menu + optional Desktop `.lnk`).
- Wire `claude-fix create`, `list`, `remove`, and `import-default`.

### Phase 3 — `claude://` OAuth Router & Registry Integration
- Implement `Shared/ProfileDetector.cs` (running-profile detection without WMI).
- Implement `Router/Program.cs` and `Router/PickerForm.cs` (strict `claude://` validation, auto-route if 1 active, clean DPI-aware WinForms dialog with keyboard shortcuts `1–9` / `Enter` / `Esc` and last-used preselection when 0 or ≥2 active).
- Implement `Registry.psm1` (snapshots pre-existing keys/values once into `registry-backup.json`, ProgID + `Capabilities\URLAssociations` + `RegisteredApplications`, `HKCU\Software\Classes\claude`, `UserChoice` inspection, clean restore/unregister on `oauth-router off`).
- Wire `claude-fix oauth-router on|off|status`.

### Phase 4 — Claude Code Pairing, Installer & Verification
- Implement `Shims.psm1` (`claude-<slug>.cmd` and `claude-<slug>.ps1` in `%USERPROFILE%\.claude-fix\bin` that resolve the real Claude Code CLI rather than `WindowsApps\Claude.exe`) and `claude-fix config-dir`.
- Implement `claude-fix clean [--purge-data]` and `install.ps1` (standalone `uninstall.ps1` + Pester tests implemented).
- Add `.github/workflows/release.yml` (tagged GitHub Release workflow compiling pre-built WinExe binaries + SHA256 checksums on `windows-latest`, while keeping `install.ps1` zero-dependency local `csc.exe` compilation as a first-class path).
- Update [README.md](README.md) with install/usage docs and a Windows manual smoke-test checklist.

---

## 5. Decisions

1. **Windows testing access & Phase 0 spike results (Verified on Windows 11 Build 26300, Claude MSIX `19.56994.1.0`):**
   - Current MSIX builds declare App Execution Alias `claude-desktop.exe` (not `Claude.exe`) in `AppxManifest.xml`, and register `claude://` with `Parameters="-- \"%1\""`.
   - Launching `claude-desktop.exe --user-data-dir="<dir>"` cleanly isolates multiple profiles simultaneously alongside the default profile (`[user-data-move] stay_chosen_folder`), preserves MSIX package identity & Cowork (`[WarmLifecycle:cowork] Initialized`), and leaves `%LOCALAPPDATA%\Claude-Data` untouched—no `LOCALAPPDATA` override required.
   - Electron holds an exclusive OS lock on `<userDataDir>\lockfile` (`SingletonLock` is absent on Windows), confirming non-destructive lockfile probes for `ProfileDetector.cs`. Process-based fallbacks must exclude bundled `claude-code\...\claude.exe` and WinGet `Anthropic.ClaudeCode` CLI binaries.
   - Forwarding `--user-data-dir="<dir>" -- "claude://..."` via `claude-desktop.exe` triggers `second-instance` exclusively in the targeted profile window and exits cleanly (`ExitCode=0`).
2. **Distribution format:** Support **both** local zero-dependency PowerShell installation (`install.ps1` compiling C# via inbox `csc.exe`) and a GitHub Release workflow (`.github/workflows/release.yml`) publishing pre-built binaries + SHA256 checksums.
3. **Profile isolation default:** `isolateLocalAppData` defaults to `false` (relying on `--user-data-dir` alone, which preserves MSIX/Cowork health on current builds), with a per-profile opt-in `--isolate-localappdata` flag for older MSIX builds (`v2.42304.x` / `v3.1623.0`) that redirect to `%LOCALAPPDATA%\Claude-Data`.
