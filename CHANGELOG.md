# Changelog

Downloads are on [GitHub Releases](https://github.com/gmaggiotti/glassmux/releases).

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

**Install:** open the DMG and drag Glassmux to Applications. This build is
ad-hoc signed, not notarized, so the first time **right-click Glassmux → Open
→ Open**.

**Verify the download** (the `.sha256` file is attached to the release):

```bash
shasum -a 256 -c Glassmux-0.1.0.dmg.sha256
```
