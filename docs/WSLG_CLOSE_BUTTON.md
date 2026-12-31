# Safe Custom Close (`×`) Button for WSLg Profile Windows

## 1. Summary & Problem Statement

On native Windows, clicking the titlebar `×` button in **Claude Desktop** always hides the window to the system tray — leaving long-running **agents**, Cowork sessions, MCP tools, and scheduled tasks running undisturbed in the background.

Inside the WSL2 + WSLg sandbox (`claude-fix-sandbox`), official Linux **Claude Desktop** has no close-to-tray behavior: its `window-all-closed` handler immediately calls `app.quit()`. As a result, a single muscle-memory click on `×` terminates the entire Electron process and aborts any active agent run without warning.

Hiding the `×` button via `gtk-decoration-layout=:minimize,maximize` prevents accidental termination, but removes the familiar top-right close affordance. This document outlines how to provide a **custom, safe `×` button** on WSLg profile windows that matches Windows close-to-tray / minimize-to-taskbar muscle memory — **without** modifying `app.asar` or injecting code into Linux `claude-desktop` or `msrdc.exe`.

---

## 2. Why Linux / WSLg Alone Cannot Remap `×`

- **Chromium CSD handles `×` internally:** When launched under WSLg Wayland (`--ozone-platform=wayland --enable-features=UseOzonePlatform,WaylandWindowDecorations`), Chromium draws its own Client-Side Decorations (CSD) using GTK's `NavButtonProviderGtk` and wires clicking `×` directly in C++ to `Widget::Close()` → Electron `BrowserWindow` `close` → `app.quit()`.
- **GTK / GSettings only configure layout:** `gtk-decoration-layout` and `org.gnome.desktop.wm.preferences button-layout` control *which* caption buttons are shown and in what order (`:minimize,maximize`), not what clicking `close` does.
- **Wayland & WSLg compositor boundaries:** Wayland forbids another sandboxed Linux process from positioning an overlay window over Claude's titlebar (`xdg_toplevel` has no global screen positioning), and WSLg's Weston compositor (`rdprail-shell`) runs inside Microsoft's read-only WSLg system distro rather than `claude-fix-sandbox`.

---

## 3. Proposed Design: Win32 Owned Overlay `×` + GTK CSS Slot Spacer

```mermaid
flowchart LR
    subgraph WSL["WSL2 Sandbox (claude-fix-sandbox)"]
        GtkCfg["Per-profile gtk-3.0/4.0 settings.ini\n(:minimize,maximize — no live close button)"]
        GtkCss["Per-profile gtk-3.0/4.0 gtk.css\n(margin-right on .titlebutton.maximize\nreserves top-right slot)"]
        Claude["Linux claude-desktop\n(Wayland CSD titlebar: —  □  [empty slot])"]
        GtkCfg --> Claude
        GtkCss --> Claude
    end

    subgraph Win["Windows Host"]
        Rail["msrdc.exe RAIL_WINDOW\n(WSLg window for profile)"]
        Launcher["claude-<slug>.exe\n(Already running for URL bridge\n& TaskbarIdentity watcher)"]
        Overlay["Owned Win32 Layered Popup ×\n(WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE\nGWLP_HWNDPARENT = RAIL_WINDOW)"]

        Claude -.->|"WSLg / RDP RAIL"| Rail
        Launcher -->|"SetWinEventHook tracks\nmove / resize / min / max"| Rail
        Launcher -->|"Creates & repositions\nover reserved top-right slot"| Overlay
        Overlay -->|"Left-click: SW_MINIMIZE / SW_HIDE\n(agents keep running)"| Rail
    end
```

### Part 1 — Reserve the Top-Right Slot in GTK (`src/PowerShell/SandboxWsl.psm1`)

- Keep `gtk-decoration-layout=:minimize,maximize` in per-profile GTK 3/4 `settings.ini` and `/usr/share/glib-2.0/schemas/99-claude-fix.gschema.override`.
  - **Fail-safe guarantee:** Because no live GTK `close` button exists underneath, even if a click lands early during startup or slightly misses the overlay during a fast drag, it hits inert titlebar area and can never terminate active agents.
- Seed per-profile `xdg/config/gtk-3.0/gtk.css` and `xdg/config/gtk-4.0/gtk.css` in `claude-fix-launch` with a right-margin spacer on `.titlebutton.maximize`:
  ```css
  headerbar.titlebar button.titlebutton.maximize {
    margin-right: 36px;
  }
  ```
  Chromium's `NavButtonProviderGtk` respects GTK titlebutton margins, shifting `—` and `□` left by one button slot so a clean, empty top-right corner is reserved for the overlay `×`.

### Part 2 — Attach an Owned Win32 `×` Button (`src/CSharp/Launcher/Program.cs` & `src/CSharp/Shared/TaskbarIdentity.cs`)

- **Zero extra background daemons:** Host the overlay inside the existing per-profile `claude-<slug>.exe` process, which already stays alive at 0% CPU for the lifetime of the WSL2 profile running `RunWslHttpsUrlBridgeLoop` and `TaskbarIdentity.MaintainWslgWindowIdentity` (and already tracks the profile's exact `RAIL_WINDOW` HWND).
- **Win32 window & Z-order mechanics:**
  - Create a tiny DPI-aware Win32 popup (`WS_POPUP`) with extended styles `WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE | WS_EX_LAYERED` so it never appears in Alt+Tab or the taskbar and never steals keyboard focus.
  - Set `GWLP_HWNDPARENT` on the overlay HWND to the profile's `msrdc.exe` `RAIL_WINDOW` HWND. Win32 cross-process ownership (both run at Medium IL) keeps the overlay **immediately above that specific Claude window** in Z-order — *not* globally `TopMost`, so switching to another app covers both windows normally — and hides it automatically when minimized.
- **Live position & state tracking:**
  - Install a `SetWinEventHook` (`WINEVENT_OUTOFCONTEXT`) scoped to the `RAIL_WINDOW`'s PID/TID for `EVENT_OBJECT_LOCATIONCHANGE`, `EVENT_SYSTEM_MINIMIZESTART`, `EVENT_SYSTEM_MINIMIZEEND`, `EVENT_OBJECT_SHOW`, `EVENT_OBJECT_HIDE`, and `EVENT_OBJECT_DESTROY`.
  - Reposition using `SetWindowPos(..., SWP_NOACTIVATE | SWP_NOZORDER)` whenever the window moves, resizes, or toggles maximized/restored state, and tear down cleanly when the `RAIL_WINDOW` is destroyed or `wsl.exe` exits.

### Part 3 — Click Semantics

- **Left-click `×` (safe tuck-away — agents keep running):**
  - **Default (`SW_MINIMIZE`):** Calls `ShowWindow(railHwnd, SW_MINIMIZE)`. The window collapses cleanly to its stamped profile taskbar icon and restores with a single taskbar click — works standalone even when `claude-fix tray` is not running.
  - **Optional Close-to-Background (`SW_HIDE`):** Calls `ShowWindow(railHwnd, SW_HIDE)` for exact parity with native Windows close-to-tray. Requires extending `FindWslgWindowsForProfile` with an `includeHidden` option so `FocusRunningProfile` (invoked by Start Menu shortcuts, pinned taskbar icons, `claude-fix launch`, or `claude-fix tray`) calls `ShowWindow(railHwnd, SW_SHOW)` + `SetForegroundWindow(railHwnd)`.
- **Right-click or `Shift`+Click `×` *(optional)*:**
  - Shows a compact 2-item context menu:
    1. **Minimize (keep agents running)**
    2. **Quit Profile** (explicitly stops the WSL2 Claude Desktop instance when intended)

---

## 4. Calibration & Edge-Case Watchpoints

1. **WSLg CSD transparent shadow inset & DPI scaling:**
   - Unmaximized WSLg Wayland CSD windows include a transparent client-side drop-shadow border inside `GetWindowRect(railHwnd)` (often ~10–32 px depending on GTK/Weston frame extents and scale factor), whereas maximized windows collapse that inset to `0`.
   - Detect maximized vs. restored state (e.g., checking `IsZoomed` / comparing window rect against monitor `rcWork`) and scale button size and offsets via per-monitor DPI (`GetDpiForWindow`).
2. **Light & dark titlebar contrast:**
   - Render a clean neutral semi-transparent `×` glyph readable on both light and dark Claude Desktop titlebars, transitioning to the standard Windows `#E81123` red hover fill with a white `×` glyph on pointer hover (`TrackMouseEvent` + `WM_MOUSELEAVE`).
3. **Rapid drag latency:**
   - Because `WINEVENT_OUTOFCONTEXT` delivers `EVENT_OBJECT_LOCATIONCHANGE` asynchronously, rapid window dragging may show a ~1-frame (~8–16 ms) visual trail on the overlay button.
4. **Target window scoping:**
   - Attach strictly to the profile's claimed main `Claude (<distro>)` `RAIL_WINDOW` (already validated via `IsWslgClaudeWindowTitle` and `ClaudeFix.Profile.<slug>` `AppUserModelID`), never to auxiliary dialogs such as fallback Zenity prompts.

---

## 5. Alternatives Considered & Rejected

| Alternative | Why Rejected |
| :--- | :--- |
| **Unpack & patch `/usr/lib/claude-desktop/.../app.asar`** | Packaged Electron burns Fuses disabling `NODE_OPTIONS=--require`, so hooking `BrowserWindow.on('close')` requires mutating `app.asar` on disk. That breaks bundle integrity, risks anti-tamper flags, and gets overwritten on every `apt-get upgrade claude-desktop`. |
| **`LD_PRELOAD` hooking inside WSL2** | Clicking Chromium's CSD `×` button does not traverse Wayland `xdg_toplevel::close` (handled internally in Chromium C++ views), and injecting shared libraries into `claude-desktop` conflicts with our zero-tamper security stance. |
| **Custom X11 Window Manager under XWayland** | WSLg's Weston `weston-xwm` running inside Microsoft's locked system distro already owns `SubstructureRedirectMask` on `DISPLAY=:0`, so a user-space WM cannot replace it. |
| **Cross-process `GWLP_WNDPROC` subclassing of `msrdc.exe`** | Requires DLL injection into signed Microsoft `msrdc.exe`, violating project security invariants and risking Windows Defender / EDR alerts. |
