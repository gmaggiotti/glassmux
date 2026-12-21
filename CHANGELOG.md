# Changelog

Preview builds are on [GitHub Releases](https://github.com/gmaggiotti/glassmux/releases).

## 0.6.1 (2026-12-21)

- ⌘1–⌘9 (go to a workspace), ⇧⌘[ and ⇧⌘] (previous and next workspace) and
  ⌃⌘= (equalize panes) work while a terminal is focused. The terminal was
  taking those keys and doing nothing with them.
- Switching workspaces several times very quickly no longer leaves glassmux
  jumping between them on its own.

## 0.6.0 (2026-12-20)

- Change glassmux's keyboard shortcuts. Add lines like
  `keybind = super+shift+x=split-right` to `~/.glassmux/config` and restart.
  An action can have several keys, `unbind` frees a key for the terminal, and
  a line glassmux can't use is reported when it starts. The README lists every
  action under Changing shortcuts. The default shortcuts haven't changed.
- The Linux app, built from source, now has workspaces, splits, a sidebar,
  agents with live status and notifications, session restore, light and dark,
  and safe close. There's no Linux package yet: this release's download is
  for the Mac.

## 0.5.1 (2026-12-06)

- Find in the terminal. ⌘F opens a find bar over the focused pane:
  matches highlight as you type, with a "3 of 12" count. Enter and ⇧Enter
  (or ⌘G / ⇧⌘G) step through them, ⌘E searches for the selected text, and
  Esc closes it. It searches the whole scrollback.

## 0.5.0 (2026-12-06)

- Run Codex and Gemini CLI agents, not just Claude Code. The New Agent sheet
  (⇧⌘A) offers Claude Code, Codex, Gemini and a custom command. Their hooks
  report live status like Claude Code's (working, needs you, finished), and
  restarts and restore resume each agent's own conversation. Codex asks you
  to trust glassmux's hooks once in `/hooks`.
- Traces for Codex agents: prompts, tool calls, replies and tokens in the
  trace inspector (⌥⌘I), from Codex's own transcripts. Codex models have no
  built-in price, so the sidebar shows tokens until you add the model to
  `~/.glassmux/pricing.json`.
- Codex agents get the `glassmux-browser` skill and can drive a browser pane.
  Codex's sandbox blocks the command from reaching glassmux by default, so
  Codex asks you to approve each browser command.
- Fixed: a command that can't reach glassmux because a sandbox blocks it now
  says "permission denied" instead of "glassmux isn't running".

## 0.4.0 (2026-12-05)

- Talk to your agents. Hold ⌥Space, speak, and let go: it's typed into the
  focused pane (agent or shell) and submitted. Start with an agent's name
  ("socket-api, run the tests and commit") to send it to that agent instead,
  wherever it is. Names match the way speech writes them ("socket api",
  "agent one" for `agent-1`). Recognition is on-device only; no audio leaves
  your Mac. An agent blocked on a permission prompt is never typed into: a
  panel says why. Turn off Edit → Voice → Send on Release to check and edit
  the text first (Enter sends, Esc cancels). The toolbar mic does the same
  (click, speak, click again) and turns red while listening; macOS dictation
  stays in the Edit menu.
- `glassmux send NAME TEXT` types text into an agent's terminal and presses
  Enter (`--no-enter` to only type it, `-` to read stdin, `--pane ID` for any
  terminal). It's a paste, so multi-line text stays intact, and focus never
  moves. It refuses while the agent is blocked on a permission prompt or has
  exited, unless `--force`. Also on the socket as `{"cmd":"send",…}`.
- Fixed: typing `glassmux` in a glassmux terminal launched a second copy of
  the app instead of the CLI. Panes now find the bundled CLI first on `PATH`,
  with no install step.

## 0.3.0 (2026-12-04)

- Agents and terminals are easier to tell apart: agents show a robot icon
  and shells a terminal icon, in the sidebar and in pane headers. Plain
  shell panes now get a header too (icon, title and directory). An agent's
  robot keeps its status color (blue working, orange blocked, green done).

## 0.2.1 (2026-12-02)

- Fixed: prompt garbling on resize in an agent's pane after the agent exits
  (shell integration now loads there).

## 0.2.0 (2026-11-29)

- A finished agent no longer turns orange after a minute: Claude Code's
  "waiting for your input" reminder (`idle_prompt`) is logged but doesn't
  count as blocked. Only permission prompts and questions do.
- The UI calls the `waiting` status *blocked*, which says what it means.
  The CLI and socket keep the name `waiting`.
- An agent that finishes a turn while you're elsewhere shows as *done*,
  with a green dot, until you look at it; then it's *idle*, in gray. ⇧⌘U
  visits blocked agents first, then done ones.
- In-app browser (⇧⌘B, or the globe in the toolbar): a browser pane next to
  your terminals, with back, forward, reload, an address bar (⌘L) and a close
  button. Each pane uses its own private, throwaway session (no Safari
  cookies or logins), and comes back with its page after a restart.
  Zoom the page with ⌘+, ⌘− and ⌘0, or pinch. The divider next to a
  browser pane shows its resize cursor and drags like any other.
- `glassmux browser …` lets agents drive it: `open`, `navigate`, `snapshot`
  (the page as a text tree with refs like `e3`), `click`, `fill`, `type`,
  `press`, `scroll`, `wait`, `get`, `screenshot`, `console` and `eval`.
  Commands act on the browser in the caller's own workspace and never take
  focus. Failures carry a code (`stale_ref`, `timeout`, `not_supported`, …).
- Claude Code agents get a `glassmux-browser` skill in their worktree (kept
  out of git) that teaches them the snapshot → act → snapshot loop.
- `glassmux ls [--json]` lists workspaces, panes and agents, and
  `glassmux focus NAME` brings one into view.
- Trace inspector (⌥⌘I): the focused agent's prompts, tool calls (duration,
  failures, subagents), tokens and estimated cost per turn, with totals per
  model. The sidebar shows each agent's running cost. Read from Claude
  Code's transcripts; prices can be overridden in `~/.glassmux/pricing.json`.
  File paths in tool calls are shown relative to the agent's folder, and
  long durations as hours and minutes (`2h 03m`).
- Fixed: a custom Claude command that picks its own conversation
  (`claude --continue`, `--resume <id>`) failed to start, because glassmux
  also passed `--session-id`.
- CI: every PR runs `make check` (tests, `swift-format` lint, and a build
  with zero warnings) on GitHub Actions.
- The close-agent dialog says whether the agent changed anything, counts the
  commits only on its branch, and confirms your own checkout isn't affected.

## 0.1.0 (2026-11-27): first preview

- Native macOS terminal on libghostty, with your Ghostty config and themes.
- Workspaces sidebar, split panes (drag, keyboard resize, equalize, zoom, swap).
- Agents (Claude Code, Codex or any command) side by side, each in its own
  git worktree and branch, with live status, pane headers and attention routing
  (pulsing ring, badges, notifications).
- Safe close: never discards uncommitted work or deletes a branch without asking.
- Session restore: workspaces, splits and agents come back after a restart,
  and Claude Code agents resume their conversation.

**Requirements:** macOS 14 or later, Apple Silicon.

**Unsigned preview.** This build isn't signed with a Developer ID or
notarized yet, so macOS blocks it the first time. To install:

1. Open the DMG and drag Glassmux to Applications.
2. Open Glassmux once; when macOS says it can't verify it, click **Done**.
3. **System Settings → Privacy & Security → Open Anyway**, then confirm.

Or: `xattr -dr com.apple.quarantine /Applications/Glassmux.app`. Prefer to
build it yourself? See [Build from source](https://github.com/gmaggiotti/glassmux#build-from-source).

**Verify the download** (the `.sha256` file is attached to the release):

```bash
shasum -a 256 -c Glassmux-0.1.0.dmg.sha256
```
