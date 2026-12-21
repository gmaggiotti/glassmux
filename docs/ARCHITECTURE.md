# Architecture

glassmux is a native macOS app (Swift + AppKit + libghostty), with a native
Linux port (GTK 4 + libghostty) in progress. The plans are in
[MAC_APP_PLAN.md](MAC_APP_PLAN.md) and [LINUX_APP_PLAN.md](LINUX_APP_PLAN.md).
`GlassmuxCore` and the CLI are shared by both and are built and tested on
both platforms. The retired Rust TUI is
commit `4f7ff88`. This document describes the Swift code as it lands.

## Layout

| Path | What it is |
| --- | --- |
| `Package.swift` | SwiftPM manifest: `GlassmuxCore` and the `glassmux` CLI. |
| `Sources/glassmux/` | The CLI (bundled in the app as `Contents/MacOS/glassmux-cli`). |
| `Sources/GlassmuxCore/` | Pure Swift, no AppKit. Tested with `make test`. |
| `Tests/GlassmuxCoreTests/` | Swift Testing unit tests. Git tests use real repos in temp dirs. |
| `project.yml` | XcodeGen spec for the `Glassmux` app target (`make project` → `glassmux.xcodeproj`, gitignored). |
| `App/` | The AppKit app: `AppDelegate`, `MainMenu`, `MainWindowController`, `Workspaces/`, `Sidebar/`, `Terminal/`. |
| `Scripts/bootstrap.sh` | Toolchain check behind `make bootstrap`; on Linux it also builds libghostty. |
| `Linux/` | The GTK 4 app ([LINUX_APP_PLAN.md](LINUX_APP_PLAN.md)); see [libghostty on Linux](#libghostty-on-linux). |
| `Scripts/build-libghostty.sh`, `patches/ghostty/` | Builds `vendor/libghostty-linux/` (gitignored) from the pinned Ghostty commit, with our patch. |

### GlassmuxCore today

| File | Responsibility | Ported from |
| --- | --- | --- |
| `Paths.swift` | `~/.glassmux` layout; `GLASSMUX_HOME` / `GLASSMUX_SOCKET` overrides; `GlassmuxError`. | `paths.rs` |
| `AgentStatus.swift` | starting / working / waiting / idle / exited. | `protocol.rs` `Status` |
| `Git.swift` | Worktree add (resume an existing branch, prune first), remove, delete branch, `info/exclude` in the common dir, dirty summary, commits only on a branch. | `git.rs` |
| `Hooks.swift` | Hook payload (Claude Code, Codex, Gemini CLI) → `HookUpdate`; merge glassmux hooks into `.claude/settings.local.json` or `.gemini/settings.json` without clobbering the user's hooks; Codex's `-c hooks.…` overrides. | `hooks.rs` |
| `AgentKind.swift` | The agents glassmux knows (`claude`, `codex`, `gemini`), from a command line's first word: how each starts or resumes a conversation and takes its prompt. Plan: [AGENTS_PLAN.md](AGENTS_PLAN.md). | — |
| `GhosttyUserConfig.swift` | Find the user's Ghostty config files, pull out `theme`, pin relative includes, map libghostty diagnostics back to file:line. | — |
| `SplitTree.swift` | `SplitNode`: split, remove (with the focus target), layout with gaps, dividers by path, ratios, keyboard nudge, equalize, swap, `neighbor(of:_:in:)`. | `layout.rs` |
| `WorkspaceList.swift` | Workspaces, selection, focus rules for every action (split, close, move, swap, zoom). | `server.rs` (tab logic) |
| `AppearanceMode.swift` | System / light / dark (default dark). | — |
| `SocketProtocol.swift` | Versioned newline-delimited JSON: `Request`/`Command`, `Response`, `JSONValue`, `LineCodec`. | `protocol.rs` (new format) |
| `WorkspaceSummary.swift` | What `ls` returns (`WorkspaceSummary`/`PaneSummary`/`AgentSummary`) and its text table. | (new) |
| `BrowserProtocol.swift` | `glassmux browser` requests and results, error codes, and the CLI's argument parser and output (`BrowserCommandLine`). | (new, M7) |
| `BrowserSkill.swift` | The `glassmux-browser` skill installed into Claude Code and Codex agent directories. | (new, M7) |
| `Send.swift` | `glassmux send`: `SendRequest`, its CLI parser, and `WorkspaceList.resolveSend` (which terminal, or why not: blocked, exited, browser, ambiguous). | (new, V1) |
| `Voice.swift` | The `SpeechEngine` protocol and `StubSpeechEngine`; `VoiceDraft`, the push-to-talk panel's state (what Enter sends, when auto-send fires); `agentNames`/`focusedAgentName`. | (new, V2) |
| `VoiceAddress.swift` | Spoken addressing: "socket api, run the tests" → `socket-api` + "run the tests" (loose name keys, spelled numbers; a pause after the opening words counts as a comma); the recognizer's vocabulary. | (new, V3) |
| `CommandPath.swift` | Puts the bundled `glassmux` link first on panes' `PATH`. | (new) |
| `Browser.swift` | Pane kinds (`PaneKind`, `BrowserPane`) and `BrowserAddress.normalize` for typed URLs. Browser panes live in `Workspace.browsers`, beside `agents`; `WorkspaceList.openBrowser`/`resolveBrowser` open them and pick a command's target. | (new, M7) |
| `UnixSocket.swift` | `SocketServer` (thread per connection, 0600, stale-socket recovery) and `SocketClient`. | `client.rs`/`server.rs` |
| `EventStore.swift` | SQLite event log, same schema as Rust. | `store.rs` |
| `InheritedEnvironment.swift` | Which inherited variables (a parent Claude Code session's markers) terminals must not get. | — |
| `Session.swift` | `SessionSnapshot` (versioned JSON) and `WorkspaceList.restore`, which renumbers pane ids. | — |
| `RelativeAge.swift` | "now", "42s", "5m"… for the sidebar. | — |
| `Pricing.swift` | `TokenUsage` (input, output, 5m/1h cache writes, cache reads), the built-in list-price table, `~/.glassmux/pricing.json` overrides, cost per response. | — |
| `Trace.swift` | `TraceBuilder` (one transcript → turns, tool calls, usage), `AgentTrace.merge` (sessions + subagents), `TraceFormat`. | — |
| `TraceReader.swift` | Where Claude Code keeps transcripts, and incremental reading of an agent's files (either format). | — |
| `CodexTrace.swift` | Where Codex keeps transcripts, `CodexTraceBuilder` (one rollout → turns, tool calls, usage), `AgentTrace.merge(codex:)`. | — |
| `AgentWorkspace.swift` | Name validation, `prepare` (worktree + hooks + exclude), the agent's command line, safe `cleanup` (refuse when dirty unless forced; keep the branch unless asked). `CloseAgentText.swift` words the close dialog. | `workspace.rs` |

Differences from the Rust code, all deliberate:
- The path of the CLI the hooks call is a parameter (`cli:`), because in the
  app it's the bundled `Contents/MacOS/glassmux-cli`, not the running binary.
- `prepare` validates the name itself instead of relying on its caller.
- The default socket is `~/.glassmux/glassmux.sock` (the plan's name), not
  `server.sock`.

## Windows, workspaces and panes (M2)

```
MainWindowController (NSWindow, full-size content, unified toolbar)
└─ NSSplitViewController
   ├─ sidebar item: NSHostingController(SidebarView)   ← SidebarModel (@Observable)
   └─ content: WorkspaceController (NSViewController)
      └─ one PaneContainerView per workspace (only the selected one shown)
         ├─ GlassmuxTerminalView per pane (all siblings, frames from SplitNode.layout)
         ├─ DimView per pane (veils unfocused panes)
         └─ DividerView per split (drag / double-click)
```

- **The model is the truth.** Every action mutates `WorkspaceList`
  (GlassmuxCore, unit-tested), then `WorkspaceController.render()` mirrors
  it: visibility, frames, dims, first responder, sidebar rows, window title.
- **Terminals are never re-parented.** All panes of a workspace are direct
  subviews of its container, and splitting or closing only changes frames.
  Hidden panes (other workspaces, or behind a zoom) get
  `setSurfaceVisible(false)`: no rendering, but the shell and scrollback live on.
- **Closing a pane:** `view.delegate = nil; view.controller = nil` (the
  package's public teardown, which ends the shell), then remove the view. A
  shell that exits on its own arrives as `terminalDidClose` and takes the
  same path. Focus goes to the pane that was next to the closed one
  (`SplitNode.removing`).
- **Focus by click:** `TerminalSurfaceFocusDelegate.terminalDidChangeFocus(true)`
  updates the model.
- **Dimming:** an overlay in the terminal background color at 40% opacity
  (like Ghostty's `unfocused-split-opacity`), re-read on light/dark changes.
- **Menu targets:** workspace actions target the `WorkspaceController`
  directly (not the responder chain), so they work whether focus is in a
  terminal or the sidebar.

## Agents and status (M3)

```
New Agent sheet ─▶ AgentWorkspace.prepare (background: git worktree, hooks, exclude)
                └▶ workspace + pane running:  $SHELL -l -i -c '<agent> <prompt>; glassmux-cli report exited; exec $SHELL -l'

claude ─hook JSON─▶ glassmux-cli hook ─┐
glassmux report ───────────────────────┼─▶ SocketServer (thread) ─main.sync─▶ WorkspaceController.handle
                                       │      → WorkspaceList.report → render (sidebar, ring, Dock badge)
                                       │      → AgentNotifier (on waiting / finished turn / exited)
                                       │      → EventStore.record
```

- **Socket:** `Paths.socket` (`~/.glassmux/glassmux.sock`, or
  `GLASSMUX_SOCKET`). The server refuses to start if another instance
  answers a ping there, and replaces a stale socket file. Each connection gets
  a thread; the handler hops to the main thread with `DispatchQueue.main.sync`,
  because all state lives there.
- **Protocol:** one JSON object per line, `{"v":1,"cmd":...}`. Unknown
  versions, commands and statuses get an error that says what to do.
  Commands today: `hook`, `report`, `ping`, `ls` (answers with
  `workspaces: [WorkspaceSummary]`, built by `WorkspaceList.summaries`;
  pane `cwd` comes from libghostty), `focus` (takes a workspace or
  agent name in `workspace`, and activates the app) and `send` (`workspace`
  name or `pane` id, `text`, optional `submit` (default true) and `force`;
  resolved and checked by `WorkspaceList.resolveSend`, delivered with
  `paste(text:)` then `sendKey(.enter)`, refused with code `blocked` or
  `exited` unless forced; focus never moves). Dates are ISO 8601.
  Response fields are optional and only ever added, so older CLIs keep
  working. M4 adds the rest.
- **CLI bundling:** `project.yml` builds the `glassmux-cli` tool target and
  copies it into the app's `Contents/MacOS` (Copy Files → Executables).
  Hooks reference that absolute path. libghostty appends the running
  binary's directory (`Contents/MacOS`) to every shell's `PATH`; on a
  case-insensitive volume `glassmux` there matches the app binary
  `Glassmux` and launches a second app. So a build phase links
  `Contents/Resources/bin/glassmux` → `../../MacOS/glassmux-cli`, and
  panes get that directory first on `PATH` (`CommandPath`).
- **Launching:** agents run through the user's login shell (from
  `getpwuid`, not `$SHELL`, which a Finder-launched app may lack) with
  `-l -i`, so `PATH` from `.zprofile`/`.zshrc` (nvm, Homebrew, ~/.local/bin)
  applies. `TerminalSurfaceOptions.command` takes the whole line, and Ghostty
  runs it through its login wrapper (verified with `ps`). When the agent
  exits, the wrapper reports `exited` and leaves a login shell open.
- **Environment:** every pane gets `GLASSMUX=1`, `GLASSMUX_WORKSPACE`,
  `GLASSMUX_SOCKET` (`TerminalSurfaceOptions.envVars`, verified from inside
  the agent with `env`; `ps eww` truncates long environments, so don't
  rely on it).
- **Agents live in panes.** `Workspace.agents: [PaneID: PaneAgent]`
  (name, `AgentLaunch`, `StatusInfo`). An agent opens in a new workspace
  (`WorkspaceList.add(name:agent:)`, which takes the agent's name) or in a
  split of the current one (`splitFocused(_:agent:agentName:)`), so several
  agents can run side by side. `Workspace.status` holds workspace-level
  reports (`glassmux report` from a plain shell pane), and `summaryStatus`
  is the most urgent of all (waiting > working > starting > idle > exited).
- **Addresses:** agent and workspace names share one namespace.
  `report(target:)` resolves an agent name first, then a workspace name.
  Agent panes get `GLASSMUX_AGENT`, every pane gets `GLASSMUX_WORKSPACE`,
  and the CLI targets `--agent`, then `$GLASSMUX_AGENT`, then
  `$GLASSMUX_WORKSPACE`. Hooks are installed as `hook --agent <name>`
  (Gemini's add `--reply-json`: it reads a hook's stdout as JSON, so the
  CLI prints `{}`).
  Renaming a workspace never renames its agents. An agent's name is its
  branch and worktree.
- **Attention:** set on becoming *waiting* (shown as *blocked*), or on
  finishing a turn (*working*/*waiting* → *idle*, shown as *done*), while
  the pane isn't visible (other workspace, or hidden behind a zoom). A fresh
  session's first *idle* doesn't set it. Cleared when that pane is seen: its
  workspace is selected and it's visible. `StatusInfo.attention` says which
  kind (`.blocked` or `.done`); only blocked counts toward the Dock badge
  and gets the ring. `nextNeedingAttention()` returns a (workspace, pane)
  for ⇧⌘U and notification clicks: blocked agents first, then done ones.
- **Notifications from hooks:** only `notification_type`s that block the
  agent (`permission_prompt`, `elicitation_dialog`, …) mean *waiting*.
  Informational ones, above all `idle_prompt` (a finished agent untouched
  for a minute), are logged without changing the status (`Hooks.swift`).
- **One interpreter for every agent:** Codex and Gemini CLI send the same
  payload shape as Claude Code with their own event names, so
  `Hooks.interpret` maps them all: Codex's `PermissionRequest` and
  Gemini's `ToolPermission` notification mean *waiting*; `Interrupt` and
  `AfterAgent` end a turn like `Stop`; `BeforeAgent`/`BeforeTool`/`AfterTool`
  mirror `UserPromptSubmit`/`PreToolUse`/`PostToolUse`.
- **Where each agent's hooks go:** Claude Code's in
  `.claude/settings.local.json`, Gemini's in `.gemini/settings.json` (both
  merged and git-excluded; a Gemini settings file the repository tracks is
  left alone, and that agent runs without status). Codex's go on its
  command line as `-c hooks.<Event>=[…]` TOML overrides: Codex only reads a
  project's `.codex/` once the folder is trusted, and a repository may
  commit its own hooks there. Codex skips a hook until the user trusts it
  in `/hooks`, and trust is keyed by the hook's content, so the Codex hook
  is `glassmux hook` without `--agent`: one command for every agent, found
  through the pane's `$GLASSMUX_AGENT`, trusted once.
- **Pane headers:** `PaneContainerView` carves a 24-pt `PaneHeaderBar`
  (SwiftUI in `NSHostingView`) from the top of each agent pane. It holds the
  status, action and branch, and an ⋯ menu that also opens on right-click.
  Rings and dim overlays cover header plus terminal.
- **Sidebar:** a workspace that is a single agent of the same name shows
  inline, as before. Otherwise agents are child rows (`SidebarModel.Item`
  is `.workspace` or `.agent`), and clicking one focuses its pane.
- **Closing:** ⌘W on an agent pane, *Close Agent…*, or ⇧⌘W (which asks
  agent by agent, and Cancel stops) shows a sheet. With uncommitted changes,
  the choices are *Keep Worktree* (the default) or *Discard Changes*
  (destructive). When clean, they're *Close* or *Keep Worktree*. "Also
  delete branch" is an explicit checkbox. The wording (`CloseAgentText`)
  says whether the agent changed anything, counts the commits that exist
  only on its branch (`Git.commitsOnlyOn`, which is what deleting the branch
  would lose), and states that the user's own checkout isn't affected. The
  pane header's branch label and ⋯ menu show the worktree path next to the
  checkout it came from. If the agent's shell simply exits,
  its worktree is kept. Cleanup runs `AgentWorkspace.cleanup` per agent and
  is logged.
- **Notifications:** `UNUserNotificationCenter`. Permission is requested
  when the first agent starts, not at launch. There's one notification per
  workspace (newer replaces older), it's cleared when you view the workspace,
  and clicking it focuses the workspace. Banners show even while the app is
  frontmost, unless you're already looking at that workspace.
- **Claude Code trust prompt:** each new worktree is a new folder, so
  Claude asks to trust it once and mentions our hooks. glassmux doesn't
  bypass that prompt, nor Codex's or Gemini's review of new hooks.

## Session restore and packaging (M5)

- **What's saved:** `SessionSnapshot` (in `~/.glassmux/session.json`) holds
  each workspace's name, `SplitNode` tree (ratios included), focused pane,
  zoom, every pane's last directory (OSC 7), and its agents (name,
  `AgentLaunch`, last status). It's written on quit and every 15 s when it
  changed (`WorkspaceController.saveSession`), so a crash loses little.
- **Loading never blocks startup:** a missing, corrupt or newer-version file
  is ignored, and the app opens a fresh shell instead.
- **Restore:** `WorkspaceList.restore` renumbers pane ids (they're only
  unique per run), keeps layouts, focus and zoom, and skips name clashes.
  Agents come back as **exited**, because processes don't survive, and their
  panes reopen as login shells in the worktree. **Claude Code agents then
  resume automatically** (`relaunch`, using `claude --resume <id>`; Codex and
  Gemini agents too), since
  that only reopens the conversation. Other agents wait for Restart Agent. If that folder is gone, the
  pane opens in the repository (or home), with a note in the header.
- **Resume / Restart Agent** (header ⋯ menu, sidebar): runs
  `AgentWorkspace.prepare` again, which resumes the worktree and branch and
  reinstalls hooks with the current helper path. Then it replaces the pane's
  terminal. It never re-sends the original prompt, and asks first if the
  agent is still running.
- **Claude Code conversations:** a new Claude agent starts with
  `--session-id <uuid>` that glassmux chooses. Every hook payload carries
  `session_id`, so `/clear` or a new session updates it (`setSessionID`).
  The ID is saved in the session. Resume runs `claude --resume <id>`, or
  `--continue` for agents from before IDs were tracked (latest conversation
  in their own worktree). Codex and Gemini CLI can't be given an id up
  front, so theirs comes from their first hook event; Resume runs
  `codex resume <id>` / `gemini --resume <id>`, or before any hook
  `codex resume --last` / `gemini --resume latest`, which both look only at
  the current folder, the agent's own worktree (`AgentKind.commandLine`).
  Restore resumes them automatically too. Other agents just restart.
- **Inherited environment:** launched from inside a Claude Code session
  (e.g. `make run` typed in Claude Code), glassmux would pass that session's
  markers (`CLAUDECODE`, `CLAUDE_CODE_CHILD_SESSION`, its session ID and
  messaging token…) to every terminal. Claude Code then treats agents as
  child sessions and **doesn't save their transcripts**, so they can't be
  resumed. `main.swift` unsets them at startup
  (`InheritedEnvironment.namesToRemove`); user configuration such as
  `ANTHROPIC_*` is kept.
- **Packaging:** `make app` builds Release into `build/release/Glassmux.app`
  (ad-hoc signed, hook helper in `Contents/MacOS`, icon from
  `App/Assets.xcassets`). `make dmg` wraps it with an Applications link using
  `hdiutil` (UDZO). The placeholder icon is drawn by
  `Scripts/make-icon.swift` (`make icon`). `make signed-dmg` re-signs a
  copy with the Developer ID and hardened runtime (CLI first, then the app),
  and notarizes and staples both the app and the DMG. `make release` publishes
  that DMG.

## Traces

The trace inspector (⌥⌘I) and the sidebar's cost come from the transcripts
Claude Code and Codex already write (Codex: see the end of this section). There's no proxy, no telemetry endpoint and no
API key, and nothing leaves the machine.

- **Where.** `~/.claude/projects/<dir>/<session-id>.jsonl` (or under
  `CLAUDE_CONFIG_DIR`), where `<dir>` is the session's working directory
  with every non-alphanumeric character replaced by `-`. Subagents write to
  `<session-id>/subagents/*.jsonl`. Hook payloads carry `transcript_path`,
  and when one arrives its folder is used instead of the derived name.
- **Which files are an agent's.** An agent with its own worktree owns every
  session in that worktree's folder, so its history survives `/clear` and
  restarts. An agent sharing a directory owns only its current session id.
- **Format, as observed in Claude Code 2.1.** One JSON object per line.
  `user` lines are prompts (string or text/image blocks) or `tool_result`
  blocks (`tool_use_id`, `is_error`). `isMeta` lines and `<command-…>`
  wrappers are bookkeeping, except a slash command becomes the prompt
  `/name args`. Each content block of an `assistant` response is its own line,
  and every one repeats `message.id` and `message.usage`, so usage is counted
  once per id. `cost-state` lines hold Claude Code's own running total per
  process (`startTime`, `totalCostUSD`). All other line types are ignored.
- **Cost.** Each response is priced by model (longest matching id prefix,
  `[1m]`-style suffixes stripped), with 5-minute and 1-hour cache writes
  priced separately, ×2 for `speed: "fast"`, and Haiku 5.5's long-prompt
  rate. Per session the total is the larger of that estimate and Claude
  Code's recorded total, because Claude Code makes a few requests it doesn't
  write to the transcript (title generation, retries). Checked against real
  sessions: estimates match `totalCostUSD` exactly when nothing is missing.
  Prices are Anthropic's list prices (table dated in
  `Pricing.builtInAsOf`); subscription plans aren't billed per token.
- **Reading.** `TraceStore` keeps one `TraceReader` per agent and reads on
  a utility queue. Each file is read from the last offset, and only complete
  lines are consumed (Claude Code may be mid-write). A refresh runs on every
  hook event for the agent, every 15 seconds, at launch and when the
  inspector opens; concurrent requests coalesce. A 44 MB session with
  subagents takes about 0.4 s to read the first time.
- **Codex, as observed in Codex 0.174.** One file per session,
  `<CODEX_HOME or ~/.codex>/sessions/YYYY/MM/DD/rollout-<time>-<id>.jsonl`,
  each line `{type, timestamp, payload}`. A turn runs from `event_msg`
  `task_started` to `task_complete` or `turn_aborted` (`turn_id`). Finished
  items arrive as `event_msg` `item_completed`: `UserMessage` is the prompt
  (AGENTS.md and other context are user-role `response_item`s, ignored),
  `AgentMessage` the reply, `Reasoning` is skipped, and everything else
  (`CommandExecution`, `Extension` web searches, file changes, MCP calls)
  is a tool call with `started_at_ms`/`completed_at_ms`, failed on
  `exit_code` ≠ 0 or `status` failed. Usage is one `token_usage_record` per
  response (`response_id`, `model`); `input_tokens` includes
  `cached_input_tokens`, so the uncached part is the difference.
  `token_count` events repeat running totals and are ignored. Checked
  against real sessions: the records add up to Codex's own total.
- **Which Codex files are an agent's.** Codex files sessions by date, not
  folder, so an agent owns the files its hooks named (`transcript_path`)
  and the file of its tracked session id, found once by name. After a
  restart, sessions before the resumed one aren't counted.
- **Codex cost.** The built-in table only has Anthropic prices, and
  glassmux doesn't guess OpenAI's: Codex tokens count but cost shows as
  unknown (tokens in the sidebar, "—" in the inspector) until the model is
  added to `pricing.json`. Gemini CLI still has no reader.

## Browser panes (M7)

- **Model:** `Workspace.browsers[pane]` (a `BrowserPane` holding the URL);
  every other pane is a terminal. Split, focus, zoom, swap and close are
  shared code, so both kinds behave the same. `WorkspaceList.openBrowser`
  can open a pane beside any pane without moving focus or selection, so
  agents never take focus away from the user.
- **View:** `App/Browser/WebPane.swift`. A `WebPaneView` (header with back,
  forward, reload, URL field and close, above a `WKWebView`) is added to the
  `PaneContainerView` like a terminal and only ever gets new frames.
  `WorkspaceController.browsers` sits beside `panes`.
- **Isolation:** each pane gets its own `WKWebsiteDataStore.nonPersistent()`.
  Cookies and storage die with the pane and are never shared with Safari or
  with other panes.
- **Addresses:** `BrowserAddress.normalize` turns typed text into a URL:
  local hosts get http, other hosts get https, and other schemes are
  refused. Navigation allows http(s), file, about, data and blob. Other
  schemes open in their own app, and only when a link was clicked.
  `target=_blank` loads in the same pane.
- **ATS:** `NSAllowsArbitraryLoadsInWebContent` and `NSAllowsLocalNetworking`
  (in `project.yml`), because dev servers are plain http.
- **Session:** `WorkspaceSnapshot.browsers` (optional, so older files still
  load) stores each pane's URL. KVO on `WKWebView.url` keeps the model
  current after every navigation.
- **Focus:** `GlassmuxWebView.becomeFirstResponder` and the URL field's
  begin-editing tell the controller, which updates the model. `focus()`
  never pulls the user out of the URL field.

### Browser commands (`glassmux browser …`)

- **Protocol:** `{"v":1,"cmd":"browser","browser":{"action":"click","ref":"e3",…}}`
  (`BrowserRequest`, a flat struct with optional fields). The answer is
  `Response.browser` (`BrowserResult`). Failures set `Response.code`
  (`stale_ref`, `timeout`, `no_browser`, `script_failed`, `not_supported`).
  The CLI parses arguments with `BrowserCommandLine` in the core, where it's
  tested.
- **Threading:** browser requests are async (page loads, JavaScript). The
  socket thread starts a main-actor task and waits on a semaphore
  (`ResponseSlot`). Other commands still use `DispatchQueue.main.sync`. The
  CLI's timeout is the command's own timeout plus 20 s.
- **Targeting:** `--pane`, else the only browser in the caller's workspace
  (`GLASSMUX_AGENT`, else `GLASSMUX_WORKSPACE`). Never chosen from focus.
  `open` goes beside the calling agent's pane and takes focus only when
  there's no caller or with `--focus true`.
- **Page scripts** (`App/Browser/PageScripts.swift`, written from scratch):
  `agent` is a user script in the `.defaultClient` content world, so pages
  can't see or tamper with it. It builds the snapshot (an ARIA-ish role tree
  with `eN` refs on interactive elements, including a pointer-cursor
  heuristic for framework click handlers) and does click, fill, type, press
  and scroll as DOM events. Refs live in that world's `window`, so a
  navigation drops them and a stale ref fails with `STALE:` → `stale_ref`.
  `console` runs in the page world and posts logs and uncaught errors to a
  `WKScriptMessageHandler` (500 kept per pane). `eval` runs in the page world
  through `callAsyncJavaScript` with `(0, eval)(code)`.
- **Loads:** `WebPane.settledLoads` counts finished or failed navigations.
  Navigation commands wait for it to move (15 s), and acting commands with
  `--snapshot-after` wait 150 ms, plus the load if one started.
- **Skill:** `BrowserSkill` writes `.claude/skills/glassmux-browser/SKILL.md`
  (with the CLI's absolute path) into each Claude Code agent's directory
  next to the hooks, git-excluded the same way. Codex agents get the same
  file at `.agents/skills/glassmux-browser/SKILL.md`, where Codex looks for
  a project's skills.
- **Sandboxed agents:** Codex runs commands in a sandbox that, by default,
  blocks connecting to the socket (`connect` fails with EPERM). The CLI
  reports that as "permission denied … sandbox", not "isn't running", and
  the skill tells the agent to ask to run the command outside its sandbox.
  Hooks are unaffected: Codex runs them outside the sandbox.
- **Known limits:** no Chrome DevTools Protocol in WKWebView, so no Playwright
  or Puppeteer, network mocking, tracing, raw input, uploads or downloads
  (`not_supported`). Clicks and keys are synthetic DOM events (`isTrusted`
  is false). Snapshots skip iframes. A screenshot of a browser in a hidden
  workspace may be blank.

## Voice (push-to-talk)

Plan: [VOICE_PLAN.md](VOICE_PLAN.md). `App/Voice/VoiceController` holds a
local `NSEvent` key monitor. It sees keys before the terminal view, so
⌥Space (also in `reservedKeys`) never reaches the shell. On key-down
(main window or the panel only, not sheets) it opens `VoicePanel`, a
borderless child window centered near the bottom of the main window, and
starts the `SpeechEngine`. The target is `focusedVoiceTarget`: the focused
terminal by pane id, agent or plain shell. Key-up (even if ⌥ was let go
first, or the app lost focus) stops the engine. With auto-send (the
`voiceAutoSend` default, on unless turned off), a clean transcript is sent
at once and the panel closes. Otherwise, or when sending fails, the
transcript lands in the panel's text field, which takes the keyboard.
Sending builds the request with `VoiceDraft.sendRequest()` (never `force`)
and calls the same `handle(.send)` as the socket, so a blocked agent is
refused and the panel shows why. Closing the panel makes the main window
key again, so focus returns to the pane it was in. The toolbar mic calls
`toggleListening` (click to start, click to stop), which runs the same
session but ignores Space key-ups, and shows a red `mic.fill` while
listening. The item is an `NSButton` view: the toolbar doesn't redraw a
plain item when its `image` changes. The red is a non-template palette
image, because a `contentTintColor` turns grey when the window is inactive.

The engine is `AppleSpeechEngine` (`-voiceEngine stub -voiceStubText …`
swaps in `StubSpeechEngine` for testing without a microphone). It asks for
microphone and speech permission on first use, then streams `AVAudioEngine`
input into an `SFSpeechAudioBufferRecognitionRequest` with
`requiresOnDeviceRecognition` (no server fallback: if the language has no
on-device model, the panel says so), `addsPunctuation`, and the agent
names, plus spaced forms, as `contextualStrings`. The audio tap and the
recognizer's callback run off the main thread, so their closures are made
in `nonisolated` helpers: built inside a `@MainActor` method they would
inherit its isolation, and Swift 6 traps when they run elsewhere. On the
final result, `VoiceAddress.bestTranscript` keeps the punctuated text,
unless only the segment timings (a pause after the name) address an
agent. `VoiceDraft.apply(_:agents:)` then routes it. The hardened-runtime
build needs `com.apple.security.device.audio-input`
(`App/Glassmux.entitlements`, which `make signed-dmg` re-signs with), or the
microphone delivers silence.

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
| Scrollback search | `TerminalSurfaceSearchDelegate`: `terminalDidStartSearch(needle:)`, `terminalDidEndSearch()`, `terminalDidUpdateSearchTotal(_:)`, `terminalDidUpdateSearchSelected(_:)` (0-based) |
| Also | scrollbar, font size, mouse shape, color change, hover link |

### Input from code

On `AppTerminalView` (and `TerminalSurface`):
- `paste(text:)`: the **text path**. Bracketed paste applies, so `\r` inside
  is a pasted character, not Enter.
- `sendKey(_ key: TerminalKey, modifiers:)` / `sendKey(_ press: TerminalKeyPress)`:
  real key presses, encoded for the program's key mode. Use
  `sendKey(.enter)` to submit.
- `performBindingAction(_:)`: any Ghostty action string (`"search:foo"`,
  `"increase_font_size:1"` …).
- Search is driven by binding actions (names in `TerminalSearch`):
  `start_search`, `search:<needle>` (an empty needle stops it),
  `navigate_search:next` / `:previous`, `search_selection`, `end_search`.
  libghostty searches on its own thread, case-insensitively, and reports
  through the search delegate. `start_search` reaches the delegate but
  `performBindingAction` returns false for it, so results aren't checked.
  The find bar (`FindBar`, SwiftUI) sits in `PaneContainerView` over the
  pane, not inside the terminal view, whose layer is its own Metal layer.
  It opens on `terminalDidStartSearch`, so a user's own Ghostty search
  keybind opens it too. ⌘F, ⌘G, ⇧⌘G and ⌘E are reserved for the menu.
- `acquireProgrammaticFocus()`, `setSurfaceVisible(_:)` (stop rendering
  hidden tabs while keeping state), `snapshotImage()`.

So `glassmux send <agent> <text>` = `paste(text:)` then `sendKey(.enter)`.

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
  which are M2's shortcuts. `GhosttyUserConfig.reservedKeys(_:)` appends
  `keybind = <key>=unbind` after the user's config for every key in the
  live `Keybindings` table, so those keys fall through to our menu items,
  which take their key equivalents from the same table. Digits and
  punctuation need two lines, by position (`super+digit_1`) and by
  character (`super+1`): Ghostty treats them as separate bindings. Default
  keys the
  user freed (a rebound or `unbind` line in glassmux's `config`) are
  unbound *before* the user's Ghostty config: Ghostty's built-in binding
  (often an action the package drops) goes, and the user's own binding, if
  any, still wins. **A new shortcut goes in `Keybindings`' defaults**;
  only Push to Talk (⌥Space, held) is reserved by hand.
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


## libghostty on Linux

`libghostty-spm` is macOS-only, so on Linux we build libghostty from
Ghostty's source and embed it in GTK 4 ourselves. Everything here was read
from Ghostty at the same commit the macOS package wraps (`56de3f0f6786`)
and checked in the app (`Linux/GlassmuxLinux`, M2).

### Building it

`Scripts/build-libghostty.sh` (run by `make bootstrap` on Linux):

- Downloads Zig **0.17.1** (sha256-checked) and a shallow Ghostty checkout
  into `vendor/`, resets it, applies `patches/ghostty/*.patch` in order,
  and runs `zig build -Dapp-runtime=none -Doptimize=Debug -j2`.
- Installs `vendor/libghostty-linux/lib/libghostty.so` (Ghostty's
  `ghostty-internal.so`, whose SONAME is already `libghostty.so`),
  `include/ghostty.h`, and Ghostty's resources: `share/ghostty/` (themes,
  shell integration) and `share/terminfo/`. A stamp of commit, mode and patch hash skips
  rebuilds; editing a patch rebuilds.
- **Memory:** a `ReleaseFast` build runs one LLVM step of over 10 GB and
  can get a desktop OOM-killed. Debug with 2 jobs peaks around 3 GB in
  about 70 s. Release builds for packaging are a Linux M8 question. While
  developing, cap heavy builds:
  `systemd-run --user --scope -p MemoryMax=7G -p MemorySwapMax=0 <cmd>`.
- System packages: `libgtk-4-dev`, `libegl-dev`, `libsqlite3-dev`,
  `pkg-config`, `curl`.

### The patch (`patches/ghostty/0001-embed-on-linux.patch`)

Ghostty's embedded apprt only knows macOS and iOS. On Linux its OpenGL
renderer already draws headless on its own EGL context and exports each
frame (`renderer.takeFrame()`), but only Ghostty's own GTK app consumes
them, and there's no C API. The patch (about 180 lines) adds:

- `GHOSTTY_PLATFORM_LINUX` and `ghostty_platform_linux_s { void *egl_display; }`.
  The union member is **`egl`**, not `linux`: `linux` is a predefined
  macro in GNU C. Pass GDK's EGL display so frames are allocated on the
  GPU GTK composites with; `NULL` means a surfaceless Mesa display.
- `bool ghostty_surface_take_frame(surface, ghostty_frame_s *out)` and
  `void ghostty_frame_free(ghostty_frame_s *)`. A frame is either
  `GHOSTTY_FRAME_DMABUF` (fourcc, modifier, up to 4 planes of
  fd/offset/stride) or `GHOSTTY_FRAME_MEMORY` (premultiplied RGBA8,
  stride `width * 4`). Only the latest frame is kept; take frames until it
  returns false. Every frame taken must be freed (that closes its fds).
- `ghostty_surface_report_presentation_health(surface, health)`. Report
  `GHOSTTY_RENDERER_HEALTH_UNHEALTHY` when a DMA-BUF import fails, and the
  renderer switches to memory frames.
- `src/build/SharedDeps.zig`: Ghostty links glad and EGL only into its
  executable; the patch also links them into the library.
- `build.zig`: install Ghostty's resources with the Linux library, as the
  macOS xcframework build does. `-Dapp-runtime=none` skipped them.

No redraw callback was needed: a new frame is announced with
`GHOSTTY_ACTION_RENDER` through the normal action callback.

`make test-libghostty` (`Scripts/libghostty-smoke.c`) checks the patch
headlessly: a surface renders, frames arrive, and reporting unhealthy
brings CPU frames. It needs no display; without a GPU it gets Mesa's
software renderer, as in CI's `linux-app` job.

Keep the patch minimal and rebase it with every Ghostty bump (and bump the
macOS package in the same change).

### Embedding API

- **Startup:** set `GHOSTTY_RESOURCES_DIR` (below), `ghostty_init(argc, argv)`,
  `ghostty_config_new()`, `ghostty_config_load_default_files()`,
  `ghostty_config_finalize()`, then `ghostty_app_new(&runtime, config)`.
- **Runtime callbacks** (`ghostty_runtime_config_s`): `wakeup_cb` can come
  from any thread, so it only schedules `ghostty_app_tick(app)` on the GTK
  main loop (`g_idle_add`). `action_cb` runs during the tick, on the main
  thread; a surface's actions find their `TerminalPane` through
  `ghostty_surface_userdata`. Return false for actions we don't handle, so
  libghostty can fall back (it prints "Process exited" in the terminal
  for `SHOW_CHILD_EXITED`, for one). `close_surface_cb` fires when the
  shell exits or a close binding runs.
- **Surface:** `ghostty_surface_config_new()`, set
  `platform_tag = GHOSTTY_PLATFORM_LINUX`, `platform.egl.egl_display`,
  `userdata`, `scale_factor` and `working_directory`; then
  `ghostty_surface_new(app, &config)`. With no `command`, libghostty runs
  the user's `$SHELL` as `sh -c $SHELL`, not a login shell, exactly like
  Ghostty on Linux. The child gets `TERM=xterm-ghostty`, `TERMINFO`
  pointing at our `share/terminfo`, and shell integration.
- **Size:** `ghostty_surface_set_content_scale(s, scale, scale)` then
  `ghostty_surface_set_size(s, width_px, height_px)`, in **device pixels**
  (widget size × `gdk_surface_get_scale`, which can be fractional;
  `gtk_widget_get_scale_factor` rounds up). Moving a window to a monitor
  with another scale changes no allocation, so the view also watches its
  `GdkSurface`'s `scale`.
- **Mouse:** `ghostty_surface_mouse_pos` takes **points** (widget
  coordinates), unlike `set_size`; `(-1, -1)` on leave. Scrolling follows
  Ghostty's GTK app: both axes inverted and multiplied by the scale, and
  touchpad scrolls (`GDK_SCROLL_UNIT_SURFACE`) ×10 and marked precise
  (scroll mods bit 0).
- **Focus:** `ghostty_surface_set_focus` from a `GtkEventControllerFocus`;
  `ghostty_app_set_focus` from the window's `is-active`.

### The Linux app (`Linux/GlassmuxLinux`, M2)

One `GtkApplication` (`dev.glassmux.app`, single instance: a second launch
brings the window forward) with one window and one `TerminalPane`.

- **Resources.** `GhosttyRuntime` sets `GHOSTTY_RESOURCES_DIR` to the
  `share/ghostty` next to the libghostty it loaded (`dladdr`, then
  `GhosttyResources.directory(forLibraryAt:)` in GlassmuxCore). It
  overrides any inherited value on purpose: launched from a Ghostty
  window, the app would otherwise use that Ghostty's resources, of another
  version. Logged as `glassmux: ghostty resources: …`.
- **Config.** The full libghostty loads the user's Ghostty files itself
  (`$XDG_CONFIG_HOME/ghostty/config.ghostty` and legacy `config`),
  resolves `theme =` from the resources' 900-odd themes, and skips bad
  lines with a diagnostic, exactly as Ghostty does. So the Linux app
  doesn't use `GhosttyUserConfig` (that exists for the macOS package's
  limits). Diagnostics are logged and shown once in a dialog. Linux has no
  reserved-keys list: the window takes its shortcuts before the terminal
  sees the key (M3, below).
- **Keys and input methods.** Every key event goes through a
  `GtkIMMulticontext` first. `InputMethodState` (GlassmuxCore, tested)
  decides what reaches libghostty: text committed during a plain press
  travels with that key; a commit from finishing a composition or an
  on-screen keyboard is sent alone; a press the input method consumed
  (dead key, composition) is swallowed. Preedit text goes to
  `ghostty_surface_preedit`, and `ghostty_surface_ime_point` (points)
  places the candidate window. Key events carry the XKB keycode, mods with
  sides (GTK omits the modifier whose own key is pressed),
  `consumed_mods`, and `unshifted_codepoint` from the layout's level 0
  (`gdk_display_map_keycode`). Same logic as Ghostty's GTK surface.
- **Clipboard.** `supports_selection_clipboard = true`: Ghostty's
  `SELECTION` and `PRIMARY` map to GDK's primary clipboard, `STANDARD` to
  the regular one. Reads are async (`gdk_clipboard_read_text_async`) and
  complete with `ghostty_surface_complete_clipboard_request`; `state` is
  libghostty's until completed or denied. Text only for now: requests for
  other MIME types complete empty. `confirm_read_clipboard_cb` (unsafe
  paste, OSC 52 read) and writes with `confirm` ask with a `GtkAlertDialog`.
- **Light/dark.** A mode, as on macOS: System (the default on Linux),
  Light or Dark, from the ☰ menu's radio items (a stateful `appearance`
  action) or the header bar's toggle, saved in `settings.json`
  (`AppSettings`). In System mode, `Appearance` reads GTK's
  `gtk-interface-color-scheme` (GTK 4.20+, the desktop's setting) or
  `gtk-application-prefer-dark-theme` (older GTK, where a pick of Light or
  Dark overwrites the desktop's value until System is chosen again). The
  scheme goes to `ghostty_app_set_color_scheme` and each surface, and
  follows changes. That picks the half of a
  `theme = light:A,dark:B`. It also sets
  `gtk-application-prefer-dark-theme` to match: plain GTK (4.22) reports
  the desktop's scheme but keeps its own widgets light until the app asks
  (libadwaita would do this for us; we don't use it). That also overrides
  a stale `gtk-application-prefer-dark-theme=0` in `settings.ini`.
- **Other actions:** title, OSC 7 working directory (`glassmux: pwd: …`),
  mouse shape and visibility, bell (`gtk_widget_error_bell`), open URL
  (`GtkUriLauncher`), fullscreen, maximize, quit. New windows are
  ignored; tabs and splits are in M3, below.
- **Closing.** `close_surface_cb` runs inside libghostty's handling of
  that surface, so the pane closes the window from an idle callback, not
  in place. The window asks first if `ghostty_surface_needs_confirm_quit`.
  **swift-cross-ui gotcha:** its `Window` connects a `close-request`
  handler that returns `void`, so the signal's `gboolean` result is
  garbage and usually reads as "handled". Our handler always handles it
  and destroys the window itself. The window is destroyed before the pane
  is freed, because destruction sends the pane focus-leave.
- C callbacks and GTK signal handlers run on the main thread; they enter
  the main actor with `MainActor.assumeIsolated`, and raw pointers cross
  in as `nonisolated(unsafe)` locals.

### Workspaces, splits and sidebar (Linux, M3)

As on macOS, `WorkspaceList` and `SplitNode` (GlassmuxCore) are the truth,
and `WorkspaceController.render()` mirrors them into widgets. A
`GtkStack` holds one pane container per workspace.

- **Pane container.** `GlassmuxPaneContainer` (C, CSS name
  `glassmux-panes`) measures 0, so it never sizes the window, and its
  `size_allocate` calls back into Swift (`PaneContainer.layout`), which
  places every child from the split tree with `gtk_widget_size_allocate`.
  Terminals are added once and only moved, hidden (zoom) or shown: **never
  re-parented**. Each pane has a header (icon, title, working directory;
  click to focus) and a dim overlay (`can_target` off) on top; dividers
  are raised above everything, with a 7 px grab area around the 1 px line
  (the container's background showing through the gap). Drag sets the
  ratio; double-click resets it to ½.
- **Dim.** Unfocused panes are veiled like Ghostty's: color
  `unfocused-split-fill` (else `background`), alpha
  1 − `unfocused-split-opacity`, read with `ghostty_config_get` at start
  and on an app-targeted `CONFIG_CHANGE`, written into the app's CSS
  (`Styles`).
- **Occlusion.** Panes in hidden workspaces, or behind a zoom, get
  `ghostty_surface_set_occlusion(false)` so they stop rendering.
- **Shortcuts.** `Keybindings` (GlassmuxCore, tested) is the table: the
  Linux defaults plus the `keybind` lines in `~/.config/glassmux/config`,
  read at launch (`Shortcuts` in the app). Defaults the user freed are
  unbound in a small Ghostty config file loaded *before* the user's
  Ghostty files (`ghostty_config_load_file`), so the key reaches the
  terminal and the user's own Ghostty binding still wins. A
  window-level `GtkEventControllerKey` in **capture phase** sees each key
  before the terminal (and works from the sidebar). A press reads as the
  level-0 character of its keycode (`gdk_display_map_keycode`), plus a
  level-1 digit (AZERTY) and the Latin character from any other layout
  group, so shortcuts work on non-Latin layouts. Rule: a glassmux shortcut
  only takes a key Ghostty's Linux defaults leave free, or one where
  Ghostty does the same thing (tested against Ghostty's list). Ghostty's
  own `goto_tab` previous/next arrives as `GHOSTTY_ACTION_GOTO_TAB`
  (−1, −2) and switches workspaces; numbered tabs are declined so Alt+digit
  reaches the shell. Ghostty's split and close actions don't arrive: the
  same keys are glassmux's and are taken first.
- **Sidebar.** A `GtkListBox` (`navigation-sidebar`) of workspace rows and
  agent child rows, rebuilt only when the list of items changes. The robot
  icon is an embedded SVG recolored per status and loaded with
  `gdk_texture_new_from_bytes`: GTK's symbolic recoloring fills shapes,
  which ruins an outline icon. Right-click: rename (errors from
  `WorkspaceList` shown inline) and close.
- **Closing.** Pane, workspace and window close ask first when
  `ghostty_surface_needs_confirm_quit` says something is running. Focus
  after a close follows `WorkspaceList`. `TerminalPane.close()` removes its
  event controllers and disconnects its input method's signals before the
  surface is freed: otherwise GTK's focus-out reaches a freed input-method
  context. The widget leaves the container before the surface is freed,
  because leaving sends focus-leave.

### Agents, status and notifications (Linux, M4)

The same GlassmuxCore code as macOS (`AgentWorkspace`, `Hooks`,
`SocketServer`, `SessionSnapshot`, `EventStore`); the app side mirrors
`App/Agents/` in `Linux/GlassmuxLinux/Agents/`.

- **Main thread.** On Linux the GTK main loop owns the main thread and
  never drains Dispatch's main queue, so `DispatchQueue.main` and
  `MainActor.run` don't run there. Socket requests come back with
  `onMainLoopAndWait` (a `g_idle_add` plus a semaphore); git work runs on
  a global queue and returns with `onMainLoop`.
- **The CLI** is built next to the app (`make build` builds both), and the
  app finds it beside its own executable. Panes get `GLASSMUX`,
  `GLASSMUX_WORKSPACE`, `GLASSMUX_SOCKET`, `GLASSMUX_AGENT` (agents) and
  the CLI's directory first on `PATH`.
- **Launching.** An agent runs as the surface's `command`
  (`ghostty_surface_config_s.command`, `env_vars`): its command line in
  the user's login shell (`LoginShell`), ending in a shell when it exits.
  libghostty copies the environment but keeps the command pointer, so the
  pane owns that string for its life. The dialog's state and rules are
  `NewAgentForm` (GlassmuxCore, tested).
- **`glassmux send`** uses `ghostty_surface_text`, which is a bracketed
  paste without paste protection, then a press and release of Return
  (XKB keycode 36).
- **Notifications** go to `org.freedesktop.Notifications` over GDBus
  (`Notify`, `CloseNotification`, and the `ActionInvoked`,
  `ActivationToken` and `NotificationClosed` signals). Not
  `GNotification`: on GNOME it goes through `org.gtk.Notifications`,
  which drops notifications from apps without an installed .desktop file.
  A click's activation token goes to `gtk_window_set_startup_id` before
  the window is presented, so Wayland lets it come forward. Text and
  when to notify: `AgentNotification` (GlassmuxCore).
- **Status in the UI.** Agent pane headers (robot tinted by status, name,
  "status · age", detail, branch, ⋯ menu) and a pulsing orange ring
  (CSS animation, `can_target` off) around a waiting agent's pane.
- **Session.** Saved on the 15 s timer and when the window closes, to
  `session.json` in the state directory; restored at launch. Known agents
  resume their conversation; others wait for Restart Agent.
- **Safe close (M5).** Closing an agent's pane or workspace asks how,
  with macOS's wording (`CloseAgentText`): Keep Worktree, Discard
  Changes (only with uncommitted changes, and marked destructive) or
  Close, and an unticked "also delete branch". `CloseAgentDialog` is a
  window of our own because GtkAlertDialog has no checkbox. Agents are
  asked about one by one; Cancel leaves the rest open. An agent whose
  shell exits, and every agent when the app quits (they come back with
  the session), keep their worktree.
- **CI.** The `linux-app` job builds libghostty (cached on the build
  script and patches), runs `make check`, then `make smoke`
  (`Scripts/smoke-linux.sh`): the app under Xvfb with Mesa's llvmpipe and
  `dbus-run-session`, an isolated `GLASSMUX_HOME` and Ghostty config, a
  shell that must run what `glassmux send` types, frames presented, and
  no GTK criticals.

### Presenting frames (`Linux/GlassmuxGtkShims`)

A small C target, because a `GtkWidget` subclass is GObject macros and the
DMA-BUF builder needs C destroy callbacks. `GlassmuxTerminalView`:

- Wraps DMA-BUF frames in a `GdkDmabufTextureBuilder` texture (zero copy;
  the frame is freed in the texture's destroy notify) and memory frames in
  a `GdkMemoryTexture` (`GDK_MEMORY_R8G8B8A8_PREMULTIPLIED`).
- Draws the texture **flipped**: OpenGL frames are bottom-up. It sizes it
  from the texture's pixels ÷ scale, not from the widget, so a resize in
  flight doesn't stretch the old frame.
- Logs `glassmux: presenting DMA-BUF frames` (or `CPU frames`) when the
  path changes: the first thing to check when a terminal is slow or blank.
- `glassmux_gdk_egl_display()` returns the Wayland or X11 GDK display's
  EGL display. The X11 accessor is deprecated without replacement (X11 is
  best effort).

Its header uses `void *` for GTK and Ghostty types on purpose: Swift sees
GTK through swift-cross-ui's `CGtk` and Ghostty through `CLibghostty`, and
a second declaration of either would give Swift two incompatible types.

### GTK binding

**swift-cross-ui's `Gtk` product**, pinned to exactly `0.11.0` (MIT): a
generated GTK 4 binding (`Application`, `ApplicationWindow`, widgets and
signals) plus its raw `CGtk` C module. We use only `Gtk`, not the
SwiftCrossUI framework. Chosen over rhx/SwiftGtk (GTK 4 lives on a side
branch and its own dependencies follow `main`, so it can't be pinned) and
Adwaita for Swift (archived). Gaps are filled by calling the C API
directly: controller types are opaque (`OpaquePointer`), and signals are
connected with `g_signal_connect_data` and `@convention(c)` closures.

### SwiftPM on Linux

- The Linux targets are in `Package.swift` only with
  **`GLASSMUX_LINUX_APP=1`**, so the core-only build (CI's linux job, a
  fresh clone) needs neither GTK nor Zig. It's an environment variable and
  not a check for the built library because SwiftPM caches the manifest's
  result keyed on its environment, not on other files.
- `Package.resolved` is gitignored: a core-only build deletes it.
- SwiftPM prints three warnings that aren't from our code: `prohibited
  flag(s): -pthread` (GTK's pkg-config flags, for our `CGtk4` and
  swift-cross-ui's `CGtk`) and a hint to install `gtk+-3.0` (for
  swift-cross-ui's unused `Gtk3` target). The compiler itself is clean.
  `make check` on Linux allows exactly those lines
  (`KNOWN_SWIFTPM_WARNINGS` in the Makefile) and fails on any other
  warning.

Run it:

```bash
make bootstrap   # once: system packages, then libghostty
make run         # GLASSMUX_LINUX_APP=1 swift build --product GlassmuxLinux, then launch
make check       # tests, lint, test-libghostty, zero-warning build
```

### Known gaps

- Clipboard MIME types other than text (images, Kitty's clipboard
  protocol beyond text).
- Shortcuts aren't configurable yet (M6). No browser panes, traces or
  cost yet; `glassmux browser` says so.
- The resources ship Ghostty's shell-integration scripts, which are GPL.
  The macOS app ships the same scripts through libghostty-spm, unmodified
  and as separate files, and so does the Linux app; we don't copy their
  code into ours.
