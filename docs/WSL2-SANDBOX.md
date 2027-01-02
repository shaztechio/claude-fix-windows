# WSL2 Sandboxing & Umber Finch Deep-Dive

- **Status:** Available on `main` (Phases 0–3 shipped in PRs #30–#33). Works on **Windows 10/11 Home, Pro, Enterprise, and Education**.
- **Prefer a visual ELI5 walkthrough?** Read the **[4-Page Sunday Funnies Comic Strip: The Glass Room](WSL2-SANDBOX-COMIC.md)**.

---

## 1. What Was Umber Finch (`umber-finch.bin`)?

In late December 2026, independent researchers reverse-engineering **Claude Desktop** (e.g., `v20.3155.1`) discovered a dormant, encrypted ~255 KB WebAssembly module bundled inside the app (`resources/umber-finch.bin`).

### How It Worked

1. **Remote Activation Gate**
   - After sign-in, Claude Desktop queried `/api/organizations/{org}/device_check_token`.
   - For a targeted subset of personal accounts (<10% of Free/Pro/Max/Ultra; not Team, Enterprise, or API), Anthropic's servers returned a challenge and an **AES-256-GCM decryption key**.
2. **Deep Host Profiling (~153 Native Queries)**
   - Once decrypted in memory, the module ran native OS queries producing up to 136 telemetry fields:
   - **Hardware & Persistent IDs:** Machine IDs, motherboard serials, SMBIOS/ACPI firmware tables, TPM public keys/signatures.
   - **Windows Registry & OS Config:** OS version/build, KMS/licensing status, Developer Mode, Windows Insider settings.
   - **Security & Defense Software:** Windows Defender real-time/tamper protection and definition state, third-party antivirus, BitLocker encryption, Secure Boot.
   - **Network, Proxies & Open Ports:** Network interfaces, listening TCP ports, routing/DNS tables, `hosts` file edits, local proxy footprints (e.g., Clash / Sing-box default ports).
   - **Virtualization, Debugging & Hooking Checks:** Detection for VMware, VirtualBox, QEMU, Parallels, Xen, cloud hosts, debuggers, and hooking frameworks (**Frida**, **MinHook**).
   - **Session & Input Signals:** Local vs. RDP session state, user privileges/groups, environment variables, uptime, and 5-second mouse/keyboard event-count windows.
3. **Encrypted Exfiltration**
   - Collected findings were bundled into an **application-layer encrypted payload** and uploaded back to Anthropic's servers.

### Current Status & Why Sandboxing Still Matters

- **Incident resolution:**
  - Anthropic described Umber Finch as an unannounced anti-fraud experiment (Dec 15–27, 2026) targeting commercial account farms/resellers.
  - Anthropic disabled the server-side trigger, purged collected data (except where legally required), and removed `umber-finch.bin` starting in **Claude Desktop `v20.3155.2`**.
- **The deeper lesson:**
  - Any auto-updating **full-trust** native desktop app retains full read access to everything your Windows user account can query.
  - Profile isolation (`--user-data-dir` / `LOCALAPPDATA`) isolates accounts from *each other*, **not** from your Windows host.

---

## 2. Why Other Workarounds Fall Short on Windows

| Approach | Blocks host profiling? | Why it falls short |
| :--- | :--- | :--- |
| **`--user-data-dir` & MSIX (`runFullTrust`)** | **No** | Separates Chromium profile folders only; still runs with your full Windows user token (Registry, WMI, TPM/SMBIOS, Defender/BitLocker, ports, user files). |
| **Local TLS proxy (`mitmproxy` + `--proxy-server`)** | **Weak / Reactive** | Can inspect/block known URLs (e.g., `/device_check_token`), but **cannot read application-layer encrypted payloads**, breaks under TLS pinning, and misses piggybacked API traffic. |
| **API hooking / shimming (Detours / MinHook / Frida)** | **Dangerous / Fragile** | DLL injection into signed MSIX `Claude.exe` triggers **Defender / EDR quarantine**, conflicts with `WindowsApps` & Chromium mitigations, and trips **anti-tamper / ban checks** (Umber Finch scanned for MinHook & Frida). |
| **Sandboxie-Plus / Separate Windows User** | **Partial** | Sandboxie clashes with MSIX `WindowsApps` (breaking Cowork, auto-updates, Claude Code terminals); neither seals machine-wide SMBIOS/TPM/WMI/Defender/port queries. |
| **Windows Sandbox (`.wsb`)** | **Yes** *(Pro/Ent only)* | **Unavailable on Windows Home.** Wipes the VM on close (30–60s reinstall every time), regenerates DPAPI keys every boot (**re-login every launch**), allows only **1 VM**, and lacks Cowork. |
| **WSL2 + WSLg (`claude-fix-sandbox`)** | **Yes** *(Home & Pro)* | Uses Windows' built-in Hyper-V utility VM (free on **Home, Pro, Enterprise, Education**), boots in ~2–5s, **persists logins**, runs multiple profiles side-by-side, and renders native Windows windows via WSLg. |

---

## 3. How the WSL2 Glass Room Works (ELI5)

Think of your Windows PC as your **house**:
- Normally, Claude Desktop lives inside the house with access to your files (`C:\`), blueprints (Registry & WMI), alarm panel (Defender & BitLocker), and open doors (ports).
- With **WSL2 sandboxing**, `claude-fix-windows` places official Linux Claude Desktop inside a **locked glass room** (`claude-fix-sandbox`) next to your house:

1. **Crystal clear from your side (WSLg):** Renders directly onto your Windows desktop as normal windows—no nested VM desktop.
2. **Locked solid from Claude's side:** Hardened `/etc/wsl.conf` enforces `automount=false`, `interop=false`, non-root user `claude`, and isolated NAT networking.
3. **Fast, persistent multi-profile lockers:** *Work*, *Personal*, and *Client* run side-by-side via `--user-data-dir`, booting in seconds with saved logins.
4. **Two tiny one-way slots for seamless sign-in:**
   - **Sandbox → Host (`https://`-only bridge):** Clicking **Sign in** writes the URL to a private `chmod 600` FIFO relayed over `wsl.exe` stdout to `claude-<slug>.exe`, which validates `https://` (rate-limited) and opens your **Windows default browser**—keeping `interop=false` locked.
   - **Host → Sandbox (`claude://` OAuth ticket):** After signing in with your Windows password manager / passkeys, `claude-router.exe` validates the `claude://` callback and forwards *only* that URI one-way into WSL2.
5. **Zero folders shared by default:** Windows drives stay hidden unless you explicitly opt in to mount one folder (`claude-fix sandbox mount`).

### Architecture & Isolation Boundary

```mermaid
flowchart LR
    subgraph Host["Your Windows PC (Protected Host)"]
        Private["Private Host Data (C: Drive, Registry, WMI, TPM, Antivirus, Open Ports)"]
        Shortcut["Start Menu / Desktop Icon (Claude Work / Personal)"]
        Browser["Your Windows Default Browser (Sign-In & Connectors)"]
        Router["claude-router.exe (Validates claude:// Ticket)"]
        Launcher["claude-work.exe (Silent Launcher + https:// URL Bridge)"]
    end

    subgraph Wall["Hyper-V VM Wall (WSL2 — Works on Windows Home & Pro)"]
        subgraph Sandbox["Locked Glass Room: claude-fix-sandbox (Linux)"]
            Wrapper["claude-fix-launch (--url-bridge + GNOME Keyring + Per-PID FIFO)"]
            XdgOpen["xdg-open (Writes https:// to Private FIFO)"]
            ClaudeW["Claude Desktop (Work Profile — Wayland + XDG Isolated)"]
            ClaudeP["Claude Desktop (Personal Profile — Wayland + XDG Isolated)"]
            NoAccess["Blocked: No C: Drive, No Windows Apps, No Registry or Hardware IDs"]
        end
    end

    Shortcut --> Launcher
    Launcher -->|"1. wsl.exe --exec --url-bridge work"| Wrapper
    Wrapper --> ClaudeW
    ClaudeW -->|"2. Click Sign In"| XdgOpen
    XdgOpen -->|"3. Private FIFO -> stdout"| Launcher
    Launcher -->|"4. Strict https:// only (1/sec)"| Browser
    Browser -->|"5. claude:// callback"| Router
    Router -->|"6. One-way validated ticket"| ClaudeW
    ClaudeW -.->|"Normal app window on screen (WSLg)"| Host
    ClaudeP -.->|"Normal app window on screen (WSLg)"| Host
    Sandbox -.->|"Blocked by VM + automount=false + interop=false"| Private
```

### Launch & One-Way OAuth Sign-In Flow

```mermaid
sequenceDiagram
    actor User
    participant Win as Windows Shortcut / Browser
    participant Launcher as claude-work.exe (Launcher + URL Bridge)
    participant Router as claude-router.exe (OAuth Router)
    participant VM as WSL2 Sandbox (claude-fix-launch + xdg-open)
    participant App as Linux Claude Desktop (Wayland + Keyring)

    User->>Win: Clicks "Claude (Work)" icon
    Win->>Launcher: Runs claude-work.exe
    Launcher->>VM: wsl.exe --exec claude-fix-launch --url-bridge work
    VM->>VM: Auto-unlock GNOME Keyring & open private chmod 600 FIFO
    VM->>App: Starts claude-desktop (Wayland, XDG isolated, gnome-libsecret)
    App-->>User: Appears as normal Windows window via WSLg

    Note over VM,Win: Sandbox cannot read C:\, Registry, WMI, TPM, or run .exe files

    User->>App: Clicks "Sign in"
    App->>VM: Calls /usr/local/bin/xdg-open (https://claude.ai/login?...)
    VM-->>Launcher: Relays __CLAUDE_FIX_OPEN_URL__:https://... over stdout
    Launcher->>Launcher: Validates https:// only (no whitespace/quotes, 1 open/sec)
    Launcher->>Win: Opens Windows default browser directly
    User->>Win: Completes sign-in (host password manager / passkeys)
    Win->>Router: Fires claude://oauth/callback?...
    Router->>Router: Validates URI & detects running WSL2 profile
    Router->>VM: wsl.exe --exec claude-fix-launch work -- "claude://..."
    VM->>App: Hands callback via second-instance
    App-->>User: Logged in (session encrypted & persisted in GNOME Keyring)
```

---

## 4. Bridge Internals & Headless GNOME Keyring

### One-Way `https://`-Only Host Browser Bridge (Keeping `interop=false`)

Enabling `interop=true` would let Linux invoke Windows binaries (`cmd.exe`, `powershell.exe`, `reg.exe`), weakening isolation. Instead, `claude-fix-windows` keeps `interop=false` and mediates browser opens on the host:

1. **Private Per-PID FIFO (`/usr/local/bin/claude-fix-launch --url-bridge`)**
   - Primary launches from `claude-<slug>.exe` create a `chmod 600` FIFO at `/run/user/<uid>/claude-fix-url-$$.fifo`, hold it read-write on fd `3` (avoiding blocking writers / premature EOF), export `CLAUDE_FIX_URL_FIFO`, and relay fd `3` to `wsl.exe` stdout.
   - `claude-desktop` stdout/stderr go to `/dev/null` and fd `3` is closed inside `claude-desktop`, keeping app logs separate from bridge directives.
   - A `trap ... EXIT INT TERM` handler cleans up the relay and FIFO on exit.
   - Secondary launches (`claude-router.exe` forwarding `claude://`) omit `--url-bridge`, exit in ~1.5s, and never disturb the primary FIFO.

2. **Automatic `xdg-open` Handoff (`/usr/local/bin/xdg-open`)**
   - When `CLAUDE_FIX_URL_FIFO` is active, writes `__CLAUDE_FIX_OPEN_URL__:<https-url>` (2-second timeout) and exits silently—no popup dialog.
   - If launched manually inside WSL without `claude-<slug>.exe`, falls back to copying the URL via `wl-copy`/`xclip` and showing a Zenity notice.

3. **Host-Side Validation & Rate Limiting (`ProcessLauncher.cs` + `Launcher/Program.cs`)**
   - `claude-<slug>.exe` blocks quietly on `wslProcess.StandardOutput.ReadLine()` (0% CPU, no background daemons, no open ports) until Claude exits.
   - `TryExtractOpenUrlFromBridgeLine` + `IsValidExternalHttpsUrl` enforce: **strictly `https://` only**, max 4 KB, valid host—rejecting `http://`, `file://`, `ms-*`, UNC paths, whitespace, quotes (`"`, `'`), `<`, `>`, backticks, and control chars.
   - Enforces a **1 open/second rate limit** against tab-flooding before calling `Process.Start` (`UseShellExecute = true`).

### Headless GNOME Keyring Auto-Unlock & Multi-Profile Rendering

- **Persistent encrypted logins (`--password-store=gnome-libsecret`):**
  - Headless WSL2 has no PAM graphical login to unlock GNOME Keyring.
  - Before setting per-profile `XDG_*` paths, `claude-fix-launch` checks `busctl --user get-property org.freedesktop.secrets /org/freedesktop/secrets/aliases/default org.freedesktop.Secret.Collection Locked`.
  - If locked or inactive, generates a random `chmod 600` passphrase once at `~/.claude-profiles/.keyring-pass` and unlocks `gnome-keyring-daemon --replace --unlock --components=secrets --daemonize` silently (leaving already-unlocked sessions untouched when launching a second profile).
- **Per-profile Wayland & XDG isolation:**
  - Assigns each profile isolated `XDG_CONFIG_HOME`, `XDG_CACHE_HOME`, and `XDG_DATA_HOME` directories under `~/.claude-profiles/<slug>/xdg/` (preventing `~/.config/Claude` collisions).
  - Launches with `--ozone-platform=wayland --enable-features=UseOzonePlatform,WaylandWindowDecorations` for reliable side-by-side WSLg rendering.
  - Overrides Ubuntu/GNOME's Close-only titlebar (`appmenu:close`) with right-aligned **Minimize** and **Maximize** buttons only (`:minimize,maximize`, intentionally omitting `×` so Windows close-to-tray muscle memory cannot accidentally stop running agents) by seeding per-profile GTK 3/4 `settings.ini` and compiling a system-wide GSettings override (`/usr/share/glib-2.0/schemas/99-claude-fix.gschema.override`) during `sandbox init` / `sandbox update`.

---

## 5. Prerequisites & First-Time WSL2 Setup

- **WSL2 is 100% optional:** Standard multi-profile mode (`claude-fix setup`) requires **no WSL2, no virtualization, and no Administrator privileges**.
- Only enable WSL2 if you want OS-level VM sandboxing ("The Glass Room").

### System Requirements
- **OS:** Windows 11 (Home, Pro, Enterprise, Education) or Windows 10 22H2 (Build 19044+) with Microsoft Store WSL (`>= 2.4.4`, includes WSLg).
- **Hardware:** 64-bit CPU with hardware virtualization (**Intel VT-x** or **AMD-V / SVM**) enabled in BIOS/UEFI.
- **Disk space:** ~4–6 GB free for Ubuntu 24.04 + Linux Claude Desktop.
- **Privileges:** One-time **Administrator** prompt + reboot to enable WSL2; everyday `claude-fix` usage requires zero admin rights.

### Fresh PC (WSL2 Not Installed Yet) — 3 Steps

1. **Install WSL2 (no default distro needed)**
   ```powershell
   claude-fix sandbox install-wsl
   ```
   - Opens a single UAC prompt (or run `wsl --install --no-distribution` manually in an elevated PowerShell).
2. **Reboot Windows**
   - Completes enabling Virtual Machine Platform and the WSL2 kernel.
3. **Create your sandboxed profiles** *(normal non-admin PowerShell)*
   ```powershell
   claude-fix setup --sandbox
   ```
   - If WSL2 is missing or outdated, the wizard automatically detects it, offers to launch the elevated install/update, or lets you fall back to native Windows profiles.

### Troubleshooting Common WSL2 Blockers

| Symptom / Readiness State | Cause | Fix |
| :--- | :--- | :--- |
| **`WslNotInstalled`** *(stub `wsl.exe`)* | Windows ships a `System32\wsl.exe` stub even when WSL2 isn't installed. | Run `claude-fix sandbox install-wsl` (or `wsl --install --no-distribution` as Admin), then **reboot**. |
| **`UpdateRequired`** *(old inbox WSL / no WSLg)* | Older inbox WSL lacks WSLg GUI support or `2.4.4+` `--from-file` provisioning. | Run `claude-fix sandbox install-wsl` (or `wsl --update` as Admin). |
| **`VirtualizationDisabled`** *(`0x80370102` / `HCS_E_HYPERV_NOT_INSTALLED`)* | **Intel VT-x** / **AMD-V** is disabled in BIOS/UEFI, or inside a VM without nested virtualization. | Enable VT-x / AMD-V in BIOS/UEFI + **Virtual Machine Platform** in Windows Features, then reboot. |
| **`WindowsVersionUnsupported`** *(Win10 build < 19044)* | Windows 10 builds before 21H2 do not support Store WSL + WSLg. | Upgrade to Windows 10 22H2+ / Windows 11, or use native mode (`claude-fix setup`). |
| **Corporate / managed PC** *(no Admin or locked VT-x)* | IT policy blocks WSL2 or virtualization. | Use native mode (`claude-fix setup`): zero admin rights, full multi-profile isolation, icons, OAuth router, and Claude Code pairing. |

Check readiness anytime with `claude-fix sandbox status` or `claude-fix doctor`.

---

## 6. CLI Usage & Security Invariants

### Everyday Commands

```powershell
# Optional one-time WSL2 install/update (requires Admin + reboot)
claude-fix sandbox install-wsl

# Guided one-command setup (checks WSL2 + initializes sandbox + creates profiles + enables router)
claude-fix setup --sandbox

# Or step-by-step:
claude-fix sandbox init                            # One-time distro + Linux Claude Desktop install (add --with-cli for Linux Claude Code)
claude-fix sandbox install-cli                     # Install Linux Claude Code CLI inside the sandbox anytime
claude-fix create Work Personal --sandbox          # Sandboxed profiles with shortcuts & custom icons
claude-fix config-dir Work                         # Pair WSL2-native claude-work shim (or pass --host <WinPath> for host CLI)
claude-fix launch Work                             # Launch normally

# Everyday maintenance & opt-in single-folder mounting
claude-fix sandbox list
claude-fix sandbox status --probe
claude-fix sandbox update
claude-fix sandbox reset-notice                    # Re-enable the WSLg launch notice dialog
claude-fix sandbox mount "C:\Projects\my-app"      # Supports --read-only
claude-fix sandbox unmount "C:\Projects\my-app"
claude-fix sandbox remove                          # Unregisters claude-fix-sandbox
```

### Why the `×` Button Is Disabled & How to Close WSLg Windows

- **Why the `×` close button is hidden (protecting running agents):**
  - On native Windows Claude Desktop, clicking `×` **always hides the window to the system tray**, leaving long-running **agents**, Cowork sessions, MCP tools, and scheduled tasks running safely in the background.
  - Official Linux Claude Desktop inside WSLg has **no close-to-tray mode** (`window-all-closed` immediately calls `app.quit()`), so a single muscle-memory click on `×` terminates the entire app and aborts any active agent execution without warning.
  - To match Windows' safe default behavior, WSLg profile windows show **Minimize (`—`)** and **Maximize (`□`)** only (`:minimize,maximize`), so top-right clicks never kill running agents.
- **How to tuck a window away (keep agents running):**
  - Click **`—` (Minimize)** on the title bar, click the profile's **Windows Taskbar icon**, or press **`Win + Down`**.
- **How to intentionally close / quit a WSLg Claude Desktop window:**
  1. **Windows Taskbar:** Right-click the profile's taskbar icon → **Close window**.
  2. **Keyboard shortcuts:** Press **`Ctrl + Q`** or **`Alt + F4`** while the window is focused.
  3. **Title-bar context menu:** Right-click the window's title bar → **Close**.
  4. **Profile Picker or System Tray:** Right-click the `[WSL2]` profile in `claude-fix launch` (or select it in `claude-fix tray`) → **Quit Profile**.
- **Dismissible launch notice:**
  - When launching a WSLg profile, `claude-<slug>.exe` displays a non-blocking notice summarizing why the profile runs in WSLg, why `×` is disabled, and how to close it, with a **Don't show this notice again** checkbox saved globally in `%USERPROFILE%\.claude-fix\state.json`.
  - Run `claude-fix sandbox reset-notice` anytime to clear the checkbox and show the notice again on the next launch (check its current state with `claude-fix sandbox status`).

### Hardened `/etc/wsl.conf` Inside `claude-fix-sandbox`

```ini
[boot]
systemd=true

[automount]
enabled=false

[interop]
enabled=false
appendWindowsPath=false

[user]
default=claude
```

### Security Invariants

- **Dedicated distro only:** Never modifies your existing WSL distros (`Ubuntu`, `Debian`, etc.).
- **No shell interpolation across Windows → WSL2:**
  - `ProcessLauncher.cs` and `WslCliHelper.cs` invoke fixed root-owned wrappers (`/usr/local/bin/claude-fix-launch`, `/usr/local/bin/claude-fix-cli`, `/usr/local/bin/claude-fix-url-relay`) directly by argv—never `bash -lc "..."`.
  - Enforces `IsValidSlug`, `IsValidClaudeUri`, strict `/home/<user>/` path confinement, and Win32 `CommandLineToArgvW` escaping.
- **NAT networking check:** `claude-fix doctor` warns if `%USERPROFILE%\.wslconfig` sets `networkingMode=mirrored` (which shares host loopback/ports instead of NAT).
- **Zero cold-boot during status checks:** `ProfileDetector.cs` checks `wsl.exe --list --running` first so `list`, `tray`, and `claude-router.exe` never wake a stopped VM.
- **Known trade-offs:**
  - Windows-native `.exe` MCP servers and Windows Computer Use are intentionally unreachable from inside WSL2 (Linux MCP servers and Linux Claude Code work inside the distro).
  - Linux Cowork requires nested virtualization (`nestedVirtualization=true` in `.wslconfig` on Windows 11 + KVM).

### WSL2-Native Claude Code CLI Shims (`claude-<slug>`)

- **Sandbox-by-default:** Running `claude-fix config-dir <WslProfile>` (or `claude-fix create <Name> --sandbox wsl2 --claude-config-dir auto`) pairs `/home/claude/.claude-profiles/<slug>/claude-config` and generates `claude-<slug>` shims backed by `claude-wsl-cli.exe` → `/usr/local/bin/claude-fix-cli`. Your Windows terminal is only the attached TTY; Linux `claude` executes inside `claude-fix-sandbox`.
- **Per-profile `CLAUDE_CONFIG_DIR` + `XDG_*` isolation & Desktop parity:**
  - Both Linux `claude-desktop` (via `claude-fix-launch --config-dir`) and Linux `claude` (via `claude-fix-cli --config-dir`) export the same per-profile `CLAUDE_CONFIG_DIR`.
  - `claude-fix-cli` also isolates `XDG_CONFIG_HOME`, `XDG_CACHE_HOME`, and `XDG_DATA_HOME` under `/home/claude/.claude-profiles/<slug>/xdg/{config,cache,data}` (`chmod 700`), matching `claude-fix-launch` so MCP servers and helper tools never collide across profiles.
- **Install Linux CLI:** Run `claude-fix sandbox install-cli` (or `claude-fix sandbox init --with-cli`). `claude-fix sandbox update` refreshes `/usr/local/bin/claude-fix-cli`, `/usr/local/bin/claude-fix-url-relay`, Linux `claude` (if installed), and rebuilds `claude-wsl-cli.exe`.
- **Host-browser OAuth login (sideband `https://` bridge):**
  - Because `claude`'s stdout is an interactive ConPTY TUI, `claude-wsl-cli.exe` spawns a quiet background sideband relay (`/usr/local/bin/claude-fix-url-relay`) reading a per-session `0600` FIFO (`/home/<user>/.claude-profiles/<slug>/url-<16hex>.fifo`) and exports `CLAUDE_FIX_URL_FIFO` + `BROWSER=/usr/local/bin/xdg-open` into `claude-fix-cli`.
  - Validated `https://`-only URLs (via `ProcessLauncher.TryExtractOpenUrlFromBridgeLine`, 1 open/sec rate limit) auto-open your Windows default browser just like WSLg; when `claude` exits, closing relay stdin cleanly terminates the relay and removes the FIFO.
- **Interactive confirmation-gated auto-mount:**
  - **Saved mounts (fast path):** If your Windows `cwd` matches an entry in `sandbox.mounts` (longest prefix match), `claude-wsl-cli.exe` ensures the `drvfs` mount is active (auto-remounting if the VM restarted) and lands directly in `/home/claude/workspace/<mount>/...`.
  - **Unmounted folders:** After running host safety checks (`IsSafeHostAutoMountPath` — refusing drive roots, system/user directories, `.claude-fix`, `Claude-Profiles`, and NTFS junctions) and optional `.git` repo-root detection, `claude-wsl-cli.exe` prompts interactively on the host before entering the VM:
    - `[1]` Mount read-write for this session (non-lazy `EBUSY`-safe unmount on exit)
    - `[2]` Mount read-write and save to `sandbox.mounts`
    - `[3]` Mount read-only for this session (unmount on exit)
    - `[4]` Start in `/home/claude/workspace` without mounting
    - `[q]` Cancel
  - **Non-interactive / piped runs:** Fail fast (exit `2`) with a hint (`claude-fix sandbox mount .` or `--no-mount`) instead of hanging.
  - **No guest `sudo`:** Mounts and unmounts are invoked from the Windows host via `System32\wsl.exe -u root`; mount-name collisions are disambiguated with a 6-char SHA-256 suffix.
- **Explicit host opt-out:** Pass `--host <WinPath>` to `config-dir` or `create` if you intentionally want Claude Desktop sandboxed in WSL2 while running Claude Code CLI on the Windows host (labeled `[host]` in `list` and `CLI (host)` in the Profile Picker).

```mermaid
flowchart TB
    subgraph HOST["Windows Host (Terminal / Picker)"]
        USER["User runs: claude-work [args] from host CWD"]
        SHIM["Host Shim: bin\\claude-work.cmd / .ps1"]
        BRIDGE["claude-wsl-cli.exe (C# Console Proxy)"]
        RELAY_LOOP["Background Thread: https:// URL Bridge (1/sec)"]
        BROWSER["Windows Default Browser"]

        USER --> SHIM --> BRIDGE
        BRIDGE -. "Interactive auto-mount prompt (if unmounted)" .-> BRIDGE
        RELAY_LOOP -- "Validated https:// only" --> BROWSER
    end

    WSL_CLI["System32\\wsl.exe -u claude --exec /usr/local/bin/claude-fix-cli (TTY inherited)"]
    WSL_RELAY["System32\\wsl.exe -u claude --exec /usr/local/bin/claude-fix-url-relay (sideband)"]

    BRIDGE --> WSL_CLI
    BRIDGE --> WSL_RELAY
    WSL_RELAY -- "__CLAUDE_FIX_OPEN_URL__:https://..." --> RELAY_LOOP

    subgraph VM["WSL2 Sandbox: claude-fix-sandbox (automount=false, interop=false, NAT)"]
        CLIWRAP["/usr/local/bin/claude-fix-cli (CLAUDE_CONFIG_DIR + XDG_* + CLAUDE_FIX_URL_FIFO)"]
        RELAY["/usr/local/bin/claude-fix-url-relay (0600 FIFO -> stdout)"]
        CC["Linux Claude Code CLI"]
        STATE["/home/claude/.claude-profiles/work/ (claude-config + xdg)"]
        MNT["/home/claude/workspace/<mount> (saved or session drvfs)"]

        CLIWRAP --> CC
        CC --> STATE
        CC --> MNT
        CC -. "xdg-open -> FIFO" .-> RELAY
    end

    WSL_CLI --> CLIWRAP
    WSL_RELAY --> RELAY
```

---

## 7. Implementation Milestones (Completed)

- [x] **Phase 0 — Feasibility Spike (`scripts/spike-wsl2.ps1`, PR #30)**
  - Validated SHA256-verified offline `.wsl` provisioning from Microsoft's `DistributionInfo.json` and hardened `/etc/wsl.conf`.
  - Verified official Linux `claude-desktop` APT install, per-profile Wayland + `XDG_*` rendering, clipboard `xdg-open` bridge, and one-way `claude://` forwarding.
- [x] **Phase 1 — Provisioning & Diagnostics (`SandboxWsl.psm1`, `Doctor.psm1`, `Config.psm1`, PR #31)**
  - Implemented `sandbox init|status|update|mount|unmount|remove` and backwards-compatible `config.json` sandbox schema.
  - Added WSL2/mirrored-network diagnostics and host `umber-finch.bin` audit in `claude-fix doctor`.
- [x] **Phase 2 — Shared C# Launcher, Router & Detector (`ConfigModels.cs`, `ProcessLauncher.cs`, `ProfileDetector.cs`, `Launcher`, `Router`, `Tray`, PR #32)**
  - Wired direct-argv `wsl.exe --exec` launching, zero-cold-boot batched WSL2 detection, `[WSL2]` chooser/tray badges, and `claude-fix create --sandbox wsl2`.
- [x] **Phase 3 — Setup Wizard, Uninstall & Tests (`Setup.psm1`, `uninstall.ps1`, PR #33)**
  - Added `claude-fix setup --sandbox wsl2`, safe `-PurgeSandbox` / `--purge-sandbox` handling (preserving `<InstallRoot>\sandbox` by default), and Pester + C# unit tests.
- [x] **Post-Release Hardening & UX (PRs #35 & #36)**
  - Added idempotent headless GNOME Keyring auto-unlock (`--password-store=gnome-libsecret` + `busctl` check + `.keyring-pass`) for persistent logins across WSL restarts.
  - Added the one-way `https://`-only Host Browser URL Bridge (`--url-bridge` private FIFO → `Launcher/Program.cs` strict validator + 1/sec rate limit → Windows default browser).
- [x] **WSL2-Native Claude Code CLI Shims (`#76`)**
  - Added `claude-wsl-cli.exe` (`WslCliHelper.cs`, `WslCli/Program.cs`), `/usr/local/bin/claude-fix-cli` (per-profile `CLAUDE_CONFIG_DIR` + `XDG_*`), `/usr/local/bin/claude-fix-url-relay` (sideband `https://` browser bridge), `sandbox install-cli` / `init --with-cli`, confirmation-gated interactive auto-mounting, and `--host` opt-out.
