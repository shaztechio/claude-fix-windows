# Differences vs. macOS `claude-fix`

`claude-fix-windows` brings the core workflow of [`sarhej/claude-fix`](https://github.com/sarhej/claude-fix) natively to Windows 10/11, with several Windows-specific additions:

- **Shared goals:** Isolated multi-account Claude Desktop profiles, `claude://` OAuth routing, and `CLAUDE_CONFIG_DIR` Claude Code pairing—without modifying the official app.
- **Navigation:** Back to **[README.md](../README.md)** · Low-level Windows internals (MSIX vs. legacy, `UserChoice`/`UCPD.sys`, lockfile probing): **[DEVELOPMENT.md](../DEVELOPMENT.md)**.

---

| Feature | macOS (`sarhej/claude-fix`) | Windows (`claude-fix-windows`) |
| :--- | :--- | :--- |
| **Installation & dependencies** | Homebrew (`brew install`) or `curl \| bash` | One-line SHA256-verified PowerShell (`irm \| iex`), double-click `setup.cmd`, or `install.ps1` + guided `claude-fix setup`<br>**Zero external dependencies** (native PowerShell + inbox `.NET Framework 4.x`) |
| **Profile launchers** | AppleScript `.app` bundles in `~/Applications` (optional Desktop copies) | Silent compiled C# WinExe launchers (`claude-<slug>.exe`) + Start Menu / Desktop `.lnk` shortcuts<br>Also launchable via `claude-fix launch <Name>` |
| **Taskbar / Dock separation** | Separate Dock icons + programmatic `--dock` pinning | Separate taskbar buttons (`AppUserModelID` + `RelaunchIconResource` + `WM_SETICON`) with manual **Pin to taskbar** per profile *(Windows restricts programmatic pinning)* |
| **Custom icons** | Generated `.app` icons | `claude-fix icon` supports colored letter badges (`--color`, `--label`), `.ico`/`.png`/`.jpg`/`.bmp`/`.exe`, or official Claude icon (`--default`), with automatic icon-cache busting |
| **System tray & close behavior** | Native macOS menu bar | Automatic per-profile tray icon + **`Claude (<Name>)`** tooltip<br>Optional unified **`claude-fix tray`** switcher (Focus/Quit, autostart, **"Keep closed profiles in taskbar"**) |
| **OAuth / `claude://` router** | Launch Services helper `.app` + `osascript` dialog | `claude-router.exe` registered via Windows Default Apps ProgID (`Capabilities\URLAssociations`) + native DPI-aware WinForms picker (`1–9`, last-used preselection, single-profile auto-route) |
| **OS-level sandboxing** | — | Optional **WSL2 + WSLg sandbox** (`claude-fix sandbox`) for Linux Claude Desktop (`automount=false`, `interop=false`, NAT, persistent GNOME Keyring, host-browser OAuth bridge); see [docs/WSL2-SANDBOX.md](WSL2-SANDBOX.md) |
| **Importing existing account** | Manual profile setup | `claude-fix import-default <Name>` copies your existing MSIX/legacy profile non-destructively |
| **Backup (`export` / `import`)** | — | `.zip` archives for managed or `--default` profiles (skips regenerable caches by default, optional `--include-claude-config`, safe `--replace --backup`) |
| **Claude Code CLI pairing** | Shell wrappers setting `CLAUDE_CONFIG_DIR` | `claude-<slug>` `.cmd` & `.ps1` shims resolving the real Claude Code CLI directly (avoiding `WindowsApps` alias shadowing) |
| **Diagnostics & uninstall** | Interactive menu, `status`, `clean` | `doctor` / `status` / `list` (`--json`), plus `claude-fix clean` & standalone `uninstall.ps1` (`-WhatIf`, verbatim `registry-backup.json` restore) |
