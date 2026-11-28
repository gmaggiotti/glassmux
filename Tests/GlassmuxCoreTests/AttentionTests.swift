import Foundation
import Testing

@testable import GlassmuxCore

/// Blocked and done: the two reasons an agent wants the user.
struct AttentionTests {
    let t0 = Date(timeIntervalSince1970: 1_000_000)
    func launch() -> AgentLaunch {
        AgentLaunch(agent: "claude", prompt: nil, workdir: .init(dir: URL(fileURLWithPath: "/w")))
    }

    func status(_ list: WorkspaceList, _ name: String) -> StatusInfo? {
        list.agent(named: name)?.agent.status
    }

    @Test func finishingATurnUnseenIsDoneUntilLookedAt() throws {
        var list = WorkspaceList()
        let a = list.add(name: "auth", agent: launch(), now: t0)
        list.add()  // the user looks elsewhere
        list.report(target: "auth", status: .working, detail: "Bash: ls", now: t0 + 1)
        let t = list.report(target: "auth", status: .idle, detail: "finished turn", now: t0 + 9)
        #expect(t?.to == .idle)
        #expect(status(list, "auth")?.attention == .done)
        #expect(status(list, "auth")?.label == "done")
        #expect(list.workspace(named: "auth")?.attention == .done)

        // Another Stop, or the idle reminder logged without a status, keeps
        // it done and keeps the age counting from when it finished.
        list.report(target: "auth", status: .idle, detail: "", now: t0 + 70)
        #expect(status(list, "auth")?.attention == .done)
        #expect(status(list, "auth")?.since == t0 + 9)

        list.select(id: a.workspace)
        #expect(status(list, "auth")?.attention == nil)
        #expect(status(list, "auth")?.label == "idle")
    }

    @Test func finishingWhileWatchedIsJustIdle() {
        var list = WorkspaceList()
        list.add(name: "auth", agent: launch(), now: t0)  // selected and visible
        list.report(target: "auth", status: .working, detail: "Bash: ls", now: t0 + 1)
        list.report(target: "auth", status: .idle, detail: "finished turn", now: t0 + 9)
        #expect(status(list, "auth")?.attention == nil)
    }

    @Test func aFreshSessionIsIdleNotDone() {
        var list = WorkspaceList()
        list.add(name: "auth", agent: launch(), now: t0)
        list.add()
        list.report(target: "auth", status: .idle, detail: "session started", now: t0 + 1)
        #expect(status(list, "auth")?.attention == nil)
        #expect(status(list, "auth")?.label == "idle")
    }

    @Test func blockedOutranksDone() {
        var list = WorkspaceList()
        let (team, _) = list.add(name: "team", agent: launch(), now: t0)
        list.splitFocused(.right, agent: launch(), agentName: "api")
        list.add()
        for name in ["team", "api"] {
            list.report(target: name, status: .working, detail: "Bash: ls", now: t0 + 1)
        }
        list.report(target: "team", status: .idle, detail: "finished turn", now: t0 + 2)
        list.report(target: "api", status: .waiting, detail: "needs permission", now: t0 + 3)
        #expect(list.workspaces.first { $0.id == team }?.attention == .blocked)
        #expect(status(list, "api")?.label == "blocked")
    }

    @Test func jumpVisitsBlockedAgentsBeforeDoneOnes() throws {
        var list = WorkspaceList()
        let done = list.add(name: "docs", agent: launch(), now: t0)
        let blocked = list.add(name: "api", agent: launch(), now: t0)
        list.add()
        for name in ["docs", "api"] {
            list.report(target: name, status: .working, detail: "Bash: ls", now: t0 + 1)
        }
        list.report(target: "docs", status: .idle, detail: "finished turn", now: t0 + 2)
        list.report(target: "api", status: .waiting, detail: "needs permission", now: t0 + 3)

        #expect(list.nextNeedingAttention()?.pane == blocked.pane)
        list.report(target: "api", status: .working, detail: "Bash: ls", now: t0 + 4)  // unblocked
        #expect(list.nextNeedingAttention()?.pane == done.pane)
        list.focus(pane: done.pane)  // looked at it
        #expect(list.nextNeedingAttention() == nil)
    }
}
