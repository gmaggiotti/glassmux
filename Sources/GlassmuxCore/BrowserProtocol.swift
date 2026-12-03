import Foundation

/// One `glassmux browser …` command, as sent over the socket inside
/// `{"v":1,"cmd":"browser","browser":{…}}`. Flat on purpose: each action
/// uses a few of the optional fields, and new ones can be added without
/// breaking older CLIs.
public struct BrowserRequest: Codable, Equatable, Sendable {
    public enum Action: String, Codable, Sendable, CaseIterable {
        case open, navigate, back, forward, reload
        case snapshot, get, screenshot, console
        case click, fill, type, press, scroll, eval
        case wait

        public init(from decoder: any Decoder) throws {
            let raw = try decoder.singleValueContainer().decode(String.self)
            guard let action = Action(rawValue: raw) else {
                throw DecodingError.dataCorrupted(
                    .init(
                        codingPath: decoder.codingPath,
                        debugDescription: "unknown browser command \(raw); is glassmux up to date?"))
            }
            self = action
        }

        /// Actions that change the page, which take `--snapshot-after`.
        public var acts: Bool { [.click, .fill, .type, .press, .scroll, .eval].contains(self) }
        /// Actions that load a page and wait for it.
        public var loads: Bool { [.open, .navigate, .back, .forward, .reload].contains(self) }
    }

    public enum Property: String, Codable, Sendable { case url, title, text, html }
    public enum ScrollDirection: String, Codable, Sendable { case up, down, left, right }

    public struct WaitCondition: Codable, Equatable, Sendable {
        public enum Kind: String, Codable, Sendable { case selector, text, urlContains, loadState }
        public var kind: Kind
        public var value: String

        public init(_ kind: Kind, _ value: String) {
            self.kind = kind
            self.value = value
        }
    }

    public var action: Action
    /// The browser to act on. Without it, the app uses the only browser in
    /// `caller`'s workspace (see `WorkspaceList.resolveBrowser`).
    public var pane: PaneID?
    /// The workspace or agent the command runs in ($GLASSMUX_AGENT or
    /// $GLASSMUX_WORKSPACE).
    public var caller: String?
    public var url: String?
    public var split: SplitAxis?
    public var focus: Bool?
    public var ref: String?
    public var text: String?
    public var key: String?
    public var selector: String?
    public var property: Property?
    public var direction: ScrollDirection?
    public var pixels: Int?
    public var script: String?
    public var path: String?
    public var interactive: Bool?
    public var snapshotAfter: Bool?
    public var wait: WaitCondition?
    public var timeoutMs: Int?

    public init(_ action: Action, pane: PaneID? = nil, caller: String? = nil) {
        self.action = action
        self.pane = pane
        self.caller = caller
    }

    public static let defaultTimeoutMs = 10_000
}

public struct BrowserResult: Codable, Equatable, Sendable {
    public var pane: PaneID
    public var url: String?
    public var title: String?
    /// The snapshot, or what `get` asked for.
    public var text: String?
    /// Where `screenshot` wrote its PNG.
    public var path: String?
    /// What `eval` returned.
    public var value: JSONValue?
    public var console: [ConsoleEntry]?

    public init(
        pane: PaneID, url: String? = nil, title: String? = nil, text: String? = nil, path: String? = nil,
        value: JSONValue? = nil, console: [ConsoleEntry]? = nil
    ) {
        self.pane = pane
        self.url = url
        self.title = title
        self.text = text
        self.path = path
        self.value = value
        self.console = console
    }
}

public struct ConsoleEntry: Codable, Equatable, Sendable {
    /// log, info, warn, error, debug; "error" also for uncaught exceptions.
    public var level: String
    public var message: String
    public var at: Date

    public init(level: String, message: String, at: Date) {
        self.level = level
        self.message = message
        self.at = at
    }
}

/// Machine-readable reasons a browser command failed, in `Response.code`.
public enum BrowserErrorCode {
    public static let notSupported = "not_supported"
    public static let staleRef = "stale_ref"
    public static let timeout = "timeout"
    public static let noBrowser = "no_browser"
    public static let scriptFailed = "script_failed"
}

extension JSONValue {
    /// Convert what `JSONSerialization` or WebKit's JavaScript bridge hands
    /// back (NSNumber, NSString, NSArray, NSDictionary, NSNull, Date).
    public init(any value: Any?) {
        switch value {
        case nil, is NSNull:
            self = .null
        case let n as NSNumber:
            self = n.isBoolean ? .bool(n.boolValue) : .number(n.doubleValue)
        case let s as String:
            self = .string(s)
        case let d as Date:
            self = .string(ISO8601DateFormatter().string(from: d))
        case let a as [Any]:
            self = .array(a.map { JSONValue(any: $0) })
        case let o as [String: Any]:
            self = .object(o.mapValues { JSONValue(any: $0) })
        default:
            self = .string(String(describing: value!))
        }
    }

    /// Compact JSON text, for printing `eval` results.
    public var text: String {
        if case let .string(s) = self { return s }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(self)).map { String(decoding: $0, as: UTF8.self) } ?? "null"
    }
}

extension NSNumber {
    /// Booleans arrive as NSNumber too. Darwin marks them as CFBoolean;
    /// Linux Foundation has no CoreFoundation API, but gives them the C type
    /// code of `BOOL` ("c"), and JSON integers never get that code there.
    fileprivate var isBoolean: Bool {
        #if canImport(Darwin)
            CFGetTypeID(self) == CFBooleanGetTypeID()
        #else
            String(cString: objCType) == "c"
        #endif
    }
}

/// Parses `glassmux browser …` arguments into a request, and formats the
/// answer. Lives here, not in the CLI, so it's tested.
public enum BrowserCommandLine {
    public static let usage = """
        usage: glassmux browser <command> [--pane ID] [--json]

        creating:
          open URL [--split right|down] [--focus true|false]
                                   open a browser pane in this workspace; prints its pane id.
                                   Doesn't take focus when run by an agent unless --focus true.
        navigating:
          navigate URL | back | forward | reload
        reading:
          snapshot [-i|--interactive]  the page as a text tree; refs (e1, e2, …) mark what you
                                   can act on, valid until the next snapshot or navigation
          get url|title | get text|html [SELECTOR]
          screenshot [PATH]        save a PNG; prints its path
          console                  logs and errors the page printed
        acting (each takes --snapshot-after):
          click REF | fill REF TEXT | type TEXT | press KEY
          scroll up|down|left|right [PIXELS] | eval JS
        waiting:
          wait --selector CSS | --text TEXT | --url-contains TEXT | --load-state load|domcontentloaded
               [--timeout-ms N]   (default 10000)

        Without --pane, commands use the only browser in your workspace.
        """

    /// Things agents may try that a WKWebView can't do (no DevTools protocol).
    static let unsupported: [String: String] = [
        "route": "network mocking", "network": "network inspection", "trace": "tracing",
        "tracing": "tracing", "cdp": "the Chrome DevTools Protocol", "connect": "attaching Playwright or Puppeteer",
        "mouse": "raw mouse input", "keyboard": "raw keyboard input", "upload": "file uploads",
        "download": "downloads", "pdf": "printing to PDF", "har": "HAR recording",
    ]

    /// - Parameters:
    ///   - caller: the workspace or agent this runs in, from the environment.
    ///   - cwd: to resolve a relative screenshot path (the app's directory differs).
    public static func parse(_ arguments: [String], caller: String?, cwd: String) -> Result<
        BrowserRequest, GlassmuxError
    > {
        var args = arguments
        func fail(_ message: String) -> Result<BrowserRequest, GlassmuxError> { .failure(GlassmuxError(message)) }
        func take(_ name: String) -> String?? {
            guard let i = args.firstIndex(where: { $0 == name || $0.hasPrefix(name + "=") }) else { return nil }
            if args[i].hasPrefix(name + "=") {
                defer { args.remove(at: i) }
                return .some(String(args[i].dropFirst(name.count + 1)))
            }
            guard i + 1 < args.count else {
                args.remove(at: i)
                return .some(nil)
            }
            defer { args.removeSubrange(i...i + 1) }
            return .some(args[i + 1])
        }
        func flag(_ names: String...) -> Bool {
            guard let i = args.firstIndex(where: names.contains) else { return false }
            args.remove(at: i)
            return true
        }

        args.removeAll { $0 == "--json" }
        guard let verb = args.first else { return fail("missing browser command\n\n\(usage)") }
        args.removeFirst()
        if let what = unsupported[verb] {
            return .failure(
                GlassmuxError(
                    "not supported: \(what). glassmux browsers are WKWebViews, which have no DevTools protocol; use snapshot, click, fill and eval instead",
                    code: BrowserErrorCode.notSupported))
        }
        guard let action = BrowserRequest.Action(rawValue: verb) else {
            return fail("unknown browser command \(verb)\n\n\(usage)")
        }
        var r = BrowserRequest(action, caller: caller)

        switch take("--pane") {
        case nil: break
        case let .some(value):
            guard let value, let id = PaneID(value.hasPrefix("p") ? String(value.dropFirst()) : value) else {
                return fail("--pane needs a pane id (see glassmux ls)")
            }
            r.pane = id
        }
        if action.acts {
            r.snapshotAfter = flag("--snapshot-after") ? true : nil
        }

        switch action {
        case .open:
            if case let .some(value) = take("--split") {
                guard let value, let axis = SplitAxis(rawValue: value) else {
                    return fail("--split takes right or down")
                }
                r.split = axis
            }
            if case let .some(value) = take("--focus") {
                switch value {
                case "true", "yes", "1": r.focus = true
                case "false", "no", "0": r.focus = false
                default: return fail("--focus takes true or false")
                }
            }
            guard let url = args.first else { return fail("open which URL?") }
            guard let normalized = BrowserAddress.normalize(url) else {
                return fail("\(url) isn't a URL; try something like localhost:3000 or https://example.com")
            }
            r.url = normalized
            args.removeFirst()
        case .navigate:
            guard let url = args.first else { return fail("navigate where?") }
            guard let normalized = BrowserAddress.normalize(url) else {
                return fail("\(url) isn't a URL; try something like localhost:3000 or https://example.com")
            }
            r.url = normalized
            args.removeFirst()
        case .back, .forward, .reload, .console:
            break
        case .snapshot:
            r.interactive = flag("-i", "--interactive") ? true : nil
        case .get:
            guard let raw = args.first, let property = BrowserRequest.Property(rawValue: raw) else {
                return fail("get what? url, title, text [SELECTOR] or html [SELECTOR]")
            }
            r.property = property
            args.removeFirst()
            if property == .text || property == .html, !args.isEmpty {
                r.selector = args.joined(separator: " ")
                args.removeAll()
            }
        case .screenshot:
            if let path = args.first {
                let url = URL(
                    fileURLWithPath: (path as NSString).expandingTildeInPath,
                    relativeTo: URL(fileURLWithPath: cwd, isDirectory: true))
                r.path = url.standardizedFileURL.path
                args.removeFirst()
            }
        case .click, .fill:
            guard let raw = args.first else { return fail("\(verb) which element? pass a ref from snapshot, like e3") }
            guard let ref = normalizeRef(raw) else {
                return fail("\(raw) isn't a ref; run glassmux browser snapshot and use one of its refs, like e3")
            }
            r.ref = ref
            args.removeFirst()
            if action == .fill {
                guard !args.isEmpty else { return fail("fill \(ref) with what?") }
                r.text = args.joined(separator: " ")
                args.removeAll()
            }
        case .type:
            guard !args.isEmpty else { return fail("type what?") }
            r.text = args.joined(separator: " ")
            args.removeAll()
        case .press:
            guard let key = args.first else { return fail("press which key? (Enter, Tab, Escape, ArrowDown, a, …)") }
            r.key = key
            args.removeFirst()
        case .scroll:
            guard let raw = args.first, let direction = BrowserRequest.ScrollDirection(rawValue: raw) else {
                return fail("scroll up, down, left or right?")
            }
            r.direction = direction
            args.removeFirst()
            if let px = args.first {
                guard let n = Int(px), n > 0 else { return fail("scroll distance must be a positive number of pixels") }
                r.pixels = n
                args.removeFirst()
            }
        case .eval:
            guard !args.isEmpty else { return fail("eval what JavaScript?") }
            r.script = args.joined(separator: " ")
            args.removeAll()
        case .wait:
            let options: [(String, BrowserRequest.WaitCondition.Kind)] = [
                ("--selector", .selector), ("--text", .text), ("--url-contains", .urlContains),
                ("--load-state", .loadState),
            ]
            for (name, kind) in options {
                if case let .some(value) = take(name) {
                    guard let value, !value.isEmpty else { return fail("\(name) needs a value") }
                    guard r.wait == nil else { return fail("wait for one thing at a time") }
                    if kind == .loadState, !["load", "domcontentloaded"].contains(value) {
                        return fail("--load-state takes load or domcontentloaded")
                    }
                    r.wait = .init(kind, value)
                }
            }
            guard r.wait != nil else {
                return fail("wait for what? --selector, --text, --url-contains or --load-state")
            }
        }
        if case let .some(value) = take("--timeout-ms") {
            guard let value, let ms = Int(value), ms > 0 else { return fail("--timeout-ms needs a positive number") }
            r.timeoutMs = ms
        }
        if let extra = args.first {
            return fail("unexpected argument \(extra) for browser \(verb)")
        }
        return .success(r)
    }

    /// "e3", "@e3" and "ref=e3" all mean e3.
    static func normalizeRef(_ raw: String) -> String? {
        var ref = raw
        if ref.hasPrefix("@") { ref.removeFirst() }
        if ref.hasPrefix("ref=") { ref.removeFirst(4) }
        guard ref.count > 1, ref.first == "e", Int(ref.dropFirst()) != nil else { return nil }
        return ref
    }

    /// How long the CLI waits for the app: the command's own timeout plus
    /// room for the page load around it.
    public static func clientTimeout(for request: BrowserRequest) -> TimeInterval {
        TimeInterval(request.timeoutMs ?? BrowserRequest.defaultTimeoutMs) / 1000 + 20
    }

    /// What the CLI prints for a successful command (without --json).
    public static func output(_ result: BrowserResult, for request: BrowserRequest) -> String? {
        switch request.action {
        case .open:
            return "\(result.pane)"
        case .screenshot:
            return result.path
        case .eval:
            if request.snapshotAfter == true, let text = result.text {
                return (result.value?.text ?? "null") + "\n\n" + text
            }
            return result.value?.text ?? "undefined"
        case .console:
            let entries = result.console ?? []
            return entries.isEmpty ? nil : entries.map { "[\($0.level)] \($0.message)" }.joined(separator: "\n")
        default:
            return result.text
        }
    }
}
