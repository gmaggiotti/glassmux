import Foundation
import Testing

@testable import GlassmuxCore

struct BrowserPaneTests {
    let launch = AgentLaunch(agent: "claude", prompt: nil, workdir: .init(dir: URL(fileURLWithPath: "/w")))

    @Test func openingABrowserSplitsAndFocusesIt() throws {
        var list = WorkspaceList()
        let (_, shell) = list.add(name: "web")
        let browserPane = list.openBrowser(.right, url: "http://localhost:3000")
        let browser = try #require(browserPane)
        let ws = try #require(list.selected)
        #expect(ws.panes == [shell, browser])
        #expect(ws.focused == browser)
        #expect(ws.kind(of: shell) == .terminal)
        #expect(ws.kind(of: browser) == .browser)
        #expect(ws.browsers[browser]?.url == "http://localhost:3000")
        #expect(ws.browserPanes == [browser])
    }

    @Test func agentsOpenBrowsersWithoutStealingFocus() throws {
        var list = WorkspaceList()
        let (_, agentPane) = list.add(name: "auth", agent: launch)
        let (_, other) = list.add(name: "notes")  // the user is looking here
        let browserPane = list.openBrowser(.down, beside: agentPane, focus: false)
        let browser = try #require(browserPane)
        #expect(list.selected?.name == "notes")
        #expect(list.focusedPane == other)
        let ws = try #require(list.workspace(named: "auth"))
        #expect(ws.focused == agentPane)
        #expect(ws.panes == [agentPane, browser])
        #expect(ws.browsers[browser] == BrowserPane(url: ""))
    }

    @Test func browserPanesFocusZoomSwapAndCloseLikeTerminals() throws {
        var list = WorkspaceList()
        let (_, shell) = list.add(name: "web")
        let browserPane = list.openBrowser(.right)
        let browser = try #require(browserPane)
        list.toggleZoom()
        #expect(list.selected?.zoomed == true)
        list.toggleZoom()
        let moved = list.moveFocus(.left)
        #expect(moved == shell)
        let swapped = list.swapFocused(.right)
        #expect(swapped)
        #expect(list.selected?.panes == [browser, shell])
        let closed = list.close(pane: browser)
        #expect(closed == .paneClosed(workspace: list.selectedID!, focus: shell))
        #expect(list.selected?.browsers.isEmpty == true)
        #expect(list.selected?.kind(of: shell) == .terminal)
    }

    @Test func navigationIsRemembered() throws {
        var list = WorkspaceList()
        list.add(name: "web")
        let browserPane = list.openBrowser(.right, url: "http://localhost:3000")
        let browser = try #require(browserPane)
        list.setBrowserURL("http://localhost:3000/login", pane: browser)
        #expect(list.selected?.browsers[browser]?.url == "http://localhost:3000/login")
        // Terminals don't become browsers by accident.
        let shell = list.selected!.panes[0]
        list.setBrowserURL("http://x.dev", pane: shell)
        #expect(list.selected?.kind(of: shell) == .terminal)
    }

    @Test func sessionRestoresBrowserPanesAndTheirPages() throws {
        var list = WorkspaceList()
        list.add(name: "web", agent: launch)
        let browserPane = list.openBrowser(.right, url: "http://localhost:5173/form")
        _ = try #require(browserPane)
        let snapshot = SessionSnapshot(list: list, directory: { _ in nil })
        let tmp = try TempDir()
        let url = tmp.url.appendingPathComponent("session.json")
        try snapshot.save(to: url)
        let loaded = try #require(SessionSnapshot.load(from: url))

        var fresh = WorkspaceList()
        let panes = fresh.restore(loaded)
        #expect(panes.map(\.kind) == [.terminal, .browser])
        let restored = try #require(panes.last)
        #expect(restored.browser?.url == "http://localhost:5173/form")
        #expect(fresh.selected?.browsers[restored.pane]?.url == "http://localhost:5173/form")
        #expect(panes.first?.agent?.name == "web")
    }

    @Test func sessionsFromBeforeBrowsersStillLoad() throws {
        let tmp = try TempDir()
        let url = tmp.url.appendingPathComponent("session.json")
        let old = """
            {"version":1,"savedAt":"2026-11-01T10:00:00Z","selectedIndex":0,"workspaces":[
              {"name":"shell","tree":{"leaf":{"_0":1}},"focused":1,"zoomed":false,"directories":{},"agents":{}}]}
            """
        try old.write(to: url, atomically: true, encoding: .utf8)
        let loaded = try #require(SessionSnapshot.load(from: url))
        var fresh = WorkspaceList()
        let panes = fresh.restore(loaded)
        #expect(panes.map(\.kind) == [.terminal])
    }
}

struct ResolveBrowserTests {
    let launch = AgentLaunch(agent: "claude", prompt: nil, workdir: .init(dir: URL(fileURLWithPath: "/w")))

    func message(_ r: Result<PaneID, GlassmuxError>) -> String? {
        if case let .failure(e) = r { return e.message }
        return nil
    }

    @Test func usesTheOnlyBrowserInTheCallersWorkspace() throws {
        var list = WorkspaceList()
        let (_, agentPane) = list.add(name: "web", agent: launch)
        let browserPane = list.openBrowser(.right, beside: agentPane, focus: false)
        let browser = try #require(browserPane)
        list.add(name: "notes")
        list.openBrowser(.right)  // a browser elsewhere, under focus: must not be picked
        #expect(try list.resolveBrowser(pane: nil, caller: "web").get() == browser)
    }

    @Test func findsTheWorkspaceOfAnAgentInASplit() throws {
        var list = WorkspaceList()
        list.add(name: "web")
        list.splitFocused(.right, agent: launch, agentName: "auth")
        let browserPane = list.openBrowser(.down)
        let browser = try #require(browserPane)
        #expect(try list.resolveBrowser(pane: nil, caller: "auth").get() == browser)
    }

    @Test func explicitPaneWins() throws {
        var list = WorkspaceList()
        let (_, shell) = list.add(name: "web")
        let aPane = list.openBrowser(.right)
        let a = try #require(aPane)
        let bPane = list.openBrowser(.down)
        let b = try #require(bPane)
        #expect(try list.resolveBrowser(pane: b, caller: nil).get() == b)
        #expect(try list.resolveBrowser(pane: a, caller: "web").get() == a)
        #expect(message(list.resolveBrowser(pane: shell, caller: nil))?.contains("is a terminal") == true)
        #expect(message(list.resolveBrowser(pane: 999, caller: nil))?.contains("glassmux ls") == true)
    }

    @Test func failsClearlyInsteadOfGuessing() throws {
        var list = WorkspaceList()
        list.add(name: "web")
        #expect(message(list.resolveBrowser(pane: nil, caller: nil))?.contains("--pane") == true)
        #expect(message(list.resolveBrowser(pane: nil, caller: "nope"))?.contains("no agent or workspace") == true)
        #expect(message(list.resolveBrowser(pane: nil, caller: "web"))?.contains("browser open") == true)
        list.openBrowser(.right)
        list.openBrowser(.down)
        #expect(message(list.resolveBrowser(pane: nil, caller: "web"))?.contains("several browsers") == true)
    }
}

struct BrowserAddressTests {
    @Test func normalizesTypedAddresses() {
        let cases: [(String, String?)] = [
            ("localhost:3000", "http://localhost:3000"),
            ("localhost", "http://localhost"),
            ("127.0.0.1:8080/api", "http://127.0.0.1:8080/api"),
            ("app.localhost:5173", "http://app.localhost:5173"),
            ("myhost.local", "http://myhost.local"),
            ("[::1]:3000", "http://[::1]:3000"),
            ("example.com", "https://example.com"),
            ("example.com/a?b=c", "https://example.com/a?b=c"),
            ("  https://example.com  ", "https://example.com"),
            ("http://localhost:3000", "http://localhost:3000"),
            ("file:///tmp/x.html", "file:///tmp/x.html"),
            ("about:blank", "about:blank"),
            ("dashboard", nil),
            ("two words", nil),
            ("", nil),
            ("javascript:alert(1)", nil),
            ("ftp://example.com", nil),
            ("https://", nil),
        ]
        for (input, expected) in cases {
            #expect(BrowserAddress.normalize(input) == expected, "\(input)")
        }
    }
}

struct BrowserSummaryTests {
    @Test func lsReportsPaneKindsAndURLs() throws {
        var list = WorkspaceList()
        let (_, shell) = list.add(name: "web")
        let browserPane = list.openBrowser(.right, url: "http://localhost:3000")
        let browser = try #require(browserPane)
        let panes = list.summaries { _ in "/src" }[0].panes
        #expect(panes.map(\.kind) == [.terminal, .browser])
        #expect(panes[0] == PaneSummary(id: shell, focused: false, cwd: "/src", agent: nil))
        #expect(
            panes[1]
                == PaneSummary(
                    id: browser, kind: .browser, focused: true, cwd: nil, agent: nil, url: "http://localhost:3000"))
        #expect(WorkspaceTable.render(list.summaries()).contains("browser \(browser)  ") == true)
    }

    @Test func olderAppsWithoutKindsDecodeAsTerminals() throws {
        let line = #"{"v":1,"ok":true,"workspaces":[{"name":"a","selected":true,"panes":[{"id":1,"focused":true}]}]}"#
        let r = try LineCodec.decodeResponse(Data(line.utf8))
        #expect(r.workspaces?[0].panes[0].kind == .terminal)
    }
}
