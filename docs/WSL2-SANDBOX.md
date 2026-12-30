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
4. **One-way `claude://` OAuth mail slot:** You still sign in with your normal Windows browser and password manager. `claude-router.exe` validates the `claude://` callback URI and forwards *only* that link one-way into WSL2 (`Windows → Sandbox` works even with `interop=false`).
5. **Zero folders shared by default:** Your Windows drives stay invisible unless you explicitly opt in to share one specific project folder (`claude-fix sandbox mount`).

### Architecture & Isolation Boundary

```mermaid
flowchart LR
    subgraph Host["Your Windows PC (Protected Host)"]
        Private["Private Host Data (C: Drive, Registry, WMI, TPM, Antivirus, Open Ports)"]
        Shortcut["Start Menu / Desktop Icon (Claude Work / Personal)"]
        Browser["Your Windows Browser (Sign-In & Connectors)"]
        Router["claude-router.exe (Validates claude:// Ticket)"]
        Launcher["claude-work.exe (Silent Launcher)"]
    end

    subgraph Wall["Hyper-V VM Wall (WSL2 — Works on Windows Home & Pro)"]
        subgraph Sandbox["Locked Glass Room: claude-fix-sandbox (Linux)"]
            ClaudeW["Claude Desktop (Work Profile)"]
            ClaudeP["Claude Desktop (Personal Profile)"]
            NoAccess["Blocked: No C: Drive, No Windows Apps, No Registry or Hardware IDs"]
        end
    end

    Shortcut --> Launcher
    Launcher -->|"1. Launch profile inside VM"| ClaudeW
    Browser -->|"2. claude:// callback"| Router
    Router -->|"3. One-way validated ticket"| ClaudeW
    ClaudeW -.->|"4. Normal app window on screen (WSLg)"| Host
    ClaudeP -.->|"Normal app window on screen (WSLg)"| Host
    Sandbox -.->|"Blocked by VM + automount=false + interop=false"| Private
```

### Launch & One-Way OAuth Sign-In Flow

```mermaid
sequenceDiagram
    actor User
    participant Win as Windows Shortcut / Browser
    participant CF as claude-fix (Launcher / Router)
    participant VM as WSL2 Sandbox (claude-fix-sandbox)
    participant App as Linux Claude Desktop

    User->>Win: Clicks "Claude (Work)" icon
    Win->>CF: Runs claude-work.exe
    CF->>VM: wsl.exe -d claude-fix-sandbox -- launch work
    VM->>App: Starts claude-desktop with Work profile
    App-->>User: Appears as normal Windows window via WSLg

    Note over VM,Win: Sandbox cannot read C:\, Registry, WMI, TPM, or run .exe files

    User->>Win: Signs in via Windows browser
    Win->>CF: Sends claude://oauth/callback?...
    CF->>CF: Validates URI & picks Work profile
    CF->>VM: Passes only validated claude:// URI one-way
    VM->>App: Hands callback to running Work window
    App-->>User: Logged in (session stays saved inside sandbox)
```

---

## 4. CLI Usage & Security Invariants

### Everyday Commands

```powershell
# Guided one-command setup (initializes sandbox + creates WSL2 profiles + enables OAuth router)
claude-fix setup --sandbox wsl2

# Or step-by-step:
# 1. One-time sandbox setup (creates locked-down distro + installs official Linux Claude Desktop)
claude-fix sandbox init

# 2. Create sandboxed profiles (reuses Start Menu / Desktop shortcuts & custom icons)
claude-fix create Work Personal --sandbox wsl2

# 3. Launch normally
claude-fix launch Work

# 4. Everyday sandbox maintenance & opt-in single-folder mounting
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

## 5. Implementation Milestones (Completed)

- [x] **Phase 0 — Feasibility Spike (`scripts/spike-wsl2.ps1`, PR #30):** Validated offline `.wsl` provisioning from Microsoft's `DistributionInfo.json` with SHA256 verification, hardened `/etc/wsl.conf` (`automount=false`, `interop=false`, `appendWindowsPath=false`, non-root `claude`), official Linux `claude-desktop` APT install, per-profile Wayland + `XDG_*` rendering, clipboard `xdg-open` sign-in bridge, and one-way `claude://` forwarding.
- [x] **Phase 1 — Provisioning & Diagnostics (`SandboxWsl.psm1`, `Doctor.psm1`, `Config.psm1`, PR #31):** Implemented `sandbox init|status|update|mount|unmount|remove`, backwards-compatible `config.json` sandbox schema, WSL2/mirrored-network diagnostics, and host `umber-finch.bin` audit in `claude-fix doctor`.
- [x] **Phase 2 — Shared C# Launcher, Router & Detector (`ConfigModels.cs`, `ProcessLauncher.cs`, `ProfileDetector.cs`, `Launcher`, `Router`, `Tray`, PR #32):** Wired direct-argv `wsl.exe --exec` launching, zero-cold-boot batched WSL2 detection, `[WSL2]` chooser/tray badges, and `claude-fix create --sandbox wsl2`.
- [x] **Phase 3 — Setup Wizard, Uninstall & Tests (`Setup.psm1`, `uninstall.ps1`, PR #33):** Added `claude-fix setup --sandbox wsl2`, safe `-PurgeSandbox` / `--purge-sandbox` handling (preserving `<InstallRoot>\sandbox` by default), and Pester + C# unit tests.
