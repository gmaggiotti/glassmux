import Foundation

/// What `glassmux ls` reports about one workspace. Part of the socket
/// protocol, so keep fields additive and optional where they can be absent.
public struct WorkspaceSummary: Codable, Equatable, Sendable {
    public var name: String
    /// The workspace shown in the window.
    public var selected: Bool
    /// The most urgent status among its agents (and its own).
    public var status: AgentStatus?
    /// Panes in reading order.
    public var panes: [PaneSummary]

    public init(name: String, selected: Bool, status: AgentStatus?, panes: [PaneSummary]) {
        self.name = name
        self.selected = selected
        self.status = status
        self.panes = panes
    }
}

public struct PaneSummary: Codable, Equatable, Sendable {
    /// Stable for the life of the pane; later commands can target it.
    public var id: PaneID
    public var kind: PaneKind
    public var focused: Bool
    /// The terminal's working directory, when the app knows it.
    public var cwd: String?
    public var agent: AgentSummary?
    /// The page a browser pane shows.
    public var url: String?

    public init(
        id: PaneID, kind: PaneKind = .terminal, focused: Bool, cwd: String?, agent: AgentSummary?, url: String? = nil
    ) {
        self.id = id
        self.kind = kind
        self.focused = focused
        self.cwd = cwd
        self.agent = agent
        self.url = url
    }

    private enum CodingKeys: String, CodingKey {
        case id, kind, focused, cwd, agent, url
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(PaneID.self, forKey: .id)
        // Apps from before browser panes don't send a kind.
        kind = try c.decodeIfPresent(PaneKind.self, forKey: .kind) ?? .terminal
        focused = try c.decode(Bool.self, forKey: .focused)
        cwd = try c.decodeIfPresent(String.self, forKey: .cwd)
        agent = try c.decodeIfPresent(AgentSummary.self, forKey: .agent)
        url = try c.decodeIfPresent(String.self, forKey: .url)
    }
}

public struct AgentSummary: Codable, Equatable, Sendable {
    public var name: String
    /// The command it was started with (`claude`, `codex`, …).
    public var command: String
    public var status: AgentStatus
    public var detail: String
    /// When it entered its current status.
    public var since: Date
    public var branch: String?

    public init(name: String, command: String, status: AgentStatus, detail: String, since: Date, branch: String?) {
        self.name = name
        self.command = command
        self.status = status
        self.detail = detail
        self.since = since
        self.branch = branch
    }
}

extension WorkspaceList {
    /// Everything `ls` reports. `cwd` looks up a pane's working directory,
    /// which only the app (through libghostty) knows.
    public func summaries(cwd: (PaneID) -> String? = { _ in nil }) -> [WorkspaceSummary] {
        workspaces.map { ws in
            WorkspaceSummary(
                name: ws.name, selected: ws.id == selectedID, status: ws.summaryStatus,
                panes: ws.panes.map { pane in
                    PaneSummary(
                        id: pane, kind: ws.kind(of: pane), focused: pane == ws.focused,
                        cwd: ws.browsers[pane] == nil ? cwd(pane) : nil,
                        agent: ws.agents[pane].map { a in
                            AgentSummary(
                                name: a.name, command: a.launch.agent, status: a.status.status,
                                detail: a.status.detail, since: a.status.since, branch: a.launch.workdir.branch)
                        },
                        url: ws.browsers[pane]?.url)
                })
        }
    }
}

/// The human-readable table `glassmux ls` prints: one row per workspace
/// (`*` marks the one on screen), with its agents and browsers indented
/// underneath.
public enum WorkspaceTable {
    public static func render(_ workspaces: [WorkspaceSummary], now: Date = Date()) -> String {
        guard !workspaces.isEmpty else { return "no workspaces" }
        var rows: [[String]] = []
        for ws in workspaces {
            let count = ws.panes.count == 1 ? "1 pane" : "\(ws.panes.count) panes"
            rows.append([(ws.selected ? "* " : "  ") + ws.name, ws.status?.rawValue ?? "-", "", count])
            for pane in ws.panes {
                if let agent = pane.agent {
                    rows.append([
                        "    " + agent.name, agent.status.rawValue, RelativeAge.format(since: agent.since, now: now),
                        agent.detail,
                    ])
                } else if pane.kind == .browser {
                    rows.append([
                        "    browser \(pane.id)", "", "", pane.url.flatMap { $0.isEmpty ? nil : $0 } ?? "blank",
                    ])
                }
            }
        }
        let widths = (0..<3).map { col in rows.map { $0[col].count }.max() ?? 0 }
        return rows.map { row in
            (0..<3).map { row[$0].padding(toLength: widths[$0], withPad: " ", startingAt: 0) }
                .joined(separator: "  ") + "  " + row[3]
        }
        .map { $0.replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression) }
        .joined(separator: "\n")
    }
}
