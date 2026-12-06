import Foundation
import Testing

@testable import GlassmuxCore

/// Builds transcript lines shaped like the ones Codex writes (rollout JSONL).
private enum C {
    static func json(_ object: [String: Any]) -> String {
        String(data: try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]), encoding: .utf8)!
    }

    static func line(_ type: String, at time: String, _ payload: [String: Any]) -> String {
        json(["type": type, "timestamp": time, "payload": payload])
    }

    static func meta(id: String = "s1", cwd: String = "/w") -> String {
        line("session_meta", at: "2026-12-06T15:20:31.793Z", ["id": id, "session_id": id, "cwd": cwd])
    }

    static func event(_ type: String, turn: String, at time: String, _ extra: [String: Any] = [:]) -> String {
        line("event_msg", at: time, extra.merging(["type": type, "turn_id": turn]) { $1 })
    }

    static func item(_ item: [String: Any], turn: String, at time: String, startMs: Int? = nil, endMs: Int? = nil)
        -> String
    {
        var extra: [String: Any] = ["item": item]
        if let startMs { extra["started_at_ms"] = startMs }
        if let endMs { extra["completed_at_ms"] = endMs }
        return event("item_completed", turn: turn, at: time, extra)
    }

    static func prompt(_ text: String, turn: String, at time: String) -> String {
        item(
            ["type": "UserMessage", "id": "u-\(turn)", "content": [["type": "text", "text": text]]], turn: turn,
            at: time)
    }

    static func reply(_ text: String, turn: String, at time: String) -> String {
        item(
            ["type": "AgentMessage", "id": "m-\(text.hashValue)", "content": [["type": "Text", "text": text]]],
            turn: turn, at: time)
    }

    static func usage(
        response: String, turn: String, at time: String, model: String = "gpt-test",
        input: Int = 16133, cached: Int = 10368, output: Int = 13
    ) -> String {
        line(
            "token_usage_record", at: time,
            [
                "turn_id": turn, "response_id": response, "model": model,
                "usage": [
                    "input_tokens": input, "cached_input_tokens": cached, "cache_write_input_tokens": 0,
                    "output_tokens": output, "reasoning_output_tokens": 0, "total_tokens": input + output,
                ],
            ])
    }

    static func build(_ lines: [String], pricing: Pricing = .builtIn) -> CodexTraceBuilder {
        var b = CodexTraceBuilder(pricing: pricing)
        for l in lines { b.consume(line: Data(l.utf8)) }
        return b
    }
}

struct CodexTraceTests {
    @Test func aTurnHasItsPromptReplyAndEnd() {
        let b = C.build([
            C.meta(),
            C.event("task_started", turn: "t1", at: "2026-12-06T15:20:36.370Z"),
            // Codex also sends AGENTS.md as a user-role response_item; only
            // the UserMessage item is the prompt.
            C.line(
                "response_item", at: "2026-12-06T15:20:36.558Z",
                ["type": "message", "role": "user", "content": [["type": "input_text", "text": "# AGENTS.md"]]]),
            C.prompt("hi, ping", turn: "t1", at: "2026-12-06T15:20:36.607Z"),
            C.reply("Hi! What can I help you with?", turn: "t1", at: "2026-12-06T15:20:38.062Z"),
            C.event("task_complete", turn: "t1", at: "2026-12-06T15:20:38.095Z", ["completed_at": 1_796_570_438]),
        ])
        #expect(b.sessionIDs == ["s1"])
        #expect(b.turns.count == 1)
        let turn = b.turns[0]
        #expect(turn.id == "t1")
        #expect(turn.prompt == "hi, ping")
        #expect(turn.reply == "Hi! What can I help you with?")
        #expect(turn.sessionID == "s1")
        #expect(turn.end == Date(timeIntervalSince1970: 1_796_570_438))
    }

    @Test func usageCountsEachResponseOnceWithCachedInputSplitOut() {
        let b = C.build([
            C.meta(),
            C.event("task_started", turn: "t1", at: "2026-12-06T15:20:36Z"),
            C.usage(response: "r1", turn: "t1", at: "2026-12-06T15:20:37Z"),
            C.usage(response: "r1", turn: "t1", at: "2026-12-06T15:20:37Z"),
            // Running totals repeat the records: not counted again.
            C.event(
                "token_count", turn: "t1", at: "2026-12-06T15:20:38Z",
                ["info": ["total_token_usage": ["input_tokens": 99999, "output_tokens": 99999]]]),
        ])
        let usage = b.turns[0].usage
        #expect(usage == TokenUsage(input: 16133 - 10368, output: 13, cacheRead: 10368))
        #expect(b.turns[0].responses == 1)
        #expect(b.turns[0].models == ["gpt-test"])
    }

    @Test func unpricedModelsCountTokensButNoCost() {
        let lines = [
            C.meta(), C.event("task_started", turn: "t1", at: "2026-12-06T15:20:36Z"),
            C.usage(response: "r1", turn: "t1", at: "2026-12-06T15:20:37Z", input: 1_000_000, cached: 0, output: 0),
        ]
        let unpriced = AgentTrace.merge(codex: [C.build(lines)])
        #expect(unpriced.unpricedModels == ["gpt-test"])
        #expect(unpriced.costIsUnknown)
        #expect(unpriced.usage.total == 1_000_000)

        // A price from pricing.json makes it count.
        let priced = Pricing(models: ["gpt-test": ModelPrice(input: 2, output: 8, cacheRead: 0.2)])
        let trace = AgentTrace.merge(codex: [C.build(lines, pricing: priced)])
        #expect(trace.cost == 2)
        #expect(!trace.costIsUnknown)
    }

    @Test func commandsAndSearchesAreToolCalls() {
        let b = C.build([
            C.meta(cwd: "/w"),
            C.event("task_started", turn: "t1", at: "2026-12-06T15:20:36Z"),
            C.item(
                [
                    "type": "CommandExecution", "id": "e1", "status": "completed", "exit_code": 0,
                    "command": ["/opt/homebrew/bin/bash", "-lc", "rg -n codex Sources"],
                ], turn: "t1", at: "2026-12-06T15:20:37Z", startMs: 1_796_570_436_000, endMs: 1_796_570_436_500),
            C.item(
                ["type": "CommandExecution", "id": "e2", "exit_code": 1, "command": ["make", "test"]],
                turn: "t1", at: "2026-12-06T15:20:38Z"),
            C.item(
                ["type": "Extension", "kind": "web.search", "id": "e3", "query": "codex hooks"],
                turn: "t1", at: "2026-12-06T15:20:39Z"),
            C.item(
                ["type": "FileChange", "id": "e4", "changes": [["path": "/w/Sources/A.swift"]]],
                turn: "t1", at: "2026-12-06T15:20:40Z"),
            C.item(["type": "Reasoning", "id": "rs"], turn: "t1", at: "2026-12-06T15:20:40Z"),
        ])
        let tools = b.turns[0].tools
        #expect(tools.map(\.name) == ["Shell", "Shell", "web.search", "Edit"])
        #expect(tools.map(\.summary) == ["rg -n codex Sources", "make test", "codex hooks", "Sources/A.swift"])
        #expect(tools.map(\.failed) == [false, true, false, false])
        #expect(tools[0].duration == 0.5)
    }

    @Test func anInterruptedTurnStillEnds() {
        let b = C.build([
            C.meta(),
            C.event("task_started", turn: "t1", at: "2026-12-06T15:20:36Z"),
            C.prompt("check it", turn: "t1", at: "2026-12-06T15:20:36Z"),
            C.event("turn_aborted", turn: "t1", at: "2026-12-06T15:20:54Z", ["reason": "interrupted"]),
            C.event("task_started", turn: "t2", at: "2026-12-06T15:21:00Z"),
            C.prompt("again", turn: "t2", at: "2026-12-06T15:21:00Z"),
        ])
        #expect(b.turns.map(\.prompt) == ["check it", "again"])
        #expect(b.turns[0].end == TraceBuilder.parseDate("2026-12-06T15:20:54Z"))
    }

    @Test func readerFindsASessionByIdAndFollowsItsFile() throws {
        let tmp = try TempDir()
        let day = try tmp.sub("sessions/2026/12/06")
        let file = day.appendingPathComponent("rollout-2026-12-06T10-20-31-s1.jsonl")
        let other = day.appendingPathComponent("rollout-2026-12-06T10-21-00-s2.jsonl")
        try
            ([C.meta(id: "s2"), C.prompt("not mine", turn: "x", at: "2026-12-06T15:21:00Z")].joined(separator: "\n")
            + "\n").write(to: other, atomically: true, encoding: .utf8)
        try (C.meta(id: "s1") + "\n").write(to: file, atomically: true, encoding: .utf8)

        let sessions = tmp.url.appendingPathComponent("sessions")
        #expect(CodexTranscripts.file(forSession: "s1", in: sessions)?.lastPathComponent == file.lastPathComponent)
        let reader = TraceReader(scope: .codex(sessionsDir: sessions, ids: ["s1"], files: []), pricing: .builtIn)
        #expect(reader.refresh().turns.isEmpty)

        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data((C.prompt("mine", turn: "t1", at: "2026-12-06T15:20:36Z") + "\n").utf8))
        try handle.close()
        let trace = reader.refresh()
        #expect(trace.turns.map(\.prompt) == ["mine"])
        #expect(trace.sessions == 1)

        // A file the hooks named counts too, even with no id known yet.
        let named = TraceReader(scope: .codex(sessionsDir: sessions, ids: [], files: [other]), pricing: .builtIn)
        #expect(named.refresh().turns.map(\.prompt) == ["not mine"])
    }

    @Test func sessionsDirFollowsCodexHome() {
        #expect(CodexTranscripts.sessionsDir(environment: ["CODEX_HOME": "/c"]).path == "/c/sessions")
    }

    @Test func onlyGeminiHasNoTraces() {
        #expect(AgentKind.claude.hasTraces && AgentKind.codex.hasTraces && !AgentKind.gemini.hasTraces)
    }
}
