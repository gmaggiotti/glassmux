import Foundation

/// What a speech engine reports while push-to-talk is held and after.
public enum SpeechEvent: Equatable, Sendable {
    /// The best guess so far, while still listening.
    case partial(String)
    /// The transcript, once listening has stopped.
    case final(String)
    /// Listening isn't possible; the message says what to do about it.
    case failed(String)
}

/// A speech recognizer behind push-to-talk. Voice control only talks to
/// this, so engines (Apple's on-device recognizer, WhisperKit, a stub for
/// testing) can be swapped without touching the panel or the send path.
@MainActor
public protocol SpeechEngine: AnyObject {
    /// Start listening. `vocabulary` lists words to favor (agent names).
    /// Events arrive on the main actor until `stop` delivers the final one,
    /// or `cancel` is called.
    func start(vocabulary: [String], onEvent: @escaping @MainActor (SpeechEvent) -> Void)
    /// Stop listening; a `.final` or `.failed` event follows.
    func stop()
    /// Stop and drop whatever was heard; no more events.
    func cancel()
}

/// Hears the same text every time, so the panel can be built and tested
/// without a microphone.
@MainActor
public final class StubSpeechEngine: SpeechEngine {
    public var text: String
    private var onEvent: (@MainActor (SpeechEvent) -> Void)?

    public init(text: String) {
        self.text = text
    }

    public func start(vocabulary _: [String], onEvent: @escaping @MainActor (SpeechEvent) -> Void) {
        self.onEvent = onEvent
    }

    public func stop() {
        let deliver = onEvent
        onEvent = nil
        deliver?(.final(text))
    }

    public func cancel() {
        onEvent = nil
    }
}

/// The voice panel's state: who it goes to, what was heard (and edited),
/// and why it can't be sent. Sending itself goes through `glassmux send`'s
/// path, so a blocked agent is refused there too.
public struct VoiceDraft: Equatable, Sendable {
    public enum Phase: Equatable, Sendable {
        /// The key is held; the text is a partial transcript.
        case listening
        /// The key is released; the text can be edited and sent.
        case editing
    }

    public var phase: Phase = .listening
    /// The agent it goes to; nil until one is picked.
    public var target: String?
    /// Where it goes when no name is said: the focused agent, or the one
    /// it went to before listening again.
    public var fallbackTarget: String?
    public var text = ""
    /// Why the last attempt didn't work (recognition or send), if it didn't.
    public var error: String?

    public init(target: String?) {
        self.target = target
        fallbackTarget = target
    }

    /// Start listening again (the key was pressed with the panel open),
    /// keeping the target.
    public mutating func relisten() {
        phase = .listening
        fallbackTarget = target
        text = ""
        error = nil
    }

    /// Take in what the engine heard. A transcript that starts with an
    /// agent's name ("socket-api, run the tests") goes to that agent, without
    /// the name; otherwise to `fallbackTarget`.
    public mutating func apply(_ event: SpeechEvent, agents: [String] = []) {
        switch event {
        case let .partial(heard):
            guard phase == .listening else { return }
            address(heard, agents: agents)
        case let .final(heard):
            address(heard, agents: agents)
            phase = .editing
        case let .failed(message):
            error = message
            phase = .editing
        }
    }

    private mutating func address(_ heard: String, agents: [String]) {
        if let hit = VoiceAddress.resolve(heard, agents: agents) {
            (target, text) = (hit.agent, hit.text)
        } else {
            (target, text) = (fallbackTarget, heard)
        }
    }

    /// What Enter sends, or why it can't. Voice never forces: a blocked
    /// agent is refused, and the panel shows why.
    public func sendRequest() -> Result<SendRequest, GlassmuxError> {
        guard let target else { return .failure(GlassmuxError("pick an agent to send to")) }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .failure(GlassmuxError("nothing to send yet")) }
        return .success(SendRequest(target: .name(target), text: trimmed))
    }

    /// Whether releasing the key should send right away: only with
    /// auto-send on, after a clean transcript, to a known agent.
    public func sendsOnRelease(autoSend: Bool) -> Bool {
        guard autoSend, phase == .editing, error == nil else { return false }
        if case .success = sendRequest() { return true }
        return false
    }
}

extension WorkspaceList {
    /// Every agent's name, in sidebar order: the voice panel's target menu
    /// and the recognizer's vocabulary.
    public var agentNames: [String] {
        workspaces.flatMap { ws in ws.agentPanes.compactMap { ws.agents[$0]?.name } }
    }

    /// The agent in the focused pane, if that pane runs one: where voice
    /// goes when no name is said.
    public var focusedAgentName: String? {
        guard let ws = selected else { return nil }
        return ws.agents[ws.focused]?.name
    }
}
