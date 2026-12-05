import Foundation

/// `glassmux send`: type text into an agent's (or a shell's) terminal, as
/// if it were pasted, then press Enter. Voice control is a front end for
/// this same path.
public struct SendRequest: Equatable, Sendable {
    public enum Target: Equatable, Sendable {
        /// An agent or workspace name, resolved like `glassmux focus`.
        case name(String)
        /// A pane id from `glassmux ls`.
        case pane(PaneID)
    }

    public var target: Target
    public var text: String
    /// Press Enter after the text (`--no-enter` turns it off).
    public var submit: Bool
    /// Send even if the agent is blocked on a prompt or has exited.
    public var force: Bool

    public init(target: Target, text: String, submit: Bool = true, force: Bool = false) {
        self.target = target
        self.text = text
        self.submit = submit
        self.force = force
    }

    /// What the event log records: the text, flattened and cut short.
    public var logDetail: String {
        "sent: " + Hooks.oneLine(text, max: 120) + (submit ? "" : " (no enter)") + (force ? " (forced)" : "")
    }
}

/// Stable reasons a send was refused (`Response.code`), for scripts and the
/// voice panel.
public enum SendErrorCode {
    /// The agent is waiting on a permission prompt or question.
    public static let blocked = "blocked"
    /// The agent has exited; its pane is a plain shell now.
    public static let exited = "exited"
    /// No such agent, workspace or pane.
    public static let notFound = "not_found"
    /// The target isn't a terminal (a browser pane), or is ambiguous.
    public static let badTarget = "bad_target"
}

extension WorkspaceList {
    /// Where a send goes: the terminal pane, and the name to log it under.
    public struct SendDestination: Equatable, Sendable {
        public var pane: PaneID
        public var name: String
    }

    /// Which terminal a `send` types into, or why it must not.
    ///
    /// A name is an agent first, then a workspace; a workspace must have a
    /// single terminal, because focus isn't a safe guess (the user may be
    /// looking at another pane). Agents blocked on a prompt or exited are
    /// refused unless `force`: text typed there would answer the prompt or
    /// run in the shell left behind.
    public func resolveSend(_ request: SendRequest) -> Result<SendDestination, GlassmuxError> {
        let pane: PaneID
        let workspace: Workspace
        switch request.target {
        case let .pane(id):
            guard let ws = self.workspace(containing: id) else {
                return .failure(
                    GlassmuxError("no pane \(id); run glassmux ls to see the panes", code: SendErrorCode.notFound))
            }
            (pane, workspace) = (id, ws)
        case let .name(name):
            if let hit = agent(named: name) {
                (pane, workspace) = (hit.pane, hit.workspace)
            } else if let ws = self.workspace(named: name) {
                let terminals = ws.panes.filter { ws.kind(of: $0) != .browser }
                guard terminals.count == 1 else {
                    let ids = terminals.map(String.init).joined(separator: ", ")
                    return .failure(
                        GlassmuxError(
                            terminals.isEmpty
                                ? "workspace \(name) has no terminal"
                                : "workspace \(name) has several terminals (panes \(ids)); pass --pane ID",
                            code: SendErrorCode.badTarget))
                }
                (pane, workspace) = (terminals[0], ws)
            } else {
                return .failure(
                    GlassmuxError(
                        "no agent or workspace named \(name); run glassmux ls to see them",
                        code: SendErrorCode.notFound))
            }
        }
        if workspace.kind(of: pane) == .browser {
            return .failure(
                GlassmuxError(
                    "pane \(pane) is a browser, not a terminal; use glassmux browser fill/type",
                    code: SendErrorCode.badTarget))
        }
        guard let agent = workspace.agents[pane] else {
            return .success(SendDestination(pane: pane, name: workspace.name))
        }
        if !request.force {
            switch agent.status.status {
            case .waiting:
                let why = agent.status.detail.isEmpty ? "" : " (\(agent.status.detail))"
                return .failure(
                    GlassmuxError(
                        "\(agent.name) is blocked on a prompt\(why); answer it in the app, or pass --force to type anyway",
                        code: SendErrorCode.blocked))
            case .exited:
                return .failure(
                    GlassmuxError(
                        "\(agent.name) has exited; its pane is a plain shell now. Restart the agent, or pass --force to type there anyway",
                        code: SendErrorCode.exited))
            case .starting, .working, .idle:
                break
            }
        }
        return .success(SendDestination(pane: pane, name: agent.name))
    }
}

/// Parsing `glassmux send`'s arguments, kept here so it's tested.
public enum SendCommandLine {
    public static let usage = """
        usage: glassmux send NAME [--no-enter] [--force] TEXT…
               glassmux send --pane ID [--no-enter] [--force] TEXT…

        Types TEXT into an agent's (or workspace's) terminal as a paste, then
        presses Enter. TEXT "-" reads it from stdin. NAME is an agent or
        workspace (see glassmux ls); --pane ID picks a terminal pane.

          --no-enter   type the text but don't submit it
          --force      send even if the agent is blocked on a prompt or has exited
        """

    /// - Parameter stdin: read when the text is `-`.
    public static func parse(_ args: [String], stdin: () -> String) -> Result<SendRequest, GlassmuxError> {
        var submit = true
        var force = false
        var pane: PaneID?
        var words: [String] = []
        var i = 0
        var optionsDone = false
        while i < args.count {
            let arg = args[i]
            i += 1
            if optionsDone || !arg.hasPrefix("--") {
                words.append(arg)
                continue
            }
            switch arg {
            case "--": optionsDone = true
            case "--no-enter": submit = false
            case "--force": force = true
            case "--pane":
                guard i < args.count else { return .failure(GlassmuxError("--pane needs a pane id (see glassmux ls)")) }
                guard let id = PaneID(args[i]) else {
                    return .failure(GlassmuxError("--pane takes a number (see glassmux ls), not \(args[i])"))
                }
                pane = id
                i += 1
            default:
                if arg.hasPrefix("--pane="), let id = PaneID(arg.dropFirst("--pane=".count)) {
                    pane = id
                } else {
                    return .failure(GlassmuxError("unknown option \(arg)\n\n\(usage)"))
                }
            }
        }
        let target: SendRequest.Target
        if let pane {
            target = .pane(pane)
        } else {
            guard !words.isEmpty else { return .failure(GlassmuxError("send to which agent?\n\n\(usage)")) }
            target = .name(words.removeFirst())
        }
        var text: String
        if words == ["-"] {
            // `echo` and heredocs end in a newline; it isn't meant as Enter.
            text = stdin()
            while text.last?.isNewline == true { text.removeLast() }
        } else {
            text = words.joined(separator: " ")
        }
        if text.isEmpty && !submit {
            return .failure(GlassmuxError("nothing to send: give some text, or drop --no-enter to just press Enter"))
        }
        return .success(SendRequest(target: target, text: text, submit: submit, force: force))
    }
}
