import Foundation

/// Everything needed to rebuild the window after a restart: workspaces,
/// split layouts (with divider ratios), each pane's directory, and agents.
/// Processes don't survive; agents come back as shells in their worktrees.
public struct SessionSnapshot: Codable, Equatable, Sendable {
    /// Bumped when the format changes incompatibly; older files are ignored.
    public static let currentVersion = 1

    public var version: Int
    public var savedAt: Date
    public var workspaces: [WorkspaceSnapshot]
    public var selectedIndex: Int?

    public struct WorkspaceSnapshot: Codable, Equatable, Sendable {
        public var name: String
        public var tree: SplitNode
        public var focused: PaneID
        public var zoomed: Bool
        /// Working directory per pane (last one the shell reported).
        public var directories: [PaneID: String]
        public var agents: [PaneID: AgentSnapshot]
        /// URL per browser pane. Optional so sessions saved before browsers
        /// existed still load.
        public var browsers: [PaneID: String]?
    }

    public struct AgentSnapshot: Codable, Equatable, Sendable {
        public var name: String
        public var launch: AgentLaunch
        /// Last known status, for the record ("idle · finished turn").
        public var lastStatus: AgentStatus
        public var lastDetail: String
        /// Claude Code conversation to resume.
        public var sessionID: String?
    }

    /// Capture `list`. `directory` gives each pane's current directory.
    public init(list: WorkspaceList, directory: (PaneID) -> String?, now: Date = Date()) {
        version = Self.currentVersion
        savedAt = now
        selectedIndex = list.selectedIndex
        workspaces = list.workspaces.map { ws in
            var dirs: [PaneID: String] = [:]
            for pane in ws.panes {
                if let d = directory(pane) { dirs[pane] = d }
            }
            return WorkspaceSnapshot(
                name: ws.name, tree: ws.tree, focused: ws.focused, zoomed: ws.zoomed,
                directories: dirs,
                agents: ws.agents.mapValues {
                    AgentSnapshot(
                        name: $0.name, launch: $0.launch,
                        lastStatus: $0.status.status, lastDetail: $0.status.detail,
                        sessionID: $0.sessionID)
                },
                browsers: ws.browsers.isEmpty ? nil : ws.browsers.mapValues(\.url)
            )
        }
    }

    // MARK: - Files

    public func save(to url: URL) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(self).write(to: url, options: .atomic)
    }

    /// The saved session, or nil if there is none, it's unreadable, or it's
    /// from an incompatible version. Never throws: a bad session file must
    /// not stop the app from starting.
    public static func load(from url: URL) -> SessionSnapshot? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let snapshot = try? decoder.decode(SessionSnapshot.self, from: data),
            snapshot.version == currentVersion, !snapshot.workspaces.isEmpty
        else { return nil }
        return snapshot
    }
}

/// A pane to recreate after restoring a session.
public struct RestoredPane: Equatable, Sendable {
    public var workspace: WorkspaceID
    public var pane: PaneID
    public var directory: String?
    /// Set for panes that ran an agent (it isn't restarted automatically).
    public var agent: PaneAgent?
    /// Set for browser panes: the page to load again.
    public var browser: BrowserPane?

    public var kind: PaneKind { browser == nil ? .terminal : .browser }
}

extension WorkspaceList {
    /// Rebuild workspaces from a snapshot. Pane ids are renumbered (they're
    /// only unique within a run); layouts, ratios, focus and zoom are kept.
    /// Agents come back as *exited*: their process didn't survive.
    public mutating func restore(_ snapshot: SessionSnapshot, now: Date = Date()) -> [RestoredPane] {
        var restored: [RestoredPane] = []
        for saved in snapshot.workspaces {
            // Skip names already in use (restoring twice, or a clash).
            guard !isNameTaken(saved.name) else { continue }
            var mapping: [PaneID: PaneID] = [:]
            for old in saved.tree.panes {
                mapping[old] = allocatePaneID()
            }
            let tree = saved.tree.renumbered(mapping)
            let focused = mapping[saved.focused] ?? tree.panes[0]
            var agents: [PaneID: PaneAgent] = [:]
            for (old, agent) in saved.agents {
                guard let new = mapping[old], !isNameTaken(agent.name) else { continue }
                agents[new] = PaneAgent(
                    name: agent.name, launch: agent.launch,
                    status: StatusInfo(
                        status: .exited,
                        detail: "not running since the app restarted",
                        since: now, updated: now, needsAttention: false),
                    sessionID: agent.sessionID
                )
            }
            var browsers: [PaneID: BrowserPane] = [:]
            for (old, url) in saved.browsers ?? [:] {
                if let new = mapping[old], agents[new] == nil { browsers[new] = BrowserPane(url: url) }
            }
            let id = appendRestored(
                name: saved.name, tree: tree, focused: focused,
                zoomed: saved.zoomed && tree.panes.count > 1, agents: agents, browsers: browsers)
            for old in saved.tree.panes {
                let new = mapping[old]!
                restored.append(
                    RestoredPane(
                        workspace: id, pane: new,
                        directory: saved.directories[old], agent: agents[new], browser: browsers[new]))
            }
        }
        if let index = snapshot.selectedIndex, workspaces.indices.contains(index) {
            select(index: index)
        } else if let first = workspaces.first {
            select(id: first.id)
        }
        return restored
    }
}

extension SplitNode {
    /// The same tree with pane ids replaced through `mapping`.
    func renumbered(_ mapping: [PaneID: PaneID]) -> SplitNode {
        switch self {
        case let .leaf(id):
            return .leaf(mapping[id] ?? id)
        case let .split(axis, ratio, first, second):
            return .split(axis, ratio: ratio, first: first.renumbered(mapping), second: second.renumbered(mapping))
        }
    }
}
