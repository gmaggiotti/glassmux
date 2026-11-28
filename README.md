# glassmux

**The see-through terminal for coding agents.**

> **Note:** glassmux is being rebuilt as a native macOS app. This README describes the Rust TUI, which now lives on the `rust-tui` branch. See [docs/MAC_APP_PLAN.md](docs/MAC_APP_PLAN.md).

glassmux is a terminal multiplexer (think tmux) built for running Claude Code, Codex, or any agent in parallel. Each agent gets its own git worktree and tab, and a live sidebar shows what every agent is doing and which one is waiting for you.

```
 glassmux   1:shell  2:login-fix ●  3:api-tests ◆
 workspaces              │─ claude ──────────────────────────────────────────
   shell                 │ ✻ Reading src/auth/session.ts…
   1 pane                │
 ● login-fix             │
   Edit: src/auth.ts     │
▌◆ api-tests             │
   needs permission: Bash│
 ◆ api-tests needs you: Claude needs your permission to use Bash  (Ctrl-g w)
```

- **One binary, no tmux needed:** its own terminals, tabs, splits, and detach/reattach.
- **Agent workspaces:** `glassmux new fix-login` creates a worktree on its own branch and starts the agent there.
- **Live status:** working, waiting for you, idle, from Claude Code hooks or `glassmux report` from any agent.
- **Scriptable:** everything works from the CLI (`ls`, `capture`, `send-keys`, …), so agents can drive glassmux too.

> **Status:** early (v0.2). Traces, an inner browser and voice are next. See the [roadmap](#roadmap).

## Install

Requirements: macOS or Linux, `git`, and Rust to build.

```bash
git clone https://github.com/gmaggiotti/glassmux.git
cd glassmux
make install          # cargo install --path .
```

## Quick start

```bash
cd ~/src/my-app                       # any git repo with at least one commit
glassmux                              # start and attach
```

Inside glassmux, press **Ctrl-g a**, type `fix-login claude fix the login redirect`, and press Enter. Or, from any shell:

```bash
glassmux new fix-login -p "fix the login redirect bug"
glassmux new api-tests --agent codex
glassmux ls
```

## Keys

The prefix is **Ctrl-g**, then:

| Key | Action |
| --- | --- |
| `a` | New agent workspace (`name [agent] [prompt…]`) |
| `c` | New shell tab |
| `1`–`9`, `n`, `p` | Go to tab, next, previous |
| `w` | Jump to the next agent waiting for you |
| `\|` or `s` / `-` or `v` | Split right / split down |
| `h j k l` or arrows | Move focus |
| `o` / `z` | Next pane / zoom pane |
| `x` | Close pane |
| `d` | Detach (everything keeps running) |
| `?` | Help |
| `Ctrl-g` | Send a literal Ctrl-g |

## Commands

| Command | What it does |
| --- | --- |
| `glassmux` | Attach (starts the server if needed) |
| `glassmux new <name> [-a agent] [-p prompt] [--no-worktree]` | Agent workspace: worktree on `glassmux/<name>` plus a tab running the agent (`claude` by default; also `codex`, `shell`, or any command) |
| `glassmux tab <name>` | Plain shell tab |
| `glassmux ls [--json]` | Tabs and agent status |
| `glassmux capture <name>` | Print a tab's visible screen |
| `glassmux send-keys <name> <text> [-e]` | Type into a tab (`-e` presses Enter) |
| `glassmux kill <name> [--force] [--delete-branch] [--keep-worktree]` | Close a tab and remove its worktree. **The branch is kept** by default, and `new` with the same name resumes it. |
| `glassmux log <name>` | A workspace's event history |
| `glassmux report <working\|waiting\|idle\|exited> [msg]` | Report status from inside a pane |
| `glassmux kill-server` | Stop everything |

## How agent status works

- **Claude Code:** `glassmux new` adds hooks to the worktree's `.claude/settings.local.json`, keeping any hooks you already have, and adds that file to git's local exclude list. Prompts, tool calls, permission requests and turn ends update the sidebar.
- **Anything else:** every pane has `GLASSMUX_WORKSPACE` set, so an agent or script can run `glassmux report waiting "need a decision"`.

State lives in `~/.glassmux/` (socket, `state.db` event log, `worktrees/`, `server.log`). Set `GLASSMUX_HOME` to use a different directory, for example to run an isolated test session.

## Roadmap

1. ✅ Multiplexer core: server/client, tabs, splits, detach, sidebar, agent workspaces and status.
2. **Traces:** a per-workspace LLM proxy (LiteLLM-based, like [clauden](https://github.com/gmaggiotti/clauden)) recording every model call, with a timeline of prompts, tool calls, tokens and cost, and a model choice per pane.
3. **Inner browser:** headless Chromium per workspace that agents drive through MCP, with console errors and screenshots fed back to the agent.
4. **Voice:** push-to-talk with local Whisper, and voice routing ("agent 2, run the tests").
5. Scrollback/copy mode, mouse support, an optional libghostty-vt backend, rewind and fork.

## Contributing

glassmux is built to be worked on with coding agents. Point yours at [AGENTS.md](AGENTS.md): it has the code map, the conventions, and how to verify changes without a terminal (`make check`, plus headless end-to-end tests in `tests/cli.rs`). Architecture notes are in [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).

## License

MIT. See [LICENSE](LICENSE).
