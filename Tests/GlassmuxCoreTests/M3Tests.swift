import Foundation
import Testing

@testable import GlassmuxCore

struct SocketProtocolTests {
    func roundTrip(_ r: Request) throws -> Request {
        let line = try LineCodec.encode(r)
        #expect(line.last == 0x0A)
        return try LineCodec.decodeRequest(line.dropLast()).get()
    }

    @Test func requestsRoundTrip() throws {
        let payload = JSONValue.parse(
            Data(#"{"hook_event_name":"PreToolUse","tool_input":{"command":"ls"},"n":3,"ok":true,"x":null}"#.utf8))
        for r in [
            Request(.hook(workspace: "auth", payload: payload)),
            Request(.report(workspace: "auth", status: .waiting, message: "needs you")),
            Request(.report(workspace: "auth", status: .idle, message: nil)),
            Request(.ping),
        ] {
            #expect(try roundTrip(r) == r)
        }
    }

    @Test func wireFormatIsStable() throws {
        let line = try LineCodec.encode(Request(.report(workspace: "a", status: .idle, message: "done")))
        #expect(
            String(decoding: line, as: UTF8.self)
                == #"{"cmd":"report","message":"done","status":"idle","v":1,"workspace":"a"}"# + "\n")
    }

    @Test func rejectsUnknownVersionCommandAndStatus() {
        func error(_ json: String) -> String? {
            if case let .failure(e) = LineCodec.decodeRequest(Data(json.utf8)) { return e.message }
            return nil
        }
        #expect(error(#"{"v":2,"cmd":"ping"}"#)?.contains("update glassmux") == true)
        #expect(error(#"{"v":1,"cmd":"dance"}"#)?.contains("unknown command") == true)
        #expect(error(#"{"v":1,"cmd":"report","workspace":"a","status":"busy"}"#)?.contains("unknown status") == true)
        #expect(error("not json") != nil)
    }

    @Test func hookPayloadSurvivesForInterpretation() {
        let payload = JSONValue.parse(
            Data(#"{"hook_event_name":"Notification","message":"Claude needs your permission"}"#.utf8))
        let u = Hooks.interpret(json: payload.data)
        #expect(u.status == .waiting)
        #expect(u.detail == "Claude needs your permission")
    }
}

struct SocketTests {
    /// Unix socket paths are limited to ~104 bytes, so keep test paths short.
    func shortPath() -> URL {
        URL(fileURLWithPath: "/tmp/gmx-\(UUID().uuidString.prefix(8)).sock")
    }

    @Test func serverAnswersClient() throws {
        let path = shortPath()
        let server = SocketServer(path: path) { request in
            if case let .report(ws, status, _) = request.command, ws == "a", status == .waiting { return .ok }
            return .failure("unexpected \(request.command)")
        }
        try server.start()
        defer { server.stop() }
        let r = try SocketClient.send(Request(.report(workspace: "a", status: .waiting, message: nil)), to: path)
        #expect(r == .ok)
        let bad = try SocketClient.send(Request(.ping), to: path)
        #expect(bad.ok == false)
    }

    @Test func secondServerOnSamePathRefuses() throws {
        let path = shortPath()
        let first = SocketServer(path: path) { _ in .ok }
        try first.start()
        defer { first.stop() }
        #expect(throws: GlassmuxError.self) { try SocketServer(path: path) { _ in .ok }.start() }
    }

    @Test func staleSocketFileIsReplaced() throws {
        let path = shortPath()
        _ = FileManager.default.createFile(atPath: path.path, contents: Data())
        let server = SocketServer(path: path) { _ in .ok }
        try server.start()
        defer { server.stop() }
        #expect(try SocketClient.send(Request(.ping), to: path) == .ok)
    }

    @Test func clientExplainsWhenAppIsNotRunning() {
        let error = #expect(throws: GlassmuxError.self) { try SocketClient.send(Request(.ping), to: shortPath()) }
        #expect(error?.message.contains("isn't running") == true)
    }

    @Test func aBlockedSocketIsNotCalledNotRunning() {
        let path = URL(fileURLWithPath: "/tmp/g.sock")
        // What a sandbox that blocks the socket returns (Codex's, by default).
        for code in [EPERM, EACCES] {
            let message = SocketClient.connectError(code, path: path).message
            #expect(message.hasPrefix("can't reach glassmux at /tmp/g.sock: permission denied"))
            #expect(message.contains("sandbox"))
            #expect(!message.contains("isn't running"))
        }
        #expect(SocketClient.connectError(ECONNREFUSED, path: path).message.contains("isn't running"))
        #expect(
            SocketClient.connectError(ETIMEDOUT, path: path).message.hasPrefix("can't reach glassmux at /tmp/g.sock: "))
    }
}

struct EventStoreTests {
    @Test func recordsAndListsNewestFirst() throws {
        let tmp = try TempDir()
        let store = try EventStore(path: tmp.url.appendingPathComponent("s.db"))
        try store.record(workspace: "auth", kind: "PreToolUse", detail: "Bash: ls")
        try store.record(workspace: "auth", kind: "Notification", detail: "needs permission")
        try store.record(workspace: "other", kind: "Stop", detail: "")
        let ev = try store.events(workspace: "auth", limit: 10)
        #expect(ev.count == 2)
        #expect(ev[0].kind == "Notification")
    }
}

struct AgentStatusTests {
    let t0 = Date(timeIntervalSince1970: 1_000_000)
    func launch() -> AgentLaunch {
        AgentLaunch(agent: "claude", prompt: nil, workdir: .init(dir: URL(fileURLWithPath: "/tmp")))
    }

    @Test func agentWorkspaceRunsTheAgentInItsFirstPane() {
        var list = WorkspaceList()
        let a = list.add(name: "auth", agent: launch(), now: t0)
        #expect(list.selected?.agents[a.pane]?.name == "auth")
        #expect(list.selected?.agents[a.pane]?.status.status == .starting)
        #expect(list.selected?.summaryStatus == .starting)
    }

    @Test func agentsInSplitsHaveTheirOwnStatus() {
        var list = WorkspaceList()
        let (ws, p1) = list.add(name: "team", agent: launch(), now: t0)
        let p2 = list.splitFocused(.right, agent: launch(), agentName: "api", now: t0)!
        let p3 = list.splitFocused(.down)!  // a plain shell
        #expect(list.selected?.agentPanes == [p1, p2])
        #expect(list.agent(in: p3) == nil)
        #expect(list.agent(named: "api")?.pane == p2)
        list.report(target: "api", status: .working, detail: "Bash: ls", now: t0 + 1)
        list.report(target: "team", status: .idle, detail: "finished turn", now: t0 + 1)
        #expect(list.agent(named: "api")?.agent.status.status == .working)
        #expect(list.agent(named: "team")?.agent.status.status == .idle)
        #expect(list.workspace(named: "team")?.summaryStatus == .working, "most urgent wins")
        // Closing a pane forgets its agent.
        _ = list.close(pane: p2)
        #expect(list.agent(named: "api") == nil)
        #expect(list.workspaces.first { $0.id == ws }?.agentPanes == [p1])
    }

    @Test func reportsTransitionsAndAttention() {
        var list = WorkspaceList()
        let a = list.add(name: "auth", agent: launch(), now: t0)
        list.add()  // select another workspace, so "auth" isn't being looked at
        let t1 = list.report(target: "auth", status: .working, detail: "Bash: ls", now: t0 + 5)
        #expect(t1?.from == .starting && t1?.to == .working && t1?.pane == a.pane)
        // Same status: no transition, but the detail moves on.
        #expect(list.report(target: "auth", status: .working, detail: "Edit: a.swift", now: t0 + 9) == nil)
        #expect(list.agent(named: "auth")?.agent.status.detail == "Edit: a.swift")
        #expect(list.agent(named: "auth")?.agent.status.since == t0 + 5)
        // Detail-only update keeps the status.
        list.report(target: "auth", status: nil, detail: "done: Edit: a.swift", now: t0 + 10)
        #expect(list.agent(named: "auth")?.agent.status.status == .working)

        let w = list.report(target: "auth", status: .waiting, detail: "needs permission", now: t0 + 20)
        #expect(w?.to == .waiting)
        #expect(list.workspace(named: "auth")?.needsAttention == true)
        #expect(list.nextNeedingAttention()?.workspace == a.workspace)
        #expect(list.nextNeedingAttention()?.pane == a.pane)
        // Looking at it clears the attention flag but it's still waiting.
        list.select(id: a.workspace)
        #expect(list.workspace(named: "auth")?.needsAttention == false)
        #expect(list.agent(named: "auth")?.agent.status.status == .waiting)
    }

    @Test func aWaitingAgentHiddenBehindZoomStillNeedsAttention() {
        var list = WorkspaceList()
        let (_, p1) = list.add(name: "a", agent: launch(), now: t0)
        list.splitFocused(.right, agent: launch(), agentName: "b", now: t0)
        list.toggleZoom()  // "b" fills the workspace; "a" is hidden
        list.report(target: "a", status: .waiting, detail: "needs you", now: t0)
        #expect(list.agent(named: "a")?.agent.status.needsAttention == true)
        list.focus(pane: p1)  // unzooms onto it
        #expect(list.agent(named: "a")?.agent.status.needsAttention == false)
    }

    @Test func workspaceLevelReportsStillWork() {
        var list = WorkspaceList()
        list.add(name: "scripts")
        let t = list.report(target: "scripts", status: .working, detail: "deploying", now: t0)
        #expect(t?.pane == nil)
        #expect(list.workspace(named: "scripts")?.summaryStatus == .working)
    }

    @Test func waitingWhileVisibleNeedsNoAttention() {
        var list = WorkspaceList()
        list.add(name: "auth", agent: launch(), now: t0)
        list.report(target: "auth", status: .waiting, detail: "x", now: t0)
        #expect(list.selected?.needsAttention == false)
    }

    @Test func unknownTargetIsIgnored() {
        var list = WorkspaceList()
        #expect(list.report(target: "ghost", status: .idle, detail: "") == nil)
        #expect(!list.isKnownTarget("ghost"))
    }

    @Test func workspaceAndAgentNamesShareANamespace() throws {
        var list = WorkspaceList()
        let a = list.add(name: "auth", agent: launch())
        list.splitFocused(.right, agent: launch(), agentName: "api")
        let s = list.add()
        #expect(throws: GlassmuxError.self) { try list.rename(s.workspace, to: "api") }
        #expect(throws: GlassmuxError.self) { try list.rename(s.workspace, to: "auth") }
        #expect(throws: GlassmuxError.self) { try list.rename(s.workspace, to: "bad name") }
        // Renaming a workspace leaves its agents' names alone.
        try list.rename(a.workspace, to: "team")
        #expect(list.agent(named: "auth") != nil)
        #expect(list.isNameTaken("team") && list.isNameTaken("api"))
    }

    @Test func relativeAges() {
        #expect(RelativeAge.format(since: t0, now: t0 + 2) == "now")
        #expect(RelativeAge.format(since: t0, now: t0 + 42) == "42s")
        #expect(RelativeAge.format(since: t0, now: t0 + 301) == "5m")
        #expect(RelativeAge.format(since: t0, now: t0 + 7300) == "2h")
        #expect(RelativeAge.format(since: t0, now: t0 + 200_000) == "2d")
    }
}
