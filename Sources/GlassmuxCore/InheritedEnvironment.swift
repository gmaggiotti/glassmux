/// Variables glassmux must not pass on to its terminals.
///
/// When glassmux is launched from inside a Claude Code session (for example
/// `make run` typed in Claude Code), it inherits that session's markers.
/// Agents would then think they're child sessions of it: Claude Code turns
/// off transcript saving for child sessions, so their conversations can't be
/// resumed, and every terminal would get the parent's messaging token.
/// User configuration (`ANTHROPIC_*`, `CLAUDE_CODE_USE_BEDROCK`, …) is kept.
public enum InheritedEnvironment {
    static let claudeSessionMarkers: Set<String> = [
        "CLAUDECODE",
        "CLAUDE_PID",
        "CLAUDE_EFFORT",
        "CLAUDE_CODE_ENTRYPOINT",
        "CLAUDE_CODE_EXECPATH",
        "CLAUDE_CODE_SSE_PORT",
    ]

    static let claudeSessionPrefixes = [
        "CLAUDE_CODE_CHILD_",  // CHILD_SESSION, CHILD_NOTES_DIR
        "CLAUDE_CODE_SESSION_",  // SESSION_ID, SESSION_ATTENDED
        "CLAUDE_CODE_MESSAGING_",  // MESSAGING_SOCKET, MESSAGING_TOKEN
    ]

    /// Names in `environment` that belong to a parent Claude Code session.
    public static func namesToRemove(from environment: [String: String]) -> [String] {
        environment.keys.filter { name in
            claudeSessionMarkers.contains(name) || claudeSessionPrefixes.contains { name.hasPrefix($0) }
        }.sorted()
    }
}
