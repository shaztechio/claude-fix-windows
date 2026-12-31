# WSL2 Sandboxing & Umber Finch Deep-Dive

> **Status:** Available on `main` (Phases 0–3 shipped in PRs #30–#33). Works on **Windows 10/11 Home, Pro, Enterprise, and Education**.
>
> Prefer a visual ELI5 walkthrough? Read the **[4-Page Sunday Funnies Comic Strip: The Glass Room](WSL2-SANDBOX-COMIC.md)**.

---

## 1. What Was Umber Finch (`umber-finch.bin`)?

In late December 2026, independent researchers reverse-engineering **Claude Desktop** (e.g., `v20.3155.1`) discovered a dormant, encrypted ~255 KB WebAssembly module bundled inside the application (`resources/umber-finch.bin`).

### How It Worked
1. **Remote Activation Gate:** After sign-in, Claude Desktop queried `/api/organizations/{org}/device_check_token`. For a targeted subset of personal accounts (<10% of Free/Pro/Max/Ultra accounts; not Team, Enterprise, or API), Anthropic's servers returned a challenge and an **AES-256-GCM decryption key**.
2. **Deep Host Profiling (~153 Native Queries):** Once decrypted in memory, the module executed native OS queries producing up to 136 telemetry fields across the host machine:
   - **Hardware & Persistent IDs:** Machine IDs, motherboard serials, SMBIOS/ACPI firmware tables, and TPM public keys/signatures.
   - **Windows Registry & OS Config:** OS version/build, KMS/licensing status, Developer Mode, and Windows Insider settings.
   - **Security & Defense Software:** Windows Defender real-time/tamper protection and definition state, third-party antivirus presence, BitLocker disk encryption, and Secure Boot configuration.
   - **Network, Proxies & Open Ports:** Network interfaces, listening TCP ports, routing/DNS tables, `hosts` file edits, and local proxy tool footprints (e.g., Clash / Sing-box default ports).
   - **Virtualization, Debugging & Hooking Checks:** Detection for VMware, VirtualBox, QEMU, Parallels, Xen, cloud hosts, debuggers, and API hooking frameworks (**Frida**, **MinHook**).
   - **Session & Input Signals:** Local vs. RDP session state, user privileges/groups, environment variables, system uptime, and 5-second mouse/keyboard event-count windows (bot-detection signals).
3. **Encrypted Exfiltration:** Collected findings were compiled into an **application-layer encrypted payload** and uploaded back to Anthropic's servers.

### Current Status & Why Sandboxing Still Matters
- Anthropic stated Umber Finch was an unannounced anti-fraud experiment (Dec 15–27, 2026) targeting commercial account farms/resellers, disabled the server-side trigger, purged collected data (except where legally required), and stripped `umber-finch.bin` starting in **Claude Desktop `v20.3155.2`** (updating removes the binary).
- **The deeper lesson:** Even with `umber-finch.bin` removed, any auto-updating **full-trust** native desktop app retains full read access to everything your Windows user account can query. Profile isolation alone (`--user-data-dir` / `LOCALAPPDATA`) isolates accounts from *each other*, **not** from your Windows host.

---

## 2. Why Other Workarounds Fall Short on Windows

| Approach | Blocks host profiling? | Why it falls short |
| :--- | :--- | :--- |
| **`--user-data-dir` & MSIX (`runFullTrust`)** | **No** | Separates Chromium profile data only; Claude Desktop still runs with your full Windows user token and can read Registry, WMI, TPM/SMBIOS, Defender/BitLocker, listening ports, and user files. |
| **Local TLS proxy (`mitmproxy` + `--proxy-server`)** | **Weak / Reactive** | Strips HTTPS transport encryption so you can see/block known URLs (like `/device_check_token`), **but cannot read application-layer encrypted payloads**, breaks under TLS certificate pinning, and fails if telemetry piggybacks on normal API endpoints. |
| **Per-process API hooking / shimming (Detours / MinHook / Frida)** | **Dangerous / Fragile** | Injecting hook DLLs into signed MSIX `Claude.exe` triggers **Windows Defender / EDR malware quarantine**, conflicts with MSIX read-only `WindowsApps` & Chromium mitigations, and trips **anti-tamper / ban detectors** (Umber Finch explicitly scanned for MinHook & Frida). |
| **Sandboxie-Plus / Separate Windows User** | **Partial** | Sandboxie clashes with MSIX `WindowsApps` packaging (breaking Cowork, auto-updates, and Claude Code terminals). Neither approach cleanly seals machine-wide SMBIOS/TPM/WMI/Defender/port queries. |
| **Windows Sandbox (`.wsb`)** | **Yes** *(Pro/Ent only)* | **Not available on Windows 10/11 Home.** Even on Pro/Enterprise, `.wsb` wipes the entire VM on close (30–60s reinstall every launch), regenerates Windows DPAPI keys every boot (forcing **re-login every launch**), allows only **1 VM at a time**, and does not support Cowork. |
| **WSL2 + WSLg (`claude-fix-sandbox`)** | **Yes** *(Home & Pro)* | Uses Windows' built-in Hyper-V utility VM (free on **Windows Home, Pro, Enterprise, and Education**), boots in ~2–5 seconds, **persists logins**, runs multiple profiles side-by-side, and renders native Windows windows via WSLg. |

---

## 3. How the WSL2 Glass Room Works (ELI5)

Think of your Windows PC as your **house**. Normally, Claude Desktop lives inside the house with keys to the filing cabinets (`C:\`), house blueprints (Registry & WMI), alarm panel (Defender & BitLocker), and open doors (ports).

With **WSL2 sandboxing**, `claude-fix-windows` builds a **locked glass room** (`claude-fix-sandbox`) next to your house using Windows' built-in virtualization:

1. **Crystal clear from your side (WSLg):** Official Linux Claude Desktop renders directly onto your Windows desktop as a normal window—no clunky nested VM desktop.
2. **Locked solid from Claude's side:** Hardened `/etc/wsl.conf` disables Windows drive mounting (`automount=false`) and Windows binary execution (`interop=false`), runs under a non-root `claude` user, and isolates network ports behind default NAT networking.
3. **Fast, persistent multi-profile lockers:** Work, Personal, and Client profiles run simultaneously inside the glass room via `--user-data-dir`, booting in a few seconds with saved logins.
4. **Two tiny one-way slots for seamless sign-in:**
   - **Sandbox → Host (`https://`-only browser bridge):** Clicking **Sign in** writes the login URL to a private `chmod 600` FIFO relayed over `wsl.exe` stdout to `claude-<slug>.exe`, which strictly validates it (`https://` only, rate-limited) and opens your **Windows default browser** directly—no popup, no copy/paste, and `interop=false` stays 100% locked!
   - **Host → Sandbox (`claude://` OAuth ticket):** After signing in with your Windows password manager / passkeys, `claude-router.exe` validates the `claude://` callback URI and forwards *only* that link one-way into WSL2 (`Windows → Sandbox` works even with `interop=false`).
5. **Zero folders shared by default:** Your Windows drives stay invisible unless you explicitly opt in to share one specific project folder (`claude-fix sandbox mount`).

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
Turning on `interop=true` in WSL2 would allow Linux to run Windows executables (`cmd.exe`, `powershell.exe`, `reg.exe`), weakening sandbox isolation. Instead, `claude-fix-windows` keeps `interop=false` and mediates external link opening strictly on the Windows host:

1. **Private Per-PID FIFO (`/usr/local/bin/claude-fix-launch --url-bridge`):**
   - On primary launch from `claude-<slug>.exe`, `claude-fix-launch` creates a `chmod 600` FIFO at `/run/user/<uid>/claude-fix-url-$$.fifo`, opens it read-write on file descriptor `3` (preventing blocking writers and premature EOF), exports `CLAUDE_FIX_URL_FIFO`, and relays lines from fd `3` to `wsl.exe` stdout.
   - `claude-desktop`'s own stdout/stderr are redirected to `/dev/null` and fd `3` is closed inside `claude-desktop`, so Chromium/Electron logs never mix with bridge directives. A `trap ... EXIT INT TERM` handler tears down the relay and deletes the FIFO as soon as `claude-desktop` closes.
   - Secondary launches (e.g., `claude-router.exe` forwarding `claude://`) omit `--url-bridge`, exit in ~1.5s, and never disturb the primary window's FIFO.
2. **Automatic `xdg-open` Handoff (`/usr/local/bin/xdg-open`):**
   - When `CLAUDE_FIX_URL_FIFO` points to an active FIFO, `xdg-open` writes `__CLAUDE_FIX_OPEN_URL__:<https-url>` (with a 2-second timeout) and exits silently—no popup dialog.
   - If Claude Desktop is launched manually inside WSL without `claude-<slug>.exe`, `xdg-open` automatically falls back to copying the URL to the WSLg clipboard (`wl-copy`/`xclip`) and displaying a Zenity notice.
3. **Host-Side Validation & Rate Limiting (`ProcessLauncher.cs` + `Launcher/Program.cs`):**
   - `claude-<slug>.exe` blocks quietly on `wslProcess.StandardOutput.ReadLine()` (0% CPU, zero background daemons, zero open network ports) until Claude exits.
   - Every bridge line is parsed by `TryExtractOpenUrlFromBridgeLine` and validated by `IsValidExternalHttpsUrl`: **strictly `https://` only**, max 4 KB, valid host, rejecting `http://`, `file://`, `ms-*`, UNC paths, whitespace, quotes (`"`, `'`), angle brackets (`<`, `>`), backticks, and control characters.
   - Enforces a **1 open/second rate limit** so a misbehaving guest cannot tab-flood the host browser before calling `Process.Start` (`UseShellExecute = true`).

### Headless GNOME Keyring Auto-Unlock & Multi-Profile Rendering
- **Persistent encrypted logins (`--password-store=gnome-libsecret`):** Because headless WSL2 has no PAM graphical login to unlock GNOME Keyring, `claude-fix-launch` checks `busctl --user get-property org.freedesktop.secrets /org/freedesktop/secrets/aliases/default org.freedesktop.Secret.Collection Locked` before setting per-profile `XDG_*` paths. If locked or inactive, it generates a random `chmod 600` passphrase once at `~/.claude-profiles/.keyring-pass` and unlocks `gnome-keyring-daemon --replace --unlock --components=secrets --daemonize` without GUI prompts (leaving already-unlocked sessions untouched when launching a second profile).
- **Per-profile Wayland & XDG isolation:** Each profile receives isolated `XDG_CONFIG_HOME`, `XDG_CACHE_HOME`, and `XDG_DATA_HOME` directories under `~/.claude-profiles/<slug>/xdg/` (avoiding shared `~/.config/Claude` collisions) and launches with `--ozone-platform=wayland --enable-features=UseOzonePlatform,WaylandWindowDecorations` so multiple WSLg windows paint reliably side-by-side. To override Ubuntu/GNOME's default Close-only titlebar (`appmenu:close`), `claude-fix-launch` seeds per-profile GTK 3/4 `settings.ini` (`gtk-decoration-layout=:minimize,maximize,close`) and `sandbox init` / `sandbox update` compile a system-wide GSettings schema override (`/usr/share/glib-2.0/schemas/99-claude-fix.gschema.override`) for standard Windows-style right-aligned Minimize, Maximize, and Close buttons.

---

## 5. Prerequisites & First-Time WSL2 Setup

> **WSL2 is 100% optional.** Standard multi-profile mode (`claude-fix setup`) requires **no WSL2, no virtualization, and no Administrator privileges**. You only need WSL2 if you want OS-level VM sandboxing ("The Glass Room").

### System Requirements
- **OS:** Windows 11 (Home, Pro, Enterprise, or Education) or Windows 10 22H2 (Build 19044+) with the Microsoft Store WSL package (`>= 2.4.4`, includes WSLg).
- **Hardware:** 64-bit CPU with hardware virtualization (**Intel VT-x** or **AMD-V / SVM**) enabled in BIOS/UEFI.
- **Disk space:** ~4–6 GB free for the Ubuntu 24.04 sandbox image and Linux Claude Desktop.
- **Privileges:** One-time **Administrator** prompt to enable Windows' built-in WSL2 feature + a reboot; everyday `claude-fix` usage requires zero admin rights.

### Fresh PC (WSL2 Not Installed Yet) — 3 Steps

1. **Install WSL2 (no default distro needed):**
   Run the guided prerequisite installer (opens a single UAC prompt):
   ```powershell
   claude-fix sandbox install-wsl
   ```
   *(Or open PowerShell **as Administrator** manually and run `wsl --install --no-distribution`.)*
2. **Reboot Windows** so the Virtual Machine Platform and WSL2 kernel finish enabling.
3. **Create your sandboxed profiles** (normal non-admin PowerShell):
   ```powershell
   claude-fix setup --sandbox wsl2
   ```
   *(If you run `claude-fix setup --sandbox wsl2` before installing WSL2, the wizard automatically detects what is missing, offers to launch the elevated WSL2 install/update for you, or lets you fall back to standard native Windows profiles on the spot.)*

### Troubleshooting Common WSL2 Blockers

| Symptom / Readiness State | Cause | Fix |
| :--- | :--- | :--- |
| **`WslNotInstalled`** *(stub-only `wsl.exe`)* | Windows ships a built-in `C:\Windows\System32\wsl.exe` stub even when WSL2 is not installed. | Run `claude-fix sandbox install-wsl` (or `wsl --install --no-distribution` as Admin), then **reboot**. |
| **`UpdateRequired`** *(old inbox WSL or missing WSLg)* | Older inbox WSL lacks WSLg GUI support or WSL `2.4.4+` `--from-file` provisioning. | Run `claude-fix sandbox install-wsl` (or `wsl --update` as Admin). |
| **`VirtualizationDisabled`** *(`0x80370102` / `HCS_E_HYPERV_NOT_INSTALLED`)* | Hardware virtualization (**Intel VT-x** / **AMD-V**) is disabled in BIOS/UEFI, or you are inside a VM without nested virtualization. | Enable VT-x / AMD-V in BIOS/UEFI and ensure **Virtual Machine Platform** is enabled in Windows Features, then reboot. |
| **`WindowsVersionUnsupported`** *(Win10 build < 19044)* | Windows 10 builds earlier than 21H2 do not support Store WSL + WSLg GUI apps. | Upgrade Windows to Windows 10 22H2+ / Windows 11, or use native mode (`claude-fix setup`). |
| **Corporate / managed PC (no Admin or VT-x locked)** | IT policy blocks installing WSL2 or enabling virtualization. | Use native Windows multi-profile mode (`claude-fix setup`): zero admin rights, full multi-account isolation, taskbar icons, OAuth routing, and Claude Code pairing. |

Check readiness anytime with `claude-fix sandbox status` or `claude-fix doctor`.

---

## 6. CLI Usage & Security Invariants

### Everyday Commands

```powershell
# Optional one-time WSL2 install/update if WSL2 is not ready yet (requires Admin + reboot)
claude-fix sandbox install-wsl

# Guided one-command setup (checks WSL2 + initializes sandbox + creates WSL2 profiles + enables OAuth router)
claude-fix setup --sandbox wsl2

# Or step-by-step:
# 1. One-time sandbox setup (creates locked-down distro + installs official Linux Claude Desktop)
claude-fix sandbox init

# 2. Create sandboxed profiles (reuses Start Menu / Desktop shortcuts & custom icons)
claude-fix create Work Personal --sandbox wsl2

# 3. Launch normally
claude-fix launch Work

# 4. Everyday sandbox maintenance & opt-in single-folder mounting
claude-fix sandbox list
claude-fix sandbox status --probe
claude-fix sandbox update
claude-fix sandbox mount "C:\Projects\my-app"      # Supports --read-only
claude-fix sandbox unmount "C:\Projects\my-app"
claude-fix sandbox remove                          # Unregisters claude-fix-sandbox
```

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
- **Dedicated distro only:** Never modifies the user's existing WSL distros (`Ubuntu`, `Debian`, etc.).
- **No shell interpolation across Windows → WSL2:** `ProcessLauncher.cs` invokes a fixed root-owned Linux wrapper (`/usr/local/bin/claude-fix-launch`) directly by argv—never `bash -lc "..."`—enforcing `IsValidSlug`, `IsValidClaudeUri`, and Win32 `CommandLineToArgvW` escaping.
- **NAT networking check:** `claude-fix doctor` warns if `%USERPROFILE%\.wslconfig` sets `networkingMode=mirrored` (which shares host loopback/ports instead of isolating behind NAT).
- **Zero cold-boot during status checks:** `ProfileDetector.cs` checks `wsl.exe --list --running` before probing Linux profiles so `claude-fix list`, `tray`, and `claude-router.exe` stay fast and never wake a stopped VM.
- **Known trade-offs:** Windows-native `.exe` MCP servers and Windows Computer Use are intentionally unreachable from inside WSL2 (Linux MCP servers and Linux Claude Code work inside the distro). Linux Cowork requires nested virtualization (`nestedVirtualization=true` in `.wslconfig` on Windows 11 + KVM).

---

## 7. Implementation Milestones (Completed)

- [x] **Phase 0 — Feasibility Spike (`scripts/spike-wsl2.ps1`, PR #30):** Validated offline `.wsl` provisioning from Microsoft's `DistributionInfo.json` with SHA256 verification, hardened `/etc/wsl.conf` (`automount=false`, `interop=false`, `appendWindowsPath=false`, non-root `claude`), official Linux `claude-desktop` APT install, per-profile Wayland + `XDG_*` rendering, clipboard `xdg-open` sign-in bridge, and one-way `claude://` forwarding.
- [x] **Phase 1 — Provisioning & Diagnostics (`SandboxWsl.psm1`, `Doctor.psm1`, `Config.psm1`, PR #31):** Implemented `sandbox init|status|update|mount|unmount|remove`, backwards-compatible `config.json` sandbox schema, WSL2/mirrored-network diagnostics, and host `umber-finch.bin` audit in `claude-fix doctor`.
- [x] **Phase 2 — Shared C# Launcher, Router & Detector (`ConfigModels.cs`, `ProcessLauncher.cs`, `ProfileDetector.cs`, `Launcher`, `Router`, `Tray`, PR #32):** Wired direct-argv `wsl.exe --exec` launching, zero-cold-boot batched WSL2 detection, `[WSL2]` chooser/tray badges, and `claude-fix create --sandbox wsl2`.
- [x] **Phase 3 — Setup Wizard, Uninstall & Tests (`Setup.psm1`, `uninstall.ps1`, PR #33):** Added `claude-fix setup --sandbox wsl2`, safe `-PurgeSandbox` / `--purge-sandbox` handling (preserving `<InstallRoot>\sandbox` by default), and Pester + C# unit tests.
- [x] **Post-Release Hardening & UX (PRs #35 & #36):** Added idempotent headless GNOME Keyring auto-unlock (`--password-store=gnome-libsecret` + `busctl` check + `.keyring-pass`) for persistent logins across WSL restarts, and the one-way `https://`-only Host Browser URL Bridge (`--url-bridge` private FIFO → `Launcher/Program.cs` strict validator + 1/sec rate limit → Windows default browser).
