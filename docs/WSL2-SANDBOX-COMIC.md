# Claude-Fix Sunday Comics: The Glass Room

A 4-page Sunday Funnies comic strip (7 panels per page, 28 panels total) explaining WSL2 sandboxing on **Windows Home & Pro**:

- How **Umber Finch**-style host telemetry works.
- Why browser-only, `mitmproxy`, API hooking, and Windows Sandbox (`.wsb`) fall short.
- How `claude-fix-windows` + **WSL2** puts Claude Desktop in a locked glass room.

**Navigation:** Full technical write-up, threat model & Mermaid diagrams → **[docs/WSL2-SANDBOX.md](WSL2-SANDBOX.md)** · Back to **[README.md](../README.md)**

---

## Part 1 of 4: The Nosy Roommate

- Why separate profile folders and MSIX still run Claude Desktop as a full-trust Windows app.
- What a remote module like `umber-finch.bin` can query: host files, Registry, WMI, TPM/SMBIOS, antivirus status, and open ports.

![Part 1 of 4: The Nosy Roommate — Claude-Fix Sunday Comics: The Glass Room](images/wsl2-comic/page-1-nosy-roommate.jpg)

---

## Part 2 of 4: Why the Usual Tricks Fall Short

- **Browser only:** Loses desktop features and workflows.
- **`mitmproxy`:** Cannot read application-layer encrypted payloads.
- **API hooking / shimming:** Triggers Windows Defender and anti-tamper bans.
- **Windows Sandbox (`.wsb`):** Excludes Windows Home and wipes logins on every close.

![Part 2 of 4: Why the Usual Tricks Fall Short — Claude-Fix Sunday Comics: The Glass Room](images/wsl2-comic/page-2-usual-tricks.jpg)

---

## Part 3 of 4: Building the Locked Glass Room

- `claude-fix sandbox init` creates a dedicated `claude-fix-sandbox` WSL2 Linux distro behind a real Hyper-V VM wall (free on Windows Home & Pro).
- Locked down by default: `automount=false`, `interop=false`, non-root user, and NAT networking.
- Renders seamlessly as native Windows windows via WSLg.

![Part 3 of 4: Building the Locked Glass Room — Claude-Fix Sunday Comics: The Glass Room](images/wsl2-comic/page-3-locked-glass-room.jpg)

---

## Part 4 of 4: Everyday Life in the Glass Room

- Fast ~3-second launches with persistent *Work* & *Personal* profile lockers.
- 1-click OAuth sign-in through the one-way `claude-router` mail slot.
- Opt-in single-folder mounting (`claude-fix sandbox mount`), easy APT updates, and optional Cowork via KVM.

![Part 4 of 4: Everyday Life in the Glass Room — Claude-Fix Sunday Comics: The Glass Room](images/wsl2-comic/page-4-everyday-life.jpg)

---

## Next Reading

- **[WSL2 Sandboxing & Umber Finch Technical Deep-Dive](WSL2-SANDBOX.md)** — Detailed breakdown of `umber-finch.bin`, sandboxing comparison matrix, Mermaid diagrams, security invariants, and implementation milestones.
- **[README.md](../README.md)** — Quick start, CLI reference, and everyday multi-profile usage.
