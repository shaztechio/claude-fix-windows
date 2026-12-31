# CLI Command Reference

Complete command reference for `claude-fix`.

- Looking for installation and everyday examples? See **[README.md](../README.md)**.
- Looking for WSL2 sandbox setup and architecture? See **[docs/WSL2-SANDBOX.md](WSL2-SANDBOX.md)**.

---

| Command | Description |
| :--- | :--- |
| `claude-fix setup` | Guided interactive setup (import/create profiles + enable `claude://` OAuth router; pass `--sandbox wsl2` to initialize WSL2 sandboxing and create sandboxed profiles) |
| `claude-fix create <Name...>` | Create isolated profile(s) with custom icons and Start Menu/Desktop shortcuts (`--sandbox <none\|wsl2>`, `--color`, `--icon`, `--label`, `--claude-config-dir`, `--user-data-dir`, `--isolate-localappdata`, `--no-desktop`) |
| `claude-fix import-default <Name>` | Copy your existing default Claude Desktop profile into an isolated profile without altering the original (`--color`, `--icon`, `--label`, `--no-desktop`) |
| `claude-fix export <Profile\|--default> [ZipPath]` | Export a managed profile or the default Claude Desktop profile to a `.zip` archive, excluding regenerable caches by default (`--default`, `--include-cache`, `--include-claude-config`, `--source-dir`, `--force`, `--json`) |
| `claude-fix import <ZipPath> [Name\|--default]` | Import a `.zip` archive as a managed profile or restore it to the default Claude Desktop profile (`--default`, `--replace`, `--backup`, `--backup-path`, `--target-dir`, `--color`, `--icon`, `--label`, `--claude-config-dir`, `--user-data-dir`, `--isolate-localappdata`, `--no-desktop`, `--json`) |
| `claude-fix launch [Name]` | Open the interactive **Claude Profile Picker** dialog (no args, supports `--rebuild`), or launch a specific profile directly (alias: `open`) |
| `claude-fix rename <Name> <NewName>` | Rename a profile, update shortcuts/launcher/CLI shims, and move its default data folder (`--keep-data-dir`, `--keep-icon`, `--color`, `--icon`, `--label`, `--no-desktop`, `--json`) |
| `claude-fix icon <Name> [ImagePath]` | Change a profile's icon from any `.ico`/`.png`/`.jpg`/`.bmp`/`.exe`, use the official Claude icon (`--default`), or regenerate its colored badge (`--color`, `--label`, `--rebuild`, `--no-desktop`) |
| `claude-fix list [--json]` | List profiles, data paths, running state, last-used marker, and paired `CLAUDE_CONFIG_DIR` |
| `claude-fix status [--json]` | Show resolved Claude Desktop executable, `claude://` router status, and profile summary |
| `claude-fix config-dir <Profile> <Path\|default>` | Pair/unpair a Claude Code `CLAUDE_CONFIG_DIR` and generate/remove `claude-<slug>` commands |
| `claude-fix oauth-router <on\|off\|status>` | Enable, disable, or inspect `claude://` OAuth & connector link routing (`--open-default-apps`, `--force-restore`) |
| `claude-fix tray <start\|stop\|status\|autostart>` | Start/stop the unified `claude-fix` system tray switcher (`start`, `stop`, `status`, `autostart on\|off`, `--rebuild`, `--keep-in-taskbar`, `--no-keep-in-taskbar`, `--json`) |
| `claude-fix sandbox <init\|list\|status\|install-wsl\|update\|mount\|unmount\|remove>` | Manage the isolated WSL2 + WSLg sandbox distro, list sandbox distros/profiles/mounts, and run first-time WSL2 prerequisite install/update (`--distro-name`, `--base-distro`, `--rootfs`, `--skip-claude-install`, `--probe`, `--mount-name`, `--read-only`, `--keep-cache`, `--json`) |
| `claude-fix doctor [--json]` | Diagnose Claude Desktop discovery, `umber-finch.bin` host privacy audit, WSL2 sandbox & `.wslconfig` privacy, `claude://` Default Apps, `PATH`, and Claude Code CLI setup |
| `claude-fix remove <Name> [--purge-data]` | Remove a profile's shortcuts, launcher, and shims (preserves profile data unless `--purge-data`) |
| `claude-fix clean [--purge-data] [--purge-sandbox]` | Uninstall `claude-fix`, remove shortcuts and `PATH`, and restore Windows registry settings (preserves profile data and WSL2 sandbox unless `--purge-data` / `--purge-sandbox` are passed) |
