# glassmux voice control: build plan

This plan is for the coding agent building voice control in the macOS app.
Work through the milestones in order. Each one ends with `make check`
passing and a commit. Read [ARCHITECTURE.md](ARCHITECTURE.md) and
[MAC_APP_PLAN.md](MAC_APP_PLAN.md) first; this plan doesn't change their
decisions.

## Goal

Talk to a specific agent: hold a key, say "socket-api, run the tests",
check what glassmux heard, and send it. Speech recognition runs on the Mac;
no audio leaves it. Plain macOS dictation into a terminal already works and
stays as it is.

## Decisions (already made — don't revisit without asking)

- **Build `glassmux send` first.** Voice is a front end for it: everything
  voice does goes through the same tested path a script or another agent
  can use.
- **Push-to-talk: hold ⌥Space** inside glassmux. Release to stop
  listening. A global (system-wide) shortcut is a later option, not V1.
- **Auto-send on release, by default** (changed by the user after trying
  V3; it was "confirm first"). Releasing sends at once. The panel stays
  open only when something needs a look: the agent is blocked, or nothing
  was heard. A setting (Send on Release) turns that off. The panel then
  shows the target and the text (`→ socket-api: run the tests`), editable;
  Enter sends and Esc cancels.
- **Target: the focused pane, agent or plain shell** (also changed by the
  user; it was "the focused agent"), unless the transcript starts with an
  agent's name.
- **Local recognition only.** V1 uses Apple's on-device recognizer
  (`SFSpeechRecognizer` with `requiresOnDeviceRecognition`), with the
  agent names passed as `contextualStrings`. It sits behind a small
  `SpeechEngine` protocol so another engine can be added without touching
  the rest. WhisperKit (MIT, Core ML) is the planned optional
  "high accuracy" engine, with its model downloaded on first use, never
  bundled in the DMG. No cloud APIs.
- **Never type into a blocked agent by accident.** If the target is waiting
  on a permission prompt, `send` refuses (unless forced) and the voice
  panel says so instead of sending.
- **Shared logic lives in GlassmuxCore**, with tests, so the Linux app can
  reuse it: parsing the `send` request, resolving the target, and matching
  spoken names to agents. AppKit, audio and the panel live in `App/`.

## Milestones

### V1: `glassmux send`

Type text into an agent's terminal from the CLI or the socket.

```bash
glassmux send socket-api "run the tests"      # types it and presses Enter
glassmux send socket-api --no-enter "draft"   # types it, doesn't submit
echo "long prompt" | glassmux send socket-api -
glassmux send --pane 7 "ls"
```

- A `send` command in `SocketProtocol` (target, text, submit, force),
  handled in `WorkspaceController+Agents` next to `focus`. Older apps and
  clients fail the way unknown commands already do (asking for an update).
- Resolve the target like `glassmux focus`: agent or workspace name, or
  `--pane ID`. Error on unknown names and browser panes.
- Deliver with the terminal view's `paste(text:)` (bracketed paste: multi
  line text stays intact, no control keys slip in), then `sendKey` Enter
  unless `--no-enter`. A pasted newline is not Enter.
- Refuse when the agent is waiting on a permission prompt, unless
  `--force`. When it has exited, say so. Never change focus. Record
  `sent: …` (truncated) in the event log.
- Tests: protocol round trip, CLI parsing, target resolution.
- Docs: README "Command line"; CHANGELOG under Unreleased.
- **Done when:** from a shell pane, `glassmux send <agent> "say hi"` is
  submitted in that agent, and `send` refuses while the agent shows a
  permission prompt.

### V2: Push-to-talk panel (no speech yet)

- Holding ⌥Space in the glassmux window opens a small floating panel
  anchored to the window; releasing it ends "listening". Key handling must
  not leak ⌥Space into the focused terminal.
- The panel shows the target (`→ agent-name`) and the text, editable.
  Enter sends through the V1 path, Esc cancels.
- Target when nothing is said: the focused pane (agent or shell); with a
  browser pane focused, the panel asks you to pick one (a small menu).
- Settings: auto-send on release (on by default; see Decisions).
- Use a stub `SpeechEngine` that returns fixed text, so the panel can be
  built and tested before audio exists.
- **Done when:** hold ⌥Space, release, see the stub text with the focused
  agent as target, Enter delivers it, Esc doesn't.

### V3: On-device speech recognition

- `AppleSpeechEngine`: `AVAudioEngine` mic input into
  `SFSpeechRecognizer` with `requiresOnDeviceRecognition = true`, partial
  results streamed into the panel while the key is held, final result on
  release. Agent names go into `contextualStrings`.
- If on-device recognition isn't available for the user's language, say so
  in the panel; don't silently fall back to Apple's servers.
- Addressing, in GlassmuxCore with tests: if the transcript starts with an
  agent's name (followed by a comma or pause), that agent is the target and
  the name is dropped from the text. Match loosely the way speech renders
  names: case, spaces vs hyphens ("socket api" → `socket-api`), spelled
  numbers ("agent one" → `agent-1`). No match: the focused pane.
- Permissions: `NSMicrophoneUsageDescription` and
  `NSSpeechRecognitionUsageDescription` in `project.yml`, and the
  **`com.apple.security.device.audio-input` entitlement**. Without it the
  signed, notarized (hardened runtime) app gets no audio, even though a
  debug build works. Check with `make signed-dmg`.
- First use asks for microphone and speech permission; a denied permission
  shows how to turn it on in System Settings.
- **Done when:** in a notarized build, "socket-api, run the tests" shows
  `→ socket-api: run the tests`, and Enter delivers it.

### V4: Optional high-accuracy engine (only if V3 isn't good enough)

- `WhisperKitEngine` (argmaxinc WhisperKit, MIT), selectable in settings.
  The model downloads on first use, with progress and its size shown;
  never bundled in the DMG.
- Decide after using V3 for a while: if Apple's recognizer handles agent
  names and coding vocabulary well, skip this milestone.

## Out of scope for V1

- A global shortcut that works when glassmux isn't frontmost.
- Wake words or always-on listening.
- Voice on Linux (the GlassmuxCore parts are shared; the Linux UI and audio
  come with the Linux plan).
- Spoken replies (text-to-speech).

## Working rules for the agent

- One milestone per branch commit series; `make check` passes before each
  commit.
- Never touch the user's real `~/.glassmux` while testing; use a temporary
  `GLASSMUX_HOME`.
- Ask before changing a decision above.
