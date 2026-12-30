# Differences vs. macOS `claude-fix`

`claude-fix-windows` shares the same core goal as [`sarhej/claude-fix`](https://github.com/sarhej/claude-fix) (isolated multi-account Claude Desktop profiles, `claude://` OAuth routing, and `CLAUDE_CONFIG_DIR` Claude Code pairing without modifying the official app), adapted natively for Windows 10/11 with several Windows-specific additions.

- Back to **[README.md](../README.md)**.
- For low-level architectural details (MSIX vs. legacy discovery, `UserChoice`/`UCPD.sys`, and lockfile probing), see **[DEVELOPMENT.md](../DEVELOPMENT.md)**.

---

| Feature | macOS (`sarhej/claude-fix`) | Windows (`claude-fix-windows`) |
| :--- | :--- | :--- |
| **Installation & dependencies** | Homebrew (`brew install`) or `curl \| bash` | One-line SHA256-verified PowerShell (`irm \| iex`), double-click `setup.cmd`, or `install.ps1` + guided `claude-fix setup`; **zero external dependencies** (native PowerShell + inbox `.NET Framework 4.x`) |
| **Profile launchers** | AppleScript `.app` bundles in `~/Applications` (optional Desktop copies) | Silent compiled C# WinExe launchers (`claude-<slug>.exe`) + Start Menu & Desktop `.lnk` shortcuts; also launchable via CLI (`claude-fix launch <Name>`) |
| **Taskbar / Dock differentiation** | Separate Dock icons + programmatic `--dock` pinning | Separate Windows Taskbar buttons (`AppUserModelID` + `RelaunchIconResource` + `WM_SETICON`) supporting manual **Pin to taskbar** per profile *(Windows restricts programmatic taskbar pinning)* |
| **Custom icons** | Generated `.app` icons | `claude-fix icon` supports colored letter badges (`--color`, `--label`), any `.ico`/`.png`/`.jpg`/`.bmp`/`.exe`, or the official Claude icon (`--default`), with automatic Windows icon-cache busting |
| **System tray & close behavior** | Native macOS menu bar | Automatically stamps each running profile's system tray icon and **`Claude (<Name>)`** hover tooltip; optional unified **`claude-fix tray`** switcher menu (icons, live running status, Focus/Quit, autostart) with **"Keep closed profiles in taskbar"** so clicking `X` keeps the taskbar running indicator lit |
| **OAuth / `claude://` router** | Launch Services helper `.app` + `osascript` dialog | `claude-router.exe` registered via Windows Default Apps ProgID (`Capabilities\URLAssociations`) + native DPI-aware WinForms picker (`1–9` shortcuts, last-used preselection, auto-route when 1 profile is running) |
| **OS-level sandboxing** | — | Optional **WSL2 + WSLg sandbox** (`claude-fix sandbox`) isolating official Linux Claude Desktop inside a locked-down VM (`automount=false`, `interop=false`, NAT networking, persistent GNOME Keyring logins, and seamless host-browser OAuth bridge); see [docs/WSL2-SANDBOX.md](WSL2-SANDBOX.md) |
| **Importing existing account** | Manual profile setup | `claude-fix import-default <Name>` copies your existing MSIX/legacy Claude Desktop profile non-destructively |
| **Backup / export & import** | — | `claude-fix export` / `claude-fix import` `.zip` archives for managed or `--default` profiles (excludes regenerable Chromium caches by default, optional `--include-claude-config`, safe `--replace --backup`) |
| **Claude Code CLI pairing** | Shell wrappers setting `CLAUDE_CONFIG_DIR` | `claude-<slug>` `.cmd` & `.ps1` shims that resolve the real Claude Code CLI directly (avoiding `WindowsApps` alias shadowing) |
| **Diagnostics & uninstall** | Interactive menu, `status`, `clean` | `claude-fix doctor` / `status` / `list` (with `--json`), plus `claude-fix clean` & standalone `uninstall.ps1` (`-WhatIf`, verbatim registry backup/restore from `registry-backup.json`) |
