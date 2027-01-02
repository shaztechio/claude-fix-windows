# Security Policy & Code Security Review

## Reporting a Vulnerability

Please report security vulnerabilities privately via [GitHub Private Vulnerability Reporting](https://github.com/shaztechio/claude-fix-windows/security/advisories/new) instead of opening a public issue—especially for:

- `claude://` URI handling or browser bridge validation
- Win32 command-line argument escaping
- Windows registry modification or restore logic
- Local privilege, ACL, or directory-deletion boundaries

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

No critical remote-code-execution vulnerabilities were identified in the committed baseline. Defensive controls already in place:

- `Set-StrictMode -Version Latest` and `$ErrorActionPreference = 'Stop'` across PowerShell scripts.
- Consistent `-LiteralPath` usage on filesystem cmdlets (preventing wildcard expansion on `[` / `]`).
- No `Invoke-Expression` (`iex`) or dynamic code evaluation; `UseShellExecute = $false` when spawning processes.
- `HKCU:\` registry root enforcement (`ConvertTo-HkcuSubKeyPath`) and relative-path traversal checks (`Test-SafeRelativeRegistryPath` rejecting `..`, `:`, and leading slashes).
- Third-party `claude://` handler preservation during uninstall unless `-ForceRestore` is passed.
- Prefix-boundary check (`$rootNorm + '\'`) before removing `.lnk` shortcuts so sibling folders (e.g., `.claude-fix-other`) are never matched.
- Isolated Pester tests using GUID-namespaced `HKCU:\Software\ClaudeFixPesterTest-*` keys with `AfterEach` teardown and `$TestDrive`.

---

## Hardening Backlog (Resolved)

### Medium Severity

#### SEC-01 — Arbitrary directory deletion & Windows PowerShell 5.1 junction traversal under `Remove-Item -Recurse -Force`
- **Status:** `[x]` Resolved (`Test-SafeDeletionPath` & non-traversing junction unlinking in `Remove-DirectorySafely` across `uninstall.ps1` and `scripts/spike-isolation.ps1`, plus Pester tests)
- **Locations:**
  - [`uninstall.ps1`](uninstall.ps1) (`Get-ConfiguredProfilePath`, lines 141–174; `InstallRoot`, `ProfilesRoot`, `customProfileDirs`, and `SpikeRoot` removal, lines 859–917)
  - [`scripts/spike-isolation.ps1`](scripts/spike-isolation.ps1) (`Invoke-Cleanup`, line 748)
- **Risk:**
  - **Unbounded deletion targets:** Under `-PurgeData`, a tampered or misconfigured `config.json` (or `-InstallRoot` / `-ProfilesRoot` / `-SpikeRoot`) pointing to `%APPDATA%\Claude`, `%APPDATA%`, `%LOCALAPPDATA%`, `%USERPROFILE%`, `.`, or `C:\` would recursively delete that tree.
  - **PS 5.1 junction traversal:** Unlike PowerShell 7+, Windows PowerShell 5.1 `Remove-Item -Recurse -Force` can follow NTFS directory junctions/reparse points and delete targets *outside* the intended folder.
- **Remediation:**
  - Added `Test-SafeDeletionPath` using `[System.IO.Path]::GetFullPath($Path)` (requires rooted path with depth >= 2; rejects drive roots and protected system/user folders: `USERPROFILE`, `APPDATA`, `LOCALAPPDATA`, `%APPDATA%\Claude`, `TEMP`, `WINDIR`, `ProgramFiles`, `ProgramFiles(x86)`, `ProgramData`).
  - Enumerate and detach child reparse points (`FileAttributes::ReparsePoint`) via `[System.IO.Directory]::Delete($reparseDir, $false)` before recursive deletion.

#### SEC-02 — `registry-backup.json` allows arbitrary `HKCU:\Software\*` writes and subtree deletions
- **Status:** `[x]` Resolved (`Test-AllowedRegistryBackupKeyPath` & `Test-AllowedRegistryBackupValueEntry` allowlists in `Restore-BackedUpRegistry`, plus Pester tests)
- **Locations:** [`uninstall.ps1`](uninstall.ps1) (`Test-SafeRelativeRegistryPath`, lines 208–224; `Restore-BackedUpRegistry`, lines 363–498)
- **Risk:**
  - `Test-SafeRelativeRegistryPath` confined operations to `HKCU:\Software` without restricting *which* subkeys could be written or deleted.
  - A tampered `registry-backup.json` with `relativePath: "Microsoft\\Windows\\CurrentVersion\\Run"` (`existed: true`) could write autorun persistence during uninstall.
  - Entries like `Microsoft` or `RegisteredApplications` (`existed: false`, or value-pruning under `keys` lines 421–426) could delete shared `HKCU:\Software` subtrees or other apps' registrations.
- **Remediation:**
  - `keys` entries allow only `^Classes\\claude($|\\)`, `^Classes\\ClaudeFix\.Router($|\\)`, and `^ClaudeFix($|\\)`.
  - `values` entries allow only the key patterns above, plus `relativePath -ieq 'RegisteredApplications'` strictly when `name -ieq 'ClaudeFix'`.

#### SEC-03 — Incomplete Win32 `CommandLineToArgvW` escaping in `Start-ClaudeSpikeProcess`
- **Status:** `[x]` Resolved (`ConvertTo-Win32CommandLineArgument` with `2n`/`2n+1` backslash rules and control-char rejection in `scripts/spike-isolation.ps1`, verified against `shell32.dll!CommandLineToArgvW` in Pester)
- **Locations:** [`scripts/spike-isolation.ps1`](scripts/spike-isolation.ps1) (`Start-ClaudeSpikeProcess`, lines 361–365)
- **Risk:**
  - `.Replace('"', '\"')` did not double backslashes preceding `"` or trailing backslashes at the end of a quoted path.
  - Under Win32 `CommandLineToArgvW` rules, a trailing `\` escapes the closing quote (`\"`), breaking argument boundaries and enabling Electron flag injection (e.g., `--gpu-launcher=...`).
  - Low current exploitability in `spike-isolation.ps1` (static literal at line 712), but unsafe to reuse in Phase 1–3 launchers (Core Engineering Invariant #2).
- **Remediation:**
  - Implemented strict `CommandLineToArgvW` quoting (`2n + 1` backslashes before `"`, `2n` before the closing quote) in both PowerShell helpers and C# `ProcessLauncher.cs`.

---

### Low Severity

#### SEC-04 — User `PATH` update converts `REG_EXPAND_SZ` to expanded `REG_SZ`
- **Status:** `[x]` Resolved (`Remove-ClaudeFixUserPath` reads `HKCU\Environment` with `DoNotExpandEnvironmentNames`, preserves `RegistryValueKind`, matches raw/expanded paths, and broadcasts `WM_SETTINGCHANGE`)
- **Locations:** [`uninstall.ps1`](uninstall.ps1) (`Remove-ClaudeFixUserPath`, lines 758–774)
- **Risk:**
  - `[System.Environment]::GetEnvironmentVariable('Path', 'User')` expanded `%USERPROFILE%` / `%LOCALAPPDATA%` tokens and wrote `Path` back as `REG_SZ` instead of `REG_EXPAND_SZ`, freezing dynamic references across the user's `PATH`.
- **Remediation:**
  - Read `HKCU\Environment` with `RegistryValueOptions::DoNotExpandEnvironmentNames`, match both raw and expanded normalized segments, preserve `RegistryValueKind` (`ExpandString`), and broadcast `WM_SETTINGCHANGE`.

#### SEC-05 — Wildcard injection & edge cases in running-process and protocol-ownership checks
- **Status:** `[x]` Resolved (`Test-PathBoundaryMatch` with regex escaping + boundaries, launcher executable matching under `$InstallRoot`, fail-closed CIM handling with `-Force` override, and argv[0]-parsed `Test-IsClaudeFixRouterCommand`)
- **Locations:**
  - [`scripts/spike-isolation.ps1`](scripts/spike-isolation.ps1) (lines 656–657, 738–741)
  - [`uninstall.ps1`](uninstall.ps1) (`Unregister-ClaudeFixProtocol`, line 534; `Get-RunningClaudeProcessMatch`, lines 625–660)
- **Risk:**
  - `spike-isolation.ps1` used `-like ('*' + $RootPath + '*')` without `[WildcardPattern]::Escape`, treating `[` / `]` in valid Windows paths as wildcard classes.
  - `Get-RunningClaudeProcessMatch` missed per-profile `launchers\<Profile>.exe`, used raw `.IndexOf($target)` (false-matching `Work` against `Work2`), and failed open if `Get-CimInstance` threw.
  - Protocol check `-like '*claude-router.exe*'` matched any path rather than `(Join-Path $InstallRoot 'claude-router.exe')`.
- **Remediation:**
  - Added path-boundary regex matching (`"` / `\` / end-of-string), matched executables under `$InstallRoot\`, made process-enumeration failures fail closed unless `-Force` is passed, and tightened `claude-router.exe` path matching.

#### SEC-06 — Unhandled type/enum exceptions on malformed `registry-backup.json` values abort uninstall mid-run
- **Status:** `[x]` Resolved (`ConvertTo-ValidatedRegistryKind` allowlist + guarded `ConvertTo-RegistryClrValue` / `Set-HkcuRegistryValue` with warnings and skip tracking, plus Pester tests)
- **Locations:** [`uninstall.ps1`](uninstall.ps1) (`ConvertTo-RegistryClrValue` and `Set-HkcuRegistryValue`, lines 235–307)
- **Risk:**
  - Under `$ErrorActionPreference = 'Stop'`, an unknown `kind` (`None`/`Unknown`), invalid Base64 for `Binary`, or `DWord` overflow threw mid-restore—aborting uninstall before cleaning shortcuts, `PATH`, and `InstallRoot`.
- **Remediation:**
  - Validate `kind` against `@('String', 'ExpandString', 'DWord', 'QWord', 'MultiString', 'Binary')` and wrap per-value restores in `try/catch` with `Write-Warning`.

#### SEC-07 — GitHub Actions workflow token permissions & module install flags
- **Status:** `[x]` Resolved (Root `permissions: contents: read`, SHA-pinned `actions/checkout@11bd71901bbe5b1630ceea73d27597364c9af683`, and removed `-SkipPublisherCheck` in `.github/workflows/ci.yml`)
- **Locations:** [`.github/workflows/ci.yml`](.github/workflows/ci.yml) (lines 6–35, 81–83)
- **Risk:**
  - Missing root `permissions:` block left `GITHUB_TOKEN` at default read/write where unrestricted.
  - `Install-Module -Name PSScriptAnalyzer ... -SkipPublisherCheck` unnecessarily bypassed Authenticode checks.
  - Mutable `actions/checkout@v4` tag instead of a pinned commit SHA.
- **Remediation:**
  - Added root `permissions: contents: read`, removed `-SkipPublisherCheck`, and pinned GitHub Actions by full commit SHA (mandatory for `release.yml`).

#### SEC-08 — Local Windows username disclosure if `%TEMP%\claude-fix-spike\report.md` is shared publicly
- **Status:** `[x]` Resolved (`Format-RedactedReportLine` redacts `$env:USERPROFILE` / `Users\<username>` + privacy notice header, verified by Pester tests)
- **Locations:** [`scripts/spike-isolation.ps1`](scripts/spike-isolation.ps1) (lines 553, 587, 725)
- **Risk:**
  - While `Invoke-Inspect` avoided logging live `Win32_Process.CommandLine` OAuth tokens, it wrote expanded `C:\Users\<username>\...` paths into a report meant for GitHub issues.
- **Remediation:**
  - Redact `$env:USERPROFILE` / `$env:USERNAME` to `%USERPROFILE%` in saved `report.md` lines and include a privacy notice header.

---

## Phase 1–4 Security Watchpoints (Resolved)

All forward-looking security controls tracked for [PLAN.md](PLAN.md) Phases 1–4 have been implemented and verified by CI tests:

- [x] **SEC-W1 — `claude-router.exe` Electron flag injection (`Phase 2 & 3`)**
  - **Resolved in:** [`src/CSharp/Shared/ProcessLauncher.cs`](src/CSharp/Shared/ProcessLauncher.cs) (`IsValidClaudeUri`, `EscapeCommandLineArgument`, `BuildClaudeArguments`) and [`src/CSharp/Router/Program.cs`](src/CSharp/Router/Program.cs).
  - **Controls:** Rejects control chars, whitespace, non-`claude://` schemes, and extra arguments; strictly escapes per Win32 `CommandLineToArgvW`; always passes `--` before the URI (`--user-data-dir="..." -- "claude://..."`).
  - **Verified in:** [`tests/CSharp/SharedTests.cs`](tests/CSharp/SharedTests.cs) and [`tests/PowerShell/Registry.Tests.ps1`](tests/PowerShell/Registry.Tests.ps1).

- [x] **SEC-W2 — Custom profile/config directory ACLs (`Phase 1 & 2`)**
  - **Resolved in:** [`src/PowerShell/Config.psm1`](src/PowerShell/Config.psm1) (`New-ProtectedDirectory`) and [`src/PowerShell/Doctor.psm1`](src/PowerShell/Doctor.psm1).
  - **Controls:** Restricts NTFS ACLs on profile / `CLAUDE_CONFIG_DIR` directories created outside `%USERPROFILE%` to `SYSTEM`, `BUILTIN\Administrators`, and the current user SID (removing inherited `Authenticated Users` Modify).
  - **Verified in:** [`tests/PowerShell/Config.Tests.ps1`](tests/PowerShell/Config.Tests.ps1).

- [x] **SEC-W3 — `.cmd` / `.ps1` shim injection & `PATH` hijacking (`Phase 1, 2 & 4`)**
  - **Resolved in:** [`src/PowerShell/Config.psm1`](src/PowerShell/Config.psm1) (`Test-ValidProfileSlug`), static template-free [`src/CSharp/Launcher/Program.cs`](src/CSharp/Launcher/Program.cs), and [`src/PowerShell/Shims.psm1`](src/PowerShell/Shims.psm1).
  - **Controls:** Enforces `^[a-z0-9][a-z0-9-]{0,62}$`, rejects control/quote chars in shim paths, escapes `%` (`.cmd`) and `'` (`.ps1`), uses `setlocal`, and invokes the full absolute path to the resolved Claude Code CLI (preventing CWD hijacking and `WindowsApps` shadowing).
  - **Verified in:** [`tests/PowerShell/Shims.Tests.ps1`](tests/PowerShell/Shims.Tests.ps1).

- [x] **SEC-W4 — Profile `.zip` export/import Zip Slip & target directory safety**
  - **Resolved in:** [`src/PowerShell/ProfileArchive.psm1`](src/PowerShell/ProfileArchive.psm1) (`Test-ArchiveSafeEntryPath`, `Test-SafeDefaultTargetDir`, `Clear-DirectoryContentsSafely`, `Copy-StagedDirectoryWithRollback`).
  - **Controls:** Rejects traversal (`..`), rooted/drive-prefixed/null-byte ZIP entries, and reparse-point ancestors; stages extractions in temp with rollback-protected replacement; requires `--replace` before overwriting; enforces running-profile lockfile guards; warns about sensitive session/MCP data.
  - **Verified in:** [`tests/PowerShell/ProfileArchive.Tests.ps1`](tests/PowerShell/ProfileArchive.Tests.ps1).

---

## Comprehensive Security Review (2026-12-25)

- **Review Date:** 2026-12-25
- **Reviewed Baseline:** `main` @ `0014863`
- **Scope:** Full repository (`install-web.ps1`, `install.ps1`, `setup.cmd`, `claude-fix.ps1`, `uninstall.ps1`, `scripts/spike-isolation.ps1`, all `src/PowerShell/*.psm1`, all `src/CSharp/**/*.cs`, and `.github/workflows/{ci,release}.yml`).

### Medium Severity (Resolved)

#### SEC-09 — CWD binary hijacking & `cmd.exe` parsing edge cases in `.cmd` shims and `setup.cmd`
- **Status:** `[x]` Resolved
- **Locations:** [`src/PowerShell/Shims.psm1`](src/PowerShell/Shims.psm1), [`setup.cmd`](setup.cmd)
- **Risk:**
  - Bare `powershell.exe` in `claude-fix.cmd` and `setup.cmd` allowed `cmd.exe` CWD executable hijacking (CWE-427).
  - Plain `setlocal` inherited `DelayedExpansion` (`!VAR!` expansion on paths with `!`), `call "{0}" %*` double-expanded `%` (and doubled `^`) on `.cmd`/`.bat` targets, and trailing backslashes escaped closing quotes under Win32 argv parsing.
- **Remediation:**
  - Invoke `"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"` in `claude-fix.cmd` and `setup.cmd`.
  - Enforce `setlocal DisableDelayedExpansion` across all `.cmd` files, reject drive roots / trailing backslashes and `%`/`^` in `.cmd`/`.bat` CLI paths, and handle `.ps1` CLI targets safely.

#### SEC-10 — Unvalidated version/repository inputs & unprotected `Expand-Archive` in `install-web.ps1`
- **Status:** `[x]` Resolved
- **Locations:** [`install-web.ps1`](install-web.ps1)
- **Risk:**
  - `$Repository` and resolved `$tag` (`-Version`, `$env:CLAUDE_FIX_VERSION`, or GitHub API `tag_name`) were interpolated into download URLs and local filenames without format validation.
  - `Expand-Archive` extracted archives without Zip Slip or Windows reserved-name validation.
- **Remediation:**
  - Strictly validate `$Repo` (`^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$`) and `$tag` (`^v[0-9]+\.[0-9]+\.[0-9]+(-[A-Za-z0-9._-]+)?$`).
  - Extract via `Expand-ReleaseArchiveSafely` (`System.IO.Compression.ZipFile` with entry-path validation and entry/byte caps).
  - *Note:* `SHA256SUMS.txt` is fetched from the same GitHub Release origin (verifying download/transport integrity rather than independent publisher signing).

#### SEC-11 — Unquoted `Start-Process -ArgumentList` splitting & autostart command quoting in `Tray.psm1` and `uninstall.ps1`
- **Status:** `[x]` Resolved
- **Locations:** [`src/PowerShell/Tray.psm1`](src/PowerShell/Tray.psm1), [`uninstall.ps1`](uninstall.ps1)
- **Risk:**
  - Passing an unquoted array to `Start-Process -ArgumentList @('--install-root', $paths.InstallRoot, ...)` split paths containing spaces into multiple tokens (breaking start/stop and enabling flag injection).
  - `Set-ClaudeFixTrayAutostart` lacked Win32 quoting and `HKCU:\` prefix enforcement on `-RunRegistryPath`, and `uninstall.ps1` matched `ClaudeFixTray` using raw `.IndexOf($InstallRoot)`.
- **Remediation:**
  - Escape arguments with `ConvertTo-Win32CommandLineArgument` before calling `Start-Process` or writing `HKCU\...\Run\ClaudeFixTray`.
  - Enforce `HKCU:\` on `-RunRegistryPath` and use `Test-PathBoundaryMatch` in `uninstall.ps1`.

#### SEC-12 — Unbounded `config.json` artifact deletion/execution & inconsistent protected-directory lists
- **Status:** `[x]` Resolved
- **Locations:** [`src/PowerShell/Profiles.psm1`](src/PowerShell/Profiles.psm1), [`src/PowerShell/ProfileArchive.psm1`](src/PowerShell/ProfileArchive.psm1), [`src/PowerShell/Config.psm1`](src/PowerShell/Config.psm1), [`src/CSharp/Tray/Program.cs`](src/CSharp/Tray/Program.cs)
- **Risk:**
  - `Remove-ClaudeFixManagedProfile`, `Start-ClaudeFixProfile`, and `claude-tray.exe` acted on `launcherExePath` / `iconPath` from `config.json` without verifying containment under `<InstallRoot>\launchers\`.
  - `Test-SafeProfilePurgePath` and `Test-SafeDefaultTargetDir` omitted user special folders (`Desktop`, `MyDocuments`, `Programs`, `StartMenu`, `Startup`, `%LOCALAPPDATA%\Microsoft`).
- **Remediation:**
  - Confine managed launcher/icon deletion and execution strictly to `<InstallRoot>\launchers\` (rejecting reparse points and unexpected extensions).
  - Unify protected system/special folder checks via `Get-ProtectedSystemDirectoryPath` in `Config.psm1`.

#### SEC-13 — Missing ACL hardening for non-default `InstallRoot` & archive staging directories, plus `New-ProtectedDirectory` TOCTOU
- **Status:** `[x]` Resolved
- **Locations:** [`install.ps1`](install.ps1), [`src/PowerShell/Config.psm1`](src/PowerShell/Config.psm1), [`src/PowerShell/ProfileArchive.psm1`](src/PowerShell/ProfileArchive.psm1), [`src/PowerShell/Doctor.psm1`](src/PowerShell/Doctor.psm1)
- **Risk:**
  - Installing outside `%USERPROFILE%` created `<InstallRoot>` without NTFS ACL restriction, and `ProfileArchive.psm1` staged sensitive exports/rollbacks under `%TEMP%` without ACL checks.
  - `New-ProtectedDirectory` had a create-then-`Set-Acl` race window and did not reject pre-existing reparse points.
- **Remediation:**
  - Harden `$normInstall` via `New-ProtectedDirectory` in `install.ps1` before copying files, protect `$stageRoot` / `$rollbackDir` in `ProfileArchive.psm1`, and flag non-`%USERPROFILE%` `InstallRoot` in `Doctor.psm1`.
  - Create protected directories atomically with `DirectorySecurity` and refuse `Set-Acl` on reparse points.

---

### Low Severity & Integrity Hardening (Resolved)

#### SEC-14 — Release workflow least-privilege token scope & `inputs.tag` validation
- **Status:** `[x]` Resolved
- **Locations:** [`.github/workflows/release.yml`](.github/workflows/release.yml)
- **Remediation:**
  - Validate `$tag` strictly against `^v[0-9]+\.[0-9]+\.[0-9]+(-[A-Za-z0-9._-]+)?$` before path/output usage (preventing `GITHUB_ENV` newline injection and traversal).
  - Split `build-and-test` (`permissions: contents: read`) from `publish-release` (`permissions: contents: write`) with SHA-pinned `actions/upload-artifact` and `actions/download-artifact`.

#### SEC-15 — Archive decompression bounds (CWE-409), Windows filename edge cases & MCP trust boundary
- **Status:** `[x]` Resolved
- **Locations:** [`src/PowerShell/ProfileArchive.psm1`](src/PowerShell/ProfileArchive.psm1)
- **Remediation:**
  - Added bounded stream copying with entry/size caps (10 MB manifest, 5 MB `icon.ico`, 50,000 entries, 8 GB extraction ceiling).
  - Hardened `Test-ArchiveSafeEntryPath` to reject control chars, invalid Windows filename characters (`< > : " | ? *`), trailing dots/spaces, and Windows DOS device names (`CON`, `NUL`, `PRN`, `AUX`, `COM1`–`COM9`, `LPT1`–`LPT9`).
- **Trust Boundary Note:**
  - Profile `.zip` archives contain `claude_desktop_config.json`, which defines local MCP server commands executed by Claude Desktop. Only import archives you created or fully trust.

#### SEC-16 — `Registry.psm1` value-restore parity, `--` protocol delimiter & `IsValidClaudeUri` tightening
- **Status:** `[x]` Resolved
- **Locations:** [`src/PowerShell/Registry.psm1`](src/PowerShell/Registry.psm1), [`src/CSharp/Launcher/Program.cs`](src/CSharp/Launcher/Program.cs), [`src/CSharp/Shared/ProcessLauncher.cs`](src/CSharp/Shared/ProcessLauncher.cs)
- **Remediation:**
  - Wrapped `Restore-ClaudeFixRegistry` value restoration in `try/catch` and enforced `$skipClaudeProto` on `Classes\claude*` value entries.
  - Registered protocol commands as `"{0}" -- "%1"` in both `Registry.psm1` and `Launcher/Program.cs` (verifying `ClaudeFix.Router` targets the same router binary before re-asserting).
  - Rejected `"`, C1 control chars (`U+0080`–`U+009F`), and URIs exceeding 16 KB in `ProcessLauncher.IsValidClaudeUri`.

#### SEC-17 — `TaskbarIdentity.cs` process verification before `Kill()` & `HICON` handle-leak elimination
- **Status:** `[x]` Resolved
- **Locations:** [`src/CSharp/Shared/TaskbarIdentity.cs`](src/CSharp/Shared/TaskbarIdentity.cs), [`src/CSharp/Tray/Program.cs`](src/CSharp/Tray/Program.cs)
- **Remediation:**
  - Verified target process name/module (`Claude` / `claude-desktop`, excluding `claude-code` CLI binaries) in `FindBrowserPidForUserDataDir` and immediately before `Process.Kill()` in `QuitRunningProfile`.
  - Cached and cleaned up `HICON` handles in `TaskbarIdentity.cs` (plus bold menu font caching and atomic temp cleanup in `Tray/Program.cs`) to eliminate handle leaks.

#### SEC-18 — `config.json` sandbox identity (`wslDistroName` / `wslUser`) reached `wsl.exe` and guest paths unvalidated
- **Status:** `[x]` Resolved
- **Locations:** [`src/PowerShell/Config.psm1`](src/PowerShell/Config.psm1) (`ConvertTo-NormalizedSandboxObject`), [`src/PowerShell/SandboxWsl.psm1`](src/PowerShell/SandboxWsl.psm1) (`Invoke-WslSandboxIsolationProbe`, `Mount-ClaudeFixWslFolder`, `Dismount-ClaudeFixWslFolder`)
- **Risk:**
  - The PowerShell side normalized `sandbox.wslDistroName` / `sandbox.wslUser` without applying the `^claude-fix-[a-z0-9][a-z0-9_-]{0,50}$` and `^[a-z_][a-z0-9_-]{0,31}$` patterns that the C# side (`JsonStore.IsValidSandboxDistroName` / `IsValidLinuxUserName`) always enforces.
  - A tampered or hand-edited `config.json` could therefore make `claude-fix` target an unrelated WSL distro (`wsl.exe -d <any distro> -u <any user>`), including `drvfs`-mounting a Windows host folder into it as `root`, and could steer `/home/<wslUser>/workspace/...` guest paths outside the managed mount root.
  - `Dismount-ClaudeFixWslFolder` additionally ran `umount` / `rmdir` as `root` on the `guestPath` recorded in `config.json` verbatim.
- **Remediation:**
  - Validate (and fall back to `claude-fix-sandbox` / `claude` with a warning) in `ConvertTo-NormalizedSandboxObject`, so every config read is sanitized at a single choke point.
  - Re-assert distro/user validation at the WSL execution boundaries (`Invoke-WslSandboxIsolationProbe`, `Mount-ClaudeFixWslFolder`, `Dismount-ClaudeFixWslFolder`).
  - Confine unmount/rmdir strictly to `^/home/<user>/workspace/<name>$`.

#### SEC-19 — Unpinned PowerShell Gallery modules in CI and release build job
- **Status:** `[x]` Resolved
- **Locations:** [`.github/workflows/ci.yml`](.github/workflows/ci.yml), [`.github/workflows/release.yml`](.github/workflows/release.yml)
- **Risk:**
  - `PSScriptAnalyzer` and `Pester` were installed from PowerShell Gallery without `-RequiredVersion`, and in `release.yml` they ran inside the same `build-and-test` job that subsequently compiled the shipped `.exe` binaries and computed `SHA256SUMS.txt`.
- **Remediation:**
  - Pin `PSScriptAnalyzer` (`1.25.0`) and `Pester` (`5.9.0`) with `-RequiredVersion` and `Import-Module -RequiredVersion` (retaining publisher verification) across `ci.yml` and `release.yml`.
  - Split `release.yml` into separate `lint-and-test` and `build-package` jobs so no third-party PowerShell Gallery modules execute inside the job that compiles and hashes release artifacts.

#### Additional Integrity Fixes
- **Reserved profile slugs**
  - Reserved `fix`, `router`, `tray`, and `desktop` in [`src/PowerShell/Config.psm1`](src/PowerShell/Config.psm1) (`Test-ValidProfileSlug`).
  - Prevents profile shims/launchers from colliding with `claude-fix`, `claude-router`, `claude-tray`, or `claude-desktop`.
- **Exact icon cleanup matching**
  - Replaced `claude-<slug>*.ico` wildcard deletion in [`src/PowerShell/Profiles.psm1`](src/PowerShell/Profiles.psm1) with strict regex `^claude-<slug>(?:-[0-9a-f]{8})?\.ico$`.
  - Ensures sibling profiles sharing a prefix (e.g., `work` vs. `work-2`) never delete each other's icons.

---

## Automated Security Review — Gemini (2026-12-31)

- **Review Date:** 2026-12-31
- **Reviewed Baseline:** `main` @ `38a90ba`
- **Full Report:** [`security-reviews/20261231-1303-gemini.md`](security-reviews/20261231-1303-gemini.md)
- **Hardening Resolution:** PR [#60](https://github.com/shaztechio/claude-fix-windows/pull/60) (`d592b80`) and workflow follow-up PR

### High Severity (Resolved)

#### SEC-20 — Root symlink following in WSL2 sandbox mount, dismount, and re-attach
- **Status:** `[x]` Resolved
- **Locations:** [`src/PowerShell/SandboxWsl.psm1`](src/PowerShell/SandboxWsl.psm1) (`Initialize-ClaudeFixWslSandbox`, `Mount-ClaudeFixWslFolder`, `Dismount-ClaudeFixWslFolder`)
- **Remediation:**
  - Added explicit symlink (`[[ -L ... ]]`) and canonical path (`realpath --`) checks across `/home`, `/home/<user>`, `/home/<user>/workspace`, and mount targets before root `chown`/`mount`/`umount`/`rmdir` operations; switched to dynamic `id -u`/`id -g` lookup and non-dereferencing `chown -h` / `chown -RPh`.

#### SEC-21 — Unqualified `wsl.exe` and `PATH` fallback passed to elevated `Start-Process -Verb RunAs`
- **Status:** `[x]` Resolved
- **Locations:** [`src/PowerShell/SandboxWsl.psm1`](src/PowerShell/SandboxWsl.psm1) (`Get-WslSandboxExecutablePath`, `Test-TrustedWslExecutablePath`, `Install-ClaudeFixWslPrerequisite`), [`scripts/spike-wsl2.ps1`](scripts/spike-wsl2.ps1)
- **Remediation:**
  - Restricted `wsl.exe` resolution strictly to `%WINDIR%\System32\wsl.exe` and `%ProgramFiles%\WSL\wsl.exe` (removing `Get-Command` `PATH` fallback and bare `'wsl.exe'` elevation fallback) and verified existence on disk before `Start-Process -Verb RunAs`.

### Medium Severity (Resolved)

#### SEC-22 — Host-folder sandbox mount junction-ancestor traversal and config/profile tree exposure
- **Status:** `[x]` Resolved
- **Locations:** [`src/PowerShell/SandboxWsl.psm1`](src/PowerShell/SandboxWsl.psm1) (`Test-SafeSandboxMountHostPath`, `Test-HostPathHasReparsePointAncestor`, `Mount-ClaudeFixWslFolder`)
- **Remediation:**
  - Walked all ancestor directories for NTFS `ReparsePoint` attributes and blocked mounting `$InstallRoot`, `$ProfilesRoot`, `%USERPROFILE%\.claude-fix`, `%APPDATA%\Claude`, `%APPDATA%\Claude-Profiles`, or any subdirectory beneath them.

#### SEC-23 — PowerShell 5.1 TLS 1.2+ enforcement, `curl` HTTPS pinning, and manifest filename validation
- **Status:** `[x]` Resolved
- **Locations:** [`src/PowerShell/SandboxWsl.psm1`](src/PowerShell/SandboxWsl.psm1), [`scripts/spike-wsl2.ps1`](scripts/spike-wsl2.ps1)
- **Remediation:**
  - Enforced TLS 1.2+ (`Tls13` where available) on `ServicePointManager.SecurityProtocol` prior to HTTPS image fetches, pinned `curl --proto '=https' --tlsv1.2` for APT key retrieval, and validated manifest filenames against `^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$`.

#### SEC-24 — Unanchored `pkill -f` regex allowing cross-profile termination
- **Status:** `[x]` Resolved
- **Locations:** [`src/CSharp/Shared/PickerHelper.cs`](src/CSharp/Shared/PickerHelper.cs) (`QuitWslProfileBestEffort`), [`src/CSharp/Tray/Program.cs`](src/CSharp/Tray/Program.cs)
- **Remediation:**
  - Escaped `\.claude-profiles`, anchored trailing slug boundary with `([[:space:]]|$)`, added `--` before the pattern (`pkill -f --`), and consolidated `Tray/Program.cs` to call `PickerHelper.QuitWslProfileBestEffort`.

#### SEC-25 — WSL2-to-host `https://` URL bridge loopback, link-local IP, userinfo, and backslash filtering
- **Status:** `[x]` Resolved
- **Locations:** [`src/CSharp/Shared/ProcessLauncher.cs`](src/CSharp/Shared/ProcessLauncher.cs) (`IsValidExternalHttpsUrl`, `IsLocalOrLinkLocalAddress`)
- **Remediation:**
  - Rejected backslashes, embedded `Uri.UserInfo`, `localhost`/`*.localhost`/`*.local`, and loopback, unspecified, link-local, or site-local IPv4/IPv6 (including IPv4-mapped IPv6) literals.

### Low Severity (Resolved)

#### SEC-26 — PowerShell 5.1 NTFS junction traversal guard during upgrade reinstall
- **Status:** `[x]` Resolved
- **Locations:** [`install.ps1`](install.ps1) (`Copy-SourceTreeToInstallApp`)
- **Remediation:**
  - Detached root and nested `ReparsePoint` directories via `[System.IO.Directory]::Delete($path, $false)` before `Remove-Item -Recurse -Force` on `app\src\*`.

#### SEC-27 — Prohibit XML DTD processing when parsing `AppxManifest.xml`
- **Status:** `[x]` Resolved
- **Locations:** [`src/PowerShell/ClaudeDiscovery.psm1`](src/PowerShell/ClaudeDiscovery.psm1), [`scripts/spike-isolation.ps1`](scripts/spike-isolation.ps1) (`Get-MsixManifestInfo`)
- **Remediation:**
  - Replaced `[xml]` cast with `XmlReaderSettings` (`DtdProcessing = Prohibit`, `XmlResolver = $null`) and `XmlDocument` (`XmlResolver = $null`).

#### SEC-28 — Validate `InstallerUrl` against CRLF/control-character YAML injection
- **Status:** `[x]` Resolved
- **Locations:** [`scripts/New-WingetManifest.ps1`](scripts/New-WingetManifest.ps1) (`New-ClaudeFixWingetManifest`)
- **Remediation:**
  - Rejected whitespace, quotes, backticks, and control characters, and validated `InstallerUrl` as an absolute `https://` `System.Uri` with a non-empty host.

#### SEC-29 — Disable `actions/checkout` credential persistence and restrict default workflow permissions
- **Status:** `[x]` Resolved
- **Locations:** [`.github/workflows/ci.yml`](.github/workflows/ci.yml), [`.github/workflows/release.yml`](.github/workflows/release.yml), [`.github/workflows/security-review.yml`](.github/workflows/security-review.yml), [`.github/workflows/security-review-advanced.yml`](.github/workflows/security-review-advanced.yml)
- **Remediation:**
  - Set `persist-credentials: false` on all `actions/checkout` steps in `ci.yml` and `release.yml` so `GITHUB_TOKEN` is not persisted in `.git/config` during subsequent build/lint/test steps.
  - Added explicit top-level `permissions: {}` to `security-review.yml` and `security-review-advanced.yml` so permissions are granted solely at the job level.

---

## Automated Security Review — Gemini (2027-01-01)

- **Review Date:** 2027-01-01
- **Reviewed Baseline:** `main` @ `1e8fc2a`
- **Full Report:** [`security-reviews/20270101-0728-gemini.md`](security-reviews/20270101-0728-gemini.md)
- **Hardening Resolution:** PR [#66](https://github.com/shaztechio/claude-fix-windows/pull/66)

### High Severity (Resolved)

#### SEC-30 — Privileged `root` username accepted in WSL2 sandbox configuration and mount validators (`SEC-R1`)
- **Status:** `[x]` Resolved
- **Locations:** [`src/PowerShell/Config.psm1`](src/PowerShell/Config.psm1) (`ConvertTo-NormalizedSandboxObject`), [`src/PowerShell/SandboxWsl.psm1`](src/PowerShell/SandboxWsl.psm1) (`Test-ValidSandboxLinuxUser`, `Dismount-ClaudeFixWslFolder`), [`src/CSharp/Shared/ConfigModels.cs`](src/CSharp/Shared/ConfigModels.cs) (`JsonStore.IsValidLinuxUserName`), [`scripts/spike-wsl2.ps1`](scripts/spike-wsl2.ps1) (`Format-WslLaunchArgumentList`, `Get-HardenedWslConfContent`)
- **Remediation:**
  - Rejected `root` (case-insensitively) across all sandbox Linux username validators (normalizing back to `claude` in `Config.psm1`) and restricted `Dismount-ClaudeFixWslFolder` to the validated non-root configured user's `/home/<user>/workspace/<name>` path.

#### SEC-31 — WSL2 host-browser `https://` URL bridge permits RFC 1918, CGNAT, ULA, and multicast IP literals (`SEC-R2`)
- **Status:** `[x]` Resolved
- **Locations:** [`src/CSharp/Shared/ProcessLauncher.cs`](src/CSharp/Shared/ProcessLauncher.cs) (`IsValidExternalHttpsUrl`, `IsNonPublicAddress`, `IsNonPublicIpv4Bytes`)
- **Remediation:**
  - Replaced `IsLocalOrLinkLocalAddress` with `IsNonPublicAddress` / `IsNonPublicIpv4Bytes` to reject RFC 1918 private ranges (`10/8`, `172.16/12` including the WSL2 host vEthernet adapter, `192.168/16`), CGNAT (`100.64/10`), multicast/reserved IPv4, IPv6 ULA (`fc00::/7`) and multicast (`ff00::/8`), IPv4-mapped/compatible IPv6 equivalents, and `localhost.localdomain`/`ip6-localhost`/`ip6-loopback`.

### Medium Severity (Resolved)

#### SEC-32 — Unvalidated `launcherExePath` and `iconPath` from `config.json` across write, export, and C# load paths (`SEC-R3`)
- **Status:** `[x]` Resolved
- **Locations:** [`src/PowerShell/Profiles.psm1`](src/PowerShell/Profiles.psm1), [`src/PowerShell/ProfileArchive.psm1`](src/PowerShell/ProfileArchive.psm1), [`install.ps1`](install.ps1), [`src/PowerShell/SandboxWsl.psm1`](src/PowerShell/SandboxWsl.psm1), [`src/CSharp/Shared/TaskbarIdentity.cs`](src/CSharp/Shared/TaskbarIdentity.cs), [`src/CSharp/SharedUi/PickerForm.cs`](src/CSharp/SharedUi/PickerForm.cs), [`src/CSharp/Tray/Program.cs`](src/CSharp/Tray/Program.cs), [`src/CSharp/Launcher/Program.cs`](src/CSharp/Launcher/Program.cs)
- **Remediation:**
  - Added `-ExpectedLaunchersDir` confinement in `Invoke-BuildProfileArtifact` via `Test-SafeManagedLauncherArtifact` for `Set-ClaudeFixProfileIcon`, `Rename-ClaudeFixManagedProfile`, and `Import-ClaudeFixProfile`; confined `iconPath` in `Start-ClaudeFixProfile`, `Export-ClaudeFixProfile`, `install.ps1`, and `Update-ClaudeFixWslSandbox`; and added `TaskbarIdentity.IsSafeLocalIconPath` (rejecting UNC/device paths, non-`.ico` extensions, and reparse points) across all C# icon loaders.

#### SEC-33 — Incomplete host mount blocklist in `Test-SafeSandboxMountHostPath` (`SEC-R4`)
- **Status:** `[x]` Resolved
- **Locations:** [`src/PowerShell/SandboxWsl.psm1`](src/PowerShell/SandboxWsl.psm1) (`Test-SafeSandboxMountHostPath`)
- **Remediation:**
  - Blocked mounting any parent directory containing a forbidden tree (`$normTree.StartsWith($normPrefix)`) and added host credential and native Claude LocalAppData directories (`%USERPROFILE%\.claude`, `.ssh`, `.aws`, `.gnupg`, `%LOCALAPPDATA%\Claude`, `%LOCALAPPDATA%\Claude-Data`, `%LOCALAPPDATA%\AnthropicClaude`) to `$forbiddenTrees`.

#### SEC-34 — Guest TOCTOU symlink race during root `mount`/`umount` in `/home/<user>/workspace` (`SEC-R5`)
- **Status:** `[x]` Resolved
- **Locations:** [`src/PowerShell/SandboxWsl.psm1`](src/PowerShell/SandboxWsl.psm1) (`Initialize-ClaudeFixWslSandbox`, `Mount-ClaudeFixWslFolder`, `Dismount-ClaudeFixWslFolder`)
- **Remediation:**
  - Set `/home/<user>/workspace` ownership to `root:root` (`0755`) and self-bind-mounted `$ws_dir` (`mount --bind "$ws_dir" "$ws_dir"`) before re-verifying symlink/canonical paths and running `mount -t drvfs` or `umount`/`rmdir`.

### Low Severity (Resolved)

#### SEC-35 — Path traversal segments accepted by `Test-ValidReleaseRepository` (`SEC-R6`)
- **Status:** `[x]` Resolved
- **Locations:** [`install-web.ps1`](install-web.ps1) (`Test-ValidReleaseRepository`)
- **Remediation:**
  - Captured owner and repository segments separately and rejected dot-only segments (`^\.+$`) such as `.` and `..`.

#### SEC-36 — `..` traversal/symlink targets in `Write-WslSandboxFile` and CR/LF injection in guest `xdg-open` (`SEC-R7`)
- **Status:** `[x]` Resolved
- **Locations:** [`src/PowerShell/SandboxWsl.psm1`](src/PowerShell/SandboxWsl.psm1) (`Write-WslSandboxFile`, `Get-WslSandboxXdgOpenScriptContent`)
- **Remediation:**
  - Rejected `..` segments, `//`, and symlink targets (`[[ -L "$1" ]]`) in `Write-WslSandboxFile`, and rejected `[[:cntrl:][:space:]]` in bridged URLs inside guest `xdg-open`.

#### SEC-37 — Pipe deadlock and unbounded stdout read in `ProfileDetector.RunWslCaptureQuick` (`SEC-R8`)
- **Status:** `[x]` Resolved
- **Locations:** [`src/CSharp/Shared/ProfileDetector.cs`](src/CSharp/Shared/ProfileDetector.cs) (`RunWslCaptureQuick`)
- **Remediation:**
  - Switched to asynchronous `BeginOutputReadLine()` / `BeginErrorReadLine()` with a 64 KB stdout capture cap and stderr draining before `WaitForExit(timeoutMs)`, killing timed-out probes cleanly.

---

## WSL2-Native Claude Code CLI Shims (`#76`) Security Controls

The WSL2-native CLI shim architecture (`src/CSharp/Shared/WslCliHelper.cs`, `src/CSharp/WslCli/Program.cs`, `src/PowerShell/Shims.psm1`, `src/PowerShell/SandboxWsl.psm1`) enforces the same defense-in-depth invariants as the WSLg Desktop sandbox:

- **Strict Linux home-path confinement (`SEC-18`):** `Test-ValidWslLinuxHomePath` and `WslCliHelper.IsValidWslLinuxPathUnderHome` confine `wslClaudeConfigDir` and guest `cwd` under `/home/<wslUser>/`, rejecting `..`/`.` traversal, control characters, semicolons, quotes, backticks, `$`, and backslashes. Both `/usr/local/bin/claude-fix-cli` and `/usr/local/bin/claude-fix-launch` re-validate `$HOME` containment inside the guest.
- **Zero shell interpolation (`SEC-W1`):** `claude-wsl-cli.exe` resolves `%WINDIR%\System32\wsl.exe` directly and invokes root-owned `/usr/local/bin/claude-fix-cli` and `/usr/local/bin/claude-fix-url-relay` via `wsl.exe --exec` with Win32 `CommandLineToArgvW` escaping.
- **Per-session `0600` sideband FIFO & `https://`-only bridge (`SEC-31`):** `WslCliHelper.IsValidWslUrlFifoPath` and `/usr/local/bin/claude-fix-url-relay` restrict FIFO paths to `/home/<user>/.claude-profiles/<slug>/url-<16hex>.fifo`, create the FIFO with mode `0600`, clean it up automatically when host stdin closes, and validate every bridged URL through `ProcessLauncher.TryExtractOpenUrlFromBridgeLine` (`https://` only, non-public IPs/loopback blocked, 1 open/sec rate limit).
- **Host-controlled confirmation-gated auto-mount (`SEC-30`, `SEC-33`):** Unmounted host folders require interactive TTY confirmation on the Windows host (non-TTY runs fail fast), pass `WslCliHelper.IsSafeHostAutoMountPath` (blocking drive roots, protected system/user directories, `InstallRoot`, `ProfilesRoot`, and NTFS reparse points/junctions), mount via host-invoked `System32\wsl.exe -u root` (never granting `sudo` inside the guest), and run non-lazy `EBUSY`-safe `umount` on exit for session-scoped mounts.
- **No silent sandbox bypass:** WSL2 profiles default to WSL2-native shims (`claudeShimMode: "wsl2"`); opting into a Windows host CLI shim requires explicit `--host`, emits a warning, and is clearly labeled `[host]` / `CLI (host)` in `list` and the Profile Picker.
