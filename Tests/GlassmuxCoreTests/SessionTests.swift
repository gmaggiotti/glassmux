import Foundation
import Testing

@testable import GlassmuxCore

struct SessionTests {
    func launch(_ dir: String) -> AgentLaunch {
        AgentLaunch(
            agent: "claude", prompt: "fix it",
            workdir: .init(
                dir: URL(fileURLWithPath: dir), repo: URL(fileURLWithPath: "/src/app"),
                branch: "glassmux/a"))
    }

    /// Two workspaces: a plain shell, and one with an agent beside a shell,
    /// a custom divider ratio, focus on the shell.
    func sample() -> (WorkspaceList, [PaneID: String]) {
        var list = WorkspaceList()
        let (_, s1) = list.add(name: "notes")
        let (_, a1) = list.add(name: "a", agent: launch("/wt/app/a"))
        let s2 = list.splitFocused(.right)!
        list.setRatio(0.3, at: [], in: list.selectedID!)
        list.focus(pane: s2)
        return (list, [s1: "/Users/me", a1: "/wt/app/a", s2: "/wt/app/a/src"])
    }

    @Test func roundTripsThroughAFile() throws {
        let (list, dirs) = sample()
        let snapshot = SessionSnapshot(list: list, directory: { dirs[$0] })
        let tmp = try TempDir()
        let url = tmp.url.appendingPathComponent("session.json")
        try snapshot.save(to: url)
        let loaded = try #require(SessionSnapshot.load(from: url))
        #expect(loaded.workspaces == snapshot.workspaces)
        #expect(loaded.selectedIndex == 1)
    }

    @Test func restoreRebuildsLayoutFocusDirectoriesAndAgents() {
        let (list, dirs) = sample()
        let snapshot = SessionSnapshot(list: list, directory: { dirs[$0] })
        var fresh = WorkspaceList()
        let panes = fresh.restore(snapshot)

        #expect(fresh.workspaces.map(\.name) == ["notes", "a"])
        #expect(fresh.selected?.name == "a")
        let ws = fresh.selected!
        guard case let .split(.right, ratio, _, _) = ws.tree else {
            Issue.record("layout lost")
            return
        }
        #expect(ratio == 0.3)
        #expect(panes.count == 3)
        // Focus is on the shell pane, which kept its directory.
        #expect(panes.first { $0.pane == ws.focused }?.directory == "/wt/app/a/src")
        // The agent is back, marked as not running.
        let agentPane = try? #require(panes.first { $0.agent != nil })
        #expect(agentPane?.agent?.name == "a")
        #expect(agentPane?.agent?.launch.workdir.branch == "glassmux/a")
        #expect(agentPane?.agent?.status.status == .exited)
        #expect(fresh.agent(named: "a")?.pane == agentPane?.pane)
        // New panes get fresh ids after restore.
        let next = fresh.splitFocused(.down)!
        #expect(!panes.map(\.pane).contains(next))
    }

    @Test func badOrForeignFilesAreIgnored() throws {
        let tmp = try TempDir()
        let url = tmp.url.appendingPathComponent("session.json")
        #expect(SessionSnapshot.load(from: url) == nil, "missing")
        try "garbage".write(to: url, atomically: true, encoding: .utf8)
        #expect(SessionSnapshot.load(from: url) == nil, "corrupt")
        var future = SessionSnapshot(list: sample().0, directory: { _ in nil })
        future.version = 99
        try future.save(to: url)
        #expect(SessionSnapshot.load(from: url) == nil, "newer format")
    }

    @Test func restoreSkipsNameClashes() {
        let (list, dirs) = sample()
        let snapshot = SessionSnapshot(list: list, directory: { dirs[$0] })
        var fresh = WorkspaceList()
        fresh.add(name: "notes")
        _ = fresh.restore(snapshot)
        #expect(fresh.workspaces.map(\.name) == ["notes", "a"])
    }

    @Test func restartMarksTheAgentStarting() {
        var list = WorkspaceList()
        let (_, pane) = list.add(name: "a", agent: launch("/wt"))
        list.report(target: "a", status: .exited, detail: "agent exited")
        list.markAgentStarting(pane)
        #expect(list.agent(named: "a")?.agent.status.status == .starting)
    }
}

struct ConversationResumeTests {
    let id = "0f3c1a2e-7b4d-4c1e-9a55-2b6f1d0e8c41"

    @Test func customCommandsThatPickAConversationGetNoSessionId() {
        #expect(AgentWorkspace.choosesOwnConversation("claude --continue"))
        #expect(AgentWorkspace.choosesOwnConversation("claude -r abc"))
        #expect(AgentWorkspace.choosesOwnConversation("claude --session-id=abc"))
        #expect(!AgentWorkspace.choosesOwnConversation("claude --model sonnet"))
        let c = AgentWorkspace.agentCommand(
            agent: "claude --continue", prompt: nil, cli: "g", conversation: .new(id: "x"))
        #expect(c.hasPrefix("claude --continue;"))
    }

    @Test func newClaudeAgentsGetASessionIDAndTheirPrompt() {
        let c = AgentWorkspace.agentCommand(agent: "claude", prompt: "fix it", cli: "g", conversation: .new(id: id))
        #expect(c.hasPrefix("claude --session-id \(id) 'fix it';"))
    }

    @Test func resumeUsesTheIDAndDoesNotResendThePrompt() {
        let c = AgentWorkspace.agentCommand(
            agent: "claude --model opus", prompt: "fix it", cli: "g",
            conversation: .resume(id: id))
        #expect(c.hasPrefix("claude --model opus --resume \(id);"))
        #expect(!c.contains("fix it"))
        let latest = AgentWorkspace.agentCommand(agent: "claude", prompt: "x", cli: "g", conversation: .continueLatest)
        #expect(latest.hasPrefix("claude --continue;"))
    }

    @Test func unknownAgentsIgnoreConversations() {
        let c = AgentWorkspace.agentCommand(agent: "aider", prompt: "p", cli: "g", conversation: .resume(id: id))
        #expect(c.hasPrefix("aider p;"))
        let launch = AgentLaunch(agent: "aider", prompt: nil, workdir: .init(dir: URL(fileURLWithPath: "/w")))
        var list = WorkspaceList()
        list.add(name: "a", agent: launch, sessionID: id)
        #expect(list.agent(named: "a")?.agent.resumeConversation == nil, "restarts instead")
    }

    @Test func codexAndGeminiResumeTheConversationTheirHooksReported() {
        for agent in ["codex", "gemini --model pro"] {
            var list = WorkspaceList()
            let launch = AgentLaunch(agent: agent, prompt: nil, workdir: .init(dir: URL(fileURLWithPath: "/w")))
            list.add(name: "a", agent: launch)
            #expect(list.agent(named: "a")?.agent.resumeConversation == .continueLatest, "\(agent)")
            list.setSessionID(id, forAgent: "a")
            #expect(list.agent(named: "a")?.agent.resumeConversation == .resume(id: id), "\(agent)")
        }
    }

    @Test func hooksReportTheSessionIDAndItIsTracked() {
        let u = Hooks.interpret([
            "hook_event_name": "SessionStart", "session_id": "abc",
            "transcript_path": "/home/.claude/projects/-w/abc.jsonl",
        ])
        #expect(u.sessionID == "abc")
        #expect(u.transcriptPath == "/home/.claude/projects/-w/abc.jsonl")
        #expect(Hooks.interpret(["hook_event_name": "Stop", "transcript_path": ""]).transcriptPath == nil)
        var list = WorkspaceList()
        let launch = AgentLaunch(agent: "claude", prompt: nil, workdir: .init(dir: URL(fileURLWithPath: "/w")))
        list.add(name: "a", agent: launch, sessionID: id)
        #expect(list.agent(named: "a")?.agent.resumeConversation == .resume(id: id))
        list.setSessionID("after-clear", forAgent: "a")
        #expect(list.agent(named: "a")?.agent.resumeConversation == .resume(id: "after-clear"))
    }

    @Test func agentsWithoutAnIDContinueTheLatestConversation() {
        var list = WorkspaceList()
        let launch = AgentLaunch(agent: "claude", prompt: nil, workdir: .init(dir: URL(fileURLWithPath: "/w")))
        list.add(name: "old", agent: launch)
        #expect(list.agent(named: "old")?.agent.resumeConversation == .continueLatest)
    }

    @Test func theSessionIDSurvivesARestart() {
        var list = WorkspaceList()
        let launch = AgentLaunch(agent: "claude", prompt: nil, workdir: .init(dir: URL(fileURLWithPath: "/w")))
        list.add(name: "a", agent: launch, sessionID: id)
        var fresh = WorkspaceList()
        _ = fresh.restore(SessionSnapshot(list: list, directory: { _ in nil }))
        #expect(fresh.agent(named: "a")?.agent.sessionID == id)
    }
}

struct InheritedEnvironmentTests {
    @Test func removesParentClaudeSessionMarkersButKeepsConfiguration() {
        let env = [
            "CLAUDECODE": "1", "CLAUDE_CODE_CHILD_SESSION": "1", "CLAUDE_CODE_SESSION_ID": "x",
            "CLAUDE_CODE_MESSAGING_TOKEN": "secret", "CLAUDE_PID": "42", "CLAUDE_CODE_ENTRYPOINT": "cli",
            "CLAUDE_CODE_USE_BEDROCK": "1", "ANTHROPIC_API_KEY": "k", "PATH": "/bin", "HOME": "/Users/me",
        ]
        #expect(
            InheritedEnvironment.namesToRemove(from: env) == [
                "CLAUDECODE", "CLAUDE_CODE_CHILD_SESSION", "CLAUDE_CODE_ENTRYPOINT",
                "CLAUDE_CODE_MESSAGING_TOKEN", "CLAUDE_CODE_SESSION_ID", "CLAUDE_PID",
            ])
    }
}

/// The shell left open after an agent exits loads libghostty's shell
/// integration the way libghostty would. Runs the real snippet under
/// /bin/sh with a fake shell that prints what it was started with.
struct FallbackShellTests {
    let tmp: TempDir
    let resources: URL

    init() throws {
        tmp = try TempDir()
        resources = try tmp.sub("resources")
    }

    /// Fake integration scripts, so the snippet finds them.
    func installScripts() throws {
        let si = resources.appendingPathComponent("shell-integration")
        for file in ["bash/ghostty.bash", "zsh/.zshenv"] {
            let url = si.appendingPathComponent(file)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try "".write(to: url, atomically: true, encoding: .utf8)
        }
    }

    /// Runs the tail of `agentCommand` with `$SHELL` set to a fake shell
    /// named `shell`, and returns what that shell saw.
    func run(shell: String, env: [String: String] = [:]) throws -> [String: String] {
        let bin = try tmp.sub("bin-\(shell)")
        let fake = bin.appendingPathComponent(shell)
        let vars = [
            "ENV", "HISTFILE", "ZDOTDIR", "GHOSTTY_BASH_INJECT", "GHOSTTY_BASH_ENV",
            "GHOSTTY_BASH_UNEXPORT_HISTFILE", "GHOSTTY_ZSH_ZDOTDIR",
        ]
        // As bash, it answers the version check: 5, or 3 when FAKE_OLD_BASH is set.
        let script =
            "#!/bin/sh\nif [ \"$1\" = -c ]; then [ -z \"$FAKE_OLD_BASH\" ]; exit; fi\necho \"args=$*\"\n"
            + vars.map { "printenv \($0) >/dev/null && echo \"\($0)=$(printenv \($0))\"\n" }.joined()
        try script.write(to: fake, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)

        // On Linux, a process another test spawns at the same moment can
        // inherit the fake shell's write handle for a moment, and exec then
        // fails with "Text file busy". Try again; it clears quickly.
        var out = ""
        for attempt in 0..<10 {
            if attempt > 0 { Thread.sleep(forTimeInterval: 0.05) }
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = ["-c", AgentWorkspace.fallbackShell]
            process.environment = [
                "PATH": "/usr/bin:/bin", "HOME": "/home/u", "SHELL": fake.path,
                "GHOSTTY_RESOURCES_DIR": resources.path,
            ].merging(env) { $1 }
            let stdout = Pipe()
            let stderr = Pipe()
            process.standardOutput = stdout
            process.standardError = stderr
            try process.run()
            process.waitUntilExit()
            out = String(decoding: stdout.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            let err = String(decoding: stderr.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            if !err.contains("Text file busy") { break }
        }
        return Dictionary(
            out.split(separator: "\n").compactMap { line in
                line.firstIndex(of: "=").map { (String(line[..<$0]), String(line[line.index(after: $0)...])) }
            }, uniquingKeysWith: { $1 })
    }

    var si: String { resources.appendingPathComponent("shell-integration").path }

    @Test func agentCommandEndsWithTheFallbackShell() {
        let c = AgentWorkspace.agentCommand(agent: "codex", prompt: nil, cli: "g")
        #expect(c.hasSuffix("exited 'agent exited' >/dev/null 2>&1; " + AgentWorkspace.fallbackShell))
    }

    @Test func bashStartsInjectedInPOSIXMode() throws {
        try installScripts()
        let seen = try run(shell: "bash")
        #expect(seen["args"] == "--posix -l")
        #expect(seen["GHOSTTY_BASH_INJECT"] == "1")
        #expect(seen["ENV"] == "\(si)/bash/ghostty.bash")
        #expect(seen["GHOSTTY_BASH_ENV"] == nil)
        // History stays in ~/.bash_history, not POSIX mode's ~/.sh_history.
        #expect(seen["HISTFILE"] == "/home/u/.bash_history")
        #expect(seen["GHOSTTY_BASH_UNEXPORT_HISTFILE"] == "1")
    }

    @Test func bashKeepsTheUsersENVAndHISTFILE() throws {
        try installScripts()
        let seen = try run(shell: "bash", env: ["ENV": "/home/u/.envrc", "HISTFILE": "/h/custom"])
        #expect(seen["GHOSTTY_BASH_ENV"] == "/home/u/.envrc")
        #expect(seen["HISTFILE"] == "/h/custom")
        #expect(seen["GHOSTTY_BASH_UNEXPORT_HISTFILE"] == nil)
    }

    @Test func zshStartsWithTheIntegrationZDOTDIR() throws {
        try installScripts()
        let plain = try run(shell: "zsh")
        #expect(plain["args"] == "-l")
        #expect(plain["ZDOTDIR"] == "\(si)/zsh")
        #expect(plain["GHOSTTY_ZSH_ZDOTDIR"] == nil)

        let custom = try run(shell: "zsh", env: ["ZDOTDIR": "/home/u/.config/zsh"])
        #expect(custom["ZDOTDIR"] == "\(si)/zsh")
        #expect(custom["GHOSTTY_ZSH_ZDOTDIR"] == "/home/u/.config/zsh")
    }

    @Test func otherShellsOldBashAndMissingScriptsStartPlain() throws {
        let noScripts = try run(shell: "bash")
        #expect(noScripts["args"] == "-l")
        #expect(noScripts["GHOSTTY_BASH_INJECT"] == nil)
        #expect(noScripts["ENV"] == nil)

        try installScripts()
        // macOS's bash 3.2 ignores ENV under --posix.
        let old = try run(shell: "bash", env: ["FAKE_OLD_BASH": "1"])
        #expect(old["args"] == "-l")
        #expect(old["GHOSTTY_BASH_INJECT"] == nil && old["HISTFILE"] == nil)

        let fish = try run(shell: "fish")
        #expect(fish["args"] == "-l")
        #expect(fish["ZDOTDIR"] == nil && fish["ENV"] == nil)
    }
}
