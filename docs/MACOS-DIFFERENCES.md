# Differences vs. macOS `claude-fix`

`claude-fix-windows` brings the core workflow of [`sarhej/claude-fix`](https://github.com/sarhej/claude-fix) natively to Windows 10/11, with several Windows-specific additions:

- **Shared goals:** Isolated multi-account Claude Desktop profiles, `claude://` OAuth routing, and `CLAUDE_CONFIG_DIR` Claude Code pairing—without modifying the official app.
- **Navigation:** Back to **[README.md](../README.md)** · WSL2 sandboxing guide: **[docs/WSL2-SANDBOX.md](WSL2-SANDBOX.md)** · Low-level Windows internals (MSIX vs. legacy, `UserChoice`/`UCPD.sys`, lockfile probing): **[DEVELOPMENT.md](../DEVELOPMENT.md)**.

---

| Feature | macOS (`sarhej/claude-fix`) | Windows (`claude-fix-windows`) |
| :--- | :--- | :--- |
| **Installation & dependencies** | Homebrew (`brew install`) or `curl \| bash` | One-line SHA256-verified PowerShell (`irm \| iex`), double-click `setup.cmd`, or `install.ps1` + guided `claude-fix setup` (`--sandbox wsl2`)<br>**Zero external dependencies** (native PowerShell + inbox `.NET Framework 4.x`) |
| **Profile launchers** | AppleScript `.app` bundles in `~/Applications` (optional Desktop copies) | Silent compiled C# WinExe launchers (`claude-<slug>.exe`) + Start Menu / Desktop `.lnk` shortcuts<br>Also launchable via `claude-fix launch [Name]` or the interactive **`Claude Profile Picker`** (`[WSL2]` badges, live status, right-click *Quit* / *Claude Code CLI*) |
| **Taskbar / Dock separation** | Separate Dock icons + programmatic `--dock` pinning | Separate taskbar buttons (`AppUserModelID` + `RelaunchIconResource` + `WM_SETICON`) with manual **Pin to taskbar** per profile for **both native and WSL2/WSLg windows** *(Windows restricts programmatic pinning)* |
| **Custom icons** | Generated `.app` icons | `claude-fix icon` supports colored letter badges (`--color`, `--label`), `.ico`/`.png`/`.jpg`/`.bmp`/`.exe`, or official Claude icon (`--default`), replacing WSLg's Linux penguin icon, updating running WSL2 windows live, and refreshing pinned taskbar shortcuts |
| **System tray & close behavior** | Native macOS menu bar | Native profiles: automatic per-profile tray icon + **`Claude (<Name>)`** tooltip<br>WSL2/WSLg profiles: `:minimize,maximize` title bar hiding `×` (protects running agents from close-to-tray muscle memory) + dismissible launch notice (`sandbox reset-notice`)<br>Optional unified **`claude-fix tray`** switcher (Focus/Quit native & `[WSL2]` profiles, autostart, **"Keep closed profiles in taskbar"**) |
| **OAuth / `claude://` router** | Launch Services helper `.app` + `osascript` dialog | `claude-router.exe` registered via Windows Default Apps ProgID (`Capabilities\URLAssociations`) + native DPI-aware WinForms picker (`1–9`, last-used preselection, single-profile auto-route across **native & WSL2** profiles with zero cold-boot detection) |
| **OS-level sandboxing** | — | Optional **WSL2 + WSLg sandbox** (`claude-fix sandbox`, free on Win 10/11 Home & Pro) running Linux Claude Desktop in a locked VM (`automount=false`, `interop=false`, NAT, persistent GNOME Keyring, one-way `https://` host-browser bridge, opt-in `sandbox mount`/`unmount`, guided `sandbox install-wsl`); see [docs/WSL2-SANDBOX.md](WSL2-SANDBOX.md) |
| **Importing existing account** | Manual profile setup | `claude-fix import-default <Name>` copies your existing MSIX/legacy profile non-destructively |
| **Backup (`export` / `import`)** | — | `.zip` archives for managed or `--default` profiles (skips regenerable caches by default, optional `--include-claude-config`, safe `--replace --backup`) |
| **Claude Code CLI pairing** | Shell wrappers setting `CLAUDE_CONFIG_DIR` | `claude-<slug>` `.cmd` & `.ps1` shims resolving the real Claude Code CLI directly (avoiding `WindowsApps` alias shadowing) |
| **Diagnostics & uninstall** | Interactive menu, `status`, `clean` | `doctor` (including WSL2/`.wslconfig` & `umber-finch.bin` checks) / `status` / `list` (`--json`), plus `claude-fix clean` & standalone `uninstall.ps1` (`-WhatIf`, `--purge-sandbox` / `-PurgeSandbox`, verbatim `registry-backup.json` restore) |
