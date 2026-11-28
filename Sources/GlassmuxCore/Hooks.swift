import Foundation

/// What one hook event means for a workspace.
public struct HookUpdate: Equatable, Sendable {
    /// New status, or nil to log the event without changing status.
    public var status: AgentStatus?
    public var kind: String
    public var detail: String
    /// Claude Code's conversation id, present on every hook event. It
    /// changes on /clear, so it's tracked to resume the right conversation.
    public var sessionID: String? = nil
    /// The conversation's transcript file, also on every hook event; it
    /// tells the trace reader exactly where to look.
    public var transcriptPath: String? = nil
}

/// Turning Claude Code hook events into glassmux status, and wiring the
/// hooks into Claude Code's per-project settings.
///
/// Claude Code runs `glassmux hook --workspace <name>` for each event and
/// passes the event as JSON on stdin. The hook must be fast, silent and
/// never fail: a broken hook must not get in the agent's way.
public enum Hooks {
    /// Claude Code hook events glassmux listens to.
    public static let claudeEvents = [
        "SessionStart",
        "UserPromptSubmit",
        "PreToolUse",
        "PostToolUse",
        "Notification",
        "Stop",
        "SubagentStop",
        "SessionEnd",
    ]

    /// Where the hooks go, relative to the workspace directory. Claude Code
    /// reads it but users don't commit it, so it's also git-excluded.
    public static let settingsPath = ".claude/settings.local.json"

    /// Tool events take a matcher; "*" matches every tool.
    static func takesMatcher(_ event: String) -> Bool {
        event == "PreToolUse" || event == "PostToolUse"
    }

    /// Interpret a raw hook payload. Anything unparseable becomes an
    /// "unknown" event with no status change, because hooks must not fail.
    public static func interpret(json data: Data) -> HookUpdate {
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        return interpret(object ?? [:])
    }

    /// Interpret a Claude Code hook payload.
    public static func interpret(_ payload: [String: Any]) -> HookUpdate {
        let kind = payload["hook_event_name"] as? String ?? "unknown"
        let status: AgentStatus?
        let detail: String
        switch kind {
        case "SessionStart":
            (status, detail) = (.idle, "session started")
        case "UserPromptSubmit":
            (status, detail) = (.working, "prompt: \(payload["prompt"] as? String ?? "")")
        case "PreToolUse":
            (status, detail) = (.working, describeTool(payload))
        case "PostToolUse":
            // Noisy; log it but keep the status from PreToolUse.
            (status, detail) = (nil, "done: \(describeTool(payload))")
        case "Notification":
            (status, detail) = (.waiting, payload["message"] as? String ?? "needs your attention")
        case "Stop":
            (status, detail) = (.idle, "finished turn")
        case "SubagentStop":
            (status, detail) = (nil, "subagent finished")
        case "SessionEnd":
            (status, detail) = (.exited, "session ended")
        default:
            (status, detail) = (nil, "")
        }
        return HookUpdate(status: status, kind: kind, detail: oneLine(detail, max: 160),
                          sessionID: (payload["session_id"] as? String).flatMap { $0.isEmpty ? nil : $0 },
                          transcriptPath: (payload["transcript_path"] as? String).flatMap { $0.isEmpty ? nil : $0 })
    }

    /// "Bash: cargo test", "Edit: src/main.rs", or just the tool name.
    static func describeTool(_ payload: [String: Any]) -> String {
        let tool = payload["tool_name"] as? String ?? "tool"
        let input = payload["tool_input"] as? [String: Any] ?? [:]
        let keys = ["command", "file_path", "path", "pattern", "url", "description"]
        guard let arg = keys.lazy.compactMap({ input[$0] as? String }).first else { return tool }
        return "\(tool): \(arg)"
    }

    /// Collapse whitespace and cut to `max` characters.
    public static func oneLine(_ text: String, max: Int) -> String {
        let flat = text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        guard flat.count > max else { return flat }
        return String(flat.prefix(Swift.max(max - 1, 0))) + "…"
    }

    /// Add glassmux hooks to `<dir>/.claude/settings.local.json`, keeping
    /// any settings and hooks already there. Safe to run repeatedly.
    public static func installClaudeHooks(in dir: URL, hookCommand: String) throws {
        let claudeDir = dir.appendingPathComponent(".claude", isDirectory: true)
        try FileManager.default.createDirectory(at: claudeDir, withIntermediateDirectories: true)
        let path = claudeDir.appendingPathComponent("settings.local.json")

        var settings: Any = [String: Any]()
        if let data = try? Data(contentsOf: path),
           !String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            do {
                settings = try JSONSerialization.jsonObject(with: data)
            } catch {
                throw GlassmuxError("\(path.path) is not valid JSON; fix it so glassmux can add its hooks")
            }
        }
        let merged = mergeHooks(settings, hookCommand: hookCommand)
        var out = try JSONSerialization.data(
            withJSONObject: merged, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        )
        out.append(0x0A)
        try out.write(to: path, options: .atomic)
    }

    /// Merge glassmux's hook groups into a settings object. User hooks are
    /// kept; a previous glassmux group (e.g. the binary moved) is replaced.
    static func mergeHooks(_ settings: Any, hookCommand: String) -> [String: Any] {
        var root = settings as? [String: Any] ?? [:]
        var hooks = root["hooks"] as? [String: Any] ?? [:]
        for event in claudeEvents {
            var list = hooks[event] as? [Any] ?? []
            list.removeAll(where: isGlassmuxGroup)
            var group: [String: Any] = ["hooks": [["type": "command", "command": hookCommand]]]
            if takesMatcher(event) {
                group["matcher"] = "*"
            }
            list.append(group)
            hooks[event] = list
        }
        root["hooks"] = hooks
        return root
    }

    static func isGlassmuxGroup(_ group: Any) -> Bool {
        guard let hooks = (group as? [String: Any])?["hooks"] as? [Any] else { return false }
        return hooks.contains { hook in
            guard let command = (hook as? [String: Any])?["command"] as? String else { return false }
            return command.contains("glassmux") && command.contains(" hook")
        }
    }
}
