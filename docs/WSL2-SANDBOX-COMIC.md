# Claude-Fix Sunday Comics: The Glass Room

A 4-page Sunday Funnies comic strip (7 panels per page, 28 panels total) explaining how **Umber Finch**-style host telemetry works, why browser-only, `mitmproxy`, API hooking, and Windows Sandbox (`.wsb`) fall short, and how `claude-fix-windows` + **WSL2** puts Claude Desktop in a locked glass room on **Windows Home & Pro**.

- Looking for the full technical write-up, threat model, Mermaid architecture diagrams, and phased WSL2 sandbox plan? Read **[docs/WSL2-SANDBOX.md](WSL2-SANDBOX.md)**.
- Back to **[README.md](../README.md)**.

---

## Part 1 of 4: The Nosy Roommate

How a full-trust Windows desktop app—even with separate profile folders and MSIX—can still query host files, Registry, WMI, TPM/SMBIOS, antivirus status, and open ports when a remote module like `umber-finch.bin` unlocks.

![Part 1 of 4: The Nosy Roommate — Claude-Fix Sunday Comics: The Glass Room](images/wsl2-comic/page-1-nosy-roommate.jpg)

---

## Part 2 of 4: Why the Usual Tricks Fall Short

Why using only the browser isn't enough, why `mitmproxy` can't read application-layer encrypted payloads, why API shimming/hooking triggers Windows Defender and anti-tamper bans, and why Windows Sandbox (`.wsb`) excludes Windows Home and resets logins on every close.

![Part 2 of 4: Why the Usual Tricks Fall Short — Claude-Fix Sunday Comics: The Glass Room](images/wsl2-comic/page-2-usual-tricks.jpg)

---

## Part 3 of 4: Building the Locked Glass Room

How `claude-fix sandbox init` creates a dedicated `claude-fix-sandbox` WSL2 Linux distro behind a real Hyper-V VM wall (free on Windows Home & Pro) with `automount=false`, `interop=false`, a non-root user, NAT networking, and seamless WSLg window rendering.

![Part 3 of 4: Building the Locked Glass Room — Claude-Fix Sunday Comics: The Glass Room](images/wsl2-comic/page-3-locked-glass-room.jpg)

---

## Part 4 of 4: Everyday Life in the Glass Room

Fast 3-second launches, persistent Work & Personal profile lockers, 1-click OAuth sign-in through the one-way `claude-router` mail slot, opt-in single-folder mounting (`claude-fix sandbox mount`), easy APT updates, and optional Cowork via KVM.

![Part 4 of 4: Everyday Life in the Glass Room — Claude-Fix Sunday Comics: The Glass Room](images/wsl2-comic/page-4-everyday-life.jpg)

---

## Next Reading

- **[WSL2 Sandboxing & Umber Finch Technical Deep-Dive](WSL2-SANDBOX.md)** — Detailed breakdown of `umber-finch.bin`, sandboxing comparison matrix, Mermaid diagrams, security invariants, and phased implementation plan.
- **[README.md](../README.md)** — Quick start, CLI reference, and everyday multi-profile usage.
