# glassmux: more agents (build plan)

This plan is for the coding agent adding live status and resume for agents
other than Claude Code. Work through the milestones in order. Each one ends
with `make check` passing. Read [ARCHITECTURE.md](ARCHITECTURE.md) and
[MAC_APP_PLAN.md](MAC_APP_PLAN.md) first; this plan doesn't change their
decisions.

## Goal

Codex and Gemini CLI agents get what Claude Code agents have today: live
status in the sidebar (working, blocked, idle, exited), the attention ring
and notifications when they need you, and Resume Agent / session restore
that reopens their own conversation. Any other command line keeps working
as now, reporting with `glassmux report` if it wants to.

## What the agents offer

| | Claude Code | Codex | Gemini CLI |
| --- | --- | --- | --- |
| Hooks | `.claude/settings.local.json` | `hooks` in config, also from `-c` on the command line | `hooks` in `.gemini/settings.json` |
| Payload | JSON on stdin, `hook_event_name`, `session_id` | same shape | same shape |
| Turn starts | `UserPromptSubmit` | `UserPromptSubmit` | `BeforeAgent` |
| Tool | `PreToolUse` / `PostToolUse` | `PreToolUse` / `PostToolUse` | `BeforeTool` / `AfterTool` |
| Needs you | `Notification` (typed) | `PermissionRequest` | `Notification` (`ToolPermission`) |
| Turn ends | `Stop` | `Stop`, `Interrupt` | `AfterAgent` |
| Start with an id | `--session-id <uuid>` | no | no |
| Resume | `--resume <id>`, `--continue` | `codex resume <id>`, `codex resume --last` (this folder) | `--resume <id>`, `--resume latest` (this project) |
| Initial prompt | positional | positional | `-i <prompt>` (stays interactive) |

## Decisions (already made — don't revisit without asking)

- **One `AgentKind` in GlassmuxCore** (`claude`, `codex`, `gemini`),
  recognized from the command line's first word. It owns everything that
  differs per agent: how hooks are wired, how a conversation is resumed,
  how the prompt is passed, which flags mean "the user already picked a
  conversation". `AgentWorkspace` and `PaneAgent` ask it instead of
  checking for `"claude"`.
- **One hook interpreter.** The three payloads share a shape, so
  `Hooks.interpret` learns the other agents' event names. No per-agent
  parsing, and `glassmux hook` stays one command.
- **Codex hooks go on the command line** (`-c hooks.<Event>=[…]`), not in a
  file: Codex only loads a project's `.codex/` once that folder is trusted,
  and a repository may commit its own `.codex/hooks.json`, which glassmux
  must not edit. Codex may ask the user to review the hooks (`/hooks`), as
  Claude Code asks to trust a new folder; glassmux doesn't bypass that.
  Codex keys that trust by the hook's content, so its hook leaves out
  `--agent` (the pane's `$GLASSMUX_AGENT` names the agent): the same for
  every agent, trusted once.
- **Gemini hooks are merged into `<worktree>/.gemini/settings.json`**, the
  same way as Claude's (user hooks kept, git-excluded). **If that file is
  tracked by git, glassmux leaves it alone** and the agent runs without
  live status: an agent's worktree must never start dirty.
- **Gemini wants JSON on stdout**, so its hook runs `glassmux hook
  --reply-json`, which prints `{}`. Otherwise `hook` still prints nothing.
- **Conversation ids come from the hooks** for Codex and Gemini (they can't
  be chosen up front). Until one arrives, resume means "latest in this
  folder", which is the agent's own: every agent has its own worktree.
- **Restore resumes Codex and Gemini automatically**, like Claude Code:
  resuming only reopens the conversation, nothing runs until you type.
- **Traces: Claude Code and Codex** (A5). Gemini's waits (see Later).

## Milestones

### A1: `AgentKind`, Claude Code moved onto it

- `Sources/GlassmuxCore/AgentKind.swift`: the enum, `init?(command:)`,
  display name, `choosesOwnConversation`, and the command line for a new or
  resumed conversation.
- `AgentWorkspace.prepare` and `agentCommand`, and
  `PaneAgent.resumeConversation`, go through it.
- No behavior change for Claude Code; the existing tests pass untouched.

### A2: Codex

- `Hooks.interpret`: `PermissionRequest` → waiting (with the tool),
  `Interrupt` → idle, `SubagentStart` logged.
- `AgentKind.codex`: `-c hooks.<Event>=[…]` for SessionStart,
  UserPromptSubmit, PreToolUse, PostToolUse, PermissionRequest, Stop,
  Interrupt and SessionEnd, calling `glassmux hook --agent NAME`.
  `codex resume <id>` / `codex resume --last`; a custom command line with
  `resume`, `fork` or `exec` keeps its own choice.
- Tests: the command lines (new, resume, custom), the TOML is valid, the
  events map to the right status.

### A3: Gemini CLI

- `Hooks.interpret`: `BeforeAgent` → working (prompt), `AfterAgent` →
  idle, `BeforeTool` → working, `AfterTool` logged, `ToolPermission`
  notifications block.
- `Hooks.installGeminiHooks`: merge into `.gemini/settings.json`, skip when
  tracked, git-exclude when written. `glassmux hook --reply-json`.
- `--resume <id>` / `--resume latest`, prompt with `-i`.
- Tests: merging keeps user hooks and settings, tracked file untouched,
  command lines, event mapping.

### A4: The app and docs

- New Agent sheet: Claude Code, Codex, Gemini, Custom.
- Launch, Resume Agent and restore use `AgentKind` (no `"claude"` checks
  left outside traces).
- README (features, How agent status works, roadmap), ARCHITECTURE
  (hooks per agent, conversations), AGENTS.md code map.

### A5: Codex traces

- `CodexTraceBuilder` reads Codex's rollout JSONL into the same turns, tool
  calls and usage as Claude Code's; `TraceReader` gets a `.codex` scope (the
  files hooks named, plus the tracked session id's file).
- No built-in OpenAI prices: tokens count, cost is unknown until the model
  is in `pricing.json`, and the UI shows tokens instead of "$0".

### A6: The browser skill for Codex

- `BrowserSkill` also goes to `<worktree>/.agents/skills/glassmux-browser/`
  for Codex agents, git-excluded.
- Codex's sandbox blocks the socket by default. glassmux doesn't loosen it:
  the CLI says "permission denied … sandbox" instead of "isn't running", and
  the skill tells the agent to ask to run the command outside the sandbox.

## Later

- Traces for Gemini (it passes `transcript_path`; the format differs).
- The `glassmux-browser` skill for Gemini.
- Status for agents without hooks from their terminal notifications
  (OSC 9 / 777), which many agents send when they need you.
