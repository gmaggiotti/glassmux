import Foundation

/// Where Codex keeps its transcripts ("rollouts"): one JSONL file per
/// session, `<CODEX_HOME>/sessions/YYYY/MM/DD/rollout-<time>-<id>.jsonl`.
public enum CodexTranscripts {
    /// `~/.codex/sessions` (or `$CODEX_HOME/sessions`).
    public static func sessionsDir(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        let home =
            environment["CODEX_HOME"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex", isDirectory: true)
        return home.appendingPathComponent("sessions", isDirectory: true)
    }

    /// The transcript of one session. Newest days first: the session an
    /// agent runs is almost always recent.
    public static func file(forSession id: String, in sessions: URL) -> URL? {
        let fm = FileManager.default
        func children(_ dir: URL) -> [URL] {
            ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []).sorted(by: >).map {
                dir.appendingPathComponent($0)
            }
        }
        let suffix = "-\(id).jsonl"
        for year in children(sessions) {
            for month in children(year) {
                for day in children(month) {
                    if let file = children(day).first(where: { $0.lastPathComponent.hasSuffix(suffix) }) {
                        return file
                    }
                }
            }
        }
        return nil
    }
}

/// Turns one Codex transcript into turns, tool calls and usage, one line at
/// a time, like `TraceBuilder` does for Claude Code.
///
/// Codex records each turn between `task_started` and `task_complete` (or
/// `turn_aborted`), every finished item (the prompt, replies, commands,
/// searches) as `item_completed`, and each model response's usage once as
/// a `token_usage_record`. Its `token_count` events repeat running totals,
/// so they're not counted.
public struct CodexTraceBuilder: Sendable {
    public private(set) var turns: [Turn] = []
    public private(set) var byModel: [String: ModelTotal] = [:]
    public private(set) var unpricedModels: Set<String> = []
    public private(set) var sessionIDs: Set<String> = []

    private let pricing: Pricing
    private var cwd: String?
    private var turnIndex: [String: Int] = [:]
    private var countedResponses: Set<String> = []

    public init(pricing: Pricing) {
        self.pricing = pricing
    }

    public mutating func consume(line: Data) {
        guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { return }
        consume(object)
    }

    public mutating func consume(_ record: [String: Any]) {
        let time = (record["timestamp"] as? String).flatMap(TraceBuilder.parseDate)
        guard let payload = record["payload"] as? [String: Any] else { return }
        switch record["type"] as? String {
        case "session_meta":
            if let id = payload["id"] as? String { sessionIDs.insert(id) }
            cwd = payload["cwd"] as? String ?? cwd
        case "turn_context":
            cwd = payload["cwd"] as? String ?? cwd
        case "token_usage_record":
            consumeUsage(payload, time: time)
        case "event_msg":
            consumeEvent(payload, time: time)
        default:
            break
        }
    }

    private mutating func consumeEvent(_ payload: [String: Any], time: Date?) {
        let turnID = payload["turn_id"] as? String
        switch payload["type"] as? String {
        case "task_started":
            _ = turn(turnID, at: time)
        case "task_complete", "turn_aborted":
            let index = turn(turnID, at: time)
            turns[index].end = Self.date(seconds: payload["completed_at"]) ?? time ?? turns[index].end
        case "item_completed":
            guard let item = payload["item"] as? [String: Any] else { return }
            let index = turn(turnID, at: time)
            let start = Self.date(milliseconds: payload["started_at_ms"]) ?? time
            let end = Self.date(milliseconds: payload["completed_at_ms"]) ?? time
            consumeItem(item, turn: index, start: start, end: end)
        default:
            break
        }
    }

    private mutating func consumeItem(_ item: [String: Any], turn index: Int, start: Date?, end: Date?) {
        let type = item["type"] as? String ?? "item"
        if let end, end > (turns[index].end ?? .distantPast) { turns[index].end = end }
        switch type {
        case "UserMessage":
            // The prompt the user typed. Codex also sends AGENTS.md and
            // other context as user-role messages, but not as this item.
            let text = Self.text(item["content"])
            if turns[index].prompt.isEmpty, !text.isEmpty { turns[index].prompt = Hooks.oneLine(text, max: 2000) }
        case "AgentMessage":
            let text = Self.text(item["content"])
            if !text.isEmpty { turns[index].reply = Hooks.oneLine(text, max: 400) }
        case "Reasoning":
            break
        default:
            let id = item["id"] as? String ?? UUID().uuidString
            guard !turns[index].tools.contains(where: { $0.id == id }) else { return }
            var call = ToolCall(
                id: id, name: Self.toolName(item, type: type), summary: Self.toolSummary(item, cwd: cwd),
                start: start, end: end)
            let status = item["status"] as? String
            let exitCode = (item["exit_code"] as? NSNumber)?.intValue
            call.failed = status == "failed" || status == "declined" || (exitCode ?? 0) != 0
            turns[index].tools.append(call)
        }
    }

    private mutating func consumeUsage(_ payload: [String: Any], time: Date?) {
        let responseID = payload["response_id"] as? String ?? UUID().uuidString
        guard countedResponses.insert(responseID).inserted, let raw = payload["usage"] as? [String: Any] else {
            return
        }
        let usage = Self.usage(raw)
        guard !usage.isZero else { return }
        let model = payload["model"] as? String ?? "unknown"
        let cost = pricing.cost(usage, model: model)
        if cost == nil { unpricedModels.insert(model) }
        let index = turn(payload["turn_id"] as? String, at: time)
        turns[index].usage += usage
        turns[index].cost += cost ?? 0
        turns[index].responses += 1
        if !turns[index].models.contains(model) { turns[index].models.append(model) }
        byModel[model, default: ModelTotal(model: model, usage: TokenUsage(), cost: 0, responses: 0)].usage += usage
        byModel[model]!.cost += cost ?? 0
        byModel[model]!.responses += 1
    }

    /// The turn with this id, started now if it's new. Records without an
    /// id go to the latest turn.
    private mutating func turn(_ id: String?, at time: Date?) -> Int {
        if let id, let index = turnIndex[id] { return index }
        if id == nil, let last = turns.indices.last { return last }
        let turnID = id ?? "\(sessionIDs.first ?? "")-\(turns.count)"
        turns.append(Turn(id: turnID, prompt: "", start: time, end: time, sessionID: sessionIDs.first))
        turnIndex[turnID] = turns.count - 1
        return turns.count - 1
    }

    /// OpenAI counts cached tokens inside `input_tokens`; `TokenUsage.input`
    /// is only the uncached part. Reasoning is inside `output_tokens`.
    static func usage(_ u: [String: Any]) -> TokenUsage {
        func int(_ key: String) -> Int { (u[key] as? NSNumber)?.intValue ?? 0 }
        let cached = int("cached_input_tokens")
        let written = int("cache_write_input_tokens")
        return TokenUsage(
            input: max(0, int("input_tokens") - cached - written), output: int("output_tokens"),
            cacheWrite5m: written, cacheRead: cached)
    }

    private static func toolName(_ item: [String: Any], type: String) -> String {
        switch type {
        case "CommandExecution": "Shell"
        case "FileChange": "Edit"
        case "Extension": item["kind"] as? String ?? "Extension"
        case "McpToolCall":
            [item["server"] as? String, item["tool"] as? String].compactMap { $0 }.joined(separator: ".")
        default: type
        }
    }

    static func toolSummary(_ item: [String: Any], cwd: String?, home: String = NSHomeDirectory()) -> String {
        if let command = item["command"] as? [String], !command.isEmpty {
            // ["/bin/bash", "-lc", "rg …"]: the script is what was asked for.
            let script =
                command.count == 3 && ["-c", "-lc"].contains(command[1]) ? command[2] : command.joined(separator: " ")
            return Hooks.oneLine(script, max: 300)
        }
        if let command = item["command"] as? String { return Hooks.oneLine(command, max: 300) }
        if let query = item["query"] as? String { return Hooks.oneLine(query, max: 300) }
        if let changes = item["changes"] as? [[String: Any]] {
            let paths = changes.compactMap { $0["path"] as? String }
                .map { TraceBuilder.shortPath($0, cwd: cwd, home: home) }
            return Hooks.oneLine(paths.joined(separator: ", "), max: 300)
        }
        if let path = item["path"] as? String { return TraceBuilder.shortPath(path, cwd: cwd, home: home) }
        return ""
    }

    /// Text of a `content` list (`{"type": "text"|"Text", "text": …}`).
    private static func text(_ content: Any?) -> String {
        if let string = content as? String { return string }
        let blocks = content as? [[String: Any]] ?? []
        return blocks.compactMap { $0["text"] as? String }.joined(separator: " ")
    }

    private static func date(seconds: Any?) -> Date? {
        (seconds as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) }
    }

    private static func date(milliseconds: Any?) -> Date? {
        (milliseconds as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue / 1000) }
    }
}

extension AgentTrace {
    /// Combine Codex transcripts: each is one session, with no subagent
    /// files and no total of Codex's own to compare against.
    public static func merge(codex builders: [CodexTraceBuilder]) -> AgentTrace {
        var trace = AgentTrace()
        trace.turns = builders.flatMap(\.turns).sorted { ($0.start ?? .distantPast) < ($1.start ?? .distantPast) }
        trace.sessions = builders.filter { !$0.turns.isEmpty }.count
        var models: [String: ModelTotal] = [:]
        for builder in builders {
            for (model, total) in builder.byModel {
                models[model, default: ModelTotal(model: model, usage: TokenUsage(), cost: 0, responses: 0)].usage +=
                    total.usage
                models[model]!.cost += total.cost
                models[model]!.responses += total.responses
            }
        }
        trace.byModel = models.values.sorted { $0.cost == $1.cost ? $0.model < $1.model : $0.cost > $1.cost }
        trace.cost = trace.byModel.reduce(0) { $0 + $1.cost }
        trace.unpricedModels = Set(builders.flatMap(\.unpricedModels)).sorted()
        return trace
    }
}
