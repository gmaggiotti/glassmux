import Foundation
import Testing

@testable import GlassmuxCore

/// Builds transcript lines shaped like the ones Claude Code writes.
private enum T {
    static func json(_ object: [String: Any]) -> String {
        String(data: try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]), encoding: .utf8)!
    }

    static func prompt(_ text: String, at time: String, session: String = "s1", meta: Bool = false) -> String {
        var o: [String: Any] = [
            "type": "user", "uuid": "u-\(text.hashValue)", "timestamp": time, "sessionId": session,
            "message": ["role": "user", "content": text],
        ]
        if meta { o["isMeta"] = true }
        return json(o)
    }

    static func usage(input: Int = 10, output: Int = 100, read: Int = 1000, write: Int = 0, oneHour: Int = 0)
        -> [String: Any]
    {
        [
            "input_tokens": input, "output_tokens": output, "cache_read_input_tokens": read,
            "cache_creation_input_tokens": write,
            "cache_creation": ["ephemeral_5m_input_tokens": write - oneHour, "ephemeral_1h_input_tokens": oneHour],
        ]
    }

    static func assistant(
        id: String, at time: String, model: String = "claude-opus-5-5",
        block: [String: Any], usage: [String: Any] = usage()
    ) -> String {
        json([
            "type": "assistant", "timestamp": time, "sessionId": "s1", "uuid": UUID().uuidString,
            "message": ["id": id, "model": model, "role": "assistant", "content": [block], "usage": usage],
        ])
    }

    static func toolUse(_ id: String, _ name: String, _ input: [String: Any]) -> [String: Any] {
        ["type": "tool_use", "id": id, "name": name, "input": input]
    }

    static func toolResult(_ id: String, at time: String, error: Bool? = nil) -> String {
        var block: [String: Any] = ["type": "tool_result", "tool_use_id": id, "content": "ok"]
        if let error { block["is_error"] = error }
        return json([
            "type": "user", "timestamp": time, "sessionId": "s1", "uuid": UUID().uuidString,
            "message": ["role": "user", "content": [block]],
        ])
    }

    static func build(_ lines: [String], pricing: Pricing = .builtIn) -> TraceBuilder {
        var b = TraceBuilder(pricing: pricing)
        for line in lines { b.consume(line: Data(line.utf8)) }
        return b
    }
}

struct PricingTests {
    @Test func estimatesEachTokenKindAtItsRate() {
        // Opus 5.5: $4 in, $20 out, $0.20 cache read, writes 1.25x / 2x input.
        let usage = TokenUsage(
            input: 1_000_000, output: 1_000_000, cacheWrite5m: 1_000_000,
            cacheWrite1h: 1_000_000, cacheRead: 1_000_000)
        let cost = Pricing.builtIn.cost(usage, model: "claude-opus-5-5")!
        #expect(abs(cost - (4 + 20 + 5 + 8 + 0.2)) < 1e-9)
    }

    @Test func explicitWriteRatesAndFastMode() {
        let usage = TokenUsage(cacheWrite5m: 1_000_000, cacheWrite1h: 1_000_000)
        #expect(Pricing.builtIn.cost(usage, model: "claude-fable-5-2") == 26)
        #expect(Pricing.builtIn.cost(TokenUsage(output: 1_000_000), model: "claude-opus-5-5", fast: true) == 40)
    }

    @Test func matchesSuffixedIdsButNotOtherModels() {
        #expect(Pricing.builtIn.price(for: "claude-opus-5-5[1m]")?.input == 4)
        #expect(Pricing.builtIn.price(for: "claude-opus-5-20260101")?.input == 5)
        // "claude-opus-5-5" must not fall back to "claude-opus-5".
        #expect(Pricing.builtIn.price(for: "claude-opus-5-5")?.input == 4)
        #expect(Pricing.builtIn.price(for: "gpt-5") == nil)
        #expect(Pricing.builtIn.price(for: "<synthetic>") == nil)
    }

    @Test func haikuLongPromptsCostMore() {
        let short = Pricing.builtIn.cost(TokenUsage(input: 100_000), model: "claude-haiku-5-5")!
        let long = Pricing.builtIn.cost(TokenUsage(input: 100_001), model: "claude-haiku-5-5")!
        #expect(abs(short - 0.01) < 1e-9)
        #expect(long > short * 4.9)
    }

    @Test func overridesMergeOverTheBuiltInTable() throws {
        let tmp = try TempDir()
        let file = tmp.url.appendingPathComponent("pricing.json")
        try
            #"{"claude-opus-5-5": {"input": 1, "output": 2, "cacheRead": 0}, "my-model": {"input": 3, "output": 3, "cacheRead": 3}}"#
            .write(to: file, atomically: true, encoding: .utf8)
        let (pricing, warning) = Pricing.load(overrides: file)
        #expect(warning == nil)
        #expect(pricing.price(for: "claude-opus-5-5")?.input == 1)
        #expect(pricing.price(for: "my-model")?.output == 3)
        #expect(pricing.price(for: "claude-sonnet-5-5")?.input == 2)

        try "not json".write(to: file, atomically: true, encoding: .utf8)
        let (fallback, broken) = Pricing.load(overrides: file)
        #expect(fallback == .builtIn)
        #expect(broken != nil)
        #expect(Pricing.load(overrides: tmp.url.appendingPathComponent("missing.json")).1 == nil)
    }

    @Test func readsUsageWithAndWithoutTheCacheBreakdown() {
        let split = TokenUsage(apiUsage: T.usage(input: 1, output: 2, read: 3, write: 10, oneHour: 4))
        #expect(split == TokenUsage(input: 1, output: 2, cacheWrite5m: 6, cacheWrite1h: 4, cacheRead: 3))
        let flat = TokenUsage(apiUsage: ["input_tokens": 1, "cache_creation_input_tokens": 7])
        #expect(flat.cacheWrite5m == 7)
        #expect(flat.prompt == 8)
    }
}

struct TraceBuilderTests {
    @Test func countsUsageOncePerResponseAcrossItsBlockLines() {
        let b = T.build([
            T.prompt("fix the tests", at: "2026-11-28T10:00:00.000Z"),
            T.assistant(id: "m1", at: "2026-11-28T10:00:01.000Z", block: ["type": "thinking", "thinking": ""]),
            T.assistant(id: "m1", at: "2026-11-28T10:00:02.000Z", block: ["type": "text", "text": "Running them."]),
            T.assistant(
                id: "m1", at: "2026-11-28T10:00:03.000Z", block: T.toolUse("t1", "Bash", ["command": "swift test"])),
        ])
        #expect(b.turns.count == 1)
        let turn = b.turns[0]
        #expect(turn.prompt == "fix the tests")
        #expect(turn.responses == 1)
        #expect(turn.usage == TokenUsage(input: 10, output: 100, cacheRead: 1000))
        #expect(turn.reply == "Running them.")
        #expect(turn.tools.map(\.summary) == ["swift test"])
        #expect(turn.tools[0].failed == nil)
        // Separate steps, so Swift 6.2 on Linux can type-check them in time.
        let input: Double = 10 * 4
        let output: Double = 100 * 20
        let cacheRead: Double = 1000 * 0.2
        let expected = (input + output + cacheRead) / 1_000_000
        #expect(abs(turn.cost - expected) < 1e-12)
    }

    @Test func toolResultsCloseCallsWithDurationAndErrors() {
        let b = T.build([
            T.prompt("go", at: "2026-11-28T10:00:00Z"),
            T.assistant(id: "m1", at: "2026-11-28T10:00:01.000Z", block: T.toolUse("a", "Read", ["file_path": "/x"])),
            T.assistant(id: "m1", at: "2026-11-28T10:00:01.000Z", block: T.toolUse("b", "Bash", ["command": "false"])),
            T.toolResult("a", at: "2026-11-28T10:00:01.500Z"),
            T.toolResult("b", at: "2026-11-28T10:00:04.000Z", error: true),
        ])
        let tools = b.turns[0].tools
        #expect(tools.map(\.failed) == [false, true])
        #expect(tools[0].duration == 0.5)
        #expect(tools[1].duration == 3)
        #expect(b.turns[0].failedTools == 1)
    }

    @Test func onlyRealPromptsStartTurns() {
        let b = T.build([
            T.prompt("first", at: "2026-11-28T10:00:00Z"),
            T.prompt("Caveat: injected context", at: "2026-11-28T10:00:00Z", meta: true),
            T.prompt("<local-command-stdout>ok</local-command-stdout>", at: "2026-11-28T10:00:01Z"),
            T.prompt(
                "<command-name>/model</command-name>\n<command-args>opus</command-args>", at: "2026-11-28T10:00:02Z"),
            T.prompt("second", at: "2026-11-28T10:00:03Z"),
        ])
        #expect(b.turns.map(\.prompt) == ["first", "/model opus", "second"])
    }

    @Test func unknownModelsCountTokensButNotCost() {
        let b = T.build([
            T.prompt("hi", at: "2026-11-28T10:00:00Z"),
            T.assistant(
                id: "m1", at: "2026-11-28T10:00:01Z", model: "mystery-1", block: ["type": "text", "text": "x"]),
            T.assistant(
                id: "m2", at: "2026-11-28T10:00:02Z", model: "<synthetic>",
                block: ["type": "text", "text": "error"], usage: T.usage(input: 0, output: 0, read: 0)),
        ])
        #expect(b.unpricedModels == ["mystery-1"])
        #expect(b.turns[0].cost == 0)
        #expect(b.turns[0].usage.total == 1110)
        #expect(b.byModel.keys.sorted() == ["mystery-1"])
    }

    @Test func activityBeforeAnyPromptGetsAnUntitledTurn() {
        let b = T.build([T.assistant(id: "m1", at: "2026-11-28T10:00:01Z", block: ["type": "text", "text": "resumed"])])
        #expect(b.turns.count == 1)
        #expect(b.turns[0].prompt == "")
    }

    @Test func toolPathsAreShownRelativeToTheAgentsDirectory() {
        let home = "/Users/someone"
        let cwd = "/Users/someone/src/app"
        #expect(
            TraceBuilder.toolSummary(
                name: "Read", input: ["file_path": "/Users/someone/src/app/Sources/a.swift"], cwd: cwd, home: home)
                == "Sources/a.swift")
        #expect(
            TraceBuilder.toolSummary(name: "Read", input: ["file_path": "/Users/someone/.zshrc"], cwd: cwd, home: home)
                == "~/.zshrc")
        #expect(
            TraceBuilder.toolSummary(name: "Read", input: ["file_path": "/etc/hosts"], cwd: cwd, home: home)
                == "/etc/hosts")
        // Commands are left alone, even when they contain paths.
        #expect(
            TraceBuilder.toolSummary(
                name: "Bash", input: ["command": "cat /Users/someone/src/app/x"], cwd: cwd, home: home)
                == "cat /Users/someone/src/app/x")
    }

    @Test func garbageLinesAreIgnored() {
        let b = T.build(["", "not json", #"{"type":"mode","mode":"x"}"#, T.prompt("ok", at: "2026-11-28T10:00:00Z")])
        #expect(b.turns.map(\.prompt) == ["ok"])
    }
}

struct AgentTraceTests {
    @Test func subagentWorkFoldsIntoTheTurnThatSpawnedIt() {
        let main = T.build([
            T.prompt("one", at: "2026-11-28T10:00:00Z"),
            T.assistant(
                id: "m1", at: "2026-11-28T10:00:01Z", block: T.toolUse("t", "Agent", ["description": "explore"])),
            T.prompt("two", at: "2026-11-28T11:00:00Z"),
        ])
        let sub = T.build([
            T.prompt("explore the repo", at: "2026-11-28T10:00:02Z"),
            T.assistant(
                id: "s1", at: "2026-11-28T10:00:03Z", model: "claude-haiku-5-5",
                block: T.toolUse("g", "Grep", ["pattern": "TODO"])),
        ])
        let trace = AgentTrace.merge(main: [main], subagents: [sub])
        #expect(trace.turns.map(\.prompt) == ["one", "two"])
        #expect(trace.turns[0].subagents == 1)
        #expect(trace.turns[0].tools.map(\.name) == ["Agent", "Grep"])
        #expect(trace.turns[0].tools.map(\.subagent) == [false, true])
        #expect(trace.turns[0].responses == 2)
        #expect(Set(trace.byModel.map(\.model)) == ["claude-opus-5-5", "claude-haiku-5-5"])
        #expect(trace.toolCalls == 2)
        #expect(trace.prompts == 2)
        #expect(abs(trace.cost - trace.turns.reduce(0) { $0 + $1.cost }) < 1e-12)
        #expect(abs(trace.cost - trace.estimatedCost) < 1e-12)
    }

    @Test func prefersClaudeCodesOwnTotalWhenItIsHigher() {
        let lines = [
            T.prompt("hi", at: "2026-11-28T10:00:00Z"),
            T.assistant(id: "m1", at: "2026-11-28T10:00:01Z", block: ["type": "text", "text": "x"]),
        ]
        let estimate = T.build(lines).byModel.values.reduce(0) { $0 + $1.cost }
        // Two processes (a resume): the last record of each counts.
        let reported = T.build(
            lines + [
                T.json(["type": "cost-state", "sessionId": "s1", "startTime": 1, "totalCostUSD": 0.5]),
                T.json(["type": "cost-state", "sessionId": "s1", "startTime": 1, "totalCostUSD": 1.0]),
                T.json(["type": "cost-state", "sessionId": "s1", "startTime": 2, "totalCostUSD": 0.25]),
            ])
        let withReport = AgentTrace.merge(main: [reported], subagents: [])
        #expect(withReport.cost == 1.25)
        #expect(withReport.usesReportedCost)
        #expect(abs(withReport.estimatedCost - estimate) < 1e-12)

        let lower = T.build(
            lines + [T.json(["type": "cost-state", "sessionId": "s1", "startTime": 1, "totalCostUSD": 0.0])])
        let withoutReport = AgentTrace.merge(main: [lower], subagents: [])
        #expect(abs(withoutReport.cost - estimate) < 1e-12)
        #expect(!withoutReport.usesReportedCost)
    }

    @Test func sessionsAreOrderedByTime() {
        let later = T.build([T.prompt("later", at: "2026-11-28T12:00:00Z")])
        let earlier = T.build([T.prompt("earlier", at: "2026-11-28T09:00:00Z")])
        let trace = AgentTrace.merge(main: [later, earlier], subagents: [])
        #expect(trace.turns.map(\.prompt) == ["earlier", "later"])
        #expect(trace.sessions == 2)
    }
}

struct TraceReaderTests {
    @Test func readsIncrementallyAndWaitsForPartialLines() throws {
        let tmp = try TempDir()
        let dir = try tmp.sub("project")
        let file = dir.appendingPathComponent("s1.jsonl")
        try (T.prompt("one", at: "2026-11-28T10:00:00Z") + "\n").write(to: file, atomically: true, encoding: .utf8)
        let reader = TraceReader(scope: .allSessions(dir), pricing: .builtIn)
        #expect(reader.refresh().turns.map(\.prompt) == ["one"])

        // Half a line: not consumed yet.
        let next = T.prompt("two", at: "2026-11-28T10:01:00Z")
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(next.prefix(20).utf8))
        #expect(reader.refresh().turns.map(\.prompt) == ["one"])
        try handle.write(contentsOf: Data((next.dropFirst(20) + "\n").utf8))
        try handle.close()
        #expect(reader.refresh().turns.map(\.prompt) == ["one", "two"])
        // Nothing new: same result, nothing counted twice.
        #expect(reader.refresh().turns.map(\.prompt) == ["one", "two"])
    }

    @Test func picksUpSubagentsAndCanLimitToSessions() throws {
        let tmp = try TempDir()
        let dir = try tmp.sub("project")
        try (T.prompt("mine", at: "2026-11-28T10:00:00Z") + "\n").write(
            to: dir.appendingPathComponent("a.jsonl"), atomically: true, encoding: .utf8)
        try (T.prompt("theirs", at: "2026-11-28T10:00:00Z") + "\n").write(
            to: dir.appendingPathComponent("b.jsonl"), atomically: true, encoding: .utf8)
        let subDir = dir.appendingPathComponent("a/subagents")
        try FileManager.default.createDirectory(at: subDir, withIntermediateDirectories: true)
        try
            ([
                T.prompt("sub", at: "2026-11-28T10:00:01Z"),
                T.assistant(id: "x", at: "2026-11-28T10:00:02Z", block: T.toolUse("g", "Glob", ["pattern": "*.swift"])),
            ]
            .joined(separator: "\n") + "\n").write(
                to: subDir.appendingPathComponent("agent-1.jsonl"), atomically: true, encoding: .utf8)

        let all = TraceReader(scope: .allSessions(dir), pricing: .builtIn).refresh()
        #expect(all.turns.map(\.prompt).sorted() == ["mine", "theirs"])
        let mine = TraceReader(scope: .sessions(dir, ids: ["a"]), pricing: .builtIn).refresh()
        #expect(mine.turns.map(\.prompt) == ["mine"])
        #expect(mine.turns[0].tools.map(\.summary) == ["*.swift"])
    }

    @Test func projectDirMatchesClaudeCodesNaming() {
        let env = ["CLAUDE_CONFIG_DIR": "/cfg"]
        #expect(
            ClaudeTranscripts.projectDir(
                for: URL(fileURLWithPath: "/Users/me/.glassmux/worktrees/app/agent-1"), environment: env
            ).path
                == "/cfg/projects/-Users-me--glassmux-worktrees-app-agent-1")
        #expect(
            ClaudeTranscripts.projectDir(for: URL(fileURLWithPath: "/tmp/claude-501/x_y"), environment: env)
                .lastPathComponent
                == "-tmp-claude-501-x-y")
    }
}

struct TraceFormatTests {
    @Test func compactNumbers() {
        #expect(TraceFormat.tokens(950) == "950")
        #expect(TraceFormat.tokens(12345) == "12k")
        #expect(TraceFormat.tokens(1234) == "1.2k")
        #expect(TraceFormat.tokens(4_500_000) == "4.5M")
        #expect(TraceFormat.cost(0) == "$0")
        #expect(TraceFormat.cost(0.004) == "<$0.01")
        #expect(TraceFormat.cost(0.4213) == "≈$0.42")
        #expect(TraceFormat.cost(123.4) == "≈$123")
        #expect(TraceFormat.duration(0.42) == "0.4s")
        #expect(TraceFormat.duration(185) == "3m 05s")
    }

    @Test func durationsAcrossSecondsMinutesAndHours() {
        // Under 10 s keeps a decimal; from 10 s it's whole seconds.
        #expect(TraceFormat.duration(0) == "0.0s")
        #expect(TraceFormat.duration(9.4) == "9.4s")
        #expect(TraceFormat.duration(10) == "10s")
        #expect(TraceFormat.duration(59.9) == "59s")
        #expect(TraceFormat.duration(60) == "1m 00s")
        #expect(TraceFormat.duration(3599) == "59m 59s")
        // From an hour on, seconds are dropped.
        #expect(TraceFormat.duration(3599.9) == "59m 59s")
        #expect(TraceFormat.duration(3600) == "1h 00m")
        #expect(TraceFormat.duration(7384) == "2h 03m")
        #expect(TraceFormat.duration(90000) == "25h 00m")
    }
}

struct TraceDateTests {
    @Test func parsesTimestampsWithAndWithoutFractionalSeconds() {
        let withFraction = TraceBuilder.parseDate("2026-11-20T10:00:00.250Z")
        let plain = TraceBuilder.parseDate("2026-11-20T10:00:00Z")
        #expect(plain != nil)
        #expect(withFraction?.timeIntervalSince(plain!) == 0.25)
        #expect(TraceBuilder.parseDate("not a date") == nil)
    }

    // Traces are read off the main thread. A shared ISO8601DateFormatter
    // crashed here on Linux.
    @Test func parsesSafelyFromManyThreadsAtOnce() async {
        let parsed = await withTaskGroup(of: Bool.self) { group in
            for i in 0..<200 {
                group.addTask {
                    TraceBuilder.parseDate("2026-11-20T10:00:\(String(format: "%02d", i % 60)).5Z") != nil
                }
            }
            return await group.reduce(0) { $0 + ($1 ? 1 : 0) }
        }
        #expect(parsed == 200)
    }
}
