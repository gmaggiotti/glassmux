# AGENTS.md

Instructions for coding agents (Claude Code, Codex, Cursor, …) working on
glassmux. Humans: this is a good summary for you too.

## What this is

glassmux is a native app for running coding agents in parallel: a macOS
app (Swift + AppKit) today, with a native Linux port (GTK 4) in progress.
`Sources/GlassmuxCore` and the CLI are shared and must keep building and
passing tests on both platforms (CI runs a macOS and a Linux job). Terminals are rendered by libghostty through the
`libghostty-spm` package. The build plan is
[docs/MAC_APP_PLAN.md](docs/MAC_APP_PLAN.md): work through its milestones in
order and don't change its decisions without asking. The Linux port
follows [docs/LINUX_APP_PLAN.md](docs/LINUX_APP_PLAN.md) the same way. Voice control follows
[docs/VOICE_PLAN.md](docs/VOICE_PLAN.md), and support for more agents
[docs/AGENTS_PLAN.md](docs/AGENTS_PLAN.md). Read
[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) before touching anything that
talks to libghostty. It records the package's real API. **Don't guess
libghostty symbol names; check the package source.**

The retired Rust TUI is commit `4f7ff88` (`git show 4f7ff88`), for reference only.

## Commands

| Task | Command |
| --- | --- |
| Check the toolchain (Xcode 26+, xcodegen; on Linux GTK 4, EGL, and build libghostty) | `make bootstrap` |
| Core unit tests (no Xcode needed; also runs on Linux) | `make test` |
| Linux: headless check of the patched libghostty | `make test-libghostty` |
| Linux: launch smoke test (headless under Xvfb when there's no display) | `make smoke` |
| Everything CI runs: tests, lint, zero-warning build (on Linux also `test-libghostty`) | `make check` |
| Lint / fix formatting (`swift-format`, config in `.swift-format`) | `make lint` / `make format` |
| Build the app (Debug; on Linux the GTK app) | `make build` |
| Build and launch | `make run` |
| Release app / DMG | `make app` / `make dmg` |
| Regenerate the placeholder icon | `make icon` |
| Delete all build outputs | `make clean` |
| Signed, notarized DMG (Developer ID; uploads to Apple) | `make signed-dmg` |
| Publish a GitHub release, signed (needs `gh`, main pushed) | `make release` |
| Regenerate the Xcode project | `make project` |

Before you say a change is done: `make check` passes (tests, lint, and a
build with **zero warnings**). Run `make format` to fix lint. Never leave
the build red. CI (`.github/workflows/ci.yml`) runs `make check` on every
PR.

## Verifying behavior without looking at the screen

- **Core logic:** put it in `GlassmuxCore` and test it with Swift Testing
  (`Tests/GlassmuxCoreTests`). Git tests create real repos in temp dirs
  (`TempDir`, `makeRepo` in `Support.swift`).
- **The app:** launch the built binary directly and read its log output:
  ```bash
  make build
  build/DerivedData.noindex/Build/Products/Debug/Glassmux.app/Contents/MacOS/Glassmux 2>&1 | grep glassmux:
  ```
  Point `XDG_CONFIG_HOME` at a temp dir to try Ghostty configs without
  touching the user's own. Inspect the shell the app started with `ps` and
  `lsof` (cwd, environment).
- **Screenshots:** you can see the app's window. Launch the binary in the
  background, find its window number with `CGWindowListCopyWindowInfo` (by
  PID), then run `screencapture -x -o -l<number> shot.png` and read the
  image. Pass settings as launch arguments (for example
  `-appearance light`) so the user's saved preferences aren't touched.
- **README screenshots** live in `docs/images/` (Retina, 2880×1760). Retake
  them when the UI changes, with a scratch clone and an isolated
  `GLASSMUX_HOME`, so no real prompts, emails or paths show. Keep pane
  content honest: real commands, and statuses sent with `glassmux report`.
- **Visual changes:** describe them, and ask the human to check. Give exact
  steps ("press Cmd-D, then Cmd-Opt-→").
- **Agents and status, headlessly:** run the app with an isolated state
  dir and socket, then drive it with the bundled CLI:
  ```bash
  export GLASSMUX_HOME=$(mktemp -d) GLASSMUX_SOCKET=$TMPDIR/gmx.sock   # socket paths max ~104 bytes
  APP=build/DerivedData.noindex/Build/Products/Debug/Glassmux.app/Contents/MacOS
  $APP/Glassmux &
  echo '{"hook_event_name":"Notification","message":"needs you"}' | $APP/glassmux-cli hook --workspace NAME
  $APP/glassmux-cli report working "msg" --workspace NAME
  sqlite3 $GLASSMUX_HOME/state.db 'select * from events'
  ```
  Then screenshot to check the sidebar and ring. Starting an agent needs the
  sheet (or M4's `glassmux new`). For a one-off check, a temporary,
  never-committed launch hook in `AppDelegate` works.

- **The Linux app** works the same way, with Linux tools:
  ```bash
  make build        # the app and the glassmux CLI, in .build/debug
  make smoke        # launch, socket, a shell that runs, frames, no GTK criticals
  export GLASSMUX_HOME=$(mktemp -d) GLASSMUX_SOCKET=$(mktemp -u).sock
  .build/debug/GlassmuxLinux 2>&1 | grep glassmux: &
  .build/debug/glassmux ls
  .build/debug/glassmux send shell 'echo hi > /tmp/out'   # proves the terminal runs
  ```
  `XDG_CONFIG_HOME` pointed at a temp dir tries Ghostty configs (and the
  app's `settings.json`) without the user's own. Without a display,
  `make smoke` uses Xvfb and Mesa's software renderer, as CI does; run it
  in the `swift:6.2-noble` container to reproduce CI exactly. Watch D-Bus
  notifications with
  `dbus-monitor "interface='org.freedesktop.Notifications'"`. Starting an
  agent needs the New Agent dialog; for a one-off check, a temporary,
  never-committed hook in `MainWindow.show()` works. Linux builds of
  libghostty and the app can each take several GB: cap them
  (`systemd-run --user --scope -p MemoryMax=7G …`) on a busy desktop.

Never touch the user's real `~/.glassmux` (on Linux, `~/.local/state/glassmux`,
`~/.local/share/glassmux` and `~/.config/glassmux`) while testing. Use
`GLASSMUX_HOME` set to a temp directory (`Paths(environment:)` in tests).

## Code map

| Path | Responsibility |
| --- | --- |
| `project.yml` | XcodeGen spec for the app. Edit this, never the generated `.xcodeproj`. |
| `Package.swift` | SwiftPM: `GlassmuxCore` (+ the CLI from M4). |
| `Sources/GlassmuxCore/` | Everything that doesn't need AppKit: split tree and workspace/focus rules, paths, git worktrees, agent kinds and their hooks (Claude Code, Codex, Gemini CLI), agent workspaces, browser pane kinds and addresses, Ghostty config parsing, the keybinding table and its config file, transcript traces (Claude Code, Codex) and pricing. |
| `App/AppDelegate.swift`, `App/MainMenu.swift` | App lifecycle and menu bar. |
| `App/AppearanceController.swift` | Light/dark/system appearance, persisted. |
| `App/MainWindowController.swift` | The window: native sidebar split, toolbar. |
| `App/Workspaces/WorkspaceController.swift` | Owns `WorkspaceList`, panes and containers; every workspace/pane action; `render()`. |
| `App/Workspaces/PaneContainerView.swift` | Lays out one workspace's panes, agent pane headers, attention rings, dividers (drag), dim overlays. |
| `App/Sidebar/SidebarView.swift` | SwiftUI sidebar (workspaces with agent child rows, status icons, ages, badges) and its `SidebarModel`. |
| `App/Agents/NewAgentSheet.swift` | The New Agent sheet (⇧⌘A) and its model. |
| `App/Agents/WorkspaceController+Agents.swift` | Socket handling, agent launch, status → UI, notifications, safe close. |
| `App/Agents/AgentNotifier.swift` | macOS notifications and click-to-focus. |
| `App/Agents/WorkspaceController+Session.swift` | Save and restore the session; Restart Agent. |
| `App/Browser/WebPane.swift` | A browser pane: URL header plus a `WKWebView` with its own non-persistent data store; load tracking, console buffer, screenshots. |
| `App/Browser/PageScripts.swift` | JavaScript run in pages: snapshot with refs, click/fill/type/press/scroll, console capture. |
| `App/Browser/WorkspaceController+Browser.swift` | Answers `glassmux browser` requests. |
| `App/Voice/VoiceController.swift`, `App/Voice/VoicePanel.swift`, `App/Voice/AppleSpeechEngine.swift` | Push-to-talk (hold ⌥Space): key monitor, the confirm panel, on-device recognition; sends through `glassmux send`'s path. |
| `App/Traces/TraceStore.swift` | One incremental `TraceReader` per Claude Code or Codex agent, refreshed on hooks and the 15 s timer, off the main thread. |
| `App/Traces/TraceInspectorView.swift` | The trace inspector (⌥⌘I): totals, token breakdown, per-turn timeline. |
| `Scripts/make-icon.swift` | Draws the placeholder app icon. |
| `Sources/glassmux/main.swift` | The CLI (`report`, `hook`, `ls`, `focus`, `browser`, `ping`). |
| `App/Terminal/GhosttyRuntime.swift` | The one `TerminalController`: user config, theme, rejected-line fallback. |
| `App/Terminal/TerminalPane.swift` | One terminal surface and its delegate callbacks. |
| `App/Terminal/GlassmuxTerminalView.swift` | Subclass of the package's view, with input fixes (dictation). |
| `App/Terminal/FindBar.swift`, `App/Terminal/WorkspaceController+Find.swift` | Scrollback search: the find bar over a terminal pane and Edit → Find (⌘F, ⌘G, ⇧⌘G, ⌘E). |
| `Linux/GlassmuxLinux/` | The GTK 4 app (in `Package.swift` only with `GLASSMUX_LINUX_APP=1`): `main.swift`, `MainWindow` (header bar, menu, shortcut capture), `Appearance`, `Styles` (CSS, status colors, robot icon), `Workspaces/` (`WorkspaceController`, `PaneContainer`, `KeyChords`), `Sidebar/`, `Agents/` (socket, launching and agent actions, session, `NewAgentDialog`, `CloseAgentDialog`, D-Bus `Notifier`), `Terminal/` (`GhosttyRuntime`, `TerminalPane` with keys and input methods, `Clipboard`). Its shortcut table is `Keybindings` in GlassmuxCore. |
| `Linux/GlassmuxGtkShims/` | C: the terminal widget (presents libghostty's frames), the pane container widget, EGL display, libghostty's path. `CLibghostty`, `CGtk4` expose the headers. |
| `Scripts/smoke-linux.sh` | `make smoke`: launches the Linux app headlessly (Xvfb, llvmpipe) and checks a terminal works; CI runs it. |
| `Scripts/build-libghostty.sh`, `patches/ghostty/` | Builds libghostty for Linux from the pinned Ghostty commit plus our patch (ARCHITECTURE.md → libghostty on Linux). |

## Conventions

- **Keep logic out of the app target.** If it can be tested without
  AppKit, it belongs in `GlassmuxCore` with tests. Pane and focus behavior
  belongs in `WorkspaceList`/`SplitNode`. The app only renders it.
- **Don't re-parent terminal views.** Change frames instead (see
  ARCHITECTURE.md → Windows, workspaces and panes).
- **Every UI action should also be scriptable.** When you add a shortcut
  that does something, plan the matching socket command and CLI subcommand
  (M4).
- **Agents' work is precious.** Never delete a branch or discard changes by
  default. Destructive options are explicit (`force`, `deleteBranch`).
- **Hooks must never break the agent.** `glassmux hook` swallows all errors
  and prints nothing.
- **License hygiene:** MIT. Never copy code from cmux (AGPL) or from
  Ghostty's GPL shell-integration scripts.
- **New shortcut? Add a `WorkspaceCommand` and its defaults to
  `Keybindings`** (GlassmuxCore) for both platforms. The menus and
  `GhosttyUserConfig.reservedKeys` follow the table, so the terminal view
  doesn't swallow it (see ARCHITECTURE.md → Reserved shortcuts). On Linux,
  pick a key Ghostty's Linux defaults leave free (`KeybindingsTests`
  checks), and list the action in README → Changing shortcuts.
- Pin dependencies exactly. libghostty's API is unstable.
- Errors (`GlassmuxError`) tell the user what to do next.
- Comments explain *why*, not *what*.

## Commits and PRs

- One logical change per commit/PR, with a test when behavior changes.
- Commit messages are imperative and short: `Add zoom toggle to splits`.
- Update `README.md` when you change features, commands or shortcuts, and
  `docs/ARCHITECTURE.md` when you change how libghostty is used or the
  socket protocol.
