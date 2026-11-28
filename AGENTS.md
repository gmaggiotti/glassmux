# AGENTS.md

> **Mid-rewrite:** glassmux is being rebuilt as a native macOS app (Swift +
> AppKit + libghostty) following [docs/MAC_APP_PLAN.md](docs/MAC_APP_PLAN.md).
> The Rust sections below describe the retired version on the `rust-tui`
> branch and will be rewritten in milestone M6. On `main` today:
> `make bootstrap` (toolchain check), `make test` (GlassmuxCore unit tests),
> and [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) for the Swift code map and
> libghostty API notes.

Instructions for coding agents (Claude Code, Codex, Cursor, …) working on
glassmux. Humans: this is a good summary for you too.

## What this is

glassmux is a terminal multiplexer (like tmux) built for running coding
agents in parallel. One `glassmux server` process owns every terminal; the
`glassmux` client attaches to it over a Unix socket and draws the UI. Read
[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) before changing anything in
`src/server.rs`, `src/protocol.rs` or `src/pane.rs`.

## Commands

| Task | Command |
| --- | --- |
| Everything CI runs (format check, lint, tests) | `make check` |
| Unit + end-to-end tests | `make test` (or `cargo test`) |
| Format | `make fmt` |
| Run it | `cargo run` |

Run `make check` before you say a change is done. It must pass with zero
warnings (clippy runs with `-D warnings`).

## Verifying behavior without a terminal

You usually can't look at the interactive UI. Use the headless path instead:

- **Tests:** `tests/cli.rs` starts a real server in a temp `GLASSMUX_HOME`
  and drives it with CLI commands (`tab`, `send-keys`, `capture`, `ls --json`).
  Add a test there for any server-side change. Copy the `Harness` pattern.
- **By hand:** isolate yourself from the user's real session:
  ```bash
  export GLASSMUX_HOME=$(mktemp -d)
  cargo run -- tab t && cargo run -- send-keys t "echo hi" --enter
  cargo run -- capture t          # prints the pane's screen
  cargo run -- ls --json
  cargo run -- kill-server
  ```
  The server's log goes to `$GLASSMUX_HOME/server.log`.
- **Rendering:** `src/render.rs` only paints a `Frame`. If you change it,
  describe the visual change in your PR. A screenshot from a human is best.

Never run commands against the user's default `~/.glassmux` session while
testing. Always set `GLASSMUX_HOME` to a temp directory.

## Code map

| File | Responsibility |
| --- | --- |
| `src/main.rs` | CLI definitions (clap). Each subcommand is a thin call. |
| `src/protocol.rs` | Every message on the socket. Changing it changes the wire format. |
| `src/server.rs` | All live state: tabs, panes, clients, key handling, frames. |
| `src/pane.rs` | One PTY plus its VT100 screen model. |
| `src/layout.rs` | Split tree and focus geometry. Pure, fully unit-tested. |
| `src/client.rs` | Auto-start server, one-shot requests, the attached client. |
| `src/render.rs` | Paint a `Frame` with ratatui. No logic. |
| `src/workspace.rs` | Agent workspaces: worktree setup and cleanup, agent command line. |
| `src/hooks.rs` | Claude Code hook events → status; installing hooks. |
| `src/git.rs` | Git worktree helpers. |
| `src/store.rs` | SQLite event log (`glassmux log`). |

## Conventions

- **The server owns state; threads only send `Event`s.** Don't add locks or
  shared mutable state. Add an `Event` variant and handle it in `Server::handle`.
- **Every UI action should also be scriptable.** If you add a key binding
  that does something, add a matching `Request` and CLI subcommand, so agents
  and scripts can do it too.
- **Agents' work is precious.** Never delete a branch or discard changes by
  default. Destructive options are explicit flags (`--force`, `--delete-branch`).
- **Hooks must never break the agent.** `glassmux hook` swallows all errors
  and prints nothing.
- Keep modules small and single-purpose; put pure logic in pure functions
  with unit tests (see `layout.rs`).
- Errors use `anyhow` with context that tells the user what to do next.
- Comments explain *why*, not *what*.

## Commits and PRs

- One logical change per PR, with a test when behavior changes.
- Commit messages are imperative and short: `Add zoom toggle to prefix keys`.
- Update `README.md` when you change commands or key bindings, and
  `docs/ARCHITECTURE.md` when you change the protocol or threading.
