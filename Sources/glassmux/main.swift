import Foundation
import GlassmuxCore

/// The `glassmux` command line: how agents, hooks and scripts talk to the
/// running app over its socket (`GLASSMUX_SOCKET`, default
/// ~/.glassmux/glassmux.sock). M4 adds new, capture and kill.

let usage = """
    usage: glassmux <command> [options]

    commands:
      report <starting|working|waiting|idle|exited> [message] [--agent NAME]
                         set an agent's (or workspace's) status; defaults to the
                         pane you run it in ($GLASSMUX_AGENT, else $GLASSMUX_WORKSPACE)
      hook --agent NAME [--reply-json]
                         agent hook (Claude Code, Codex, Gemini CLI): reads the
                         event JSON on stdin. Never fails, and prints nothing
                         (just {} with --reply-json), so it can't break the agent.
      ls [--json]        list workspaces and their agents
      focus NAME         show a workspace or agent and bring the app to the front
      send NAME TEXT     type TEXT into an agent's terminal and press Enter
                         (--no-enter, --force, --pane ID; TEXT - reads stdin)
      browser COMMAND    drive a browser pane (glassmux browser --help)
      ping               check that the app is running
    """

let environment = ProcessInfo.processInfo.environment
let paths = Paths(environment: environment)
var args = Array(CommandLine.arguments.dropFirst())

/// Remove `--name VALUE` (or `--name=VALUE`) from `args` and return VALUE.
@MainActor func takeOption(_ name: String) -> String? {
    for (i, arg) in args.enumerated() {
        if arg == name, i + 1 < args.count {
            let value = args[i + 1]
            args.removeSubrange(i...i + 1)
            return value
        }
        if arg.hasPrefix(name + "=") {
            args.remove(at: i)
            return String(arg.dropFirst(name.count + 1))
        }
    }
    return nil
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("glassmux: \(message)\n".utf8))
    exit(1)
}

/// Who a command is about: `--agent`/`--workspace`, else the pane it runs in.
@MainActor func target() -> String? {
    takeOption("--agent") ?? takeOption("--workspace")
        ?? environment["GLASSMUX_AGENT"].flatMap { $0.isEmpty ? nil : $0 }
        ?? environment["GLASSMUX_WORKSPACE"].flatMap { $0.isEmpty ? nil : $0 }
}

@MainActor func send(_ command: Command) -> Response {
    do {
        return try SocketClient.send(Request(command), to: paths.socket)
    } catch {
        fail(error.localizedDescription)
    }
}

guard let command = args.first else {
    print(usage)
    exit(0)
}
args.removeFirst()

switch command {
case "hook":
    // Hooks must never get in the agent's way: swallow every error, print
    // nothing, always exit 0, and give up quickly if the app is busy.
    // Gemini CLI reads a hook's stdout as JSON: `{}` changes nothing.
    let replyJSON = args.contains("--reply-json")
    if replyJSON { print("{}") }
    let workspace = target()
    let input = FileHandle.standardInput.readDataToEndOfFile()
    if let workspace {
        _ = try? SocketClient.send(
            Request(.hook(workspace: workspace, payload: JSONValue.parse(input))),
            to: paths.socket, timeout: 2)
    }
    exit(0)

case "report":
    guard let workspace = target() else {
        fail("which agent? run this inside a glassmux terminal or pass --agent NAME")
    }
    guard let raw = args.first else { fail("missing status\n\n\(usage)") }
    guard let status = AgentStatus(parsing: raw) else {
        fail("unknown status \(raw); use starting, working, waiting, idle or exited")
    }
    let message = args.dropFirst().joined(separator: " ")
    let response = send(.report(workspace: workspace, status: status, message: message.isEmpty ? nil : message))
    if !response.ok { fail(response.error ?? "the app refused the report") }

case "ping":
    let response = send(.ping)
    print(response.ok ? "glassmux is running" : (response.error ?? "error"))

case "ls":
    let json = args.contains("--json")
    let response = send(.list)
    guard response.ok, let workspaces = response.workspaces else {
        fail(response.error ?? "the app didn't list its workspaces; is glassmux up to date?")
    }
    if json {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(workspaces) else { fail("could not encode the list") }
        print(String(decoding: data, as: UTF8.self))
    } else {
        print(WorkspaceTable.render(workspaces))
    }

case "browser":
    if args.isEmpty || args.first == "--help" || args.first == "-h" || args.first == "help" {
        print(BrowserCommandLine.usage)
        exit(0)
    }
    let json = args.contains("--json")
    let caller =
        environment["GLASSMUX_AGENT"].flatMap { $0.isEmpty ? nil : $0 }
        ?? environment["GLASSMUX_WORKSPACE"].flatMap { $0.isEmpty ? nil : $0 }
    let request: BrowserRequest
    switch BrowserCommandLine.parse(args, caller: caller, cwd: FileManager.default.currentDirectoryPath) {
    case let .success(r): request = r
    case let .failure(error): fail(error.message)
    }
    let response: Response
    do {
        response = try SocketClient.send(
            Request(.browser(request)), to: paths.socket, timeout: BrowserCommandLine.clientTimeout(for: request))
    } catch {
        fail(error.localizedDescription)
    }
    if json {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(response) { print(String(decoding: data, as: UTF8.self)) }
        exit(response.ok ? 0 : 1)
    }
    guard response.ok, let result = response.browser else {
        fail(response.error ?? "the browser command failed")
    }
    // ok with an error: it worked, with a caveat (a page that didn't load).
    if let warning = response.error { FileHandle.standardError.write(Data("glassmux: \(warning)\n".utf8)) }
    if let output = BrowserCommandLine.output(result, for: request) { print(output) }

case "focus":
    guard let name = args.first else { fail("focus which workspace or agent?\n\n\(usage)") }
    let response = send(.focus(target: name))
    if !response.ok { fail(response.error ?? "the app refused to focus \(name)") }

case "send":
    if args.first == "--help" || args.first == "-h" {
        print(SendCommandLine.usage)
        exit(0)
    }
    let request: SendRequest
    switch SendCommandLine.parse(
        args, stdin: { String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self) })
    {
    case let .success(r): request = r
    case let .failure(error): fail(error.message)
    }
    let response = send(.send(request))
    if !response.ok { fail(response.error ?? "the app refused to send") }

case "-h", "--help", "help":
    print(usage)

default:
    fail("unknown command \(command)\n\n\(usage)")
}
