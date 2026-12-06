import Foundation
import Testing

@testable import GlassmuxCore

struct AgentKindTests {
    let id = "0f3c1a2e-7b4d-4c1e-9a55-2b6f1d0e8c41"

    @Test func recognizesAgentsByTheirProgram() {
        #expect(AgentKind(command: "claude") == .claude)
        #expect(AgentKind(command: "claude --model opus") == .claude)
        #expect(AgentKind(command: "/opt/homebrew/bin/codex --full-auto") == .codex)
        #expect(AgentKind(command: "gemini") == .gemini)
        #expect(AgentKind(command: "aider --model sonnet") == nil)
        #expect(AgentKind(command: "claudette") == nil)
        #expect(AgentKind(command: "") == nil)
        #expect(AgentWorkspace.isClaude("claude --model x"))
        #expect(!AgentWorkspace.isClaude("codex"))
    }

    @Test func onlyClaudeCodeTakesAConversationIDUpFront() {
        #expect(AgentKind.claude.choosesConversationID)
        #expect(!AgentKind.codex.choosesConversationID)
        #expect(!AgentKind.gemini.choosesConversationID)
    }

    @Test func customCommandLinesThatPickTheirOwnConversation() {
        #expect(AgentWorkspace.choosesOwnConversation("codex resume --last"))
        #expect(AgentWorkspace.choosesOwnConversation("codex exec 'run the tests'"))
        #expect(!AgentWorkspace.choosesOwnConversation("codex --model o3"))
        #expect(AgentWorkspace.choosesOwnConversation("gemini -r latest"))
        #expect(AgentWorkspace.choosesOwnConversation("gemini --resume=3"))
        #expect(!AgentWorkspace.choosesOwnConversation("gemini --model pro"))
        #expect(!AgentWorkspace.choosesOwnConversation("aider --resume"))
    }

    // MARK: Codex

    @Test func codexGetsItsHooksAndPromptOnTheCommandLine() {
        let c = AgentWorkspace.agentCommand(agent: "codex --model o3", prompt: "fix it", cli: "/A/glassmux-cli")
        let line = String(c.prefix(upTo: c.firstIndex(of: ";")!))
        #expect(line.hasPrefix("codex --model o3 -c 'hooks.SessionStart="))
        #expect(line.hasSuffix(" 'fix it'"))
        for event in Hooks.codexEvents {
            #expect(
                line.contains(
                    #"-c 'hooks.\#(event)=[{hooks=[{type="command",command="/A/glassmux-cli hook"}]}]'"#),
                "\(event)")
        }
    }

    @Test func codexResumesWithItsSubcommandAndNoPrompt() {
        let c = AgentWorkspace.agentCommand(
            agent: "codex --model o3", prompt: "fix it", cli: "g", conversation: .resume(id: id))
        #expect(c.hasPrefix("codex resume \(id) -c "))
        #expect(c.contains(" --model o3;"), "the user's options come after the subcommand")
        #expect(!c.contains("fix it"))
        let latest = AgentWorkspace.agentCommand(agent: "codex", prompt: nil, cli: "g", conversation: .continueLatest)
        #expect(latest.hasPrefix("codex resume --last -c "))
    }

    @Test func codexCommandsThatPickTheirConversationAreLeftAlone() {
        let c = AgentWorkspace.agentCommand(
            agent: "codex resume --last", prompt: nil, cli: "g", conversation: .resume(id: id))
        #expect(c.hasPrefix("codex resume --last -c "))
        #expect(!c.contains(id))
    }

    @Test func codexHookCommandsAreValidTOMLStrings() {
        #expect(Hooks.tomlString(#"/My "Apps"/g\x"#) == #""/My \"Apps\"/g\\x""#)
        #expect(Hooks.tomlString("a\nb\u{1}") == #""a\nb\u0001""#)
        // A path with spaces is shell-quoted inside, then the whole override
        // is shell-quoted again; the shell undoes the outer layer.
        let c = AgentWorkspace.agentCommand(agent: "codex", prompt: nil, cli: "/My Apps/g")
        #expect(c.contains(#"command="'\''/My Apps/g'\'' hook""#))
    }

    // MARK: Gemini

    @Test func geminiGetsItsPromptInteractively() {
        let c = AgentWorkspace.agentCommand(agent: "gemini", prompt: "fix 'it'", cli: "g")
        #expect(c.hasPrefix(#"gemini -i 'fix '\''it'\'''; "#))
        #expect(AgentWorkspace.agentCommand(agent: "gemini", prompt: nil, cli: "g").hasPrefix("gemini; "))
    }

    @Test func geminiResumesItsSessionAndNotThePrompt() {
        let c = AgentWorkspace.agentCommand(
            agent: "gemini --model pro", prompt: "x", cli: "g", conversation: .resume(id: id))
        #expect(c.hasPrefix("gemini --model pro --resume \(id); "))
        let latest = AgentWorkspace.agentCommand(agent: "gemini", prompt: "x", cli: "g", conversation: .continueLatest)
        #expect(latest.hasPrefix("gemini --resume latest; "))
    }

    @Test func prepareGivesCodexTheBrowserSkillAndExcludesIt() throws {
        let tmp = try TempDir()
        let repo = try makeRepo(in: tmp)
        let p = try AgentWorkspace.prepare(
            name: "c1", agent: "codex", from: repo, worktree: true, paths: tmp.paths, cli: "/A/glassmux-cli")
        let skill = try String(contentsOf: p.dir.appendingPathComponent(BrowserSkill.codexPath), encoding: .utf8)
        #expect(skill.hasPrefix("---\nname: glassmux-browser\n"))
        #expect(skill.contains("/A/glassmux-cli browser"))
        #expect(skill.contains("permission denied"), "tells a sandboxed agent what a blocked socket looks like")
        #expect(Git.dirtySummary(p.dir) == nil, "excluded, so the worktree starts clean")
        // Codex's hooks are on its command line, and it reads no Claude files.
        #expect(!FileManager.default.fileExists(atPath: p.dir.appendingPathComponent(Hooks.settingsPath).path))
        #expect(!FileManager.default.fileExists(atPath: p.dir.appendingPathComponent(BrowserSkill.path).path))
    }

    @Test func prepareWiresGeminiHooksAndExcludesThem() throws {
        let tmp = try TempDir()
        let repo = try makeRepo(in: tmp)
        let p = try AgentWorkspace.prepare(
            name: "g1", agent: "gemini", from: repo, worktree: true, paths: tmp.paths, cli: "/A/glassmux-cli")
        let data = try Data(contentsOf: p.dir.appendingPathComponent(Hooks.geminiSettingsPath))
        let settings = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let hooks = try #require(settings["hooks"] as? [String: Any])
        #expect(Set(hooks.keys) == Set(Hooks.geminiEvents))
        let tool = try #require((hooks["BeforeTool"] as? [[String: Any]])?.first)
        #expect(tool["matcher"] as? String == "*")
        let hook = try #require((tool["hooks"] as? [[String: Any]])?.first)
        #expect(hook["command"] as? String == "/A/glassmux-cli hook --agent g1 --reply-json")
        #expect(hook["name"] as? String == "glassmux")
        #expect(Git.dirtySummary(p.dir) == nil, "excluded, so the worktree starts clean")
        // No Claude files for a Gemini agent.
        #expect(!FileManager.default.fileExists(atPath: p.dir.appendingPathComponent(Hooks.settingsPath).path))
    }

    @Test func prepareLeavesATrackedGeminiSettingsFileAlone() throws {
        let tmp = try TempDir()
        let repo = try makeRepo(in: tmp)
        let settings = repo.appendingPathComponent(Hooks.geminiSettingsPath)
        try FileManager.default.createDirectory(
            at: settings.deletingLastPathComponent(), withIntermediateDirectories: true)
        let team = #"{"theme": "Default"}"# + "\n"
        try team.write(to: settings, atomically: true, encoding: .utf8)
        try git(repo, "add", Hooks.geminiSettingsPath)
        try git(repo, "commit", "-q", "-m", "team gemini settings")

        let p = try AgentWorkspace.prepare(
            name: "g2", agent: "gemini", from: repo, worktree: true, paths: tmp.paths, cli: "g")
        let after = try String(contentsOf: p.dir.appendingPathComponent(Hooks.geminiSettingsPath), encoding: .utf8)
        #expect(after == team)
        #expect(Git.dirtySummary(p.dir) == nil)
    }

    @Test func codexPrepareWritesNoFiles() throws {
        let tmp = try TempDir()
        let repo = try makeRepo(in: tmp)
        let p = try AgentWorkspace.prepare(
            name: "c1", agent: "codex", from: repo, worktree: true, paths: tmp.paths, cli: "g")
        for path in [Hooks.settingsPath, Hooks.geminiSettingsPath, ".codex"] {
            #expect(!FileManager.default.fileExists(atPath: p.dir.appendingPathComponent(path).path), "\(path)")
        }
    }
}

struct AgentHookEventTests {
    @Test func codexEvents() {
        var u = Hooks.interpret([
            "hook_event_name": "PermissionRequest", "session_id": "s1",
            "tool_name": "Bash", "tool_input": ["command": "rm -rf build"],
        ])
        #expect(u.status == .waiting)
        #expect(u.detail == "needs permission: Bash: rm -rf build")
        #expect(u.sessionID == "s1")
        u = Hooks.interpret(["hook_event_name": "Interrupt"])
        #expect(u.status == .idle)
        #expect(u.detail == "interrupted")
        u = Hooks.interpret(["hook_event_name": "SubagentStart"])
        #expect(u.status == nil)
    }

    @Test func geminiEvents() {
        var u = Hooks.interpret(["hook_event_name": "BeforeAgent", "prompt": "add tests"])
        #expect(u.status == .working)
        #expect(u.detail == "prompt: add tests")
        u = Hooks.interpret([
            "hook_event_name": "BeforeTool", "tool_name": "read_file",
            "tool_input": ["absolute_path": "/w/a.swift"],
        ])
        #expect(u.status == .working)
        #expect(u.detail == "read_file: /w/a.swift")
        u = Hooks.interpret(["hook_event_name": "AfterTool", "tool_name": "read_file"])
        #expect(u.status == nil)
        u = Hooks.interpret([
            "hook_event_name": "Notification", "notification_type": "ToolPermission",
            "message": "Allow run_shell_command?",
        ])
        #expect(u.status == .waiting)
        #expect(!u.logOnly)
        u = Hooks.interpret(["hook_event_name": "AfterAgent", "prompt_response": "done"])
        #expect(u.status == .idle)
        u = Hooks.interpret(["hook_event_name": "SessionEnd", "reason": "exit"])
        #expect(u.status == .exited)
    }
}
