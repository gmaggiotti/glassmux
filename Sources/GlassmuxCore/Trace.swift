import Foundation

/// One tool call an agent made, with how it ended.
public struct ToolCall: Equatable, Sendable, Identifiable {
    public var id: String
    public var name: String
    /// The interesting argument: the command, file, pattern or URL.
    public var summary: String
    public var start: Date?
    public var end: Date?
    /// Nil while the call hasn't returned.
    public var failed: Bool?
    /// Made by a subagent rather than the main conversation.
    public var subagent = false

    public var duration: TimeInterval? {
        guard let start, let end else { return nil }
        return end.timeIntervalSince(start)
    }
}

/// One prompt and everything the agent did for it.
public struct Turn: Equatable, Sendable, Identifiable {
    public var id: String
    /// What the user asked ("" when activity came before any prompt).
    public var prompt: String
    public var start: Date?
    public var end: Date?
    public var tools: [ToolCall] = []
    /// The agent's last text reply in this turn.
    public var reply = ""
    public var usage = TokenUsage()
    /// Estimated USD of the responses that have a known price.
    public var cost = 0.0
    /// Model API calls made in this turn (main conversation and subagents).
    public var responses = 0
    public var subagents = 0
    public var models: [String] = []
    public var sessionID: String?

    public var failedTools: Int { tools.filter { $0.failed == true }.count }
}

/// Usage and estimated cost for one model.
public struct ModelTotal: Equatable, Sendable, Identifiable {
    public var id: String { model }
    public var model: String
    public var usage: TokenUsage
    public var cost: Double
    public var responses: Int
}

/// Everything an agent's transcripts say, newest turn last.
public struct AgentTrace: Equatable, Sendable {
    public var turns: [Turn] = []
    public var byModel: [ModelTotal] = []
    /// Models with usage but no price: their tokens count, their cost doesn't.
    public var unpricedModels: [String] = []
    public var sessions = 0
    /// Total USD: per session, the larger of our estimate and the total
    /// Claude Code recorded itself (which includes requests it doesn't
    /// write to the transcript, like retries and title generation).
    public var cost = 0.0
    /// Whether `cost` uses any total Claude Code recorded.
    public var usesReportedCost = false

    public init() {}

    public var usage: TokenUsage { byModel.reduce(TokenUsage()) { $0 + $1.usage } }
    public var estimatedCost: Double { byModel.reduce(0) { $0 + $1.cost } }
    public var prompts: Int { turns.filter { !$0.prompt.isEmpty }.count }
    public var toolCalls: Int { turns.reduce(0) { $0 + $1.tools.count } }
    public var failedTools: Int { turns.reduce(0) { $0 + $1.failedTools } }
    public var isEmpty: Bool { turns.isEmpty && byModel.isEmpty }
    /// No model it used has a price (Codex's, until the user adds them to
    /// pricing.json): "$0" would be wrong, so show tokens instead.
    public var costIsUnknown: Bool { cost == 0 && !unpricedModels.isEmpty }

    /// Combine per-file results: main conversations in time order, each
    /// subagent's activity folded into the turn that was running when it
    /// started.
    public static func merge(main: [TraceBuilder], subagents: [TraceBuilder]) -> AgentTrace {
        var trace = AgentTrace()
        trace.turns = main.flatMap(\.turns).sorted { ($0.start ?? .distantPast) < ($1.start ?? .distantPast) }
        trace.sessions = main.filter { !$0.turns.isEmpty }.count
        for sub in subagents where !sub.turns.isEmpty {
            let start = sub.turns.compactMap(\.start).min()
            let tools = sub.turns.flatMap(\.tools).map {
                var t = $0
                t.subagent = true
                return t
            }
            let index = trace.turns.lastIndex { ($0.start ?? .distantPast) <= (start ?? .distantFuture) }
            if let index {
                trace.turns[index].usage += sub.turns.reduce(TokenUsage()) { $0 + $1.usage }
                trace.turns[index].cost += sub.turns.reduce(0) { $0 + $1.cost }
                trace.turns[index].responses += sub.turns.reduce(0) { $0 + $1.responses }
                trace.turns[index].tools += tools
                trace.turns[index].subagents += 1
                for m in sub.turns.flatMap(\.models) where !trace.turns[index].models.contains(m) {
                    trace.turns[index].models.append(m)
                }
            } else {
                var turn = sub.turns[0]
                turn.prompt = "(subagent) " + turn.prompt
                turn.tools = tools
                trace.turns.insert(turn, at: 0)
            }
        }

        var models: [String: ModelTotal] = [:]
        var unpriced = Set<String>()
        for builder in main + subagents {
            for (model, total) in builder.byModel {
                models[model, default: ModelTotal(model: model, usage: TokenUsage(), cost: 0, responses: 0)].usage +=
                    total.usage
                models[model]!.cost += total.cost
                models[model]!.responses += total.responses
            }
            unpriced.formUnion(builder.unpricedModels)
        }
        for builder in main {
            let estimate =
                builder.byModel.values.reduce(0) { $0 + $1.cost }
                + builder.subagentCost(in: subagents)
            let reported = builder.reportedCost
            if reported > estimate {
                trace.cost += reported
                trace.usesReportedCost = true
            } else {
                trace.cost += estimate
            }
        }
        // Subagents whose parent transcript is missing still count.
        let parented = Set(main.flatMap(\.sessionIDs))
        for sub in subagents where sub.sessionIDs.isDisjoint(with: parented) {
            trace.cost += sub.byModel.values.reduce(0) { $0 + $1.cost }
        }
        trace.byModel = models.values.sorted { $0.cost == $1.cost ? $0.model < $1.model : $0.cost > $1.cost }
        trace.unpricedModels = unpriced.sorted()
        return trace
    }
}

/// Turns one Claude Code transcript (JSONL) into turns, tool calls and
/// usage, one line at a time, so a growing file can be read incrementally.
///
/// Claude Code writes each content block of a response on its own line,
/// and every one of those lines repeats the response's id and usage, so
/// usage is counted once per response id.
public struct TraceBuilder: Sendable {
    public private(set) var turns: [Turn] = []
    public private(set) var byModel: [String: ModelTotal] = [:]
    public private(set) var unpricedModels: Set<String> = []
    /// Sessions this file belongs to (subagent files carry their parent's).
    public private(set) var sessionIDs: Set<String> = []
    /// Claude Code's own running total per process (keyed by its start
    /// time); the last record of each process wins.
    private var reportedByProcess: [Double: Double] = [:]

    public var reportedCost: Double { reportedByProcess.values.reduce(0, +) }

    /// Estimated cost of the subagent files that belong to this session.
    func subagentCost(in subagents: [TraceBuilder]) -> Double {
        subagents.filter { !$0.sessionIDs.isDisjoint(with: sessionIDs) }
            .reduce(0) { $0 + $1.byModel.values.reduce(0) { $0 + $1.cost } }
    }

    private let pricing: Pricing
    private var countedResponses: Set<String> = []
    private var openTools: [String: (turn: Int, tool: Int)] = [:]

    public init(pricing: Pricing) {
        self.pricing = pricing
    }

    public mutating func consume(line: Data) {
        guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { return }
        consume(object)
    }

    public mutating func consume(_ record: [String: Any]) {
        let time = (record["timestamp"] as? String).flatMap(Self.parseDate)
        let session = record["sessionId"] as? String
        if let session { sessionIDs.insert(session) }
        switch record["type"] as? String {
        case "cost-state":
            if let total = (record["totalCostUSD"] as? NSNumber)?.doubleValue {
                reportedByProcess[(record["startTime"] as? NSNumber)?.doubleValue ?? 0] = total
            }
        case "user":
            consumeUser(record, time: time, session: session)
        case "assistant":
            consumeAssistant(record, time: time, session: session, cwd: record["cwd"] as? String)
        default:
            break
        }
    }

    private mutating func consumeUser(_ record: [String: Any], time: Date?, session: String?) {
        guard let message = record["message"] as? [String: Any] else { return }
        if let blocks = message["content"] as? [[String: Any]] {
            var sawResult = false
            for block in blocks where block["type"] as? String == "tool_result" {
                sawResult = true
                guard let id = block["tool_use_id"] as? String, let at = openTools.removeValue(forKey: id) else {
                    continue
                }
                turns[at.turn].tools[at.tool].end = time
                turns[at.turn].tools[at.tool].failed = (block["is_error"] as? Bool) ?? false
                turns[at.turn].end = time
            }
            if sawResult { return }
        }
        guard record["isMeta"] as? Bool != true, let prompt = Self.promptText(message["content"]) else { return }
        turns.append(
            Turn(
                id: (record["uuid"] as? String) ?? "\(session ?? "")-\(turns.count)",
                prompt: prompt, start: time, end: time, sessionID: session))
    }

    private mutating func consumeAssistant(_ record: [String: Any], time: Date?, session: String?, cwd: String?) {
        guard let message = record["message"] as? [String: Any] else { return }
        if turns.isEmpty {
            turns.append(Turn(id: "\(session ?? "")-start", prompt: "", start: time, end: time, sessionID: session))
        }
        let index = turns.count - 1
        turns[index].end = time ?? turns[index].end

        let responseID = (message["id"] as? String) ?? (record["requestId"] as? String) ?? UUID().uuidString
        if countedResponses.insert(responseID).inserted, let raw = message["usage"] as? [String: Any] {
            let usage = TokenUsage(apiUsage: raw)
            let model = (message["model"] as? String) ?? "unknown"
            if !usage.isZero {
                let cost = pricing.cost(usage, model: model, fast: raw["speed"] as? String == "fast")
                if cost == nil { unpricedModels.insert(model) }
                turns[index].usage += usage
                turns[index].cost += cost ?? 0
                turns[index].responses += 1
                if !turns[index].models.contains(model) { turns[index].models.append(model) }
                byModel[model, default: ModelTotal(model: model, usage: TokenUsage(), cost: 0, responses: 0)].usage +=
                    usage
                byModel[model]!.cost += cost ?? 0
                byModel[model]!.responses += 1
            }
        }

        for block in (message["content"] as? [[String: Any]]) ?? [] {
            switch block["type"] as? String {
            case "tool_use":
                let id = (block["id"] as? String) ?? UUID().uuidString
                guard openTools[id] == nil else { continue }
                let name = (block["name"] as? String) ?? "tool"
                let summary = Self.toolSummary(name: name, input: block["input"] as? [String: Any] ?? [:], cwd: cwd)
                openTools[id] = (index, turns[index].tools.count)
                turns[index].tools.append(ToolCall(id: id, name: name, summary: summary, start: time))
            case "text":
                if let text = block["text"] as? String, !text.isEmpty {
                    turns[index].reply = Hooks.oneLine(text, max: 400)
                }
            default:
                break
            }
        }
    }

    /// The text of a real prompt, or nil for tool results, slash-command
    /// output and other bookkeeping Claude Code stores as user messages.
    static func promptText(_ content: Any?) -> String? {
        var text: String
        if let string = content as? String {
            text = string
        } else if let blocks = content as? [[String: Any]] {
            let parts = blocks.compactMap { block -> String? in
                switch block["type"] as? String {
                case "text": block["text"] as? String
                case "image": "[image]"
                default: nil
                }
            }
            guard !parts.isEmpty else { return nil }
            text = parts.joined(separator: " ")
        } else {
            return nil
        }
        if let range = text.range(of: "<command-name>"),
            let end = text.range(of: "</command-name>", range: range.upperBound..<text.endIndex)
        {
            text = String(text[range.upperBound..<end.lowerBound])
            let args = Self.between(text: content as? String ?? "", "<command-args>", "</command-args>")
            if let args, !args.isEmpty { text += " " + args }
        } else if text.hasPrefix("<") {
            return nil
        }
        let flat = Hooks.oneLine(text, max: 2000)
        return flat.isEmpty ? nil : flat
    }

    private static func between(text: String, _ open: String, _ close: String) -> String? {
        guard let a = text.range(of: open), let b = text.range(of: close, range: a.upperBound..<text.endIndex) else {
            return nil
        }
        return String(text[a.upperBound..<b.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func toolSummary(
        name: String, input: [String: Any], cwd: String? = nil,
        home: String = NSHomeDirectory()
    ) -> String {
        let keys = [
            "command", "file_path", "notebook_path", "path", "pattern", "url", "query", "description", "prompt",
        ]
        guard let key = keys.first(where: { !((input[$0] as? String) ?? "").isEmpty }),
            let arg = input[key] as? String
        else { return "" }
        let isPath = key.hasSuffix("path")
        return Hooks.oneLine(isPath ? shortPath(arg, cwd: cwd, home: home) : arg, max: 300)
    }

    /// Absolute paths are long and all start the same: show them relative
    /// to the agent's directory, or under `~`.
    static func shortPath(_ path: String, cwd: String?, home: String) -> String {
        if let cwd, !cwd.isEmpty {
            let base = cwd.hasSuffix("/") ? cwd : cwd + "/"
            if path.hasPrefix(base), path.count > base.count { return String(path.dropFirst(base.count)) }
        }
        let homeBase = home.hasSuffix("/") ? home : home + "/"
        if !home.isEmpty, path.hasPrefix(homeBase) { return "~/" + path.dropFirst(homeBase.count) }
        return path
    }

    // Format styles are Sendable values. A shared ISO8601DateFormatter is
    // safe on macOS but not on Linux, where traces parsed on several threads
    // crashed in its lazy setup.
    private static let dateStyle = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    private static let plainDateStyle = Date.ISO8601FormatStyle()

    static func parseDate(_ text: String) -> Date? {
        (try? dateStyle.parse(text)) ?? (try? plainDateStyle.parse(text))
    }
}

/// Compact numbers for the sidebar and inspector.
public enum TraceFormat {
    /// 950, 12.3k, 4.5M
    public static func tokens(_ n: Int) -> String {
        switch n {
        case ..<1000: "\(n)"
        case ..<10000: String(format: "%.1fk", Double(n) / 1000)
        case ..<1_000_000: "\(n / 1000)k"
        default: String(format: "%.1fM", Double(n) / 1_000_000)
        }
    }

    /// ≈$0.42, ≈$12, <$0.01
    public static func cost(_ usd: Double) -> String {
        switch usd {
        case ..<0.000_001: "$0"
        case ..<0.01: "<$0.01"
        case ..<100: String(format: "≈$%.2f", usd)
        default: String(format: "≈$%.0f", usd)
        }
    }

    /// 0.4s, 12s, 3m 05s, 2h 03m
    public static func duration(_ seconds: TimeInterval) -> String {
        switch seconds {
        case ..<10: String(format: "%.1fs", seconds)
        case ..<60: "\(Int(seconds))s"
        case ..<3600: String(format: "%dm %02ds", Int(seconds) / 60, Int(seconds) % 60)
        default: String(format: "%dh %02dm", Int(seconds) / 3600, Int(seconds) % 3600 / 60)
        }
    }
}
