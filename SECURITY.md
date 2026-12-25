# Security Policy & Code Security Review

## Reporting a Vulnerability

If you discover a security vulnerability in `claude-fix-windows`, please report it privately via [GitHub Private Vulnerability Reporting](https://github.com/shaztechio/claude-fix-windows/security/advisories/new) rather than opening a public issue—especially if it involves `claude://` URI handling, Win32 command-line argument escaping, registry modification, or local privilege/data boundaries.

---

## Security Review Baseline (Phase 0 + Uninstaller)

- **Review Date:** 2026-12-21
- **Reviewed Baseline:** `main` @ `13f452b`
- **Hardening Resolution:** PR [#5](https://github.com/shaztechio/claude-fix-windows/pull/5) (`0833c8f`)
- **Files Reviewed:**
  - [`uninstall.ps1`](uninstall.ps1)
  - [`scripts/spike-isolation.ps1`](scripts/spike-isolation.ps1)
  - [`tests/PowerShell/Uninstall.Tests.ps1`](tests/PowerShell/Uninstall.Tests.ps1)
  - [`.github/workflows/ci.yml`](.github/workflows/ci.yml)
  - [`PSScriptAnalyzerSettings.psd1`](PSScriptAnalyzerSettings.psd1)

### Summary & Existing Controls Verified

No critical remote-code-execution vulnerabilities were identified in the committed baseline. The following defensive controls are already in place:

- `Set-StrictMode -Version Latest` and `$ErrorActionPreference = 'Stop'` across PowerShell scripts.
- Consistent `-LiteralPath` usage on filesystem cmdlets (preventing PowerShell wildcard metacharacter expansion on paths containing `[` or `]`).
- No `Invoke-Expression` (`iex`) or dynamic code evaluation, and `UseShellExecute = $false` when spawning processes.
- `HKCU:\` registry root enforcement (`ConvertTo-HkcuSubKeyPath`) and relative-path traversal checks (`Test-SafeRelativeRegistryPath` rejecting `..`, `:`, and leading slashes).
- Third-party `claude://` handler preservation during uninstall unless `-ForceRestore` is explicitly supplied.
- Prefix-boundary check (`$rootNorm + '\'`) before removing `.lnk` shortcuts so sibling directories (e.g., `.claude-fix-other`) are never matched.
- Isolated Pester tests using GUID-namespaced `HKCU:\Software\ClaudeFixPesterTest-*` keys with `AfterEach` teardown and `$TestDrive`.

---

## Hardening Backlog (Resolved)

### Medium Severity

#### SEC-01 — Arbitrary directory deletion & Windows PowerShell 5.1 junction traversal under `Remove-Item -Recurse -Force`
- **Status:** `[x]` Resolved (`Test-SafeDeletionPath` & iterative non-traversing junction unlinking in `Remove-DirectorySafely` across `uninstall.ps1` and `scripts/spike-isolation.ps1`, plus Pester tests)
- **Locations:** [`uninstall.ps1`](uninstall.ps1) (`Get-ConfiguredProfilePath`, lines 141–174; `InstallRoot`, `ProfilesRoot`, `customProfileDirs`, and `SpikeRoot` removal, lines 859–917), [`scripts/spike-isolation.ps1`](scripts/spike-isolation.ps1) (`Invoke-Cleanup`, line 748)
- **Risk:**
  1. **Unbounded deletion targets from `config.json` and CLI parameters:** Under `-PurgeData`, `Get-ConfiguredProfilePath` reads `userDataDir` and `localAppDataDir` from `config.json` and passes them directly to `Remove-Item -LiteralPath $dataDir -Recurse -Force`. If a tampered or misconfigured `config.json` (or future `import-default`) points a profile to `%APPDATA%\Claude`, `%APPDATA%`, `%LOCALAPPDATA%`, `%USERPROFILE%`, `.`, or a drive root (`C:\`), `-PurgeData` would recursively delete that directory tree. `-InstallRoot`, `-ProfilesRoot`, and `-SpikeRoot` similarly lack root/system-folder guards.
  2. **Windows PowerShell 5.1 NTFS junction/symlink traversal:** Unlike PowerShell 7+, Windows PowerShell 5.1's `Remove-Item -Recurse -Force` can traverse NTFS directory junctions/reparse points and delete target contents *outside* the intended directory tree.
- **Remediation:**
  - Introduce a `Test-SafeDeletionPath` validator that resolves `[System.IO.Path]::GetFullPath($Path)`, requires a rooted path with depth >= 2, and rejects drive roots and protected system/user directories (`$env:USERPROFILE`, `$env:APPDATA`, `$env:LOCALAPPDATA`, `$env:APPDATA\Claude`, `$env:TEMP`, `$env:WINDIR`, `$env:ProgramFiles`, `${env:ProgramFiles(x86)}`, `$env:ProgramData`).
  - Before recursive deletion, enumerate and detach any child directory reparse points (`Attributes -band [System.IO.FileAttributes]::ReparsePoint`) via `[System.IO.Directory]::Delete($reparseDir, $false)` so Windows PowerShell 5.1 never follows junctions.

#### SEC-02 — `registry-backup.json` allows arbitrary `HKCU:\Software\*` writes and subtree deletions
- **Status:** `[x]` Resolved (`Test-AllowedRegistryBackupKeyPath` and `Test-AllowedRegistryBackupValueEntry` allowlist enforced in `Restore-BackedUpRegistry`, plus Pester tests)
- **Locations:** [`uninstall.ps1`](uninstall.ps1) (`Test-SafeRelativeRegistryPath`, lines 208–224; `Restore-BackedUpRegistry`, lines 363–498)
- **Risk:** `Test-SafeRelativeRegistryPath` confines operations to `HKCU:\Software`, but does not restrict *which* subkeys under `HKCU:\Software` can be written or deleted:
  - A tampered or malformed `registry-backup.json` containing `relativePath: "Microsoft\\Windows\\CurrentVersion\\Run"` (`existed: true`) could write autorun persistence during uninstall.
  - An entry with `relativePath: "Microsoft"` or `"RegisteredApplications"` (`existed: false`) would invoke `DeleteSubKeyTree`, deleting shared `HKCU:\Software` trees; or if `RegisteredApplications` were listed under `keys` (`existed: true`), the value-pruning loop (lines 421–426) would delete every other application's `RegisteredApplications` entry.
- **Remediation:** Enforce an explicit allowlist in `Restore-BackedUpRegistry`:
  - `keys` entries: allow only `^Classes\\claude($|\\)`, `^Classes\\ClaudeFix\.Router($|\\)`, and `^ClaudeFix($|\\)`.
  - `values` entries: allow only the key patterns above, plus `relativePath -ieq 'RegisteredApplications'` strictly when `name -ieq 'ClaudeFix'`.

#### SEC-03 — Incomplete Win32 `CommandLineToArgvW` escaping in `Start-ClaudeSpikeProcess`
- **Status:** `[x]` Resolved (`ConvertTo-Win32CommandLineArgument` with `2n`/`2n+1` backslash rules and control-char rejection in `scripts/spike-isolation.ps1`, verified against Win32 `shell32.dll!CommandLineToArgvW` in Pester)
- **Locations:** [`scripts/spike-isolation.ps1`](scripts/spike-isolation.ps1) (`Start-ClaudeSpikeProcess`, lines 361–365)
- **Risk:** `$UserDataDir.Replace('"', '\"')` and `$ExtraArgument.Replace('"', '\"')` do not double backslashes preceding `"` or trailing backslashes at the end of a quoted path. Under Win32 `CommandLineToArgvW` rules (used by Chromium/Electron), a trailing `\` inside `"..."` escapes the closing quote (`\"`), breaking argument boundaries and permitting Electron flag injection (e.g., `--gpu-launcher=...`). Current exploitability in `spike-isolation.ps1` is low (`ExtraArgument` is only passed a static test literal at line 712), but reusing this pattern in Phase 1–3 launchers would violate Core Engineering Invariant #2.
- **Remediation:** Implement strict `CommandLineToArgvW` quoting (`2n + 1` backslashes before `"`, `2n` backslashes before the closing quote) in PowerShell helpers as well as C# `ProcessLauncher.cs`.

---

### Low Severity

#### SEC-04 — User `PATH` update converts `REG_EXPAND_SZ` to expanded `REG_SZ`
- **Status:** `[x]` Resolved (`Remove-ClaudeFixUserPath` reads `HKCU\Environment` with `DoNotExpandEnvironmentNames`, preserves `RegistryValueKind`, matches both raw and expanded paths, and broadcasts `WM_SETTINGCHANGE`)
- **Locations:** [`uninstall.ps1`](uninstall.ps1) (`Remove-ClaudeFixUserPath`, lines 758–774)
- **Risk:** `[System.Environment]::GetEnvironmentVariable('Path', 'User')` expands `%USERPROFILE%` / `%LOCALAPPDATA%` tokens, and `[System.Environment]::SetEnvironmentVariable('Path', ..., 'User')` writes `HKCU\Environment\Path` back as `REG_SZ` instead of `REG_EXPAND_SZ`, freezing dynamic environment variable references across the user's `PATH`.
- **Remediation:** Read `HKCU\Environment` with `[Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames`, compare both raw and expanded normalized segments, preserve the existing `RegistryValueKind` (`ExpandString`), and broadcast `WM_SETTINGCHANGE`.

#### SEC-05 — Wildcard injection & edge cases in running-process and protocol-ownership checks
- **Status:** `[x]` Resolved (`Test-PathBoundaryMatch` with regex escaping + path boundaries, launcher executable matching under `$InstallRoot`, fail-closed CIM handling with `-Force` override, and argv[0]-parsed `Test-IsClaudeFixRouterCommand`)
- **Locations:** [`scripts/spike-isolation.ps1`](scripts/spike-isolation.ps1) (lines 656–657, 738–741), [`uninstall.ps1`](uninstall.ps1) (`Unregister-ClaudeFixProtocol`, line 534; `Get-RunningClaudeProcessMatch`, lines 625–660)
- **Risk:**
  - `spike-isolation.ps1` uses `$_.CommandLine -like ('*' + $RootPath + '*')` without `[WildcardPattern]::Escape($RootPath)`. Paths containing `[` or `]` (valid in Windows folder names) are treated as wildcard character classes, potentially missing active processes before `Remove-Item -Recurse -Force`.
  - `Get-RunningClaudeProcessMatch` in `uninstall.ps1`:
    1. Filters only `Claude.exe` and `claude-router.exe` (missing per-profile compiled launcher executables under `launchers\<Profile>.exe`).
    2. Uses raw `.IndexOf($target)` substring matching (`C:\Profiles\Work` false-matches `C:\Profiles\Work2`).
    3. Fails open if `Get-CimInstance` throws an exception (logs a warning, returns `@()`, and proceeds with deletion).
  - Protocol ownership check `([string]$cmdVal) -like '*claude-router.exe*'` matches any `claude-router.exe` location rather than checking against `(Join-Path $InstallRoot 'claude-router.exe')`.
- **Remediation:** Escape wildcards or match with path-boundary checks (`"` / `\` / end-of-string), include processes whose `ExecutablePath` starts with `$InstallRoot\`, fail closed (skip deletion unless `-Force` is passed) when process enumeration fails, and tighten `claude-router.exe` path matching.

#### SEC-06 — Unhandled type/enum exceptions on malformed `registry-backup.json` values abort uninstall mid-run
- **Status:** `[x]` Resolved (`ConvertTo-ValidatedRegistryKind` allowlist + guarded `ConvertTo-RegistryClrValue` / `Set-HkcuRegistryValue` with warnings and skip tracking, plus Pester tests)
- **Locations:** [`uninstall.ps1`](uninstall.ps1) (`ConvertTo-RegistryClrValue` and `Set-HkcuRegistryValue`, lines 235–307)
- **Risk:** With `$ErrorActionPreference = 'Stop'`, an unknown `kind` string (`[Enum]::Parse`), `kind = "None"`/`"Unknown"`, malformed Base64 for `Binary`, or integer overflow for `DWord` throws an uncaught exception partway through `Restore-BackedUpRegistry`, aborting uninstall before shortcuts, `PATH`, and `InstallRoot` are cleaned up.
- **Remediation:** Validate `kind` against `@('String', 'ExpandString', 'DWord', 'QWord', 'MultiString', 'Binary')` and wrap per-value restore operations in `try/catch` with `Write-Warning`.

#### SEC-07 — GitHub Actions workflow token permissions & module install flags
- **Status:** `[x]` Resolved (Added root `permissions: contents: read`, SHA-pinned `actions/checkout@11bd71901bbe5b1630ceea73d27597364c9af683`, and removed `-SkipPublisherCheck` in `.github/workflows/ci.yml`)
- **Locations:** [`.github/workflows/ci.yml`](.github/workflows/ci.yml) (lines 6–35, 81–83)
- **Risk:**
  - Missing top-level `permissions:` block (`GITHUB_TOKEN` defaults to read/write unless restricted in repository/organization settings).
  - `Install-Module -Name PSScriptAnalyzer ... -SkipPublisherCheck` bypasses Authenticode publisher checks (`PSScriptAnalyzer` is Microsoft-signed and does not require `-SkipPublisherCheck`, and both `PSScriptAnalyzer` and `Pester` v5 are preinstalled on `windows-latest`).
  - `actions/checkout@v4` uses a mutable major version tag rather than a full commit SHA (especially important to enforce before adding `.github/workflows/release.yml` in Phase 4).
- **Remediation:** Add `permissions: contents: read` at the workflow root, remove `-SkipPublisherCheck` from `PSScriptAnalyzer` installation, and pin third-party/GitHub Actions by full commit SHA (mandatory for `release.yml`).

#### SEC-08 — Local Windows username disclosure if `%TEMP%\claude-fix-spike\report.md` is shared publicly
- **Status:** `[x]` Resolved (`Format-RedactedReportLine` redacts `$env:USERPROFILE` / `Users\<username>` in saved `report.md` lines + privacy notice header, verified by Pester tests)
- **Locations:** [`scripts/spike-isolation.ps1`](scripts/spike-isolation.ps1) (lines 553, 587, 725)
- **Risk:** `Invoke-Inspect` properly avoids logging full `Win32_Process.CommandLine` strings (preventing live `claude://oauth/callback?code=...` tokens from leaking into `report.md`), but writes expanded `%USERPROFILE%` paths (`C:\Users\<username>\...`) into a report users may paste into public GitHub issues.
- **Remediation:** Redact `$env:USERPROFILE` (and `$env:USERNAME`) to `%USERPROFILE%` in `Add-ReportLine` / `Write-SpikeReport`, or add a prominent privacy notice at the top of `report.md`.

---

## Phase 1–4 Security Watchpoints (Resolved)

All forward-looking security controls tracked for [PLAN.md](PLAN.md) Phases 1–4 have been implemented and verified by CI tests:

- `[x]` **SEC-W1 — `claude-router.exe` Electron flag injection (`Phase 2 & 3`):** Resolved in [`src/CSharp/Shared/ProcessLauncher.cs`](src/CSharp/Shared/ProcessLauncher.cs) (`IsValidClaudeUri`, `EscapeCommandLineArgument`, `BuildClaudeArguments`) and [`src/CSharp/Router/Program.cs`](src/CSharp/Router/Program.cs). Rejects control characters, whitespace, non-`claude://` schemes, and unexpected extra arguments; strictly escapes per Win32 `CommandLineToArgvW`; and always passes `--` before the URI (`--user-data-dir="..." -- "claude://..."`). Verified in [`tests/CSharp/SharedTests.cs`](tests/CSharp/SharedTests.cs) and [`tests/PowerShell/Registry.Tests.ps1`](tests/PowerShell/Registry.Tests.ps1).
- `[x]` **SEC-W2 — Custom profile/config directory ACLs (`Phase 1 & 2`):** Resolved in [`src/PowerShell/Config.psm1`](src/PowerShell/Config.psm1) (`New-ProtectedDirectory`) and [`src/PowerShell/Doctor.psm1`](src/PowerShell/Doctor.psm1). When creating profile or `CLAUDE_CONFIG_DIR` directories outside `%USERPROFILE%`, NTFS ACLs are protected and restricted to `SYSTEM`, `BUILTIN\Administrators`, and the current user SID (removing inherited `Authenticated Users` Modify). Verified in [`tests/PowerShell/Config.Tests.ps1`](tests/PowerShell/Config.Tests.ps1).
- `[x]` **SEC-W3 — `.cmd` / `.ps1` shim injection & `PATH` hijacking (`Phase 1, 2 & 4`):** Resolved across [`src/PowerShell/Config.psm1`](src/PowerShell/Config.psm1) (`Test-ValidProfileSlug`), static template-free [`src/CSharp/Launcher/Program.cs`](src/CSharp/Launcher/Program.cs), and [`src/PowerShell/Shims.psm1`](src/PowerShell/Shims.psm1). Enforces `^[a-z0-9][a-z0-9-]{0,62}$`, rejects unsafe control/quote characters in shim paths, escapes `%` in `.cmd` and `'` in `.ps1`, uses `setlocal`, and invokes the full absolute path to the resolved Claude Code CLI (preventing current-directory binary hijacking and `WindowsApps` alias shadowing). Verified in [`tests/PowerShell/Shims.Tests.ps1`](tests/PowerShell/Shims.Tests.ps1).
- `[x]` **SEC-W4 — Profile `.zip` export/import Zip Slip & target directory safety:** Resolved in [`src/PowerShell/ProfileArchive.psm1`](src/PowerShell/ProfileArchive.psm1) (`Test-ArchiveSafeEntryPath`, `Test-SafeDefaultTargetDir`, `Clear-DirectoryContentsSafely`, `Copy-StagedDirectoryWithRollback`). Rejects traversal (`..`), rooted/drive-prefixed/null-byte ZIP entries, and reparse-point ancestors before extraction; stages extractions in temp and uses rollback-protected replacement; requires `--replace` before overwriting existing profiles or non-empty default directories; enforces running-profile lockfile guards; and warns users that archives contain sensitive session/MCP configuration data. Verified in [`tests/PowerShell/ProfileArchive.Tests.ps1`](tests/PowerShell/ProfileArchive.Tests.ps1).

---

## Comprehensive Security Review (2026-12-25)

- **Review Date:** 2026-12-25
- **Reviewed Baseline:** `main` @ `0014863`
- **Scope:** Full repository (`install-web.ps1`, `install.ps1`, `setup.cmd`, `claude-fix.ps1`, `uninstall.ps1`, `scripts/spike-isolation.ps1`, all `src/PowerShell/*.psm1`, all `src/CSharp/**/*.cs`, and `.github/workflows/{ci,release}.yml`).

### Medium Severity (Resolved)

#### SEC-09 — CWD binary hijacking & `cmd.exe` parsing edge cases in `.cmd` shims and `setup.cmd`
- **Status:** `[x]` Resolved
- **Locations:** [`src/PowerShell/Shims.psm1`](src/PowerShell/Shims.psm1), [`setup.cmd`](setup.cmd)
- **Risk:** Bare `powershell.exe` in `claude-fix.cmd` and `setup.cmd` allows `cmd.exe` current-working-directory executable hijacking (CWE-427). Plain `setlocal` inherits `DelayedExpansion` (`!VAR!` expansion on paths containing `!`), `call "{0}" %*` double-expands `%` (and doubles `^`) on `.cmd`/`.bat` CLI targets, and trailing backslashes escape closing quotes under Win32 argv parsing.
- **Remediation:** Invoke `"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"` in `claude-fix.cmd` and `setup.cmd`, enforce `setlocal DisableDelayedExpansion` across all `.cmd` files, reject drive roots / trailing backslashes and `%`/`^` in `.cmd`/`.bat` CLI paths, and handle `.ps1` CLI targets safely.

#### SEC-10 — Unvalidated version/repository inputs & unprotected `Expand-Archive` in `install-web.ps1`
- **Status:** `[x]` Resolved
- **Locations:** [`install-web.ps1`](install-web.ps1)
- **Risk:** `$Repository` and resolved `$tag` (from `-Version`, `$env:CLAUDE_FIX_VERSION`, or GitHub API `tag_name`) were interpolated into download URLs and local filenames without format validation, and `Expand-Archive` extracted archives without Zip Slip / Windows reserved-name validation.
- **Remediation:** Strictly validate `$Repo` (`^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$`) and `$tag` (`^v[0-9]+\.[0-9]+\.[0-9]+(-[A-Za-z0-9._-]+)?$`), and extract via `Expand-ReleaseArchiveSafely` (`System.IO.Compression.ZipFile` with entry-path validation and entry/byte caps). Note that `SHA256SUMS.txt` is fetched from the same GitHub Release origin (verifying transport/download integrity rather than independent publisher signing).

#### SEC-11 — Unquoted `Start-Process -ArgumentList` splitting & autostart command quoting in `Tray.psm1` and `uninstall.ps1`
- **Status:** `[x]` Resolved
- **Locations:** [`src/PowerShell/Tray.psm1`](src/PowerShell/Tray.psm1), [`uninstall.ps1`](uninstall.ps1)
- **Risk:** Passing an unquoted array to `Start-Process -ArgumentList @('--install-root', $paths.InstallRoot, ...)` splits paths containing spaces into multiple tokens (breaking start/stop and allowing flag injection). `Set-ClaudeFixTrayAutostart` lacked Win32 quoting and `HKCU:\` prefix enforcement on `-RunRegistryPath`, and `uninstall.ps1` matched `ClaudeFixTray` using raw `.IndexOf($InstallRoot)` instead of a path boundary.
- **Remediation:** Escape arguments via `ConvertTo-Win32CommandLineArgument` before invoking `Start-Process` or writing `HKCU\...\Run\ClaudeFixTray`, enforce `HKCU:\` on `-RunRegistryPath`, and use `Test-PathBoundaryMatch` in `uninstall.ps1`.

#### SEC-12 — Unbounded `config.json` artifact deletion/execution & inconsistent protected-directory lists
- **Status:** `[x]` Resolved
- **Locations:** [`src/PowerShell/Profiles.psm1`](src/PowerShell/Profiles.psm1), [`src/PowerShell/ProfileArchive.psm1`](src/PowerShell/ProfileArchive.psm1), [`src/PowerShell/Config.psm1`](src/PowerShell/Config.psm1), [`src/CSharp/Tray/Program.cs`](src/CSharp/Tray/Program.cs)
- **Risk:** `Remove-ClaudeFixManagedProfile`, `Start-ClaudeFixProfile`, and `claude-tray.exe` acted on `launcherExePath` / `iconPath` from `config.json` without verifying containment under `<InstallRoot>\launchers\`. Additionally, `Test-SafeProfilePurgePath` and `Test-SafeDefaultTargetDir` omitted user special folders (`Desktop`, `MyDocuments`, `Programs`, `StartMenu`, `Startup`, `%LOCALAPPDATA%\Microsoft`).
- **Remediation:** Confine managed launcher/icon deletion and execution strictly to `<InstallRoot>\launchers\` (rejecting reparse points and unexpected extensions), and unify protected system/special folder checks via `Get-ProtectedSystemDirectoryPath` in `Config.psm1`.

#### SEC-13 — Missing ACL hardening for non-default `InstallRoot` & archive staging directories, plus `New-ProtectedDirectory` TOCTOU
- **Status:** `[x]` Resolved
- **Locations:** [`install.ps1`](install.ps1), [`src/PowerShell/Config.psm1`](src/PowerShell/Config.psm1), [`src/PowerShell/ProfileArchive.psm1`](src/PowerShell/ProfileArchive.psm1), [`src/PowerShell/Doctor.psm1`](src/PowerShell/Doctor.psm1)
- **Risk:** Installing outside `%USERPROFILE%` created `<InstallRoot>` without NTFS ACL restriction, and `ProfileArchive.psm1` staged sensitive profile exports/rollbacks under `%TEMP%` without ACL checks. `New-ProtectedDirectory` also had a create-then-`Set-Acl` race window and did not reject pre-existing reparse points.
- **Remediation:** Harden `$normInstall` via `New-ProtectedDirectory` in `install.ps1` before copying files, protect `$stageRoot` and `$rollbackDir` in `ProfileArchive.psm1`, flag `InstallRoot` outside `%USERPROFILE%` in `Doctor.psm1`, create protected directories atomically with `DirectorySecurity`, and refuse `Set-Acl` on reparse points.

---

### Low Severity & Integrity Hardening (Resolved)

#### SEC-14 — Release workflow least-privilege token scope & `inputs.tag` validation
- **Status:** `[x]` Resolved
- **Locations:** [`.github/workflows/release.yml`](.github/workflows/release.yml)
- **Remediation:** Validate `$tag` strictly against `^v[0-9]+\.[0-9]+\.[0-9]+(-[A-Za-z0-9._-]+)?$` before path/output usage (eliminating `GITHUB_ENV` newline injection and path traversal), and split `build-and-test` (`permissions: contents: read`) from `publish-release` (`permissions: contents: write`) using SHA-pinned `actions/upload-artifact` and `actions/download-artifact`.

#### SEC-15 — Archive decompression bounds (CWE-409), Windows filename edge cases & MCP trust boundary
- **Status:** `[x]` Resolved
- **Locations:** [`src/PowerShell/ProfileArchive.psm1`](src/PowerShell/ProfileArchive.psm1)
- **Remediation:** Added bounded stream copying with entry-count and size caps (10 MB manifest, 5 MB `icon.ico`, 50,000 entries, 8 GB extraction ceiling) and hardened `Test-ArchiveSafeEntryPath` to reject control chars, invalid Windows filename characters (`< > : " | ? *`), trailing dots/spaces, and Windows DOS device names (`CON`, `NUL`, `PRN`, `AUX`, `COM1`–`COM9`, `LPT1`–`LPT9`).
- **Trust Boundary Note:** Profile `.zip` archives contain `claude_desktop_config.json`, which specifies local MCP server commands executed by Claude Desktop. Only import archives you created or fully trust.

#### SEC-16 — `Registry.psm1` value-restore parity, `--` protocol delimiter & `IsValidClaudeUri` tightening
- **Status:** `[x]` Resolved
- **Locations:** [`src/PowerShell/Registry.psm1`](src/PowerShell/Registry.psm1), [`src/CSharp/Launcher/Program.cs`](src/CSharp/Launcher/Program.cs), [`src/CSharp/Shared/ProcessLauncher.cs`](src/CSharp/Shared/ProcessLauncher.cs)
- **Remediation:** Wrapped `Restore-ClaudeFixRegistry` value restoration in `try/catch` and enforced `$skipClaudeProto` on `Classes\claude*` value entries; registered protocol commands as `"{0}" -- "%1"` in both `Registry.psm1` and `Launcher/Program.cs` (verifying `ClaudeFix.Router` targets the same router binary before re-asserting); and rejected `"`, C1 control chars (`U+0080`–`U+009F`), and URIs exceeding 16 KB in `ProcessLauncher.IsValidClaudeUri`.

#### SEC-17 — `TaskbarIdentity.cs` process verification before `Kill()` & `HICON` handle-leak elimination
- **Status:** `[x]` Resolved
- **Locations:** [`src/CSharp/Shared/TaskbarIdentity.cs`](src/CSharp/Shared/TaskbarIdentity.cs), [`src/CSharp/Tray/Program.cs`](src/CSharp/Tray/Program.cs)
- **Remediation:** Verified target process name/module (`Claude` / `claude-desktop`, excluding `claude-code` CLI binaries) in `FindBrowserPidForUserDataDir` and immediately prior to `Process.Kill()` in `QuitRunningProfile`; cached and cleaned up `HICON` handles in `TaskbarIdentity.cs` (plus bold menu font caching and atomic temp cleanup in `Tray/Program.cs`) to eliminate handle exhaustion.

#### Additional Integrity Fixes
- **Reserved profile slugs:** Reserved `fix`, `router`, `tray`, and `desktop` in [`src/PowerShell/Config.psm1`](src/PowerShell/Config.psm1) (`Test-ValidProfileSlug`) so profile shims/launchers cannot collide with `claude-fix`, `claude-router`, `claude-tray`, or `claude-desktop`.
- **Exact icon cleanup matching:** Replaced `claude-<slug>*.ico` wildcard deletion in [`src/PowerShell/Profiles.psm1`](src/PowerShell/Profiles.psm1) with strict regex matching (`^claude-<slug>(?:-[0-9a-f]{8})?\.ico$`) so sibling profiles sharing a prefix (e.g., `work` vs. `work-2`) never delete each other's icons.
