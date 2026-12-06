import Foundation

/// What one hook event means for a workspace.
public struct HookUpdate: Equatable, Sendable {
    /// New status, or nil to log the event without changing status.
    public var status: AgentStatus?
    public var kind: String
    public var detail: String
    /// The agent's conversation id, present on every hook event. It
    /// changes on /clear, so it's tracked to resume the right conversation.
    public var sessionID: String? = nil
    /// The conversation's transcript file, also on every hook event; it
    /// tells the trace reader exactly where to look.
    public var transcriptPath: String? = nil
    /// Record the event, but leave the status and its detail alone (an
    /// informational notification, like the reminder that a finished agent
    /// is still waiting for its next prompt).
    public var logOnly = false
}

/// Turning agent hook events into glassmux status, and wiring the hooks
/// into each agent: Claude Code's and Gemini CLI's per-project settings,
/// Codex's command line.
///
/// The agent runs `glassmux hook --agent <name>` for each event and passes
/// the event as JSON on stdin. All three agents send the same shape
/// (`hook_event_name`, `session_id`, `transcript_path`, tool fields), with
/// their own event names. The hook must be fast, silent and never fail: a
/// broken hook must not get in the agent's way.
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

    /// Codex hook events glassmux listens to. `PermissionRequest` is its
    /// "needs you"; `Interrupt` ends a turn the user stopped.
    public static let codexEvents = [
        "SessionStart",
        "UserPromptSubmit",
        "PreToolUse",
        "PostToolUse",
        "PermissionRequest",
        "Stop",
        "Interrupt",
        "SessionEnd",
    ]

    /// Gemini CLI hook events glassmux listens to.
    public static let geminiEvents = [
        "SessionStart",
        "BeforeAgent",
        "BeforeTool",
        "AfterTool",
        "Notification",
        "AfterAgent",
        "SessionEnd",
    ]

    /// Gemini CLI's project settings, which hold its hooks. Unlike Claude
    /// Code's, a repository may commit it; `AgentWorkspace.prepare` leaves a
    /// tracked one alone.
    public static let geminiSettingsPath = ".gemini/settings.json"

    /// Tool events take a matcher; "*" matches every tool.
    static func takesMatcher(_ event: String) -> Bool {
        ["PreToolUse", "PostToolUse", "BeforeTool", "AfterTool"].contains(event)
    }

    /// Interpret a raw hook payload. Anything unparseable becomes an
    /// "unknown" event with no status change, because hooks must not fail.
    public static func interpret(json data: Data) -> HookUpdate {
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        return interpret(object ?? [:])
    }

    /// Interpret a hook payload from Claude Code, Codex or Gemini CLI.
    public static func interpret(_ payload: [String: Any]) -> HookUpdate {
        let kind = payload["hook_event_name"] as? String ?? "unknown"
        let status: AgentStatus?
        let detail: String
        switch kind {
        case "SessionStart":
            (status, detail) = (.idle, "session started")
        case "UserPromptSubmit":
            (status, detail) = (.working, "prompt: \(payload["prompt"] as? String ?? "")")
        case "BeforeAgent":
            (status, detail) = (.working, "prompt: \(payload["prompt"] as? String ?? "")")
        case "PreToolUse", "BeforeTool":
            (status, detail) = (.working, describeTool(payload))
        case "PostToolUse", "AfterTool":
            // Noisy; log it but keep the status from PreToolUse.
            (status, detail) = (nil, "done: \(describeTool(payload))")
        case "PermissionRequest":
            (status, detail) = (.waiting, "needs permission: \(describeTool(payload))")
        case "Notification":
            let message = payload["message"] as? String ?? "needs your attention"
            if notificationBlocks(type: payload["notification_type"] as? String, message: message) {
                (status, detail) = (.waiting, message)
            } else {
                return HookUpdate(
                    status: nil, kind: kind, detail: oneLine(message, max: 160),
                    sessionID: (payload["session_id"] as? String).flatMap { $0.isEmpty ? nil : $0 },
                    transcriptPath: (payload["transcript_path"] as? String).flatMap { $0.isEmpty ? nil : $0 },
                    logOnly: true)
            }
        case "Stop", "AfterAgent":
            (status, detail) = (.idle, "finished turn")
        case "Interrupt":
            (status, detail) = (.idle, "interrupted")
        case "SubagentStart":
            (status, detail) = (nil, "subagent started")
        case "SubagentStop":
            (status, detail) = (nil, "subagent finished")
        case "SessionEnd":
            (status, detail) = (.exited, "session ended")
        default:
            (status, detail) = (nil, "")
        }
        return HookUpdate(
            status: status, kind: kind, detail: oneLine(detail, max: 160),
            sessionID: (payload["session_id"] as? String).flatMap { $0.isEmpty ? nil : $0 },
            transcriptPath: (payload["transcript_path"] as? String).flatMap { $0.isEmpty ? nil : $0 })
    }

    /// Notification types where the agent can't go on until the user acts.
    static let blockingNotifications: Set<String> = [
        "permission_prompt", "worker_permission_prompt", "elicitation_dialog", "elicitation_url_dialog",
        "agent_needs_input",
        "ToolPermission",  // Gemini CLI
    ]

    /// Notification types that only inform. `idle_prompt` is the big one:
    /// Claude Code sends it when a finished agent has sat untouched for a
    /// minute, and treating it as blocked turned every finished agent orange.
    static let informationalNotifications: Set<String> = [
        "idle_prompt", "agent_completed", "auth_success", "push_notification", "plugin_notification",
        "computer_use_enter", "computer_use_exit", "model_refusal_fallback",
        "quota_auto_resume_fired", "quota_auto_resume_stale", "quota_auto_resume_disabled",
    ]

    /// Whether a Notification means the agent is blocked on the user. Types
    /// glassmux doesn't know count as blocked: a false alarm costs less than
    /// an agent stuck unnoticed. Without a type (older Claude Code), only
    /// the idle reminder's text is recognized.
    static func notificationBlocks(type: String?, message: String) -> Bool {
        if let type, !type.isEmpty {
            if blockingNotifications.contains(type) { return true }
            if informationalNotifications.contains(type) { return false }
            return true
        }
        return !message.localizedCaseInsensitiveContains("waiting for your input")
    }

    /// "Bash: cargo test", "Edit: src/main.rs", or just the tool name.
    static func describeTool(_ payload: [String: Any]) -> String {
        let tool = payload["tool_name"] as? String ?? "tool"
        let input = payload["tool_input"] as? [String: Any] ?? [:]
        let keys = ["command", "file_path", "absolute_path", "path", "pattern", "url", "description"]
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
        try installHooks(in: dir, at: settingsPath, events: claudeEvents, hookCommand: hookCommand)
    }

    /// Add glassmux hooks to `<dir>/.gemini/settings.json`, the same way.
    /// Gemini CLI reads a hook's stdout as JSON, so `hookCommand` should
    /// ask for a reply (`--reply-json`).
    public static func installGeminiHooks(in dir: URL, hookCommand: String) throws {
        try installHooks(
            in: dir, at: geminiSettingsPath, events: geminiEvents, hookCommand: hookCommand, name: "glassmux")
    }

    private static func installHooks(
        in dir: URL, at relativePath: String, events: [String], hookCommand: String, name: String? = nil
    ) throws {
        let path = dir.appendingPathComponent(relativePath)
        try FileManager.default.createDirectory(
            at: path.deletingLastPathComponent(), withIntermediateDirectories: true)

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
        let merged = mergeHooks(settings, hookCommand: hookCommand, events: events, name: name)
        var out = try JSONSerialization.data(
            withJSONObject: merged, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        )
        out.append(0x0A)
        try out.write(to: path, options: .atomic)
    }

    /// Merge glassmux's hook groups into a settings object. User hooks are
    /// kept; a previous glassmux group (e.g. the binary moved) is replaced.
    /// `name` labels the hook where the agent lists them (Gemini's /hooks).
    static func mergeHooks(
        _ settings: Any, hookCommand: String, events: [String] = claudeEvents, name: String? = nil
    ) -> [String: Any] {
        var root = settings as? [String: Any] ?? [:]
        var hooks = root["hooks"] as? [String: Any] ?? [:]
        var hook: [String: Any] = ["type": "command", "command": hookCommand]
        if let name { hook["name"] = name }
        for event in events {
            var list = hooks[event] as? [Any] ?? []
            list.removeAll(where: isGlassmuxGroup)
            var group: [String: Any] = ["hooks": [hook]]
            if takesMatcher(event) {
                group["matcher"] = "*"
            }
            list.append(group)
            hooks[event] = list
        }
        root["hooks"] = hooks
        return root
    }

    /// Codex config overrides (`-c key=value`, TOML values) that add
    /// glassmux's hooks for one run. On the command line rather than in a
    /// file: Codex only reads a project's `.codex/` once the folder is
    /// trusted, and a repository may commit its own hooks there. With no
    /// matcher, a hook runs for every tool.
    public static func codexConfigOverrides(hookCommand: String) -> [String] {
        let command = tomlString(hookCommand)
        return codexEvents.map { "hooks.\($0)=[{hooks=[{type=\"command\",command=\(command)}]}]" }
    }

    /// A TOML basic string.
    static func tomlString(_ text: String) -> String {
        var out = "\""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\t": out += "\\t"
            default:
                if scalar.value < 0x20 || scalar.value == 0x7F {
                    out += String(format: "\\u%04X", scalar.value)
                } else {
                    out.unicodeScalars.append(scalar)
                }
            }
        }
        return out + "\""
    }

    static func isGlassmuxGroup(_ group: Any) -> Bool {
        guard let hooks = (group as? [String: Any])?["hooks"] as? [Any] else { return false }
        return hooks.contains { hook in
            guard let command = (hook as? [String: Any])?["command"] as? String else { return false }
            return command.contains("glassmux") && command.contains(" hook")
        }
    }
}
