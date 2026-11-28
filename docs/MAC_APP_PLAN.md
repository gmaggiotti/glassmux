# glassmux for macOS: build plan

This plan is for the coding agent building the native app. Work through the
milestones in order. Each one ends with a build that passes and a commit.

## Goal

glassmux becomes a **native macOS app** (its own window, installable `.app`,
like cmux) for running coding agents in parallel. It embeds **libghostty**
for the terminals: GPU rendering, and it reads the user's
`~/.config/ghostty/config` for theme and fonts. On top of that:

- vertical sidebar of workspaces with live agent status;
- tabs and splits;
- agent workspaces (git worktree per agent plus Claude Code hooks);
- a socket API and a `glassmux` CLI, so agents can drive the app.

Later milestones (not in this plan): LLM traces, an in-app browser, voice.

## Decisions (already made — don't revisit without asking)

- **Swift + AppKit** for the app shell. SwiftUI is fine inside
  `NSHostingView` for the sidebar and sheets.
- **libghostty via the `Lakr233/libghostty-spm` Swift package** (prebuilt
  XCFramework plus AppKit terminal views), so contributors don't need Zig.
  The libghostty API is unstable: **pin an exact package version**.
- **macOS 14+**, Apple Silicon first (universal binary is fine if it's free).
- **License: MIT. Do not copy code from cmux** (it's AGPL). Reading its
  public docs for ideas is fine; copying code is not.
- **The Rust version is retired.** It stays on a branch for reference (see
  M0). Its `src/hooks.rs`, `src/git.rs` and `src/workspace.rs` are the spec
  for hook installation, worktree handling and safe cleanup. Port that
  behavior faithfully.
- **Mac-native keyboard shortcuts** (Cmd-based). There's no prefix key:
  Ctrl combos belong to the programs running in the terminal.
- **The Xcode project is generated with XcodeGen** from `project.yml`, so
  the project definition is plain text that's diffable and agent-editable.
  Don't commit a hand-edited `.xcodeproj`.

## Repository layout (target)

```
project.yml                 XcodeGen spec → glassmux.xcodeproj (gitignored)
Package.swift               SwiftPM manifest for GlassmuxCore + glassmux CLI
Sources/GlassmuxCore/       Pure Swift, no AppKit: models, git, hooks,
                            protocol, event log. Unit-tested with `swift test`.
Sources/glassmux/           CLI executable (talks to the app's socket)
App/                        AppKit app target (links GlassmuxCore + GhosttyKit)
  AppDelegate.swift, MainWindowController.swift, Sidebar/, Terminal/, Splits/
Tests/GlassmuxCoreTests/
Makefile                    bootstrap, build, test, run, app, dmg, check
AGENTS.md, CLAUDE.md        updated for the Swift project
docs/ARCHITECTURE.md        rewritten for the Swift architecture
```

Keep **all logic that doesn't need AppKit in GlassmuxCore**, so it can be
tested headlessly. Contributors' agents will rely on `swift test` and
`make check`.

## Milestones

### M0: Preserve the Rust version, set up the toolchain
1. Commit the current Rust code to a new branch `rust-tui` and push it.
2. Back on `main`, remove the Rust sources (`src/`, `tests/`, `Cargo.*`)
   but keep `LICENSE`, `README.md` and `docs/`.
3. Check the toolchain: Xcode, `xcodegen` (`brew install xcodegen`).
   Put the check in `make bootstrap`.
4. **Read the libghostty-spm package's source and README** to learn its
   real API: the terminal view class, how to start a shell, the
   config/theme loading, the callbacks (title, bell, close, working
   directory), and whether you can read screen text or send input
   programmatically. Write what you find in `docs/ARCHITECTURE.md` →
   "libghostty integration". Don't guess API names.

**Done when** `make bootstrap` passes and the API notes are written.

### M1: A window with one real terminal
- XcodeGen app target `Glassmux` (bundle id `dev.glassmux.app`) linking the
  package.
- One window, one Ghostty terminal view running the user's login shell in
  `$HOME`, using their Ghostty config.
- `make build` (xcodebuild, Debug) and `make run` (build and open the app).

**Done when** the app launches, you can type in it, run `vim` and `htop`
correctly, the colors match the user's Ghostty theme, and the window
resizes cleanly.

### M2: Workspaces, tabs and splits
- **Sidebar** (left, resizable, toggle with Cmd-B) listing workspaces.
  A workspace = a named split tree of terminal panes.
- Shortcuts: Cmd-T new workspace (shell), Cmd-1…9 select, Cmd-Shift-]/[
  next/previous, Cmd-D split right, Cmd-Shift-D split down,
  Cmd-Opt-arrows move focus, Cmd-W close pane (closing the last pane
  closes the workspace), Cmd-Shift-Enter zoom pane.
- The split tree is a pure model in GlassmuxCore, with unit tests (port
  the Rust `layout.rs` tests: split, remove-collapses-parent, neighbor
  lookup).
- A new pane starts in the focused pane's working directory, if libghostty
  reports it.

**Done when** all shortcuts work, the split model tests pass, and focus
always lands somewhere sensible after a close.

### M3: Agent workspaces and status
- Cmd-Shift-A opens a sheet with name, agent (claude, codex, custom
  command), optional prompt, and a "use git worktree" checkbox (on by
  default).
- Port from Rust `workspace.rs` and `git.rs`: a worktree at
  `~/.glassmux/worktrees/<repo>/<name>` on branch `glassmux/<name>`, reusing
  an existing branch to resume. Validate names. Run `git worktree prune`
  first.
- Port from Rust `hooks.rs`: merge glassmux hooks into
  `<worktree>/.claude/settings.local.json` without clobbering the user's
  hooks, and add that file to `.git/info/exclude` (the common dir).
- Each terminal's environment gets `GLASSMUX_WORKSPACE`, `GLASSMUX_SOCKET`
  and `GLASSMUX=1`.
- Status per agent workspace: starting, working, waiting, idle, exited.
  The sidebar shows an icon, the last detail (for example `Bash: cargo
  test`) and its age. **Waiting** gets an attention ring around the pane, a
  badge, and a macOS notification (UNUserNotificationCenter). Clicking the
  notification focuses that workspace. Cmd-Shift-U jumps to the next
  waiting agent.
- Closing an agent workspace: refuse if the worktree has uncommitted
  changes unless the user confirms a destructive close. **Always keep the
  branch** unless the user explicitly chooses "delete branch".
- Event log: SQLite (GRDB or plain SQLite3) at `~/.glassmux/state.db`,
  same schema as Rust `store.rs`.

**Done when** a real `claude` session started from the sheet shows working
→ waiting (on a permission prompt) → idle in the sidebar, and the
notification works.

### M4: Socket API and CLI (agentic surface): deferred to the end

> **Decision (user, 2026-11-27):** build this last, after M6. M3 already
> ships the socket and a hidden helper the Claude Code hooks call (`hook`,
> `report`, `ping`), which live status needs. The user-facing commands below,
> the PATH installer and `capture` wait until the end.
- The app listens on `~/.glassmux/glassmux.sock` (override with
  `GLASSMUX_SOCKET`). Protocol: newline-delimited JSON request/response,
  versioned (`{"v":1,"cmd":...}`). Define it in GlassmuxCore with Codable
  types and round-trip tests.
- CLI `glassmux` (SwiftPM executable, bundled inside the app at
  `Contents/MacOS/glassmux-cli`, plus a menu item "Install command-line
  tool…" that symlinks it into `/usr/local/bin` or `~/.local/bin`):
  - `glassmux new <name> [-a agent] [-p prompt] [--no-worktree]`
  - `glassmux ls [--json]`
  - `glassmux send-keys <workspace> <text> [-e]`
  - `glassmux capture <workspace>` (only if libghostty can read screen text;
    if not, document the gap)
  - `glassmux report <working|waiting|idle|exited> [msg]`
  - `glassmux hook --workspace <name>` (reads the Claude Code hook JSON on
    stdin; **never fails and never prints**)
  - `glassmux kill <name> [--force] [--delete-branch]`
  - `glassmux focus <name>`
- If the app isn't running, `new` launches it (`open -a`) and waits for the
  socket.

**Done when** each command works against the running app, and GlassmuxCore
tests cover the protocol encoding.

### M5: Session restore and packaging
- On quit, save workspaces, splits, working directories and agent metadata
  to `~/.glassmux/session.json`; restore on launch. (Agents restart as a
  shell in the worktree. Don't relaunch agents automatically.)
  > **Decision (user, 2026-11-27):** Claude Code agents *do* resume
  > automatically (`claude --resume <id>`): that only reopens the
  > conversation, and nothing runs until the user types. Other agents
  > still come back as shells with a Restart button.
- `make app` builds a Release `.app`; `make dmg` builds an unsigned DMG
  (`hdiutil`). Document signing and notarization as a later step in the
  README.
- App icon: a simple placeholder is fine.

### M6: Agent-friendly repo
- Rewrite `AGENTS.md` for the Swift project: code map, conventions,
  commands, and how to verify without looking at the screen (`swift test`
  for core, CLI commands against a running app, `GLASSMUX_SOCKET` pointing
  at a test instance).
- `make check` = `swift test` + `xcodebuild build` + `swiftformat --lint`
  (or `swift-format lint`) with zero warnings.
- CI: GitHub Actions on `macos-latest` running `make check`.
- README: install (DMG and build from source), shortcuts, CLI, roadmap.

## Working rules for the agent

- After every change: `make build` (and `swift test` once it exists). Don't
  start the next step while the build is red.
- When the libghostty-spm API surprises you, check its source. Don't
  invent symbols.
- Commit at the end of each milestone with a clear message. Push to
  `origin main` only when the user says to.
- Stop and ask the user before: changing a decision above, adding a large
  dependency, or anything destructive to their files or branches.
- At the end of each milestone, tell the user exactly what to try by hand,
  for example "press Cmd-D, then Cmd-Opt-→".
