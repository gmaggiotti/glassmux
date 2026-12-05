import Foundation

/// The app's socket protocol: one JSON object per line in each direction.
///
///     → {"v":1,"cmd":"report","workspace":"auth","status":"waiting","message":"needs you"}
///     ← {"v":1,"ok":true}
///
/// `v` lets the format evolve: the app rejects versions it doesn't know with
/// an error telling the user to update. New fields are optional, so an
/// older CLI still reads a newer app's responses.
public enum SocketProtocol {
    public static let version = 1
}

/// Any JSON value, so payloads (like Claude Code's hook JSON) can travel
/// inside a typed request without losing anything.
public enum JSONValue: Codable, Equatable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    public init(from decoder: any Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() {
            self = .null
        } else if let b = try? c.decode(Bool.self) {
            self = .bool(b)
        } else if let n = try? c.decode(Double.self) {
            self = .number(n)
        } else if let s = try? c.decode(String.self) {
            self = .string(s)
        } else if let a = try? c.decode([JSONValue].self) {
            self = .array(a)
        } else {
            self = .object(try c.decode([String: JSONValue].self))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case let .bool(b): try c.encode(b)
        case let .number(n): try c.encode(n)
        case let .string(s): try c.encode(s)
        case let .array(a): try c.encode(a)
        case let .object(o): try c.encode(o)
        }
    }

    /// Parse raw JSON text; anything unparseable becomes `.null`.
    public static func parse(_ data: Data) -> JSONValue {
        (try? JSONDecoder().decode(JSONValue.self, from: data)) ?? .null
    }

    public var data: Data {
        (try? JSONEncoder().encode(self)) ?? Data("null".utf8)
    }
}

public enum Command: Equatable, Sendable {
    /// Claude Code hook event (the JSON it passed on stdin).
    case hook(workspace: String, payload: JSONValue)
    /// `glassmux report <status> [message]`.
    case report(workspace: String, status: AgentStatus, message: String?)
    /// Is the app there? (The CLI uses it to wait for startup.)
    case ping
    /// `glassmux ls`: every workspace, its panes and their agents.
    case list
    /// `glassmux focus <name>`: bring a workspace or agent into view.
    case focus(target: String)
    /// `glassmux browser …`.
    case browser(BrowserRequest)
    /// `glassmux send`: type text into an agent's terminal.
    case send(SendRequest)
}

public struct Request: Equatable, Sendable {
    public var version: Int
    public var command: Command

    public init(_ command: Command, version: Int = SocketProtocol.version) {
        self.version = version
        self.command = command
    }
}

extension Request: Codable {
    private enum Keys: String, CodingKey {
        case v, cmd, workspace, payload, status, message, browser, pane, text, submit, force
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        version = try c.decode(Int.self, forKey: .v)
        let cmd = try c.decode(String.self, forKey: .cmd)
        switch cmd {
        case "hook":
            command = try .hook(
                workspace: c.decode(String.self, forKey: .workspace),
                payload: c.decodeIfPresent(JSONValue.self, forKey: .payload) ?? .null)
        case "report":
            let raw = try c.decode(String.self, forKey: .status)
            guard let status = AgentStatus(parsing: raw) else {
                throw DecodingError.dataCorruptedError(
                    forKey: .status, in: c,
                    debugDescription: "unknown status \(raw); use starting, working, waiting, idle or exited"
                )
            }
            command = try .report(
                workspace: c.decode(String.self, forKey: .workspace), status: status,
                message: c.decodeIfPresent(String.self, forKey: .message))
        case "ping":
            command = .ping
        case "ls":
            command = .list
        case "focus":
            command = try .focus(target: c.decode(String.self, forKey: .workspace))
        case "browser":
            command = try .browser(c.decode(BrowserRequest.self, forKey: .browser))
        case "send":
            let target: SendRequest.Target
            if let pane = try c.decodeIfPresent(PaneID.self, forKey: .pane) {
                target = .pane(pane)
            } else {
                target = try .name(c.decode(String.self, forKey: .workspace))
            }
            command = try .send(
                SendRequest(
                    target: target, text: c.decode(String.self, forKey: .text),
                    submit: c.decodeIfPresent(Bool.self, forKey: .submit) ?? true,
                    force: c.decodeIfPresent(Bool.self, forKey: .force) ?? false))
        default:
            throw DecodingError.dataCorruptedError(
                forKey: .cmd, in: c, debugDescription: "unknown command \(cmd); is glassmux up to date?"
            )
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        try c.encode(version, forKey: .v)
        switch command {
        case let .hook(workspace, payload):
            try c.encode("hook", forKey: .cmd)
            try c.encode(workspace, forKey: .workspace)
            try c.encode(payload, forKey: .payload)
        case let .report(workspace, status, message):
            try c.encode("report", forKey: .cmd)
            try c.encode(workspace, forKey: .workspace)
            try c.encode(status.rawValue, forKey: .status)
            try c.encodeIfPresent(message, forKey: .message)
        case .ping:
            try c.encode("ping", forKey: .cmd)
        case .list:
            try c.encode("ls", forKey: .cmd)
        case let .focus(target):
            try c.encode("focus", forKey: .cmd)
            try c.encode(target, forKey: .workspace)
        case let .browser(request):
            try c.encode("browser", forKey: .cmd)
            try c.encode(request, forKey: .browser)
        case let .send(request):
            try c.encode("send", forKey: .cmd)
            switch request.target {
            case let .name(name): try c.encode(name, forKey: .workspace)
            case let .pane(pane): try c.encode(pane, forKey: .pane)
            }
            try c.encode(request.text, forKey: .text)
            try c.encode(request.submit, forKey: .submit)
            try c.encode(request.force, forKey: .force)
        }
    }
}

public struct Response: Codable, Equatable, Sendable {
    public var v: Int
    public var ok: Bool
    public var error: String?
    /// Why it failed, for scripts (see `BrowserErrorCode`).
    public var code: String?
    /// The answer to `ls`.
    public var workspaces: [WorkspaceSummary]?
    /// The answer to a browser command.
    public var browser: BrowserResult?

    public init(
        v: Int = SocketProtocol.version, ok: Bool, error: String? = nil, code: String? = nil,
        workspaces: [WorkspaceSummary]? = nil, browser: BrowserResult? = nil
    ) {
        self.v = v
        self.ok = ok
        self.error = error
        self.code = code
        self.workspaces = workspaces
        self.browser = browser
    }

    public static let ok = Response(ok: true)

    public static func failure(_ message: String, code: String? = nil) -> Response {
        Response(ok: false, error: message, code: code)
    }

    public static func failure(_ error: GlassmuxError) -> Response {
        Response(ok: false, error: error.message, code: error.code)
    }
}

/// Line framing: each message is compact JSON followed by "\n".
public enum LineCodec {
    public static func encode(_ value: some Encodable) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        var data = try encoder.encode(value)
        data.append(0x0A)
        return data
    }

    /// Decode one response line (the client side).
    public static func decodeResponse(_ line: Data) throws -> Response {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(Response.self, from: line)
    }

    /// Decode one request line, turning any problem into a response the
    /// client can show (wrong version, unknown command, bad JSON).
    public static func decodeRequest(_ line: Data) -> Result<Request, GlassmuxError> {
        do {
            let request = try JSONDecoder().decode(Request.self, from: line)
            guard request.version == SocketProtocol.version else {
                return .failure(
                    GlassmuxError(
                        "protocol version \(request.version) isn't supported (the app speaks \(SocketProtocol.version)); update glassmux"
                    ))
            }
            return .success(request)
        } catch let DecodingError.dataCorrupted(context) {
            return .failure(GlassmuxError(context.debugDescription))
        } catch {
            return .failure(GlassmuxError("bad request: \(error.localizedDescription)"))
        }
    }
}
