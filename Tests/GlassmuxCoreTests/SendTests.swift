import Foundation
import Testing

@testable import GlassmuxCore

struct SendProtocolTests {
    @Test func roundTripsByNameAndPane() throws {
        let requests = [
            Request(.send(SendRequest(target: .name("socket-api"), text: "run the tests"))),
            Request(.send(SendRequest(target: .pane(7), text: "line one\nline two", submit: false, force: true))),
            Request(.send(SendRequest(target: .name("web"), text: ""))),
        ]
        for r in requests {
            let line = try LineCodec.encode(r)
            #expect(try LineCodec.decodeRequest(line.dropLast()).get() == r)
        }
        let line = try LineCodec.encode(requests[0])
        #expect(
            String(decoding: line, as: UTF8.self)
                == #"{"cmd":"send","force":false,"submit":true,"text":"run the tests","v":1,"workspace":"socket-api"}"#
                + "\n")
    }

    @Test func submitAndForceDefaultWhenAbsent() throws {
        let line = Data(#"{"v":1,"cmd":"send","pane":3,"text":"ls"}"#.utf8)
        #expect(
            try LineCodec.decodeRequest(line).get()
                == Request(.send(SendRequest(target: .pane(3), text: "ls", submit: true, force: false))))
    }

    @Test func missingTextIsAnError() {
        let line = Data(#"{"v":1,"cmd":"send","workspace":"a"}"#.utf8)
        guard case .failure = LineCodec.decodeRequest(line) else {
            Issue.record("expected a failure")
            return
        }
    }

    @Test func logDetailIsTruncatedOneLine() {
        let long = SendRequest(target: .name("a"), text: String(repeating: "word ", count: 100) + "\nend")
        #expect(long.logDetail.hasPrefix("sent: word word"))
        #expect(long.logDetail.count <= "sent: ".count + 120)
        #expect(!long.logDetail.contains("\n"))
        #expect(
            SendRequest(target: .pane(1), text: "hi", submit: false, force: true).logDetail
                == "sent: hi (no enter) (forced)")
    }
}

struct SendCommandLineTests {
    func parse(_ args: [String], stdin: String = "") -> Result<SendRequest, GlassmuxError> {
        SendCommandLine.parse(args, stdin: { stdin })
    }

    @Test func nameAndText() throws {
        #expect(
            try parse(["socket-api", "run the tests"]).get()
                == SendRequest(target: .name("socket-api"), text: "run the tests"))
        // Unquoted words are joined, like echo.
        #expect(try parse(["socket-api", "run", "the", "tests"]).get().text == "run the tests")
    }

    @Test func flagsAnywhere() throws {
        #expect(
            try parse(["socket-api", "--no-enter", "draft"]).get()
                == SendRequest(target: .name("socket-api"), text: "draft", submit: false))
        #expect(try parse(["--force", "a", "yes"]).get() == SendRequest(target: .name("a"), text: "yes", force: true))
    }

    @Test func paneTarget() throws {
        #expect(try parse(["--pane", "7", "ls"]).get() == SendRequest(target: .pane(7), text: "ls"))
        #expect(try parse(["--pane=7", "ls", "-la"]).get().text == "ls -la")
        #expect(throws: GlassmuxError.self) { try parse(["--pane", "x", "ls"]).get() }
        #expect(throws: GlassmuxError.self) { try parse(["--pane"]).get() }
    }

    @Test func stdinDropsTrailingNewlinesOnly() throws {
        #expect(try parse(["a", "-"], stdin: "long prompt\n").get().text == "long prompt")
        #expect(try parse(["a", "-"], stdin: "one\ntwo\r\n\n").get().text == "one\ntwo")
    }

    @Test func doubleDashEndsOptions() throws {
        #expect(try parse(["a", "--", "--force", "is text"]).get().text == "--force is text")
    }

    @Test func errors() throws {
        #expect(throws: GlassmuxError.self) { try parse([]).get() }
        #expect(throws: GlassmuxError.self) { try parse(["a", "--bogus", "x"]).get() }
        #expect(throws: GlassmuxError.self) { try parse(["a", "--no-enter"]).get() }
        // Just Enter is fine.
        #expect(try parse(["a"]).get() == SendRequest(target: .name("a"), text: ""))
    }
}

struct SendTargetTests {
    let launch = AgentLaunch(
        agent: "claude", prompt: nil,
        workdir: .init(dir: URL(fileURLWithPath: "/w"), repo: nil, branch: nil))

    /// shell-1 (one terminal), api (agent socket-api), web (shell + agent ui + browser).
    func makeList() -> (WorkspaceList, shell: PaneID, api: PaneID, webShell: PaneID, ui: PaneID, browser: PaneID) {
        var list = WorkspaceList()
        let (_, shell) = list.add(name: "shell-1")
        let (_, api) = list.add(name: "socket-api", agent: launch)
        let (_, webShell) = list.add(name: "web")
        let ui = list.splitFocused(.right, agent: launch, agentName: "ui")!
        let browser = list.openBrowser(.down, url: "http://localhost:3000", beside: webShell)!
        list.report(target: "socket-api", status: .idle, detail: "finished turn")
        list.report(target: "ui", status: .working, detail: "Bash: npm test")
        return (list, shell, api, webShell, ui, browser)
    }

    func resolve(_ list: WorkspaceList, _ target: SendRequest.Target, force: Bool = false) -> Result<
        WorkspaceList.SendDestination, GlassmuxError
    > {
        list.resolveSend(SendRequest(target: target, text: "hi", force: force))
    }

    func code(_ result: Result<WorkspaceList.SendDestination, GlassmuxError>) -> String? {
        if case let .failure(error) = result { return error.code }
        return nil
    }

    @Test func agentNameWins() throws {
        let (list, _, api, _, ui, _) = makeList()
        #expect(try resolve(list, .name("socket-api")).get() == .init(pane: api, name: "socket-api"))
        #expect(try resolve(list, .name("ui")).get() == .init(pane: ui, name: "ui"))
    }

    @Test func workspaceNeedsOneTerminal() throws {
        let (list, shell, _, _, _, _) = makeList()
        #expect(try resolve(list, .name("shell-1")).get() == .init(pane: shell, name: "shell-1"))
        // web has a shell and an agent: too ambiguous to guess.
        #expect(code(resolve(list, .name("web"))) == SendErrorCode.badTarget)
    }

    @Test func paneIDs() throws {
        let (list, _, api, webShell, _, browser) = makeList()
        #expect(try resolve(list, .pane(webShell)).get() == .init(pane: webShell, name: "web"))
        #expect(try resolve(list, .pane(api)).get().name == "socket-api")
        #expect(code(resolve(list, .pane(browser))) == SendErrorCode.badTarget)
        #expect(code(resolve(list, .pane(999))) == SendErrorCode.notFound)
        #expect(code(resolve(list, .name("nope"))) == SendErrorCode.notFound)
    }

    @Test func refusesBlockedAgentUnlessForced() throws {
        var (list, _, api, _, _, _) = makeList()
        list.report(target: "socket-api", status: .waiting, detail: "Claude needs your permission to use Bash")
        let refused = resolve(list, .name("socket-api"))
        #expect(code(refused) == SendErrorCode.blocked)
        if case let .failure(error) = refused {
            #expect(error.message.contains("needs your permission"))
            #expect(error.message.contains("--force"))
        }
        #expect(code(resolve(list, .pane(api))) == SendErrorCode.blocked)
        #expect(try resolve(list, .name("socket-api"), force: true).get().pane == api)
    }

    @Test func refusesExitedAgentUnlessForced() throws {
        var (list, _, api, _, _, _) = makeList()
        list.report(target: "socket-api", status: .exited, detail: "agent exited")
        #expect(code(resolve(list, .name("socket-api"))) == SendErrorCode.exited)
        #expect(try resolve(list, .name("socket-api"), force: true).get().pane == api)
    }
}
