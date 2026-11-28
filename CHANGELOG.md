# Changelog

Preview builds are on [GitHub Releases](https://github.com/gmaggiotti/glassmux/releases).

## Unreleased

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
