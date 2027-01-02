# CLI Command Reference

Complete command reference for `claude-fix`.

- Installation & everyday examples: **[README.md](../README.md)**
- WSL2 sandbox setup & architecture: **[docs/WSL2-SANDBOX.md](WSL2-SANDBOX.md)**

> **Tip:** Run `claude-fix <command> [subcommand] --help` (or `claude-fix help <command> [subcommand]`) for detailed options and examples, or `claude-fix help --all` to print every command and flag at once.

---

## Setup & Profile Management

| Command | Description | Options / Flags |
| :--- | :--- | :--- |
| `claude-fix setup` | Guided interactive setup (import/create profiles + enable `claude://` router) | `--sandbox [wsl2\|none]`, `--no-desktop` |
| `claude-fix create <Name...>` | Create isolated profile(s) with custom icons and Start Menu / Desktop shortcuts | `--sandbox [wsl2\|none]`, `--color`, `--icon`, `--label`, `--claude-config-dir`, `--host`, `--user-data-dir`, `--isolate-localappdata`, `--no-desktop` |
| `claude-fix import-default <Name>` | Copy existing default Claude Desktop profile into an isolated profile (original untouched) | `--color`, `--icon`, `--label`, `--source-dir`, `--isolate-localappdata`, `--no-desktop` |
| `claude-fix launch [Name]` | Open the interactive **Claude Profile Picker** (no args), or launch a profile directly *(alias: `open`)* | `--rebuild` |
| `claude-fix rename <Name> <NewName>` | Rename a profile, update shortcuts/launcher/shims, and move its default data folder | `--keep-data-dir`, `--keep-icon`, `--color`, `--icon`, `--label`, `--no-desktop`, `--cli-path`, `--json` |
| `claude-fix remove <Name>` | Remove a profile's shortcuts, launcher, and shims *(keeps data by default)* | `--purge-data` |

---

## Icons & System Tray

| Command | Description | Options / Flags |
| :--- | :--- | :--- |
| `claude-fix icon <Name> [ImagePath]` | Set icon from `.ico`/`.png`/`.jpg`/`.bmp`/`.gif`/`.exe`, use official Claude icon, or regenerate colored badge | `--icon`, `--default`, `--color`, `--label`, `--rebuild`, `--no-desktop` |
| `claude-fix tray <subcommand>` | Manage the unified system tray switcher (`start`, `stop`, `status`, `autostart on\|off`) | `--rebuild`, `--keep-in-taskbar`, `--no-keep-in-taskbar`, `--json` |

---

## Backups (`export` / `import`)

| Command | Description | Options / Flags |
| :--- | :--- | :--- |
| `claude-fix export <Profile\|--default> [ZipPath]` | Export a managed or default profile to `.zip` *(skips regenerable caches by default)* | `--default`, `--include-cache`, `--include-claude-config`, `--source-dir`, `--force`, `--json` |
| `claude-fix import <ZipPath> [Name\|--default]` | Import a `.zip` archive as a managed profile or restore to the default profile | `--default`, `--replace`, `--backup[=<Path>]`, `--backup-path`, `--include-cache`, `--force`, `--target-dir`, `--color`, `--icon`, `--label`, `--claude-config-dir`, `--user-data-dir`, `--isolate-localappdata`, `--no-desktop`, `--json` |

---

## Claude Code CLI & OAuth Routing

| Command | Description | Options / Flags |
| :--- | :--- | :--- |
| `claude-fix config-dir <Profile> [Path\|auto\|default]` | Pair or unpair a `CLAUDE_CONFIG_DIR` and create/remove `claude-<slug>` CLI commands (WSL2-native for WSL2 profiles by default; pass `--host` for host CLI) | `--host`, `--cli-path` |
| `claude-fix oauth-router <on\|off\|status>` | Enable, disable, or inspect `claude://` OAuth & connector link routing | `--open-default-apps`, `--force-restore`, `--json` |

---

## WSL2 Sandbox, Diagnostics & Uninstall

| Command | Description | Options / Flags |
| :--- | :--- | :--- |
| `claude-fix sandbox <subcommand>` | Manage the isolated WSL2 + WSLg sandbox (`init`, `install-cli`, `list`, `status`, `install-wsl`, `update`, `mount`, `unmount`, `reset-notice`, `remove`) | `--distro-name`, `--base-distro`, `--rootfs`, `--skip-claude-install`, `--with-cli`, `--probe`, `--mount-name`, `--read-only`, `--keep-cache`, `--json` |
| `claude-fix list` | List profiles, data paths, running state, last-used marker, and paired `CLAUDE_CONFIG_DIR` (`[WSL2]` / `[host]`) | `--json` |
| `claude-fix status` | Show resolved Claude Desktop executable, `claude://` router status, and profile summary | `--json` |
| `claude-fix doctor` | Diagnose Claude Desktop discovery, `umber-finch.bin` host audit, WSL2 & `.wslconfig`, WSL2 Linux `claude` CLI readiness, Default Apps, `PATH`, and host Claude Code CLI | `--json` |
| `claude-fix clean` | Uninstall `claude-fix`, remove shortcuts/`PATH`, and restore Windows registry *(keeps data & sandbox by default)* | `--purge-data`, `--purge-sandbox`, `--force-restore`, `--open-default-apps`, `--remove-spike` |
| `claude-fix help [command] [subcommand]` | Show general help, per-command help, or all options in one view | `--all` (`-a`) |
| `claude-fix version` | Show `claude-fix-windows` version (`--version`, `-v`) | — |

---

## Global Options

| Option | Description |
| :--- | :--- |
| `--json` | Output structured JSON (`doctor`, `list`, `status`, `rename`, `export`, `import`, `oauth-router`, `tray`, `sandbox`) |
| `--install-root <Path>` | Override installation root (default: `%USERPROFILE%\.claude-fix`) |
| `--profiles-root <Path>` | Override profiles root (default: `%APPDATA%\Claude-Profiles`) |
| `-h`, `--help` | Show help for `claude-fix` or any command / subcommand (`-?` and `/?` also accepted) |
