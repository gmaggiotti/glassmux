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

    @Test func otherAgentsIgnoreConversations() {
        let c = AgentWorkspace.agentCommand(agent: "codex", prompt: "p", cli: "g", conversation: .resume(id: id))
        #expect(c.hasPrefix("codex p;"))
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
