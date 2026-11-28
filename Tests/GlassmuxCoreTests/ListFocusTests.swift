import Foundation
import Testing

@testable import GlassmuxCore

struct ListFocusProtocolTests {
    @Test func lsAndFocusRoundTrip() throws {
        for r in [Request(.list), Request(.focus(target: "auth"))] {
            let line = try LineCodec.encode(r)
            #expect(try LineCodec.decodeRequest(line.dropLast()).get() == r)
        }
        let focus = try LineCodec.encode(Request(.focus(target: "auth")))
        #expect(String(decoding: focus, as: UTF8.self) == #"{"cmd":"focus","v":1,"workspace":"auth"}"# + "\n")
        #expect(String(decoding: try LineCodec.encode(Request(.list)), as: UTF8.self) == #"{"cmd":"ls","v":1}"# + "\n")
    }

    @Test func responseWithWorkspacesRoundTrips() throws {
        let since = Date(timeIntervalSince1970: 1_800_000_000)
        let response = Response(
            ok: true,
            workspaces: [
                WorkspaceSummary(
                    name: "web", selected: true, status: .waiting,
                    panes: [
                        PaneSummary(id: 1, focused: false, cwd: "/src/web", agent: nil),
                        PaneSummary(
                            id: 2, focused: true, cwd: nil,
                            agent: AgentSummary(
                                name: "auth", command: "claude", status: .waiting, detail: "needs you",
                                since: since, branch: "glassmux/auth")),
                    ])
            ])
        let line = try LineCodec.encode(response)
        #expect(String(decoding: line, as: UTF8.self).contains(#""since":"2027-01-15T08:00:00Z""#))
        #expect(try LineCodec.decodeResponse(line.dropLast()) == response)
    }

    @Test func plainResponsesStayCompatible() throws {
        // Older CLIs decode `{"v":1,"ok":true}`; don't start sending nulls.
        #expect(String(decoding: try LineCodec.encode(Response.ok), as: UTF8.self) == #"{"ok":true,"v":1}"# + "\n")
        #expect(try LineCodec.decodeResponse(Data(#"{"v":1,"ok":true}"#.utf8)) == .ok)
    }
}

struct WorkspaceSummaryTests {
    let launch = AgentLaunch(
        agent: "claude", prompt: nil,
        workdir: .init(dir: URL(fileURLWithPath: "/w"), repo: URL(fileURLWithPath: "/r"), branch: "glassmux/auth"))

    @Test func summarizesWorkspacesPanesAndAgents() {
        let t0 = Date(timeIntervalSince1970: 1000)
        var list = WorkspaceList()
        let (_, shell) = list.add(name: "shell")
        let (_, first) = list.add(name: "web")
        let agentPane = list.splitFocused(.right, agent: launch, agentName: "auth", now: t0)!
        list.report(target: "auth", status: .working, detail: "Bash: npm test", now: t0)

        let s = list.summaries { $0 == first ? "/src/web" : nil }
        #expect(s.map(\.name) == ["shell", "web"])
        #expect(s.map(\.selected) == [false, true])
        #expect(s[0].panes == [PaneSummary(id: shell, focused: true, cwd: nil, agent: nil)])
        #expect(s[1].status == .working)
        #expect(s[1].panes.map(\.id) == [first, agentPane])
        #expect(s[1].panes.map(\.focused) == [false, true])
        #expect(s[1].panes[0].cwd == "/src/web")
        #expect(
            s[1].panes[1].agent
                == AgentSummary(
                    name: "auth", command: "claude", status: .working, detail: "Bash: npm test", since: t0,
                    branch: "glassmux/auth"))
    }

    @Test func tableListsAgentsUnderTheirWorkspace() {
        let now = Date(timeIntervalSince1970: 10_000)
        let rows = WorkspaceTable.render(
            [
                WorkspaceSummary(
                    name: "web", selected: true, status: .waiting,
                    panes: [
                        PaneSummary(id: 1, focused: false, cwd: nil, agent: nil),
                        PaneSummary(
                            id: 2, focused: true, cwd: nil,
                            agent: AgentSummary(
                                name: "auth", command: "claude", status: .waiting, detail: "needs you",
                                since: now.addingTimeInterval(-120), branch: nil)),
                    ]),
                WorkspaceSummary(
                    name: "shell", selected: false, status: nil,
                    panes: [PaneSummary(id: 3, focused: true, cwd: nil, agent: nil)]),
            ], now: now)
        #expect(
            rows == """
                * web     waiting      2 panes
                    auth  waiting  2m  needs you
                  shell   -            1 pane
                """)
        #expect(WorkspaceTable.render([]) == "no workspaces")
    }
}
