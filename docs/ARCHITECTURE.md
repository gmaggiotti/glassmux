# Architecture

## Processes

```
 glassmux (client) ──┐                        ┌── pane 1: PTY ─ zsh
 glassmux (client) ──┼── Unix socket ── server ┼── pane 2: PTY ─ claude
 glassmux ls / hook ─┘  ~/.glassmux/server.sock └── pane 3: PTY ─ codex
```

- **Server** (`glassmux server`, started automatically in the background,
  detached with `setsid`): owns every pane and tab. It keeps running when
  clients detach, which is what makes detach/reattach work.
- **Attached clients** (`glassmux`): put the terminal in raw mode, forward
  keystrokes as raw bytes, and paint the frames the server sends.
- **One-shot clients** (`glassmux ls`, `new`, `capture`, `send-keys`,
  `hook`, `report`, …): send one `Request`, read one `Response`, exit.

## Wire protocol (`src/protocol.rs`)

Length-prefixed JSON: a 4-byte big-endian length, then a JSON body. JSON
keeps the protocol easy to debug and to speak from any language. If frame
size ever becomes a bottleneck, the encoding can change behind
`write_msg`/`read_msg` without touching callers.

- Client → server: `ClientMsg::{Attach, Resize, Input, Request}`
- Server → client: `ServerMsg::{Frame, Detached, Exit, Response}`

## Threads and state (`src/server.rs`)

- one thread accepts connections;
- one thread per connection reads `ClientMsg`s;
- one thread per pane reads PTY output;
- **the main loop owns all state** and receives everything as an `Event` on
  one channel. There are no locks.

After handling events, the server sends a frame to every attached client if
anything changed, at most every 16 ms (about 60 fps).

## Rendering

The server does the layout. Each pane has a `vt100::Parser` holding its
screen, and a `Frame` contains, per visible pane, its area plus its rows as
runs of identically styled text. The client (`src/render.rs`) just paints
that with ratatui. Keeping the client dumb means any number of clients see
the same thing, and the client never needs to understand terminal escape
sequences.

Screen layout: row 0 is the tab bar, the last row is the status line, the
left 26 columns are the sidebar (hidden below 80 columns), and the rest is
the pane area. Within a tab, panes form a binary split tree
(`src/layout.rs`). Each pane has a one-row title bar, and right-splits leave
a one-column gap that the client draws as `│`.

The terminal size is the size of the most recently attached or resized
client.

## Input

Clients send raw bytes. The server watches for the prefix key **Ctrl-g**
(`0x07`) and treats the next key as a command (see `prefix_command`).
Everything else goes to the focused pane's PTY untouched, so programs
receive exactly what the user typed.

The server also answers a few terminal queries on behalf of the panes
(cursor position, device attributes; see `Pane::process`), because some
programs wait for those replies.

## Agent workspaces

`glassmux new <name>`:
1. creates a git worktree on branch `glassmux/<name>` (or reuses the branch
   if it already exists, which resumes a closed workspace);
2. for Claude Code, adds hooks to `.claude/settings.local.json` that run
   `glassmux hook --workspace <name>`;
3. opens a tab running the agent, with `GLASSMUX_WORKSPACE` and
   `GLASSMUX_SOCKET` in its environment.

Hooks and `glassmux report` send status to the server, which updates the
sidebar and appends to the SQLite event log (`src/store.rs`).

## Known limits and next steps

- No scrollback/copy mode yet (the parser keeps 5,000 lines; there's no UI for it).
- No mouse support yet.
- Terminal emulation is the `vt100` crate. libghostty-vt is a candidate
  replacement, behind a cargo feature, for better compatibility (it needs Zig to build).
- Next milestones: LLM traces via a per-workspace proxy, an inner browser,
  voice. See the README roadmap.
