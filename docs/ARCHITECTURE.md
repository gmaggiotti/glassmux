# Architecture

glassmux is being rebuilt as a native macOS app (Swift + AppKit + libghostty).
The plan is in [MAC_APP_PLAN.md](MAC_APP_PLAN.md). The retired Rust TUI lives
on the `rust-tui` branch. This document describes the Swift code as it lands.

## Layout

| Path | What it is |
| --- | --- |
| `Package.swift` | SwiftPM manifest for `GlassmuxCore` (and, from M4, the `glassmux` CLI). |
| `Sources/GlassmuxCore/` | Pure Swift, no AppKit. Tested with `make test`. |
| `Tests/GlassmuxCoreTests/` | Swift Testing unit tests. Git tests use real repos in temp dirs. |
| `project.yml` | XcodeGen spec for the `Glassmux` app target (`make project` → `glassmux.xcodeproj`, gitignored). |
| `App/` | The AppKit app: `AppDelegate`, `MainMenu`, `MainWindowController`, `Terminal/` (`GhosttyRuntime`, `TerminalPane`). |
| `Scripts/bootstrap.sh` | Toolchain check behind `make bootstrap`. |

### GlassmuxCore today

| File | Responsibility | Ported from |
| --- | --- | --- |
| `Paths.swift` | `~/.glassmux` layout; `GLASSMUX_HOME` / `GLASSMUX_SOCKET` overrides; `GlassmuxError`. | `paths.rs` |
| `AgentStatus.swift` | starting / working / waiting / idle / exited. | `protocol.rs` `Status` |
| `Git.swift` | Worktree add (resume an existing branch, prune first), remove, delete branch, `info/exclude` in the common dir, dirty summary. | `git.rs` |
| `Hooks.swift` | Claude Code hook payload → `HookUpdate`; merge glassmux hooks into `.claude/settings.local.json` without clobbering the user's hooks. | `hooks.rs` |
| `GhosttyUserConfig.swift` | Find the user's Ghostty config files, pull out `theme`, pin relative includes, map libghostty diagnostics back to file:line. | — |
| `AgentWorkspace.swift` | Name validation, `prepare` (worktree + hooks + exclude), the agent's command line, safe `cleanup` (refuse when dirty unless forced; keep the branch unless asked). | `workspace.rs` |

Differences from the Rust code, all deliberate:
- The path of the CLI the hooks call is a parameter (`cli:`), because in the
  app it's the bundled `Contents/MacOS/glassmux-cli`, not the running binary.
- `prepare` validates the name itself instead of relying on its caller.
- The default socket is `~/.glassmux/glassmux.sock` (the plan's name), not
  `server.sock`.

## libghostty integration

Source read: [`Lakr233/libghostty-spm`](https://github.com/Lakr233/libghostty-spm)
at tag **`2.2.2026112401`** (commit `df874b7`, Ghostty upstream commit
`56de3f0f6786`). We pin this exact version. Everything below comes from that
checkout. When upgrading, re-check it against the new source.

### Requirements

- **Swift 6.2 / Xcode 26 or later** (its `swift-tools-version: 6.2`).
  The Command Line Tools alone can't build the app: `xcodebuild` needs
  Xcode.app.
- Package products: `GhosttyKit` (re-exports the C API `libghostty`,
  `ghostty.h`), `GhosttyTerminal` (Swift views and controller), `GhosttyTheme`
  (485 iTerm2-Color-Schemes themes), `ShellCraftKit` (sandboxed fake shell,
  not for us). It depends on `Lakr233/DisplayLink`.
- The trimmed libghostty has **no app runtime** (`-Dapp-runtime=none`), no
  inspector and no custom shaders. The host provides windows, tabs and menus.

### Core types (module `GhosttyTerminal`)

| Symbol | Role |
| --- | --- |
| `TerminalController` | Owns the `ghostty_app_t` and the config. One per app is enough (`TerminalController.shared` exists). |
| `AppTerminalView` (`TerminalView` typealias on macOS) | `NSView` for one surface. Properties: `delegate`, `controller`, `configuration: TerminalSurfaceOptions`. Call `fitToSize()` from `viewDidLayout`. |
| `TerminalSurfaceOptions` | Per-surface options: `backend` (`.exec` or `.inMemory(session)`), `workingDirectory`, `envVars: [String: String]`, `command: String?`, `waitAfterCommand: Bool?`, `fontSize`, `context` (`.window` …), `resizeThrottleMilliseconds`, `scrollBehavior`. Changing an identity field (all but the last two) **rebuilds the surface** and loses scrollback. |
| `TerminalSurface` | The live surface, handed out by `TerminalSurfaceLifecycleDelegate.terminalDidAttachSurface(_:)`. Its raw `ghostty_surface_t` is **internal**. |
| `TerminalViewState` | SwiftUI state container (closure-based hooks such as `onOpenURL`, `onSearch`). We use AppKit views, so delegates instead. |

### Starting a shell

`backend: .exec` (the default) has libghostty fork a PTY and run the child
itself:
- `command == nil` → the user's default shell (Ghostty's own logic).
- `workingDirectory` → `ghostty_surface_config_s.working_directory`.
- `envVars` → `ghostty_surface_config_s.env_vars`, inherited by everything the
  shell runs. This is how we'll set `GLASSMUX_WORKSPACE`, `GLASSMUX_SOCKET`
  and `GLASSMUX=1` (M3).
- `command` → `ghostty_surface_config_s.command`, the agent command line (M3).
- The package bundles its **own MIT bash/zsh shell integration** (OSC 133
  prompts, OSC 7 cwd, OSC 2 title) and injects it for `.exec` the way Ghostty
  does. It sets `GHOSTTY_RESOURCES_DIR` to the package bundle. Other shells
  (fish…) get no automatic integration. So working-directory reports need
  bash or zsh, or a shell that emits OSC 7 itself.

`backend: .inMemory(InMemoryTerminalSession(write:resize:))` is the
alternative: the host owns the process and I/O. It feeds output with
`session.receive(_ data:)`, gets keystrokes through the `write` closure and the
grid size through `resize`, and calls `session.finish(exitCode:runtimeMilliseconds:)`.

### Config and theme

- `TerminalController(configFilePath:theme:)` loads **exactly that file**
  through `ghostty_config_load_file`. It does **not** call Ghostty's
  default-file search. So we have to find the user's config ourselves:
  `$XDG_CONFIG_HOME/ghostty/config`, else `~/.config/ghostty/config`, else
  `~/Library/Application Support/com.mitchellh.ghostty/config`.
- If the config has **any diagnostics**, the whole file is rejected. The
  reason is in `controller.lastConfigurationIssue`, and the controller falls
  back. Surface that to the user, or they'll wonder why their font is gone.
- **Gotcha:** `theme:` defaults to `TerminalTheme.default` (Afterglow/Alabaster),
  whose colors are rendered *after* the user's config and override it.
  To respect the user's colors, pass an empty `TerminalTheme()`.
- The bundled resources contain only shell integration and terminfo, **no
  Ghostty themes directory**. So a `theme = Foo` line in the user's config
  probably won't resolve (verify in M1). Plan: parse the `theme` value
  (including `light:A,dark:B`), look it up with
  `GhosttyThemeCatalog.theme(named:)` and pass `definition.toTerminalTheme()`
  (or a light/dark `TerminalTheme`). Ghostty's themes come from the same
  iTerm2-Color-Schemes set.
- `controller.setColorScheme(_:)` switches light/dark. Views call it on
  appearance changes.
- `controller.updateConfigSource(.file(path))` reloads (for a future "reload
  config" action).

### Callbacks (delegate protocols, all `@MainActor`)

The view's `delegate` is one object. It adopts whichever of these protocols it
needs:

| Need | Protocol / method |
| --- | --- |
| Title (OSC 0/2) | `TerminalSurfaceTitleDelegate.terminalDidChangeTitle(_:)` |
| Working directory (OSC 7) | `TerminalSurfacePwdDelegate.terminalDidChangeWorkingDirectory(_:)` |
| Bell | `TerminalSurfaceBellDelegate.terminalDidRingBell()` |
| Child exited / surface closing | `TerminalSurfaceCloseDelegate.terminalDidClose(processAlive:)` |
| Focus | `TerminalSurfaceFocusDelegate.terminalDidChangeFocus(_:)` |
| Grid size | `TerminalSurfaceResizeDelegate.terminalDidResize(columns:rows:)` |
| OSC 9/777 notification | `TerminalSurfaceDesktopNotificationDelegate.terminalDidRequestDesktopNotification(title:body:)` |
| Command finished (OSC 133) | `TerminalSurfaceCommandFinishedDelegate.terminalDidFinishCommand(exitCode:durationNanos:)` |
| Progress (OSC 9;4) | `TerminalSurfaceProgressReportDelegate` |
| Links | `TerminalSurfaceOpenURLHandlingDelegate.terminalShouldHandleOpenURL(_:kind:)`. On macOS Ghostty's own opener **refuses** URLs found in the terminal, so we must open http(s) links ourselves. |
| Clipboard confirmation (OSC 52, paste protection) | `TerminalSurfaceClipboardConfirmationDelegate`. Without it, OSC 52 reads and writes are silently denied. |
| Surface attach / detach | `TerminalSurfaceLifecycleDelegate` |
| Also | search, scrollbar, font size, mouse shape, color change, hover link |

### Input from code

On `AppTerminalView` (and `TerminalSurface`):
- `paste(text:)`: the **text path**. Bracketed paste applies, so `\r` inside
  is a pasted character, not Enter.
- `sendKey(_ key: TerminalKey, modifiers:)` / `sendKey(_ press: TerminalKeyPress)`:
  real key presses, encoded for the program's key mode. Use
  `sendKey(.enter)` to submit.
- `performBindingAction(_:)`: any Ghostty action string (`"search:foo"`,
  `"increase_font_size:1"` …).
- `acquireProgrammaticFocus()`, `setSurfaceVisible(_:)` (stop rendering
  hidden tabs while keeping state), `snapshotImage()`.

So `glassmux send-keys <ws> <text> -e` = `paste(text:)` then `sendKey(.enter)`.

### Reading screen text (`glassmux capture`)

- The C API has `ghostty_surface_read_text(surface, ghostty_selection_s, &ghostty_text_s)`
  plus `ghostty_surface_free_text`. Patch 0018 lets `GHOSTTY_POINT_SCREEN`
  coordinates reach scrollback.
- The Swift wrapper exposes it publicly **only** as
  `InMemoryTerminalSession.readViewportText()` (in-memory backend), and as
  `readSelection()` for the current selection.
- With the `.exec` backend there is **no public way** to read the screen: the
  `ghostty_surface_t` (`TerminalSurface.rawValue`, `AppTerminalView.surface`)
  is internal.
- Options, to decide before M4 (will ask):
  1. Use `.inMemory` and own the PTY ourselves (forkpty + read loop in
     GlassmuxCore). That gives `readViewportText()`, a raw output stream
     (useful for logs and traces later) and full control of the child. The
     cost: we reimplement what `.exec` gives for free (shell integration
     injection, login shell, terminfo, env).
  2. Keep `.exec` and use `performBindingAction("select_all")` +
     `readSelection()`. That's hacky and clobbers the user's selection.
  3. Keep `.exec` and document `capture` as unsupported.

### How glassmux uses it (M1, verified)

- `GhosttyRuntime.make()` reads the user's files with `GhosttyUserConfig.load()`
  (`config.ghostty` and the legacy `config`, in `$XDG_CONFIG_HOME/ghostty`
  then `~/Library/Application Support/com.mitchellh.ghostty`). It strips
  `theme` lines and creates one `TerminalController(configSource: .generated(text), theme:)`.
- The theme is resolved with `GhosttyThemeCatalog.theme(named:)` (exact
  name; `light:A,dark:B` becomes a light/dark `TerminalTheme`). An unknown
  name, or no theme at all, gives an empty `TerminalTheme()`, i.e. Ghostty's
  default colors, never the package's Afterglow default.
- **Rejected configs:** libghostty-spm rejects the whole config on any
  diagnostic (for example `bogus-key: unknown field`, common when the
  user's Ghostty is newer than our pinned library). Ghostty itself skips
  just the bad lines, so we do the same: parse the diagnostics, drop
  those lines, `updateConfigSource(...)` once, and show the user which
  `file:line`s were skipped (`NSAlert` sheet plus `NSLog`).
- `.exec` with `workingDirectory: NSHomeDirectory()` and `command: nil` runs
  `/usr/bin/login -flp <user> /bin/bash --noprofile --norc -c "exec -l $SHELL"`,
  a real **login shell** (for bash, `--posix` is how the integration gets
  injected). The child gets `TERM=xterm-ghostty`, `COLORTERM=truecolor`,
  `TERM_PROGRAM=ghostty`, and `TERMINFO` and `GHOSTTY_RESOURCES_DIR` pointing
  into the app bundle's `GhosttyKit_GhosttyTerminal.bundle`.
- Copy/Paste/Select All: the view implements `copy(_:)`, `paste(_:)` and
  `selectAll(_:)`, so standard Edit menu items reach it via the responder
  chain.
- **Reserved shortcuts.** `AppTerminalView.performKeyEquivalent` sends any
  key that matches a Ghostty binding to libghostty *before* the menu bar
  sees it. libghostty-spm's action callback handles only about 20 actions
  (title, pwd, bell, open URL, search, notifications, …). Everything else
  Ghostty binds by default is **silently dropped**: `toggle_fullscreen`
  (Ctrl-Cmd-F), `quit` (Cmd-Q), `close_surface` (Cmd-W), and also
  `new_tab`, `new_split`, `goto_split`, `goto_tab`, `toggle_split_zoom`,
  which are M2's shortcuts. `GhosttyUserConfig.reservedKeys` appends
  `keybind = <key>=unbind` after the user's config, so those keys fall
  through to our menu items. **Every shortcut glassmux adds must be listed
  there.**
- **Light/dark:** `AppearanceController` sets `NSApp.appearance` (System,
  Light or Dark, saved in UserDefaults). `AppTerminalView` reacts to the
  effective-appearance change and calls `controller.setColorScheme`, which
  selects the light or dark half of the theme. With no `theme` configured,
  both halves would be empty (Ghostty's defaults are dark-only), so the
  terminal would ignore light mode. `GhosttyRuntime` then uses Ghostty's
  defaults for dark and `GitHub Light Default` from the catalog for light.
  This is verified with window screenshots (`screencapture -l <windowid>`)
  before and after a live toggle.
- **Dictation workaround** (`GlassmuxTerminalView`, a subclass of the open
  `AppTerminalView`): the package's `insertText` drops text when
  `NSApp.currentEvent == nil`, which is how dictation delivers it. The
  package also reports `selectedRange()` as `NSNotFound` when nothing is
  being composed, which tells macOS there's no insertion point. We paste
  event-less text ourselves and report an empty range at 0 (what Ghostty's
  own app does). Re-check both when upgrading the package.
- `terminalDidClose(processAlive:)` fires when the shell exits; for now that
  closes the window.

### Still to verify

- The exec backend's handling of child exit with `waitAfterCommand` (M3).
