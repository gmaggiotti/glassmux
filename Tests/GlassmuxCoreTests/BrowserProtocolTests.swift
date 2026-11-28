import Foundation
import Testing

@testable import GlassmuxCore

struct BrowserProtocolTests {
    func parse(_ line: String, caller: String? = "web", cwd: String = "/work") -> Result<BrowserRequest, GlassmuxError>
    {
        BrowserCommandLine.parse(line.split(separator: " ").map(String.init), caller: caller, cwd: cwd)
    }

    func error(_ line: String) -> String? {
        if case let .failure(e) = parse(line) { return e.message }
        return nil
    }

    @Test func requestsRoundTripOverTheSocket() throws {
        var fill = BrowserRequest(.fill, pane: 3, caller: "auth")
        fill.ref = "e2"
        fill.text = "me@example.com"
        fill.snapshotAfter = true
        var wait = BrowserRequest(.wait, caller: "auth")
        wait.wait = .init(.urlContains, "/done")
        wait.timeoutMs = 500
        var open = BrowserRequest(.open, caller: nil)
        open.url = "http://localhost:3000"
        open.split = .down
        open.focus = false
        for r in [fill, wait, open, BrowserRequest(.snapshot)] {
            let line = try LineCodec.encode(Request(.browser(r)))
            #expect(try LineCodec.decodeRequest(line.dropLast()).get() == Request(.browser(r)))
        }
    }

    @Test func wireFormatIsStable() throws {
        var r = BrowserRequest(.click, pane: 4)
        r.ref = "e1"
        let line = String(decoding: try LineCodec.encode(Request(.browser(r))), as: UTF8.self)
        #expect(line == #"{"browser":{"action":"click","pane":4,"ref":"e1"},"cmd":"browser","v":1}"# + "\n")
    }

    @Test func unknownActionsAskForAnUpdate() {
        let line = #"{"v":1,"cmd":"browser","browser":{"action":"teleport"}}"#
        guard case let .failure(e) = LineCodec.decodeRequest(Data(line.utf8)) else {
            Issue.record("decoded an unknown action")
            return
        }
        #expect(e.message.contains("unknown browser command teleport"))
    }

    @Test func responsesCarryResultsAndCodes() throws {
        let at = Date(timeIntervalSince1970: 1_800_000_000)
        let ok = Response(
            ok: true,
            browser: BrowserResult(
                pane: 2, url: "http://localhost:3000/", title: "App", text: "- button \"Go\" [ref=e1]",
                value: .object(["n": .number(1)]), console: [ConsoleEntry(level: "error", message: "boom", at: at)]))
        #expect(try LineCodec.decodeResponse(LineCodec.encode(ok).dropLast()) == ok)
        let stale = Response.failure(GlassmuxError("take a new snapshot", code: BrowserErrorCode.staleRef))
        #expect(String(decoding: try LineCodec.encode(stale), as: UTF8.self).contains(#""code":"stale_ref""#))
    }

    @Test func parsesEveryCommand() throws {
        #expect(try parse("open localhost:3000").get().url == "http://localhost:3000")
        let open = try parse("open example.com --split down --focus true").get()
        #expect(open.split == .down && open.focus == true && open.url == "https://example.com")
        #expect(try parse("navigate http://localhost:5173/login").get().url == "http://localhost:5173/login")
        #expect(try parse("back").get().action == .back)
        #expect(try parse("snapshot -i").get().interactive == true)
        #expect(try parse("snapshot").get().interactive == nil)
        let get = try parse("get text main > h1").get()
        #expect(get.property == .text && get.selector == "main > h1")
        #expect(try parse("get url").get().property == .url)
        #expect(try parse("screenshot shots/a.png").get().path == "/work/shots/a.png")
        #expect(try parse("screenshot /tmp/a.png").get().path == "/tmp/a.png")
        #expect(try parse("click @e3").get().ref == "e3")
        #expect(try parse("click ref=e3 --snapshot-after").get().snapshotAfter == true)
        let fill = try parse("fill e2 hello there").get()
        #expect(fill.ref == "e2" && fill.text == "hello there")
        #expect(try parse("type abc").get().text == "abc")
        #expect(try parse("press Shift+Tab").get().key == "Shift+Tab")
        let scroll = try parse("scroll down 400").get()
        #expect(scroll.direction == .down && scroll.pixels == 400)
        #expect(try parse("eval document.title").get().script == "document.title")
        let wait = try parse("wait --url-contains /done --timeout-ms 3000").get()
        #expect(wait.wait == .init(.urlContains, "/done") && wait.timeoutMs == 3000)
        #expect(try parse("wait --load-state=load").get().wait == .init(.loadState, "load"))
    }

    @Test func targetsAndCallers() throws {
        #expect(try parse("get url --pane 7").get().pane == 7)
        #expect(try parse("get url --pane=7").get().pane == 7)
        #expect(try parse("get url --json").get().caller == "web")
        #expect(try parse("get url", caller: nil).get().caller == nil)
    }

    @Test func explainsMistakes() {
        #expect(error("")?.contains("missing browser command") == true)
        #expect(error("dance")?.contains("unknown browser command") == true)
        #expect(error("open")?.contains("which URL") == true)
        #expect(error("open dashboard")?.contains("isn't a URL") == true)
        #expect(error("open localhost --split sideways")?.contains("right or down") == true)
        #expect(error("click")?.contains("ref from snapshot") == true)
        #expect(error("click button")?.contains("isn't a ref") == true)
        #expect(error("fill e2")?.contains("with what") == true)
        #expect(error("get")?.contains("get what") == true)
        #expect(error("scroll sideways")?.contains("up, down") == true)
        #expect(error("scroll down -5")?.contains("positive") == true)
        #expect(error("wait")?.contains("wait for what") == true)
        #expect(error("wait --text a --selector b")?.contains("one thing") == true)
        #expect(error("wait --load-state idle")?.contains("load or domcontentloaded") == true)
        #expect(error("get url --pane x")?.contains("pane id") == true)
        #expect(error("back now")?.contains("unexpected argument now") == true)
        #expect(error("snapshot --snapshot-after")?.contains("unexpected argument") == true)
    }

    @Test func unsupportedFeaturesSaySo() {
        guard case let .failure(e) = parse("route **/api") else {
            Issue.record("route parsed")
            return
        }
        #expect(e.code == BrowserErrorCode.notSupported)
        #expect(e.message.contains("no DevTools protocol"))
    }

    @Test func outputIsWhatAnAgentNeeds() {
        let r = BrowserResult(pane: 5, url: "u", title: "t", text: "tree", path: "/tmp/s.png", value: .bool(true))
        #expect(BrowserCommandLine.output(r, for: BrowserRequest(.open)) == "5")
        #expect(BrowserCommandLine.output(r, for: BrowserRequest(.screenshot)) == "/tmp/s.png")
        #expect(BrowserCommandLine.output(r, for: BrowserRequest(.eval)) == "true")
        #expect(BrowserCommandLine.output(r, for: BrowserRequest(.snapshot)) == "tree")
        let quiet = BrowserResult(pane: 5)
        #expect(BrowserCommandLine.output(quiet, for: BrowserRequest(.click)) == nil)
        let logs = BrowserResult(pane: 5, console: [ConsoleEntry(level: "warn", message: "careful", at: Date())])
        #expect(BrowserCommandLine.output(logs, for: BrowserRequest(.console)) == "[warn] careful")
    }

    @Test func clientWaitsLongerThanTheCommand() {
        var r = BrowserRequest(.wait)
        r.timeoutMs = 60_000
        #expect(BrowserCommandLine.clientTimeout(for: r) > 60)
        #expect(BrowserCommandLine.clientTimeout(for: BrowserRequest(.navigate)) > 15)
    }

    @Test func javascriptValuesBecomeJSON() {
        #expect(JSONValue(any: NSNumber(value: true)) == .bool(true))
        #expect(JSONValue(any: NSNumber(value: 3)) == .number(3))
        #expect(JSONValue(any: NSNull()) == .null)
        #expect(JSONValue(any: nil) == .null)
        #expect(
            JSONValue(any: ["a": [1, "x"]] as [String: Any]) == .object(["a": .array([.number(1), .string("x")])]))
        #expect(JSONValue.object(["b": .number(2), "a": .bool(false)]).text == #"{"a":false,"b":2}"#)
        #expect(JSONValue.string("plain").text == "plain")
    }
}
