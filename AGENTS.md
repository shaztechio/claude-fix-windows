# AGENTS.md

Guidance for coding agents working on `claude-fix-windows`.

## Project Overview & Key Docs

Zero-dependency Windows multi-profile switcher, Claude Code pairing tool, and `claude://` OAuth/connector link router for Claude Desktop—inspired by [`sarhej/claude-fix`](https://github.com/sarhej/claude-fix).

- [README.md](README.md) — New-user quick start, everyday CLI usage, and uninstall guide.
- [DEVELOPMENT.md](DEVELOPMENT.md) — Architecture, macOS vs. Windows mapping, Windows-specific challenges/mitigations, uninstall internals, testing, and smoke-test checklist.
- [PLAN.md](PLAN.md) — Phased implementation plan, planned repository layout, CLI contract, architectural invariants, and open decisions.
- [SECURITY.md](SECURITY.md) — Security policy, baseline code security review findings/hardening backlog, and Phase 1–4 security watchpoints.

## Target Platform & Stack Constraints

- **Target OS:** Windows 10/11 (PowerShell 5.1 and PowerShell 7+).
- **Zero external dependencies:** Use only native Windows PowerShell and inbox `.NET Framework 4.x` (`%WINDIR%\Microsoft.NET\Framework64\v4.0.30319\csc.exe /target:winexe`).
- **No unsupported or third-party build APIs:** Do **not** use `Add-Type -OutputAssembly` (removed in PowerShell 7+) or add NuGet / third-party runtime dependencies.

## Core Engineering Invariants

1. **Shared launch semantics**
   - Both `src/CSharp/Launcher/Program.cs` and `src/CSharp/Router/Program.cs` must compile against `src/CSharp/Shared/ProcessLauncher.cs`.
   - `--user-data-dir` and `LOCALAPPDATA` must match identically so Electron's `requestSingleInstanceLock()` routes `second-instance` callbacks to the right window.

2. **Safe argument escaping & URI validation**
   - `.NET Framework 4.8` lacks `ProcessStartInfo.ArgumentList`; implement strict Win32 `CommandLineToArgvW` escaping in `ProcessLauncher.cs`.
   - Validate in `claude-router.exe` that `%1` is a safe `claude://` URI (no control characters or whitespace).
   - Always pass `--` before the URI (`--user-data-dir="..." -- "claude://..."`).

3. **No batch/shell forwarding of OAuth links**
   - Never route `%1` `claude://` callback URLs through `.cmd`/`.bat` wrappers.
   - Prevents console flashes and `cmd.exe` metacharacter injection.

4. **Durable `claude://` registration**
   - Register a named ProgID (`ClaudeFix.Router`) with `Capabilities\URLAssociations\claude` and `HKCU\Software\RegisteredApplications` for Windows Default Apps compatibility under `UserChoice` / `UCPD.sys`.
   - Maintain `HKCU\Software\Classes\claude` as a fallback for non-`UserChoice` setups.

5. **Fast running-profile detection**
   - Avoid slow WMI scans across Electron child processes (`--type=renderer`, `--type=gpu-process`, etc.).
   - Prefer non-destructive Electron `lockfile` probes.
   - When inspecting processes, filter by `ExecutablePath` to exclude bundled `claude-code\...\claude.exe` and WinGet `Anthropic.ClaudeCode` CLI binaries.

6. **Avoid WindowsApps alias shadowing**
   - Current MSIX builds declare `claude-desktop.exe` (older builds used `Claude.exe`); check manifest aliases / `claude-desktop.exe` before `Claude.exe`.
   - Generated Claude Code shims (`claude-<slug>.cmd`/`.ps1`) must resolve and invoke the actual Claude Code CLI rather than bare `claude`.

7. **Registry backup & restore**
   - Snapshot any pre-existing registry key or value overwritten by `claude-fix` (such as `HKCU\Software\Classes\claude`) once into `%USERPROFILE%\.claude-fix\registry-backup.json` before modifying it.
   - Restore snapshotted keys/values verbatim on `oauth-router off`, `clean`, or `uninstall.ps1`.

## Git & Pull Request Workflow

- **Always work in an isolated Git worktree**
  - Never edit files, switch branches, or commit directly in the primary repository checkout (multiple agents or sessions may work concurrently).
  - Fetch `origin` and branch from `origin/main` into `.worktrees/<slug>` (gitignored, stays inside the workspace sandbox) or a sibling directory (`../claude-fix-windows-<slug>`):
    ```powershell
    git fetch origin
    git worktree add .worktrees/<slug> -b <type>/<slug> origin/main
    ```
  - Run all edits, tests, commits, and pushes from inside that worktree, then remove it (`git worktree remove <path>`) after the PR is merged.
- **Always use a Pull Request:** Every change—features, fixes, docs, chores, and each implementation phase—**must** go through a Pull Request. Never commit or push directly to `main`.
- **Conventional Commits:** Use [Conventional Commits](https://www.conventionalcommits.org/) (`<type>(<optional-scope>): <description>`, e.g., `feat:`, `fix:`, `docs:`, `chore:`, `ci:`, `refactor:`, `test:`) for **all** commit titles and Pull Request titles.

## Development & Verification

- **MIT license header on new files**
  - Add the header at the top of every new source/workflow file (`.ps1`/`.psm1`/`.psd1`, `.cs`, `.cmd`/`.bat`, `.github/workflows/*.yml`).
  - Use `Copyright (c) 2026 Shazron Abdullah (shaztechio)` and `SPDX-License-Identifier: MIT`.
  - In PowerShell files, place the header above `<# .SYNOPSIS ... #>` separated by one blank line (keeping `Get-Help` clean) with UTF-8 BOM and CRLF line endings.
- **Consistent line endings:** Follow `.gitattributes` (CRLF for `.cmd`/`.ps1`/`.psm1`/`.psd1`, LF for `.md`/`.yml`/`.cs`/`.json`).
- **Windows validation:** When editing from macOS/Linux, validate C# compilation (`csc.exe`), `PSScriptAnalyzer`, Pester tests, and the C# unit test runner via GitHub Actions `windows-latest` CI (or on a Windows 10/11 machine).
