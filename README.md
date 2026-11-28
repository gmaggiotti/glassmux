# glassmux

**The see-through terminal for coding agents.**

glassmux is a native macOS app for running Claude Code, Codex, or any agent
in parallel. Terminals are rendered by [libghostty](https://ghostty.org)
(GPU-accelerated, and they use your Ghostty config and theme). On top of
that, glassmux adds a sidebar of workspaces with live agent status, splits,
a git worktree per agent, and a CLI so agents can drive the app.

> **Status: early.** The app is being rebuilt from the original Rust TUI
> (kept on the [`rust-tui`](../../tree/rust-tui) branch) following
> [docs/MAC_APP_PLAN.md](docs/MAC_APP_PLAN.md). Today it opens one window
> with a sidebar of workspaces, each a tree of split terminals. Agent
> workspaces and the CLI come next (see Roadmap).

## What works today

- **Workspaces** in a native sidebar (resizable, ⌘B to hide), each a tree
  of **split panes**. New panes open in the focused pane's directory.
  Unfocused panes are dimmed, dividers can be dragged (double-click one to
  even it out), and a pane can be zoomed to fill the workspace.
- Your login shell, rendered by libghostty.
- Your Ghostty config: `~/.config/ghostty/config[.ghostty]` or
  `~/Library/Application Support/com.mitchellh.ghostty/config[.ghostty]`,
  including `theme = …` (single or `light:…,dark:…`). Lines the embedded
  libghostty doesn't understand are skipped, and you get a warning listing
  them.
- Copy/paste, Select All, Cmd-click on links.
- Dictation: Edit → Start Dictation, or the mic button in the toolbar.
- Light/dark: View → Toggle Light/Dark (or the toolbar button), or pin it
  with View → Appearance → System / Light / Dark. The terminal follows:
  with no `theme` in your config, dark mode uses Ghostty's default colors and
  light mode uses GitHub Light Default. With `theme = light:A,dark:B`, it
  switches between A and B. A single `theme = X` stays X in both modes, as in
  Ghostty.
- Full screen: View → Enter Full Screen (Ctrl-Cmd-F).
- vim, htop and other full-screen programs (`TERM=xterm-ghostty`, with the
  terminfo bundled).

## Shortcuts

| Action | Keys |
| --- | --- |
| New workspace | ⌘T |
| Select workspace 1–9 | ⌘1 … ⌘9 |
| Next / previous workspace | ⇧⌘] / ⇧⌘[ |
| Toggle sidebar | ⌘B |
| Split right / down | ⌘D / ⇧⌘D |
| Move focus | ⌥⌘ ← → ↑ ↓ |
| Focus pane 1–9 | ⌃⌘1 … ⌃⌘9 |
| Swap with neighbor | ⌥⇧⌘ ← → ↑ ↓ |
| Move divider (hold to repeat) | ⌃⌘ ← → ↑ ↓ |
| Equalize panes | ⌃⌘= |
| Zoom pane | ⇧⌘↩ |
| Close pane (the last one closes the workspace) | ⌘W |
| Close workspace | ⇧⌘W |
| Full screen | ⌃⌘F |

Ctrl combinations without ⌘ always go to the program in the terminal.
Everything is also in the menus (File, Pane, Window, View), and the main
actions are toolbar buttons too.

## Build from source

Requirements: macOS 14+, **Xcode 26 or later**, and
[XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).

```bash
make bootstrap   # checks the toolchain and says what's missing
make run         # generates the Xcode project, builds (Debug) and opens the app
make test        # unit tests for GlassmuxCore (no Xcode needed)
```

The Xcode project is generated from `project.yml` and isn't committed. Run
`make project` and open `glassmux.xcodeproj` if you want to use Xcode.

A DMG and signed builds come later (milestone M5).

## Roadmap

From [docs/MAC_APP_PLAN.md](docs/MAC_APP_PLAN.md):

1. ✅ **M0** Toolchain, and core worktree/hook logic ported from Rust.
2. ✅ **M1** A window with one real terminal.
3. ✅ **M2** Sidebar of workspaces and split panes with Cmd shortcuts.
4. **M3** Agent workspaces: a git worktree per agent on `glassmux/<name>`,
   Claude Code hooks, a working/waiting/idle status in the sidebar, and
   notifications when an agent needs you.
5. **M4** Socket API and the `glassmux` CLI (`new`, `ls`, `send-keys`,
   `report`, `hook`, `kill`, `focus`).
6. **M5** Session restore, Release `.app` and DMG.
7. **M6** CI, and a polished repo for contributors' agents.

Later: LLM traces per workspace, an in-app browser that agents drive,
and voice.

## Contributing

glassmux is built to be worked on with coding agents. Point yours at
[AGENTS.md](AGENTS.md). Architecture notes, including what the libghostty
API offers, are in [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).

## License

MIT. See [LICENSE](LICENSE). glassmux is written from scratch and contains
no code from other terminal multiplexers.
