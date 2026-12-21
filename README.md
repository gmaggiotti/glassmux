# glassmux

**Run a team of coding agents from one native macOS terminal.** Claude Code,
Codex, Gemini CLI or any agent, side by side, each on its own git branch and worktree.
glassmux shows what every agent is doing, **traces every prompt, tool call
and token it spends, with a live cost estimate**, gives agents **a browser
they can drive** while you watch, lets you **talk to any agent by name**,
and taps you on the shoulder the moment one needs you.

- **Parallel agents, isolated by git.** One worktree and branch per agent
  (`glassmux/<name>`), several per window in split panes. Agents never touch
  each other's files or your checkout.
- **Traces and cost per agent.** See exactly what each agent did and what it
  cost: every prompt, tool call (with duration and failures), token count and
  estimated cost, live in an inspector panel (⌥⌘I) and in the sidebar. Read
  from Claude Code's own transcripts: no proxy, no API key, nothing leaves
  your Mac.
- **A browser agents can drive.** A browser pane (⇧⌘B) beside your
  terminals, where agents open their dev server, read the page, fill in forms
  and click through flows with `glassmux browser`, in a private session that
  never sees your logins and never takes your keyboard focus.
- **Talk to any agent by name.** Hold ⌥Space and say "socket-api, run the
  tests and commit": it goes to that agent, even while you're looking at
  another one. No name, and it goes to the focused pane. Speech recognition
  runs on your Mac; no audio leaves it.
- **Live status from agent hooks.** Claude Code, Codex and Gemini CLI
  report per-agent state (working, blocked, idle) with the current tool
  call, plus a pane ring, Dock badge and macOS notification on permission
  prompts.
- **Session restore.** Workspaces, split layouts and working directories
  persist across restarts, and Claude Code, Codex and Gemini agents reattach
  to their conversation.
- **Non-destructive by default.** Closing an agent never discards uncommitted
  changes or deletes its branch without an explicit choice.
- **Native and fast.** Swift/AppKit with GPU rendering via
  [libghostty](https://ghostty.org), configured by your existing Ghostty config.

Free and open source (MIT).

**[Download for Mac](https://github.com/gmaggiotti/glassmux/releases/latest/download/Glassmux.dmg)** (signed and notarized, macOS 14+, Apple Silicon)
or **[build from source](#build-from-source)** · [install notes](#install) ·
[website](https://gmaggiotti.github.io/glassmux/)

**Linux (developer preview):** a native GTK 4 port is under way. Today it
has workspaces, splits, agents with live status, and notifications, with
your Ghostty config. There's no package yet: [build it from source](#linux-developer-preview).
Roadmap: [docs/LINUX_APP_PLAN.md](docs/LINUX_APP_PLAN.md).

[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
![Platform](https://img.shields.io/badge/platform-macOS%2014%2B%20%7C%20Linux%20(preview)-lightgrey)
![Swift](https://img.shields.io/badge/Swift-6-orange)

<p align="center">
  <img src="docs/images/hero.png" alt="glassmux: three coding agents side by side, one waiting for approval with an orange ring, the sidebar listing each agent's status" width="100%">
</p>

<p align="center"><sub>Three agents in one workspace, each on its own branch: <code>socket-api</code> is waiting for approval (orange ring), <code>session-restore</code> is running tests, <code>docs</code> has finished.</sub></p>

---

## Features

### Agents

- **Agents side by side.** Start an agent (⇧⌘A) in a new workspace or in a
  split of the current one, so several agents work in view at once: `claude`,
  `codex`, `gemini` or any command line, with an optional prompt. Agents run in your
  login shell, so they see the same `PATH` as your terminal.
- **Pane headers.** Every agent pane shows its name, status, current action
  and branch, with quick actions: reveal the worktree in Finder, copy the
  branch name, close.
- **One git worktree per agent.** Each agent gets its own checkout at
  `~/.glassmux/worktrees/<repo>/<name>` on branch `glassmux/<name>`.
  Parallel agents never touch each other's files or your own checkout.
  Starting an agent with an existing name resumes its branch and worktree.
- **Live status.** Claude Code, Codex and Gemini CLI hooks report every step: *starting*,
  *working*, *blocked* (on a permission prompt or a question: the `waiting`
  status in the CLI and socket), *done* (finished a turn you haven't looked
  at yet), *idle* or *exited*. The sidebar shows the status, the last action
  (`Bash: npm test`, `Edit: src/auth.ts`) and how long ago it happened.
- **Attention routing.** When an agent is blocked, its pane gets a pulsing
  ring, the sidebar shows an orange dot, the Dock a badge, and macOS sends a
  notification. When it finishes a turn while you're elsewhere, it gets a
  green dot instead, quietly, until you look at it. Click the notification,
  or press ⇧⌘U, to jump straight to the next blocked agent, then to finished
  ones.
  The sidebar lists every agent under its workspace with its own status.
- **A browser agents can drive.** ⇧⌘B (or the globe in the toolbar) opens a
  browser pane next to your terminals. Close it with its × button or ⌘W. Agents open their dev server in it, read the page, fill in forms
  and click through flows with `glassmux browser`, while you watch and keep
  typing elsewhere. Each pane uses a private, throwaway session, so agents
  never see your Safari logins. Claude Code and Codex agents get a
  `glassmux-browser` skill that teaches them how. Codex's default sandbox
  blocks the command from reaching glassmux, so Codex asks you to approve
  each browser command outside its sandbox.
- **Safe by default.** Closing an agent never discards uncommitted work or
  deletes its branch unless you choose to. glassmux shows what would be lost
  ("3 files changed") and offers to keep the worktree.
- **Scriptable.** A `glassmux` CLI and a Unix-socket JSON protocol let
  agents and scripts report status and drive the app.
- **Picks up where you left off.** Quit and relaunch: workspaces, split
  layouts, working folders and agents come back. **Claude Code, Codex and
  Gemini agents resume their exact conversation** (`claude --resume`,
  `codex resume`, `gemini --resume`), waiting for you, with nothing re-run. Other agents reopen as shells in their worktrees with a
  one-click *Restart Agent*.
- **History.** Every agent event goes to a local SQLite log
  (`~/.glassmux/state.db`).
<table>
<tr>
<td width="50%"><img src="docs/images/new-agent.png" alt="The New Agent sheet: name, agent, open in a new workspace or a split, folder, git worktree, prompt"></td>
<td width="50%"><img src="docs/images/safe-close.png" alt="Closing an agent with uncommitted changes: Keep Worktree, Discard Changes or Cancel, with an explicit checkbox to delete the branch"></td>
</tr>
<tr>
<td><sub><b>New Agent (⇧⌘A).</b> Pick the agent, where it opens (new workspace or a split next to the current pane), and an optional prompt. glassmux shows exactly which worktree and branch it will create.</sub></td>
<td><sub><b>Safe close.</b> Uncommitted work is never discarded without an explicit choice, and the branch is kept unless you tick the box.</sub></td>
</tr>
</table>

### Talk to your agents

<p align="center">
  <img src="docs/images/voice.png" alt="Three agents in one workspace with docs focused. Holding ⌥Space, the user says &quot;socket api, run the tests and commit&quot;; the voice panel shows → socket-api and the text, and the toolbar mic is red while listening" width="100%">
</p>
<p align="center"><sub>Looking at <code>docs</code>, talking to <code>socket-api</code>: the name picks the agent, the rest is the prompt.</sub></p>

Hold **⌥Space**, speak, let go. What you said is typed into the focused
pane and submitted, like you typed it yourself.

- **Talk to any agent by name.** Start with its name, like "socket-api,
  run the tests and commit", and it goes to `socket-api` without the name,
  wherever that agent is and whatever you're looking at. Give one agent a
  task while you read another one's diff. Names match the way speech
  writes them: "socket api" is `socket-api`, and "agent one" is `agent-1`.
- **Or just the pane in front of you.** With no name, it goes to the
  focused pane: an agent, or a plain shell ("git status").
- **On your Mac only.** Apple's on-device recognizer, with your agents'
  names as hints so it spells them right. No audio leaves the machine, and
  there's no fallback to a server.
- **Never into a prompt by accident.** If the agent is waiting on a
  permission prompt, nothing is typed. A panel says why, so a stray "yes"
  never approves anything.
- **Check first, if you like.** Turn off Edit → Voice → Send on Release to
  see the text before it goes: edit it, or change the target from the
  menu, then press Enter (Esc cancels). The toolbar mic does the same as
  ⌥Space: click, speak, click again.
- **Scriptable.** It's the same path as `glassmux send` (see
  [Command line](#command-line)), so scripts and other agents can do it too.

The first time, macOS asks for microphone and speech recognition access.
Plain macOS dictation still works (Edit → Start Dictation).

### Traces and cost

<p align="center">
  <img src="docs/images/traces.png" alt="The trace inspector next to a Claude Code agent: cost, tokens, prompts and tool calls, a token breakdown, and a timeline of prompts with their tool calls" width="100%">
</p>
<p align="center"><sub>A real three-prompt Claude Code session: ≈$0.27, 573k tokens (mostly cheap cache reads), 14 tool calls, 3 of them failed. The newest turn is expanded to show its commands.</sub></p>

- **Trace inspector.** The trace inspector (⌥⌘I, or the toolbar)
  shows the focused agent's timeline: each prompt, the tool calls it led to
  (command or file, duration, failures, subagent work), the reply, and tokens
  and cost per turn. Totals split tokens into input, output, cache writes and
  cache reads, per model. The sidebar shows each agent's running cost. It all
  comes from the transcripts Claude Code and Codex already write, read
  incrementally, so there's no proxy and no API key. Cost is an estimate at
  Anthropic list prices (Claude Code's own total is used when it records a
  higher one); subscription plans aren't billed per token. Codex models have
  no built-in price, so a Codex agent shows its tokens until you add its
  model to `pricing.json`. Gemini CLI agents have no trace yet.
- **Per-agent cost in the sidebar.** Each agent row shows its running cost
  (hover for tokens), and each workspace its total, so a runaway agent is
  easy to spot.
- **Your prices.** Built-in list prices for current Claude models; add or
  override any model (a Codex model such as `gpt-6-luna` too) in
  `~/.glassmux/pricing.json`.

### Terminal

- **libghostty rendering.** GPU-accelerated terminals with your
  `~/.config/ghostty/config` fonts and themes, including `light:…,dark:…`
  theme pairs. Lines the embedded libghostty doesn't understand are skipped,
  with a warning.
- **Workspaces and splits.** A native sidebar of workspaces, each a tree of
  split panes. Drag dividers or resize from the keyboard; equalize, zoom and
  swap panes. Unfocused panes are dimmed. New panes open in the focused
  pane's directory.
- **Find in the scrollback.** ⌘F opens a find bar over the focused
  terminal: matches highlight as you type, with a "3 of 12" count. Enter
  and ⇧Enter (or ⌘G / ⇧⌘G) step through them, ⌘E searches for the
  selection, Esc closes. libghostty does the searching, case-insensitively,
  over the whole scrollback.
- **Mac-native.** Cmd-based shortcuts (Ctrl combinations always go to the
  program in the terminal), menus with icons, toolbar, light/dark/system
  appearance, full screen, and dictation into the terminal.

<p align="center">
  <img src="docs/images/light-mode.png" alt="glassmux in light mode" width="80%">
</p>
<p align="center"><sub>Light mode: the terminals follow (your Ghostty <code>light:…,dark:…</code> theme pair, or Ghostty's defaults with a light companion).</sub></p>

## Requirements

- macOS 14 or later (Apple Silicon)
- Linux: developer preview, built from source (see [below](#linux-developer-preview))
- Xcode 26 or later, to build from source
- [XcodeGen](https://github.com/yonaskolb/XcodeGen): `brew install xcodegen`
- Optional: [Claude Code](https://docs.anthropic.com/en/docs/claude-code) for live agent status

## Install

### Download

**[Download Glassmux.dmg](https://github.com/gmaggiotti/glassmux/releases/latest/download/Glassmux.dmg)** ([all releases](https://github.com/gmaggiotti/glassmux/releases)) (macOS 14+ on Apple
Silicon).

Open the DMG, drag **Glassmux** to **Applications**, and open it normally. The
current release is signed with an Apple Developer ID and notarized by Apple
(0.1.0 wasn't).

Each release has a SHA-256 checksum. To check a download, put both files in
one folder and run:

```bash
shasum -a 256 -c Glassmux-0.2.1.dmg.sha256
```

### Build from source

Building it yourself takes about 30 seconds:

```bash
git clone https://github.com/gmaggiotti/glassmux.git
cd glassmux
make bootstrap   # checks Xcode 26+ and xcodegen
make dmg         # writes build/Glassmux-<version>.dmg
```

Open `build/Glassmux-<version>.dmg` and drag **Glassmux** to
**Applications**. Apps you build locally aren't quarantined, so it opens
directly.

### Developing

```bash
git clone https://github.com/gmaggiotti/glassmux.git
cd glassmux
make bootstrap   # checks the toolchain
make run         # generates the Xcode project, builds (Debug) and launches
```

| Target | What it does |
| --- | --- |
| `make run` | Debug build, then launch |
| `make app` | Optimized build to `build/release/Glassmux.app` |
| `make dmg` | `make app`, then an ad-hoc signed DMG in `build/` |
| `make signed-dmg` | `make app`, then a signed, notarized DMG in `build/signed/` (maintainers) |
| `make test` | Unit tests (no Xcode needed) |
| `make check` | Tests, `swift-format` lint and a build with zero warnings (what CI runs) |
| `make format` | Fix formatting in place |
| `make clean` | Delete all build outputs |

`make signed-dmg` (and `make release`, which uses it) needs a Developer ID
Application certificate and a notarytool keychain profile, created once with
`xcrun notarytool store-credentials glassmux-notary`. Override them with
`SIGN_IDENTITY=…` and `NOTARY_PROFILE=…`.


### Linux (developer preview)

The Linux app is early: workspaces, splits and a sidebar of terminals
running through libghostty, with your Ghostty config, theme, clipboard and
input methods. Agents (Claude Code, Codex, Gemini or any command) start
from the New Agent dialog in their own worktree, report status to the
sidebar, and send desktop notifications; `glassmux` CLI commands work from
any pane, and the session comes back on the next launch. Closing an agent
asks what to do with its worktree and branch, as on macOS. Light and dark
follow the desktop, or pick one from the ☰ menu or the header bar
([roadmap](docs/LINUX_APP_PLAN.md)). It's for trying it out and
contributing, not daily use.

On Linux, glassmux keeps its state in `~/.local/state/glassmux`, worktrees
in `~/.local/share/glassmux/worktrees`, and the socket in
`$XDG_RUNTIME_DIR`, and its settings in `~/.config/glassmux/settings.json`.
`GLASSMUX_HOME` and `GLASSMUX_SOCKET` override them, as on macOS.

`make smoke` launches the app headlessly and checks that a terminal works
(under Xvfb with software rendering when there's no display, as CI does).

Needs Swift 6.2 or later ([swift.org/install/linux](https://swift.org/install/linux)),
and on Debian/Ubuntu:

```bash
sudo apt install git curl make pkg-config libsqlite3-dev libgtk-4-dev libegl-dev
git clone https://github.com/gmaggiotti/glassmux.git
cd glassmux
make bootstrap   # once: checks packages, then builds libghostty (Zig, ~3 GB RAM)
make run         # builds and opens the Linux app
```

`make check` runs the tests, lint and a zero-warning build, as CI does.

#### Linux shortcuts

The macOS set, with ⌘ becoming Ctrl+Shift as in Ghostty on Linux.
Ghostty's own Linux bindings keep working: glassmux only takes keys
Ghostty leaves free, or ones where Ghostty does the same thing (New
Agent and Jump add Alt to macOS's ⇧⌘A and ⇧⌘U, since Ctrl+Shift+A is
Ghostty's select all and Ctrl+Shift+U the input method's Unicode entry). So
Ghostty's previous and next tab (Ctrl+Shift+← / →, Ctrl+Page Up / Down,
Ctrl+Tab) switch workspaces, and Ctrl+Shift+↑ / ↓ still jump between
prompts. The ☰ menu lists them too.

| Action | Keys |
| --- | --- |
| New workspace | Ctrl+Shift+T |
| Workspace 1–9 | Ctrl+Shift+1…9 |
| Next / previous workspace | Ctrl+Shift+] / Ctrl+Shift+[ |
| Rename workspace | right-click it in the sidebar |
| Close pane | Ctrl+Shift+W |
| Close workspace | Ctrl+Alt+Shift+W |
| Toggle sidebar | Ctrl+Shift+B |
| Split right / down | Ctrl+Shift+O / Ctrl+Shift+E |
| Focus pane left/right/up/down | Ctrl+Alt+Arrow |
| Focus pane 1–9 | Ctrl+Alt+1…9 |
| Move divider | Ctrl+Alt+Shift+Arrow |
| Swap pane left / down / up / right | Ctrl+Alt+Shift+H / N / K / L |
| Zoom pane | Ctrl+Shift+Enter |
| Equalize panes | Ctrl+Alt+= |
| New agent | Ctrl+Alt+Shift+A |
| Jump to agent needing you | Ctrl+Alt+Shift+U |
| Agent actions (open folder, copy branch, resume, close) | ⋯ in its header, or right-click it in the sidebar |
| Quit | Ctrl+Shift+Q |

Some desktops take Ctrl+Alt+Arrow and Ctrl+Alt+Shift+Arrow to switch
workspaces or move windows; there, use the mouse (click a pane, drag a
divider), or move those shortcuts ([Changing
shortcuts](#changing-shortcuts)). A new pane starts in the focused pane's
directory.

## Quick start

1. `make run`, then `cd` into a git repository in the first terminal.
2. Press **⇧⌘A**, name the agent (for example `fix-login`), pick Claude
   Code, add a prompt, choose **Open in: New Workspace**, and press
   **Start Agent**. Start a second one with **Open in: Split Right** to run
   both side by side.
3. glassmux creates the worktree and branch `glassmux/fix-login`, starts
   `claude` there and follows its status in the sidebar.
4. When it needs you, you get a notification. Press **⇧⌘U** to jump to it.
5. When you're done, close the agent (⌘W in its pane). Review and merge the
   branch as usual: `git log glassmux/fix-login`.

Claude Code asks once whether to trust each new folder, and points out the
hooks glassmux installed. Answer *Yes* to let the agent run and report status.
Codex and Gemini CLI may likewise ask you to review glassmux's hooks
before they run them. Codex skips hooks it hasn't been told to trust and
shows no status until you do: type `/hooks` in the agent and trust
glassmux's. Every Codex agent runs the same hooks, so you trust them once
(again only if the app moves).

## Keyboard shortcuts

| Action | Keys |
| --- | --- |
| New agent | ⇧⌘A |
| Talk to the focused pane, or a named agent (push to talk) | hold ⌥Space |
| Jump to the next blocked agent, then to finished ones | ⇧⌘U |
| New workspace | ⌘T |
| Select workspace 1–9 | ⌘1 … ⌘9 |
| Next / previous workspace | ⇧⌘] / ⇧⌘[ |
| Toggle sidebar | ⌘B |
| Toggle trace inspector | ⌥⌘I |
| Split right / down | ⌘D / ⇧⌘D |
| Open a browser pane / focus its address bar | ⇧⌘B / ⌘L |
| Zoom a browser page in / out / back to 100% | ⌘+ / ⌘− / ⌘0 (or pinch) |
| Move focus | ⌥⌘ ← → ↑ ↓ |
| Focus pane 1–9 | ⌃⌘1 … ⌃⌘9 |
| Swap with neighbor | ⌥⇧⌘ ← → ↑ ↓ |
| Move divider (hold to repeat) | ⌃⌘ ← → ↑ ↓ |
| Equalize panes | ⌃⌘= |
| Zoom pane | ⇧⌘↩ |
| Close pane or agent / workspace | ⌘W / ⇧⌘W |
| Full screen | ⌃⌘F |
| Find in the terminal / next / previous | ⌘F / ⌘G / ⇧⌘G |
| Find the selected text | ⌘E |

### Changing shortcuts

Rebind or free shortcuts in glassmux's `config` file (`~/.glassmux/config`
on macOS, `~/.config/glassmux/config` on Linux, `$GLASSMUX_HOME/config` if
set), one line each, in [Ghostty's trigger
syntax](https://ghostty.org/docs/config/keybind). Restart glassmux to
apply.

```
keybind = super+shift+x=split-right   # Split Right is now ⇧⌘X; ⌘D goes to the terminal
keybind = ctrl+alt+h=focus-pane:left  # on Linux, instead of Ctrl+Alt+←
keybind = super+e=unbind              # ⌘E does nothing in glassmux
```

- Binding an action replaces its default keys; bind it twice for two keys.
- A key you take from another action leaves that action unbound.
- A freed key goes to the terminal, where your own Ghostty keybinds (or
  Ghostty's defaults) apply.
- Modifiers are `ctrl`, `alt` (or `opt`), `shift` and `super` (or `cmd`).
  Every shortcut needs `ctrl`, `alt` or `super`, so typing keeps working.
- A line glassmux can't use keeps that action's default, and glassmux
  says which line and why when it starts.

| Action | macOS | Linux |
| --- | --- | --- |
| `new-workspace` | ⌘T | Ctrl+Shift+T |
| `new-agent` | ⇧⌘A | Ctrl+Alt+Shift+A |
| `rename-workspace` | — | — |
| `close-pane` / `close-workspace` | ⌘W / ⇧⌘W | Ctrl+Shift+W / Ctrl+Alt+Shift+W |
| `close-window` | ⌃⌘W | macOS only |
| `toggle-sidebar` | ⌘B | Ctrl+Shift+B |
| `toggle-trace-inspector` | ⌥⌘I | macOS only |
| `toggle-full-screen` | ⌃⌘F | macOS only |
| `split-right` / `split-down` | ⌘D / ⇧⌘D | Ctrl+Shift+O / Ctrl+Shift+E |
| `open-browser` / `focus-address-bar` | ⇧⌘B / ⌘L | macOS only |
| `zoom-pane` | ⇧⌘↩ | Ctrl+Shift+Enter |
| `equalize-panes` | ⌃⌘= | Ctrl+Alt+= |
| `focus-pane:left` (`right`, `up`, `down`) | ⌥⌘← … | Ctrl+Alt+← … |
| `swap-pane:left` (`right`, `up`, `down`) | ⌥⇧⌘← … | Ctrl+Alt+Shift+H / L / K / N |
| `move-divider:left` (`right`, `up`, `down`) | ⌃⌘← … | Ctrl+Alt+Shift+← … |
| `focus-pane:1` … `focus-pane:9` | ⌃⌘1 … | Ctrl+Alt+1 … |
| `focus-workspace:1` … `focus-workspace:9` | ⌘1 … | Ctrl+Shift+1 … |
| `next-workspace` / `previous-workspace` | ⇧⌘] / ⇧⌘[ | Ctrl+Shift+] / Ctrl+Shift+[ |
| `jump-to-waiting-agent` | ⇧⌘U | Ctrl+Alt+Shift+U |
| `find` / `find-next` / `find-previous` | ⌘F / ⌘G / ⇧⌘G | macOS only |
| `use-selection-for-find` | ⌘E | macOS only |
| `quit` | ⌘Q | Ctrl+Shift+Q |

Push to talk (hold ⌥Space) isn't configurable yet.

## Command line

The CLI ships inside the app at `Glassmux.app/Contents/MacOS/glassmux-cli`.
Inside glassmux's own terminals `glassmux` already works: the app puts a
link to it first on their `PATH`. To use it from other terminals, until the
built-in installer lands, put it on your `PATH` yourself:

```bash
ln -s "$PWD/build/DerivedData.noindex/Build/Products/Debug/Glassmux.app/Contents/MacOS/glassmux-cli" ~/.local/bin/glassmux
```

Hooks don't need this: they call the bundled CLI by absolute path. Every terminal glassmux opens has `GLASSMUX=1`, `GLASSMUX_WORKSPACE` and
`GLASSMUX_SOCKET` set, so commands run inside a pane know their workspace.

```bash
glassmux report working "running the test suite"   # set this workspace's status
glassmux report waiting "need a decision on the API shape"
glassmux hook --workspace fix-login < event.json   # agent hook (silent, never fails)
glassmux ls                                        # workspaces, agents, statuses
glassmux ls --json                                 # the same, for scripts (panes, cwd, branch)
glassmux focus fix-login                           # show a workspace or agent
glassmux send fix-login "run the tests"            # type into an agent and press Enter
glassmux send fix-login --no-enter "draft"         # type it, don't submit
echo "long prompt" | glassmux send fix-login -     # text from stdin
glassmux send --pane 7 "ls"                        # a pane id from glassmux ls
glassmux ping                                      # is the app running?
```

Any agent or script can report status this way, not just the ones with hooks.
`send` types the text as a paste (multi-line text stays intact, a newline
in it isn't Enter), then presses Enter. It never moves focus, and it
refuses while the agent is blocked on a permission prompt or has exited
(`--force` sends anyway). `new`, `capture` and `kill` are coming next.

### Browser

```bash
glassmux browser open localhost:3000       # open a browser pane in this workspace (prints its id)
glassmux browser snapshot -i               # what you can interact with, with refs
#   - textbox "Email" [ref=e2]
#   - button "Submit" [ref=e5]
glassmux browser fill e2 me@example.com
glassmux browser click e5 --snapshot-after # act, then see the new page
glassmux browser wait --url-contains /welcome
glassmux browser get text main             # also: get url|title|html, screenshot, console, eval
```

Commands act on the only browser in the workspace they run in. Pass
`--pane ID` (from `glassmux ls`) to pick another. Refs last until the next
snapshot or navigation. Agents never get keyboard focus unless they ask for
it with `open --focus true`. Run `glassmux browser --help` for every command.
Browser panes are WebKit views without a DevTools protocol, so network
mocking, tracing and Playwright aren't available. Those commands answer
`not_supported`.

### Protocol

Newline-delimited JSON over a Unix socket (`~/.glassmux/glassmux.sock`,
mode 0600), versioned per request:

```json
{"v":1,"cmd":"report","workspace":"fix-login","status":"waiting","message":"needs you"}
{"v":1,"ok":true}
{"v":1,"cmd":"ls"}
{"v":1,"ok":true,"workspaces":[{"name":"web","selected":true,"status":"working","panes":[...]}]}
{"v":1,"cmd":"focus","workspace":"fix-login"}
{"v":1,"cmd":"send","workspace":"fix-login","text":"run the tests","submit":true,"force":false}
{"v":1,"ok":false,"error":"fix-login is blocked on a prompt (…); answer it in the app, or pass --force to type anyway","code":"blocked"}
```

Dates are ISO 8601. New fields are only ever added, so scripts can ignore
what they don't know.

## How agent status works

```
agent ──hook event (JSON on stdin)──▶ glassmux-cli hook ──socket──▶ Glassmux.app
                                                                 ├─ sidebar status + age
                                                                 ├─ attention ring, badges
                                                                 ├─ macOS notification
                                                                 └─ SQLite event log
```

On agent start, glassmux wires its hooks into the agent without touching
hooks you already have:

| Agent | Where the hooks go |
| --- | --- |
| Claude Code | merged into `<worktree>/.claude/settings.local.json`, git-excluded so it never shows up as a change |
| Codex | passed on its command line (`-c hooks.…`), so no file is written |
| Gemini CLI | merged into `<worktree>/.gemini/settings.json`, git-excluded; if your repository tracks that file, glassmux leaves it alone and the agent runs without live status |

| Event (Claude Code · Codex · Gemini CLI) | Status |
| --- | --- |
| `SessionStart`; `Stop` · `Interrupt` · `AfterAgent` | idle |
| `UserPromptSubmit` · `BeforeAgent`, `PreToolUse` · `BeforeTool` | working |
| `Notification` (permission prompt, question) · `PermissionRequest` · `Notification` (`ToolPermission`) | waiting (shown as *blocked*) |
| `Notification` reminder that a finished agent awaits its next prompt (`idle_prompt`) | unchanged (logged only) |
| `SessionEnd`, or the agent process exits | exited |

Other agents can report with `glassmux report`.

## Worktrees

Each agent's worktree lives at `~/.glassmux/worktrees/<repo>/<agent>` on
branch `glassmux/<agent>`. `git worktree list` in your repository shows them,
and *Reveal Worktree in Finder* (pane header ⋯ menu, sidebar context menu or
the Pane menu) opens one.

Worktrees are **never deleted silently**:

| When | Worktree | Branch |
| --- | --- | --- |
| You close the agent and choose **Close** (no uncommitted changes) | removed | kept |
| You close the agent and choose **Discard Changes** | removed | kept |
| You choose **Keep Worktree**, the agent's shell exits, or the app quits | kept | kept |
| You tick **Also delete branch** | — | deleted |

Starting an agent with the same name later resumes its branch, and its
worktree if it was kept. To clean up by hand:
`git worktree remove <path>` and `git branch -D glassmux/<agent>`.

## Configuration

| What | Where |
| --- | --- |
| Terminal fonts, theme, keybindings | Ghostty config: `$XDG_CONFIG_HOME/ghostty/config[.ghostty]`, `~/.config/ghostty/…`, or `~/Library/Application Support/com.mitchellh.ghostty/…` |
| glassmux state (worktrees, event log, saved session, socket) | `~/.glassmux`, or set `GLASSMUX_HOME` |
| Shortcuts | `~/.glassmux/config` (Linux: `~/.config/glassmux/config`): see [Changing shortcuts](#changing-shortcuts) |
| Socket path | `GLASSMUX_SOCKET` |
| Appearance | View → Appearance (System / Light / Dark; default Dark) |
| Trace prices (USD per million tokens) | `~/.glassmux/pricing.json` overrides or adds models: `{"claude-opus-5-5": {"input": 4, "output": 20, "cacheRead": 0.2}}` (optional `cacheWrite5m`, `cacheWrite1h`) |
| Claude Code transcripts (read only) | `~/.claude/projects/…`, or `CLAUDE_CONFIG_DIR` |

## Architecture

A Swift package, `GlassmuxCore`, holds everything that doesn't need AppKit:
the split-tree and focus model, git worktrees, Claude Code hooks, the socket
protocol and server, and the event log. It's unit-tested with `make test`.
The AppKit app renders that model and embeds libghostty through
[libghostty-spm](https://github.com/Lakr233/libghostty-spm), pinned to an
exact version. See [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).

## Roadmap

- [x] Native app with libghostty terminals using your Ghostty config and themes
- [x] Find in the terminal's scrollback (⌘F, ⌘G / ⇧⌘G, ⌘E)
- [x] Workspaces sidebar and split panes (drag, keyboard resize, equalize, zoom, swap, dimming)
- [x] Mac-native shortcuts, menus with icons, toolbar, light/dark/system appearance, full screen, dictation
- [x] Agent workspaces: one git worktree and branch per agent, resumable
- [x] Live agent status from Claude Code hooks, with SQLite event history
- [x] Codex and Gemini CLI: live status from their hooks, and resume. Plan: [docs/AGENTS_PLAN.md](docs/AGENTS_PLAN.md).
- [x] Traces for Codex: prompts, tool calls and tokens (cost once its models have a price)
- [ ] Later: traces for Gemini CLI
- [x] Attention routing: pulsing ring, sidebar and Dock badges, macOS notifications, jump to the waiting agent
- [x] Several agents side by side in one workspace, with per-pane headers
- [x] Safe close: never discards uncommitted work or deletes a branch without asking
- [x] Session restore: workspaces, splits, folders and agents come back after a restart
- [x] Release `.app` and DMG (`make app`, `make dmg`), app icon
- [x] Per-agent LLM traces: prompts, tool calls, tokens and estimated cost (Claude Code)
- [x] CI: tests, lint and a zero-warning build on every PR
- [x] Developer ID signing and notarization
- [x] In-app browser that agents can drive (`glassmux browser`, ⇧⌘B)
- [x] Voice control: push-to-talk (⌥Space) with on-device speech recognition, talking to a specific agent ("socket-api, run the tests"). Plan: [docs/VOICE_PLAN.md](docs/VOICE_PLAN.md).
- [ ] Maybe: a higher-accuracy speech engine (WhisperKit), if Apple's recognizer isn't good enough
- [x] `glassmux ls`, `glassmux focus` and `glassmux send`
- [x] Configurable shortcuts on macOS and Linux: `keybind` lines in glassmux's `config` file ([Changing shortcuts](#changing-shortcuts))
- [x] Linux app (GTK 4), built from source: workspaces, splits, sidebar, agents with live status and notifications, session restore, light/dark, safe close. Plan: [docs/LINUX_APP_PLAN.md](docs/LINUX_APP_PLAN.md).
- [x] Linux app in CI: tests, lint, a zero-warning build and a launch smoke test on every PR
- [ ] Next for Linux: functional tests with real key presses, then packages to install
- [ ] Later: browser panes and traces in the Linux app
- [ ] Later: remote agents over SSH, starting with live status (sidebar and notifications) from a forwarded socket that only accepts status reports
- [ ] Later: conflict radar: warn as soon as two agents edit the same code ("socket-api and ui are both editing `Router.swift`, lines 40–80"), in the sidebar before anyone merges, with one click to tell both agents or pause one
- [ ] Later: the rest of the CLI and socket API (`new`, `capture`, `kill`)
- [ ] Later: an Android remote-control app: see your agents' status, get notified when one needs you, and reply from your phone

## Contributing

glassmux is built to be developed with coding agents. Point yours at
[AGENTS.md](AGENTS.md) for the commands, code map, conventions and how to
verify changes headlessly. Run `make check` (tests, lint, zero-warning
build) before opening a PR; CI runs the same thing.

## License

[MIT](LICENSE). glassmux is written from scratch and contains no code from
other terminal multiplexers.
