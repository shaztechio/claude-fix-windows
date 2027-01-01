# CLI Command Reference

Complete command reference for `claude-fix`.

- Installation & everyday examples: **[README.md](../README.md)**
- WSL2 sandbox setup & architecture: **[docs/WSL2-SANDBOX.md](WSL2-SANDBOX.md)**

---

## Setup & Profile Management

| Command | Description | Options / Flags |
| :--- | :--- | :--- |
| `claude-fix setup` | Guided interactive setup (import/create profiles + enable `claude://` router) | `--sandbox [wsl2\|none]`, `--no-desktop` |
| `claude-fix create <Name...>` | Create isolated profile(s) with custom icons and Start Menu / Desktop shortcuts | `--sandbox [wsl2\|none]`, `--color`, `--icon`, `--label`, `--claude-config-dir`, `--user-data-dir`, `--isolate-localappdata`, `--no-desktop` |
| `claude-fix import-default <Name>` | Copy existing default Claude Desktop profile into an isolated profile (original untouched) | `--color`, `--icon`, `--label`, `--no-desktop` |
| `claude-fix launch [Name]` | Open the interactive **Claude Profile Picker** (no args), or launch a profile directly *(alias: `open`)* | `--rebuild` |
| `claude-fix rename <Name> <NewName>` | Rename a profile, update shortcuts/launcher/shims, and move its default data folder | `--keep-data-dir`, `--keep-icon`, `--color`, `--icon`, `--label`, `--no-desktop`, `--json` |
| `claude-fix remove <Name>` | Remove a profile's shortcuts, launcher, and shims *(keeps data by default)* | `--purge-data` |

---

## Icons & System Tray

| Command | Description | Options / Flags |
| :--- | :--- | :--- |
| `claude-fix icon <Name> [ImagePath]` | Set icon from `.ico`/`.png`/`.jpg`/`.bmp`/`.exe`, use official Claude icon, or regenerate colored badge | `--default`, `--color`, `--label`, `--rebuild`, `--no-desktop` |
| `claude-fix tray <subcommand>` | Manage the unified system tray switcher (`start`, `stop`, `status`, `autostart on\|off`) | `--rebuild`, `--keep-in-taskbar`, `--no-keep-in-taskbar`, `--json` |

---

## Backups (`export` / `import`)

| Command | Description | Options / Flags |
| :--- | :--- | :--- |
| `claude-fix export <Profile\|--default> [ZipPath]` | Export a managed or default profile to `.zip` *(skips regenerable caches by default)* | `--default`, `--include-cache`, `--include-claude-config`, `--source-dir`, `--force`, `--json` |
| `claude-fix import <ZipPath> [Name\|--default]` | Import a `.zip` archive as a managed profile or restore to the default profile | `--default`, `--replace`, `--backup`, `--backup-path`, `--target-dir`, `--color`, `--icon`, `--label`, `--claude-config-dir`, `--user-data-dir`, `--isolate-localappdata`, `--no-desktop`, `--json` |

---

## Claude Code CLI & OAuth Routing

| Command | Description | Options / Flags |
| :--- | :--- | :--- |
| `claude-fix config-dir <Profile> <Path\|default>` | Pair or unpair a `CLAUDE_CONFIG_DIR` and create/remove `claude-<slug>` CLI commands | — |
| `claude-fix oauth-router <on\|off\|status>` | Enable, disable, or inspect `claude://` OAuth & connector link routing | `--open-default-apps`, `--force-restore` |

---

## WSL2 Sandbox, Diagnostics & Uninstall

| Command | Description | Options / Flags |
| :--- | :--- | :--- |
| `claude-fix sandbox <subcommand>` | Manage the isolated WSL2 + WSLg sandbox (`init`, `list`, `status`, `install-wsl`, `update`, `mount`, `unmount`, `reset-notice`, `remove`) | `--distro-name`, `--base-distro`, `--rootfs`, `--skip-claude-install`, `--probe`, `--mount-name`, `--read-only`, `--keep-cache`, `--json` |
| `claude-fix list` | List profiles, data paths, running state, last-used marker, and paired `CLAUDE_CONFIG_DIR` | `--json` |
| `claude-fix status` | Show resolved Claude Desktop executable, `claude://` router status, and profile summary | `--json` |
| `claude-fix doctor` | Diagnose Claude Desktop discovery, `umber-finch.bin` host audit, WSL2 & `.wslconfig`, Default Apps, `PATH`, and Claude Code CLI | `--json` |
| `claude-fix clean` | Uninstall `claude-fix`, remove shortcuts/`PATH`, and restore Windows registry *(keeps data & sandbox by default)* | `--purge-data`, `--purge-sandbox` |
