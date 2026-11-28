import Foundation
import Testing

@testable import GlassmuxCore

struct HooksTests {
    @Test func interpretsToolAndNotificationEvents() {
        var u = Hooks.interpret([
            "hook_event_name": "PreToolUse",
            "tool_name": "Bash",
            "tool_input": ["command": "cargo   test\n --all"],
        ])
        #expect(u.status == .working)
        #expect(u.detail == "Bash: cargo test --all")

        u = Hooks.interpret([
            "hook_event_name": "Notification",
            "message": "Claude needs your permission to use Bash",
        ])
        #expect(u.status == .waiting)

        u = Hooks.interpret(["hook_event_name": "Stop"])
        #expect(u.status == .idle)

        u = Hooks.interpret([
            "hook_event_name": "PostToolUse",
            "tool_name": "Edit",
            "tool_input": ["file_path": "src/a.rs"],
        ])
        #expect(u.status == nil)
        #expect(u.detail == "done: Edit: src/a.rs")
    }

    @Test func onlyBlockingNotificationsMeanWaiting() {
        func notification(_ type: String?, _ message: String = "Claude needs your permission to use Bash")
            -> HookUpdate
        {
            var payload: [String: Any] = ["hook_event_name": "Notification", "message": message]
            if let type { payload["notification_type"] = type }
            return Hooks.interpret(payload)
        }
        for type in ["permission_prompt", "elicitation_dialog", "elicitation_url_dialog", "agent_needs_input"] {
            let u = notification(type)
            #expect(u.status == .waiting, "\(type)")
            #expect(!u.logOnly)
        }
        // A finished agent left alone for a minute: still idle, not blocked.
        let idle = notification("idle_prompt", "Claude is waiting for your input")
        #expect(idle.status == nil)
        #expect(idle.logOnly)
        #expect(idle.detail == "Claude is waiting for your input")
        #expect(notification("auth_success", "Login successful").logOnly)
        // A type glassmux doesn't know yet might be a block: say so.
        #expect(notification("something_new").status == .waiting)
        // Older Claude Code sends no type; recognize the idle reminder by text.
        #expect(notification(nil).status == .waiting)
        #expect(notification(nil, "Claude is waiting for your input").logOnly)
    }

    @Test func theUICallsWaitingBlocked() {
        #expect(AgentStatus.waiting.label == "blocked")
        #expect(AgentStatus.idle.label == "idle")
        #expect(AgentStatus(parsing: "waiting") == .waiting)  // the CLI name is unchanged
    }

    @Test func garbageInputNeverFails() {
        let u = Hooks.interpret(json: Data("not json".utf8))
        #expect(u == HookUpdate(status: nil, kind: "unknown", detail: ""))
    }

    @Test func parsesRawJSON() {
        let u = Hooks.interpret(json: Data(#"{"hook_event_name":"SessionEnd"}"#.utf8))
        #expect(u.status == .exited)
        #expect(u.kind == "SessionEnd")
    }

    @Test func truncatesLongDetails() {
        let long = String(repeating: "x", count: 500)
        let cut = Hooks.oneLine(long, max: 10)
        #expect(cut.count == 10)
        #expect(cut.hasSuffix("…"))
    }

    @Test func mergeKeepsUserHooksAndIsIdempotent() throws {
        let start: [String: Any] = [
            "permissions": ["allow": ["Bash(ls)"]],
            "hooks": ["Stop": [["hooks": [["type": "command", "command": "say done"]]]]],
        ]
        var s = Hooks.mergeHooks(start, hookCommand: "/bin/glassmux hook --workspace a")
        s = Hooks.mergeHooks(s, hookCommand: "/new/glassmux hook --workspace a")

        let allow = (s["permissions"] as? [String: Any])?["allow"] as? [String]
        #expect(allow == ["Bash(ls)"])
        let hooks = try #require(s["hooks"] as? [String: Any])
        let stop = try #require(hooks["Stop"] as? [[String: Any]])
        #expect(stop.count == 2, "user hook kept, glassmux hook not duplicated")
        #expect(command(of: stop[0]) == "say done")
        #expect(command(of: stop[1]) == "/new/glassmux hook --workspace a")
        #expect(stop[1]["matcher"] == nil)
        let pre = try #require(hooks["PreToolUse"] as? [[String: Any]])
        #expect(pre[0]["matcher"] as? String == "*")
    }

    @Test func installsIntoSettingsFile() throws {
        let tmp = try TempDir()
        try Hooks.installClaudeHooks(in: tmp.url, hookCommand: "glassmux hook --workspace t")
        try Hooks.installClaudeHooks(in: tmp.url, hookCommand: "glassmux hook --workspace t")
        let data = try Data(contentsOf: tmp.url.appendingPathComponent(Hooks.settingsPath))
        let v = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let hooks = try #require(v["hooks"] as? [String: Any])
        #expect(hooks.count == Hooks.claudeEvents.count)
        #expect((hooks["Stop"] as? [Any])?.count == 1)
    }

    @Test func refusesToOverwriteInvalidSettings() throws {
        let tmp = try TempDir()
        let dir = try tmp.sub(".claude")
        let file = dir.appendingPathComponent("settings.local.json")
        try "{ broken".write(to: file, atomically: true, encoding: .utf8)
        #expect(throws: GlassmuxError.self) {
            try Hooks.installClaudeHooks(in: tmp.url, hookCommand: "glassmux hook --workspace t")
        }
        #expect(try String(contentsOf: file, encoding: .utf8) == "{ broken")
    }

    private func command(of group: [String: Any]) -> String? {
        ((group["hooks"] as? [[String: Any]])?.first)?["command"] as? String
    }
}
