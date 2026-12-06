import Foundation

/// The coding agents glassmux knows how to follow: how their hooks are
/// wired, how a conversation is resumed and how the first prompt is passed.
/// Everything else (`aider`, a script) is a plain command line that can
/// still report with `glassmux report`.
public enum AgentKind: String, CaseIterable, Codable, Sendable {
    case claude
    case codex
    case gemini

    /// The agent a command line runs, from its first word: "claude --model
    /// opus" and "/opt/homebrew/bin/codex" count, "aider" doesn't.
    public init?(command: String) {
        guard let first = command.split(separator: " ").first else { return nil }
        let program = URL(fileURLWithPath: String(first)).lastPathComponent
        guard let kind = AgentKind(rawValue: program) else { return nil }
        self = kind
    }

    public var displayName: String {
        switch self {
        case .claude: "Claude Code"
        case .codex: "Codex"
        case .gemini: "Gemini CLI"
        }
    }

    /// Whether glassmux reads this agent's transcripts for the trace
    /// inspector and cost.
    public var hasTraces: Bool { self != .gemini }

    /// Whether glassmux picks a new conversation's id up front. Only Claude
    /// Code takes one (`--session-id`); the others report theirs in every
    /// hook event, which is soon enough to resume it.
    public var choosesConversationID: Bool { self == .claude }

    /// True when a custom command line already picks its conversation.
    /// Adding glassmux's own choice would clash: Claude Code refuses to
    /// start with both `--resume` and `--session-id`.
    public func choosesOwnConversation(_ command: String) -> Bool {
        let args = command.split(separator: " ").dropFirst()
        switch self {
        case .claude:
            return Self.hasFlag(args, ["-c", "--continue", "-r", "--resume", "--session-id", "--from-pr"])
        case .codex:
            // Subcommands that start from a conversation of their own, or
            // run without one.
            return args.contains { ["resume", "fork", "exec", "e"].contains($0) }
        case .gemini:
            return Self.hasFlag(args, ["-r", "--resume"])
        }
    }

    private static func hasFlag(_ args: ArraySlice<Substring>, _ flags: Set<Substring>) -> Bool {
        args.contains { arg in flags.contains(arg) || flags.contains(arg.split(separator: "=").first ?? "") }
    }

    /// The agent's command line: the user's command, the hooks that ride on
    /// it (Codex), the conversation to start or resume, and the prompt. A
    /// resumed conversation never gets the prompt again.
    ///
    /// - Parameter hookCommand: what the agent runs for each hook event.
    func commandLine(
        _ command: String, prompt: String?, conversation: AgentWorkspace.Conversation?, hookCommand: String
    ) -> String {
        let quote = AgentWorkspace.shellQuote
        switch self {
        case .claude:
            var line = command
            switch conversation {
            case let .new(id): line += " --session-id \(quote(id))"
            case let .resume(id): return line + " --resume \(quote(id))"
            case .continueLatest: return line + " --continue"
            case nil: break
            }
            return line + (prompt.map { " " + quote($0) } ?? "")

        case .codex:
            let hooks = Hooks.codexConfigOverrides(hookCommand: hookCommand)
                .map { "-c " + quote($0) }.joined(separator: " ")
            // `resume` is a subcommand, so it goes right after the program,
            // before the user's own options.
            let (program, rest) = Self.splitProgram(command)
            switch conversation {
            case let .resume(id): return [program, "resume", quote(id), hooks, rest].joined(" ")
            // Scoped to the current folder: the agent's own worktree.
            case .continueLatest: return [program, "resume", "--last", hooks, rest].joined(" ")
            case .new, nil: return [command, hooks, prompt.map(quote) ?? ""].joined(" ")
            }

        case .gemini:
            switch conversation {
            case let .resume(id): return command + " --resume \(quote(id))"
            // Gemini keeps sessions per project folder: the agent's own.
            case .continueLatest: return command + " --resume latest"
            case .new, nil:
                // `-i` runs the prompt and stays interactive.
                return command + (prompt.map { " -i " + quote($0) } ?? "")
            }
        }
    }

    /// "codex --model x" → ("codex", "--model x"), keeping the rest as typed.
    private static func splitProgram(_ command: String) -> (String, String) {
        guard let space = command.firstIndex(of: " ") else { return (command, "") }
        return (String(command[..<space]), String(command[command.index(after: space)...]))
    }
}

extension [String] {
    /// Join the non-empty parts with `separator`.
    fileprivate func joined(_ separator: String) -> String {
        filter { !$0.isEmpty }.joined(separator: separator)
    }
}
