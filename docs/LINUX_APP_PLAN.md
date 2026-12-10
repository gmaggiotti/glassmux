# glassmux for Linux: build plan

This plan is for the coding agent building the native Linux app. Work
through the milestones in order. Each one ends with a build that passes and
a commit. The macOS app keeps its own plan,
[MAC_APP_PLAN.md](MAC_APP_PLAN.md). This plan must not change the macOS
app's behavior, except where a milestone says so.

## Goal

A **native Linux desktop app** that does what the macOS app does: parallel
coding agents in split terminal panes, a sidebar with live agent status,
desktop notifications, session restore, and the same socket API and
`glassmux` CLI. Terminals are rendered by **libghostty**, as on macOS, so
rendering and the user's Ghostty config behave the same on both platforms.

**In V1:** splits (drag to resize), the workspace sidebar with status,
attention rings and ages, agent lifecycle (start, status, notify, safe
close, restart), the socket API and CLI, session save and restore, D-Bus
notifications, Ghostty config and theme, light and dark appearance, and
`make check` in CI on Linux.

**Not in V1:** the in-app browser (a later milestone), the trace inspector,
remote SSH agents, and packaged releases (`.deb` and Flatpak come after the
app works).

## Decisions (already made — don't revisit without asking)

- **Swift, sharing GlassmuxCore.** Everything in `Sources/GlassmuxCore`
  and the CLI in `Sources/glassmux` is shared by both apps. Only the UI
  shell is per platform. New logic still goes in GlassmuxCore with tests.
- **GTK 4** for the UI shell (over Qt 6): C API reachable from Swift,
  WebKitGTK for the later browser pane, and no C++ glue. Which Swift
  binding to use (or thin C shims of our own) is decided in M1. See
  Open questions.
- **libghostty built from Ghostty source with Zig.** `libghostty-spm` is a
  macOS-specific shim with no Linux build. Pin the Ghostty commit (and the
  Zig version it needs) to the one `libghostty-spm`'s pinned version wraps,
  and update both platforms together. Cache the build in CI, keyed on that
  commit. **Read `ghostty.h` and Ghostty's own Linux (GTK) app for the real
  embedding API. Don't guess symbol names.**
- **SwiftPM + Makefile, no XcodeGen.** The Linux app is a SwiftPM
  executable target in `Linux/`, added to `Package.swift` only on Linux.
  It can't live under `App/`: `project.yml` compiles everything in `App/`
  into the macOS app. `make build`, `make run`, `make test` and
  `make check` work on Linux; the Makefile picks the platform.
- **XDG paths on Linux** (macOS keeps `~/.glassmux`):

  | File | Linux |
  | --- | --- |
  | `state.db`, `session.json` | `$XDG_STATE_HOME/glassmux/` (`~/.local/state/glassmux`) |
  | `pricing.json`, `config` | `$XDG_CONFIG_HOME/glassmux/` (`~/.config/glassmux`) |
  | `worktrees/` | `$XDG_DATA_HOME/glassmux/` (`~/.local/share/glassmux`) |
  | socket | `$XDG_RUNTIME_DIR/glassmux.sock` (state dir if unset) |

  `GLASSMUX_HOME` and `GLASSMUX_SOCKET` still override everything, so tests
  and isolated runs work the same on both platforms.
- **Shortcuts: Ctrl-Shift-letter by default**, like Ghostty's Linux
  defaults. Terminal programs never see Ctrl-Shift combos, while
  Ctrl-letter and Alt-letter belong to the shell and Super belongs to the
  desktop (Super-D is "show desktop" on KDE and Ubuntu, the launcher on i3
  and sway). Splits are **Ctrl-Shift-O** (right) and **Ctrl-Shift-E**
  (down). Defaults stay fixed until M6 makes them configurable.
- **Packaging: `.deb` and Flatpak**, after V1. No `.rpm` or AppImage.
- **License: MIT.** Don't copy code from cmux (AGPL) or Ghostty's GPL
  shell-integration scripts. Ghostty's own source is MIT; reading its GTK
  app for how to embed libghostty is fine.

## Repository layout (target)

```
Package.swift               + CLibghostty, CSQLite (system libraries) and
                              the GlassmuxLinux executable, on Linux only
Sources/GlassmuxCore/       shared; Darwin and SQLite3 imports made portable
Sources/glassmux/           shared CLI, installed next to the Linux app
Linux/                      GTK 4 app (GlassmuxLinux target)
  main.swift, AppDelegate.swift, MainWindow.swift, Sidebar/, Workspaces/,
  Terminal/, Agents/, Notifications.swift, Appearance.swift
vendor/libghostty-linux/    built libghostty.so + ghostty.h (gitignored)
Scripts/build-libghostty.sh pinned Zig + Ghostty build
```

## Milestones

### M0: GlassmuxCore builds and tests on Linux (1–2 days)
- `UnixSocket.swift`: `import Darwin` → `#if canImport(Darwin)` /
  `import Glibc`. Fix any Darwin-only calls and struct fields
  (`sockaddr_un`, `sun_len`).
- `EventStore.swift`: there is no `SQLite3` module on Linux. Add a `CSQLite`
  system-library target that links `libsqlite3`, and import it on Linux.
- `Paths.swift`: XDG paths on Linux (table above), with unit tests for each
  variable set, unset and empty, and for the `GLASSMUX_HOME` override.
- `make test` and `make lint` work on Linux without Xcode.
- CI: a `linux` job on `ubuntu-latest` (Swift 6 toolchain) running
  `make test` and lint.

**Done when** every existing GlassmuxCore test passes on Linux with zero
warnings, and the macOS job is still green.

> **Done (2026-12-03):** core and tests build on Linux with zero warnings
> under Swift 6.2 and 6.4. Besides the imports, Linux needed a `CSQLite`
> system library, `MSG_NOSIGNAL` instead of `SO_NOSIGPIPE`, and a portable
> boolean check in `JSONValue(any:)`. Two thread-safety bugs only Linux
> showed: a shared `ISO8601DateFormatter` in trace parsing crashed under
> parallel tests (now `Date.ISO8601FormatStyle`), and a test helper's
> freshly written fake shell could fail with "Text file busy" (it retries).
> Lint runs only in the macOS job: same sources, and two swift-format
> versions could disagree. The CI job uses the `swift:6.2-noble` image.

### M1: libghostty on Linux (3–5 days; do this early, it's the main risk)
- `Scripts/build-libghostty.sh`: install the pinned Zig, build libghostty
  from the pinned Ghostty commit, and put `libghostty.so` and `ghostty.h`
  in `vendor/libghostty-linux/`. `make bootstrap` runs it on Linux.
- A `CLibghostty` system-library target exposes the header to Swift.
- Pick the GTK binding (see Open questions) and write the result in
  `docs/ARCHITECTURE.md`.
- A throwaway GTK 4 window showing one libghostty surface running a shell:
  input, resize, OpenGL rendering. Write the real embedding API (surface
  creation, callbacks, config loading, working directory reporting) in
  `docs/ARCHITECTURE.md` → "libghostty on Linux".

**Done when** the test window runs `vim` and `htop` correctly with the
user's Ghostty theme. **If libghostty can't be embedded in GTK, stop and ask
the user** (VTE is the fallback, at a cost in parity).

> **Done (2026-12-03):** the test window runs `vim` and `htop` with the
> user's Ghostty config and theme, rendering through zero-copy DMA-BUF
> frames. libghostty couldn't be embedded as is: Ghostty's embedded API is
> macOS/iOS only. The user chose to carry a small Ghostty patch
> (`patches/ghostty/`) over VTE: a Linux platform tag and a C API to take
> the renderer's frames. GTK binding: swift-cross-ui's `Gtk` product
> (0.11.0), with a small C target for the terminal widget. Debug builds
> only for now: a ReleaseFast Zig build needs over 10 GB of memory. The
> Linux targets build with `GLASSMUX_LINUX_APP=1`. Details, and the gaps
> left for M2 (Ghostty's resources dir above all), are in ARCHITECTURE.md
> → "libghostty on Linux".

### M2: One window, one terminal (1 week)
- `GlassmuxLinux`: `GtkApplication` (app id `dev.glassmux.app`),
  `GtkApplicationWindow`, one terminal pane running the login shell in
  `$HOME` with the user's Ghostty config (`GhosttyUserConfig` is already
  XDG-aware).
- Keyboard input (including IME), resize, clipboard, OSC 7 working
  directory.
- `make build` and `make run` on Linux.

**Done when** `make run` opens a usable terminal, and the Ghostty config and
theme apply.

> **Done (2026-12-04):** `make run` opens the GTK app with the user's
> Ghostty config and theme. Checked by hand: keys, compose and input
> methods, the clipboard (with paste confirmation), resize and scale, light
> and dark, OSC 7, and closing. Three changes from the plan:
> - The Ghostty patch also installs Ghostty's resources (themes, terminfo,
>   shell integration), and the app points libghostty at its own copy.
> - The full libghostty loads the Ghostty config itself, so Linux doesn't
>   use `GhosttyUserConfig`.
> - The shell runs as `sh -c $SHELL`, as in Ghostty on Linux, not as a
>   login shell.
>
> Input-method and resources logic is unit-tested in GlassmuxCore.
> `make build`, `make run` and `make check` work on Linux. Details are in
> ARCHITECTURE.md → "The Linux app".

### M3: Workspaces, splits and sidebar (1–2 weeks)
- A pane container that lays out the `SplitTree` from GlassmuxCore, with
  draggable dividers and dim overlays. **Don't re-parent terminal widgets**;
  move and resize them, as on macOS (see ARCHITECTURE.md).
- Sidebar (`GtkListBox`): workspaces with agent child rows, status icons,
  ages and badges, toggled from the keyboard.
- Shortcuts: the macOS set, mapped to Ctrl-Shift-letter (splits are
  Ctrl-Shift-O / Ctrl-Shift-E). Write the full mapping in the README.
- A new pane starts in the focused pane's working directory.

**Done when** every shortcut works and focus lands somewhere sensible after
a close.

> **Done (2026-12-09):** workspaces, splits and the sidebar, checked by
> hand: every shortcut, divider drag and double-click, zoom, rename,
> closing with confirmation, and light and dark. Changes from the plan:
> - Ghostty's own Linux bindings come first: a glassmux shortcut only
>   takes keys Ghostty leaves free or uses for the same thing. So Ghostty's
>   tab keys switch workspaces, Ctrl+Shift+Arrow stays Ghostty's, dividers
>   move with Ctrl+Alt+Shift+Arrow, and swap is Ctrl+Alt+Shift+H/N/K/L (N,
>   because Ghostty has Ctrl+Alt+Shift+J).
> - Some desktops take Ctrl+Alt+Arrow and Ctrl+Alt+Shift+Arrow; M6's
>   customization is the answer there.
>
> The shortcut table is in GlassmuxCore with tests. Details are in
> ARCHITECTURE.md → "Workspaces, splits and sidebar (Linux, M3)".

### M4: Agents, status and notifications (1 week)
- The socket server starts with the app; `glassmux-cli` `report`, `hook`,
  `ls`, `focus` and `ping` work against it.
- The New Agent dialog (the macOS sheet's fields), worktrees and hooks
  through the existing GlassmuxCore code.
- Status in the sidebar and attention rings around waiting panes.
- Notifications over D-Bus (`org.freedesktop.Notifications`); clicking one
  focuses that workspace.
- Session save and restore, Claude Code resume and Restart Agent, as on
  macOS.

**Done when** a real `claude` session started from the dialog shows working
→ waiting → idle in the sidebar, the notification works, and the app can be
driven headlessly with an isolated `GLASSMUX_HOME` and the CLI.

> **Done (2026-12-09):** agents start from the New Agent dialog in their
> own worktree, report status through hooks and `glassmux report`, and
> show it in the sidebar, pane headers and a ring around waiting panes.
> Notifications go over D-Bus, and a click focuses the agent. `report`,
> `hook`, `ls`, `focus`, `ping` and `send` work, checked headlessly with
> an isolated `GLASSMUX_HOME`. The session saves and restores, and agents
> resume or restart. Changes from the plan:
> - New Agent is Ctrl+Alt+Shift+A and Jump to Agent Needing You is
>   Ctrl+Alt+Shift+U: Ctrl+Shift+A is Ghostty's select all, Ctrl+Shift+U
>   the input method's Unicode entry.
> - Closing an agent always keeps its worktree until M5's safe close.
> - Traces and cost aren't in the Linux app yet.
>
> The dialog's rules (`NewAgentForm`) and notification text
> (`AgentNotification`) are in GlassmuxCore with tests. Details are in
> ARCHITECTURE.md → "Agents, status and notifications (Linux, M4)".

### M5: Parity and CI (1 week)
- Light/dark/system appearance through GTK settings.
- Safe close: refuse with uncommitted changes unless confirmed; always keep
  the branch unless the user chooses to delete it.
- `make check` on Linux: tests, lint and a zero-warning build. CI runs it
  on both platforms, with the cached libghostty build. A launch smoke test
  under `Xvfb` with software rendering (`llvmpipe`).
- README: building and running on Linux, the shortcut table.
- `AGENTS.md`: the Linux code map and how to verify without a screen.

**Done when** `make check` is green on both platforms in CI.

> **Done (2026-12-09):** light, dark and system appearance (☰ menu and a
> header bar toggle, saved in `settings.json`); safe close with macOS's
> dialog; a `linux-app` CI job that builds libghostty (cached), runs
> `make check` and `make smoke`, a launch smoke test under Xvfb with
> llvmpipe. Checked by hand, and CI's steps rehearsed in the
> `swift:6.2-noble` container, which caught a Swift 6.2 build error and
> SwiftPM warnings worded differently there. Changes from the plan:
> - Linux follows the desktop's light/dark by default (macOS starts dark).
> - The core-only Linux job stays alongside `linux-app`, so a fresh clone
>   without GTK or Zig keeps building.

### M6: Shortcut customization (1 week)
Shared with macOS: this is [MAC_APP_PLAN.md](MAC_APP_PLAN.md) M8. Build it
once in GlassmuxCore.
- A keybinding table: named actions (matching socket and CLI names where
  they exist), default bindings per platform, and a parser for overrides,
  with unit tests.
- Overrides in `config` (`~/.config/glassmux/config` on Linux), one
  `keybind = <trigger>=<action>` line each, in Ghostty's trigger syntax;
  `<trigger>=unbind` frees a key.
- `GhosttyUserConfig.reservedKeys` comes from the live table, so a rebound
  shortcut isn't swallowed by the terminal and a freed one reaches it
  again.
- A bad line or a conflict keeps that action's default and shows an error
  naming the line and the fix.

**Done when** rebinding a split works after a restart on both platforms,
and the old key reaches the terminal again.

> **Built (2026-12-09):** `Keybindings` in GlassmuxCore replaces
> `LinuxShortcuts`: named actions, defaults for both platforms, the
> `keybind` parser and its errors, with unit tests. Both apps read
> `Paths.config` at launch. The macOS menu takes its key equivalents from
> the table, and `reservedKeys` follows it. Freed defaults are unbound
> *before* the user's Ghostty config (macOS: in the generated config;
> Linux: a small file loaded first), so the key reaches the terminal and
> the user's own Ghostty binding still wins. Choices the plan left open:
> - Binding an action replaces its default keys; taking another action's
>   key unbinds that action. A key bound twice in the file keeps the
>   first line.
> - A shortcut must hold Ctrl, Alt or Super, so typing keeps working.
> - Ghostty's `global:`/`all:` prefixes and key sequences are refused.
> - Push to Talk (⌥Space) stays fixed.
>
> Verified headlessly: a bad line is reported with file, line and fix.
> Pressing keys is verified by hand on Linux and by Gabe on macOS, and
> automatically from M7 on.

### M7: Functional tests
Repeatable, headless checks of what M3–M6 verified by hand, run in CI.
- **Harness.** `Scripts/smoke-linux.sh`'s setup moves into a sourced
  helper: D-Bus, Xvfb with GDK's X11 backend (or the user's own display),
  and an isolated `GLASSMUX_HOME`, `XDG_CONFIG_HOME` and socket. It
  provides `launch` (with an optional glassmux config and Ghostty config),
  `key <trigger>` (xdotool, aimed at the app's window), `wait_for`
  (polling with a timeout, never fixed sleeps) and `quit`. Each test is a
  shell function and gets a fresh app. `make functional` runs them; CI's
  `linux-app` job runs it after `make smoke`.
- **Real keys.** xdotool sends real X events, so a press goes through GTK,
  the capture-phase controller and libghostty as a user's does.
- **Assertions through the socket.** Splits, closes, focus, swap and
  workspace selection through `glassmux ls --json`; status through
  `report` and `hook`. Whether a key reached the terminal: the test's
  Ghostty config binds it to `text:<marker>` while the pane runs
  `cat > <file>`.
- **Socket additions** where `ls` can't see the result, each useful to
  scripts too: zoom and pane sizes, sidebar visibility, the open dialog
  (its title and buttons, and answering it by button name, so safe close
  and the config-problems dialog are testable), and `glassmux keys` (the
  live shortcut table). Documented in ARCHITECTURE.md → socket protocol.
- **First tests:** M6's rebind, unbind and bad-line cases; splits, focus,
  swap, zoom, equalize and workspace switching; safe close (dirty, clean,
  Cancel, several agents); appearance persisting across restarts.
- macOS comes after Linux proves out: the same shell tests with the socket
  assertions, keys sent through the menu path (an AppleScript keystroke,
  which needs Accessibility) or an XCUITest target. Decide which then.

**Done when** `make functional` passes locally and in CI, covers the
first tests above, and the M6 manual checklist is no longer needed.

### M8: Packaging
- `.deb` (`make deb`) and Flatpak (manifest in the repo) with the app, the
  CLI, `libghostty.so`, a `.desktop` file and the icon.
- "Install command-line tool" puts `glassmux` on the PATH
  (`~/.local/bin`), as on macOS. Inside Flatpak, check that the app can
  still spawn the user's shells and agents (`flatpak-spawn --host` or
  `--talk-name=org.freedesktop.Flatpak`) and document what that costs.
- `make release` attaches both to the GitHub release.

### Later: Browser pane
- WebKitGTK (`webkitgtk-6.0`, the GTK 4 build), each pane with its own
  ephemeral network session (the counterpart of the macOS non-persistent
  data store).
- Port `PageScripts.swift`'s JavaScript; it runs through
  `webkit_web_view_evaluate_javascript`. The browser protocol and CLI are
  already shared.

## Risks

- **libghostty Linux embedding (high).** The macOS shim hides how
  libghostty is built and embedded; on Linux we own that. M1 comes early so
  a dead end shows up before the UI work. Fallback: VTE, after asking.
- **Swift GTK bindings (medium).** They lag GTK releases and have gaps in
  signals and callbacks. Thin C shims fill gaps; M1 audits what M2–M4
  need.
- **Version drift (medium).** The macOS package and the Linux build must
  wrap the same Ghostty commit. Bump them in the same PR.
- **Rendering in CI (low–medium).** No GPU on CI runners: smoke-test under
  `Xvfb` + `llvmpipe` and keep pixel checks out of CI.
- **Flatpak sandbox (medium).** glassmux starts shells and agents in the
  user's repos, which a sandbox gets in the way of. Settle this in M8
  before promising Flatpak.

## Open questions

1. ~~**Which GTK binding?**~~ Decided in M1: a Swift GTK 4 binding,
   swift-cross-ui's `Gtk` product pinned to 0.11.0, plus C shims where
   GObject or C callbacks need them. See ARCHITECTURE.md → "GTK binding".
2. **Desktop targets for V1.** GNOME and KDE on Wayland are assumed; X11
   and tiling window managers are best effort.

## Working rules for the agent

- After every change: `make test` (and `make build` once it exists). Don't
  start the next step while the build is red, on either platform.
- When libghostty or GTK surprises you, read the source. Don't invent
  symbols.
- Commit at the end of each milestone. Push only when the user says to.
- Stop and ask before changing a decision above, adding a large
  dependency, or anything destructive to the user's files or branches.
- At the end of each milestone, tell the user exactly what to try by hand,
  for example "press Ctrl-Shift-O, then Ctrl-Shift-E".
