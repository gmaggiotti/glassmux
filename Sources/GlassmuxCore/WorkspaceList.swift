import Foundation

// Foundation on Linux defines CGRect and CGFloat itself.
#if canImport(CoreGraphics)
    import CoreGraphics
#endif

public typealias WorkspaceID = Int

/// A named split tree of panes. A pane is a terminal (which can run an
/// agent) or a browser.
public struct Workspace: Identifiable, Equatable, Codable, Sendable {
    public let id: WorkspaceID
    public var name: String
    public var tree: SplitNode
    /// Always a pane in `tree`.
    public var focused: PaneID
    /// When true, only `focused` is shown, filling the workspace.
    public var zoomed = false
    /// Agents, keyed by the pane they run in.
    public var agents: [PaneID: PaneAgent] = [:]
    /// Browser panes; every other pane is a terminal.
    public var browsers: [PaneID: BrowserPane] = [:]
    /// Status reported for the workspace itself (`glassmux report` from a
    /// plain shell pane), as opposed to one of its agents.
    public var status: StatusInfo?

    public var panes: [PaneID] { tree.panes }

    /// Agent panes in reading order.
    public var agentPanes: [PaneID] { panes.filter { agents[$0] != nil } }

    /// Browser panes in reading order.
    public var browserPanes: [PaneID] { panes.filter { browsers[$0] != nil } }

    public func kind(of pane: PaneID) -> PaneKind {
        browsers[pane] == nil ? .terminal : .browser
    }

    /// Whether `pane` can be seen right now (not hidden behind a zoom).
    public func isVisible(_ pane: PaneID) -> Bool {
        !zoomed || pane == focused
    }

    /// Some agent here is blocked or finished, and hasn't been looked at.
    public var needsAttention: Bool { attention != nil }

    /// What the sidebar dot shows: blocked beats done.
    public var attention: Attention? {
        let all = (agents.values.map(\.status) + [status].compactMap { $0 }).compactMap(\.attention)
        return all.contains(.blocked) ? .blocked : all.first
    }

    /// The most urgent status among its agents (and its own), for the sidebar.
    public var summaryStatus: AgentStatus? {
        (agents.values.map(\.status.status) + [status?.status].compactMap { $0 })
            .max { $0.urgency < $1.urgency }
    }
}

/// An agent running in a pane.
public struct PaneAgent: Equatable, Codable, Sendable {
    /// Its address (hooks report to it), branch suffix and worktree folder.
    public var name: String
    public var launch: AgentLaunch
    public var status: StatusInfo
    /// Conversation to resume: Claude Code's is assigned at launch, then
    /// every agent's is whatever its hooks report.
    public var sessionID: String?

    /// How Resume Agent should restart it: agents glassmux knows reopen
    /// their conversation, others start again.
    public var resumeConversation: AgentWorkspace.Conversation? {
        guard AgentKind(command: launch.agent) != nil else { return nil }
        return sessionID.map { .resume(id: $0) } ?? .continueLatest
    }
}

/// How an agent was started; enough to clean it up and, later, to restore it.
public struct AgentLaunch: Equatable, Codable, Sendable {
    /// "claude", "codex", or a custom command line.
    public var agent: String
    public var prompt: String?
    public var workdir: AgentWorkspace.Prepared

    public init(agent: String, prompt: String?, workdir: AgentWorkspace.Prepared) {
        self.agent = agent
        self.prompt = prompt
        self.workdir = workdir
    }
}

public struct StatusInfo: Equatable, Codable, Sendable {
    public var status: AgentStatus
    /// Last thing the agent did, e.g. "Bash: npm test".
    public var detail: String
    /// When `status` last changed.
    public var since: Date
    /// When `detail` last changed (any event).
    public var updated: Date
    /// Became blocked, or finished a turn, while not visible, and nobody
    /// has looked since.
    public var needsAttention: Bool

    /// Why it wants the user, if it does and they haven't looked yet.
    public var attention: Attention? {
        guard needsAttention else { return nil }
        switch status {
        case .waiting: return .blocked
        case .idle: return .done
        default: return nil
        }
    }

    /// The word the UI shows: "done" until someone looks at a finished
    /// agent, then "idle".
    public var label: String {
        attention == .done ? "done" : status.label
    }
}

/// Why an agent wants the user.
public enum Attention: Sendable, Equatable {
    /// Can't go on until the user acts (a permission prompt, a question).
    case blocked
    /// Finished a turn the user hasn't looked at yet.
    case done
}

extension AgentStatus {
    /// Which status the sidebar shows for a group: the one needing you most.
    public var urgency: Int {
        switch self {
        case .exited: 0
        case .idle: 1
        case .starting: 2
        case .working: 3
        case .waiting: 4
        }
    }
}

/// A status change worth telling the user about.
public struct StatusTransition: Equatable, Sendable {
    public var workspace: WorkspaceID
    /// The agent's pane, or nil for a workspace-level report.
    public var pane: PaneID?
    /// Agent name (or workspace name for a workspace-level report).
    public var name: String
    public var from: AgentStatus?
    public var to: AgentStatus
    public var detail: String
}

/// What closing a pane did.
public enum CloseResult: Equatable, Sendable {
    /// The pane went away; focus moved to `focus` in the same workspace.
    case paneClosed(workspace: WorkspaceID, focus: PaneID)
    /// It was the workspace's last pane, so the workspace closed too.
    case workspaceClosed(WorkspaceID)
    /// The pane isn't known (already closed).
    case notFound
}

/// Every workspace in the window and which one is selected. The app
/// mirrors this into views; all rules about focus and status live here so
/// they can be tested without AppKit.
public struct WorkspaceList: Equatable, Sendable {
    public private(set) var workspaces: [Workspace] = []
    public private(set) var selectedID: WorkspaceID?
    private var lastPane = 0
    private var lastWorkspace = 0

    public init() {}

    public var selected: Workspace? {
        workspaces.first { $0.id == selectedID }
    }

    public var selectedIndex: Int? {
        workspaces.firstIndex { $0.id == selectedID }
    }

    public func workspace(named name: String) -> Workspace? {
        workspaces.first { $0.name == name }
    }

    public func workspace(containing pane: PaneID) -> Workspace? {
        workspaces.first { $0.tree.contains(pane) }
    }

    /// The agent with this name, wherever it runs.
    public func agent(named name: String) -> (workspace: Workspace, pane: PaneID, agent: PaneAgent)? {
        for ws in workspaces {
            if let (pane, agent) = ws.agents.first(where: { $0.value.name == name }) {
                return (ws, pane, agent)
            }
        }
        return nil
    }

    public func agent(in pane: PaneID) -> PaneAgent? {
        workspace(containing: pane)?.agents[pane]
    }

    /// Workspace and agent names share one namespace: both are addresses
    /// for `glassmux report` and the CLI.
    public func isNameTaken(_ name: String) -> Bool {
        workspace(named: name) != nil || agent(named: name) != nil
    }

    /// The pane that should have keyboard focus right now.
    public var focusedPane: PaneID? { selected?.focused }

    // MARK: - Workspaces

    /// Add a workspace with one pane and select it. With `agent`, that pane
    /// runs the agent, and the workspace takes the agent's name.
    @discardableResult
    public mutating func add(
        name: String? = nil, agent: AgentLaunch? = nil, sessionID: String? = nil,
        now: Date = Date()
    )
        -> (workspace: WorkspaceID, pane: PaneID)
    {
        lastWorkspace += 1
        let pane = newPaneID()
        let wsName = name ?? uniqueName("shell")
        var workspace = Workspace(id: lastWorkspace, name: wsName, tree: .leaf(pane), focused: pane)
        if let agent {
            workspace.agents[pane] = Self.newAgent(wsName, agent, now)
            workspace.agents[pane]?.sessionID = sessionID
        }
        workspaces.append(workspace)
        selectedID = workspace.id
        return (workspace.id, pane)
    }

    /// Select by position (0-based). Returns false when out of range.
    @discardableResult
    public mutating func select(index: Int) -> Bool {
        guard workspaces.indices.contains(index) else { return false }
        selectedID = workspaces[index].id
        markSeen(selectedID)
        return true
    }

    @discardableResult
    public mutating func select(id: WorkspaceID) -> Bool {
        guard workspaces.contains(where: { $0.id == id }) else { return false }
        selectedID = id
        markSeen(id)
        return true
    }

    /// Next/previous workspace, wrapping around.
    public mutating func selectNext() { step(by: 1) }
    public mutating func selectPrevious() { step(by: -1) }

    private mutating func step(by delta: Int) {
        guard let index = selectedIndex, !workspaces.isEmpty else { return }
        let count = workspaces.count
        selectedID = workspaces[((index + delta) % count + count) % count].id
        markSeen(selectedID)
    }

    /// Rename a workspace. Agents keep their own names (their branch and
    /// hook address), so this never affects them.
    public mutating func rename(_ id: WorkspaceID, to name: String) throws {
        guard let ws = workspaces.first(where: { $0.id == id }), ws.name != name else { return }
        try AgentWorkspace.validateName(name)
        guard !isNameTaken(name) else {
            throw GlassmuxError("the name \(name) is already used by a workspace or agent")
        }
        update(id) { $0.name = name }
    }

    // MARK: - Status

    /// Record what an agent (or a workspace) reported. `target` is an agent
    /// name or a workspace name. `status == nil` updates the detail only
    /// (e.g. a PostToolUse event). Returns the transition when the status
    /// actually changed; nil also when the target is unknown.
    @discardableResult
    public mutating func report(
        target: String, status: AgentStatus?, detail: String, now: Date = Date()
    ) -> StatusTransition? {
        if let (ws, pane, agent) = agent(named: target) {
            let seen = selectedID == ws.id && ws.isVisible(pane)
            guard let info = Self.updated(agent.status, status, detail, now, seen: seen) else { return nil }
            update(ws.id) { $0.agents[pane]?.status = info }
            guard info.status != agent.status.status else { return nil }
            return StatusTransition(
                workspace: ws.id, pane: pane, name: agent.name,
                from: agent.status.status, to: info.status, detail: detail)
        }
        if let ws = workspace(named: target) {
            guard let info = Self.updated(ws.status, status, detail, now, seen: selectedID == ws.id) else { return nil }
            update(ws.id) { $0.status = info }
            guard info.status != ws.status?.status else { return nil }
            return StatusTransition(
                workspace: ws.id, pane: nil, name: ws.name,
                from: ws.status?.status, to: info.status, detail: detail)
        }
        return nil
    }

    public func isKnownTarget(_ name: String) -> Bool { isNameTaken(name) }

    private static func updated(
        _ old: StatusInfo?, _ status: AgentStatus?, _ detail: String, _ now: Date, seen: Bool
    ) -> StatusInfo? {
        guard let newStatus = status ?? old?.status else { return nil }
        let changed = old?.status != newStatus
        // Finished a turn: the agent was busy. Not a fresh session's first
        // idle (SessionStart), which has nothing to show yet.
        let finished = newStatus == .idle && (old?.status == .working || old?.status == .waiting)
        let wantsUser = newStatus == .waiting || (changed ? finished : newStatus == .idle)
        return StatusInfo(
            status: newStatus,
            detail: detail.isEmpty ? (old?.detail ?? "") : detail,
            since: changed ? now : (old?.since ?? now),
            updated: now,
            needsAttention: wantsUser && (changed ? !seen : (old?.needsAttention ?? false))
        )
    }

    /// The next blocked agent pane that needs attention after the current
    /// position (wrapping), else any blocked agent pane that isn't focused,
    /// else the next finished agent nobody has looked at.
    public func nextNeedingAttention() -> (workspace: WorkspaceID, pane: PaneID?)? {
        guard !workspaces.isEmpty else { return nil }
        let start = selectedIndex ?? 0
        let order = (0...workspaces.count).map { workspaces[(start + $0) % workspaces.count] }
        var candidates: [(WorkspaceID, PaneID?, Bool)] = []
        var done: [(WorkspaceID, PaneID?)] = []
        for ws in order {
            for pane in ws.agentPanes {
                let status = ws.agents[pane]!.status
                if status.attention == .done { done.append((ws.id, pane)) }
                guard status.status == .waiting else { continue }
                candidates.append((ws.id, pane, status.needsAttention))
            }
            if let status = ws.status {
                if status.attention == .done { done.append((ws.id, nil)) }
                if status.status == .waiting { candidates.append((ws.id, nil, status.needsAttention)) }
            }
        }
        let current = (selectedID, focusedPane)
        func isCurrent(_ ws: WorkspaceID, _ pane: PaneID?) -> Bool {
            ws == current.0 && (pane == nil || pane == current.1)
        }
        let notCurrent = candidates.filter { !isCurrent($0.0, $0.1) }
        if let hit = notCurrent.first(where: \.2) ?? candidates.first(where: \.2) ?? notCurrent.first {
            return (hit.0, hit.1)
        }
        // Nobody is blocked: next, finished work nobody has looked at.
        return done.first { !isCurrent($0.0, $0.1) }
    }

    /// Everything visible in this workspace now counts as seen.
    private mutating func markSeen(_ id: WorkspaceID?) {
        guard let id else { return }
        update(id) { ws in
            for pane in ws.agents.keys where ws.isVisible(pane) {
                ws.agents[pane]?.status.needsAttention = false
            }
            ws.status?.needsAttention = false
        }
    }

    private static func newAgent(_ name: String, _ launch: AgentLaunch, _ now: Date) -> PaneAgent {
        PaneAgent(
            name: name, launch: launch,
            status: StatusInfo(
                status: .starting, detail: "starting \(launch.agent)",
                since: now, updated: now, needsAttention: false))
    }

    // MARK: - Panes

    /// Split the selected workspace's focused pane; the new pane gets focus.
    /// With `agent`, the new pane runs that agent under `agentName`.
    @discardableResult
    public mutating func splitFocused(
        _ axis: SplitAxis, agent: AgentLaunch? = nil, agentName: String? = nil, sessionID: String? = nil,
        now: Date = Date()
    ) -> PaneID? {
        guard let ws = selected else { return nil }
        let pane = newPaneID()
        update(ws.id) {
            $0.tree.split($0.focused, axis: axis, new: pane)
            $0.focused = pane
            $0.zoomed = false
            if let agent, let agentName {
                $0.agents[pane] = Self.newAgent(agentName, agent, now)
                $0.agents[pane]?.sessionID = sessionID
            }
        }
        return pane
    }

    /// Open a browser pane by splitting `pane` (default: the selected
    /// workspace's focused pane). With `focus: false` nothing about focus or
    /// selection changes, so an agent can open one while you keep typing.
    @discardableResult
    public mutating func openBrowser(
        _ axis: SplitAxis, url: String = "", beside pane: PaneID? = nil, focus: Bool = true
    ) -> PaneID? {
        guard let ws = pane.flatMap({ workspace(containing: $0) }) ?? selected else { return nil }
        let target = pane ?? ws.focused
        let new = newPaneID()
        update(ws.id) {
            $0.tree.split(target, axis: axis, new: new)
            $0.browsers[new] = BrowserPane(url: url)
            if focus {
                $0.focused = new
                $0.zoomed = false
            }
        }
        if focus { selectedID = ws.id }
        return new
    }

    /// Remember the page a browser pane shows (after any navigation), so
    /// the session restores it.
    public mutating func setBrowserURL(_ url: String, pane: PaneID) {
        guard let ws = workspace(containing: pane), ws.browsers[pane] != nil, ws.browsers[pane]?.url != url
        else { return }
        update(ws.id) { $0.browsers[pane]?.url = url }
    }

    /// Which browser a `glassmux browser` command acts on: the pane it names,
    /// or else the only browser in the caller's workspace (`caller` is the
    /// caller's workspace or agent name). Never guesses from focus, because
    /// the user may be looking at something else.
    public func resolveBrowser(pane: PaneID?, caller: String?) -> Result<PaneID, GlassmuxError> {
        if let pane {
            guard let ws = workspace(containing: pane) else {
                return .failure(GlassmuxError("no pane \(pane); run glassmux ls to see the panes"))
            }
            guard ws.browsers[pane] != nil else {
                return .failure(GlassmuxError("pane \(pane) is a terminal, not a browser"))
            }
            return .success(pane)
        }
        guard let caller, !caller.isEmpty else {
            return .failure(
                GlassmuxError("which browser? run this inside a glassmux terminal or pass --pane ID (see glassmux ls)"))
        }
        guard let ws = agent(named: caller)?.workspace ?? workspace(named: caller) else {
            return .failure(GlassmuxError("no agent or workspace named \(caller)"))
        }
        switch ws.browserPanes.count {
        case 0:
            return .failure(
                GlassmuxError(
                    "no browser in workspace \(ws.name); open one with glassmux browser open URL",
                    code: BrowserErrorCode.noBrowser))
        case 1:
            return .success(ws.browserPanes[0])
        default:
            let ids = ws.browserPanes.map(String.init).joined(separator: ", ")
            return .failure(
                GlassmuxError("workspace \(ws.name) has several browsers (panes \(ids)); pass --pane ID"))
        }
    }

    /// Focus a pane (e.g. it was clicked), selecting its workspace.
    public mutating func focus(pane: PaneID) {
        guard let ws = workspace(containing: pane) else { return }
        selectedID = ws.id
        update(ws.id) {
            $0.focused = pane
            if $0.zoomed, ws.focused != pane { $0.zoomed = false }
        }
        markSeen(ws.id)
    }

    /// Move focus within the selected workspace. Leaves zoom, since the
    /// target pane would otherwise be hidden.
    @discardableResult
    public mutating func moveFocus(_ direction: FocusDirection) -> PaneID? {
        guard let ws = selected else { return nil }
        let frames = ws.tree.layout(in: CGRect(x: 0, y: 0, width: 1000, height: 1000))
        guard let target = neighbor(of: ws.focused, direction, in: frames) else { return nil }
        update(ws.id) {
            $0.focused = target
            $0.zoomed = false
        }
        markSeen(ws.id)
        return target
    }

    /// Focus the n-th pane (0-based, reading order) of the selected workspace.
    @discardableResult
    public mutating func focusPane(at index: Int) -> PaneID? {
        guard let ws = selected, ws.panes.indices.contains(index) else { return nil }
        let pane = ws.panes[index]
        update(ws.id) {
            $0.focused = pane
            $0.zoomed = false
        }
        markSeen(ws.id)
        return pane
    }

    /// Swap the focused pane with its neighbor; focus stays on the moved pane.
    @discardableResult
    public mutating func swapFocused(_ direction: FocusDirection) -> Bool {
        guard let ws = selected else { return false }
        let frames = ws.tree.layout(in: CGRect(x: 0, y: 0, width: 1000, height: 1000))
        guard let other = neighbor(of: ws.focused, direction, in: frames) else { return false }
        update(ws.id) {
            $0.tree = $0.tree.swapping($0.focused, other)
            $0.zoomed = false
        }
        return true
    }

    /// Move the divider next to the focused pane (keyboard resize).
    public mutating func resizeFocused(_ direction: FocusDirection, by points: CGFloat, in size: CGSize, gap: CGFloat) {
        guard let ws = selected else { return }
        update(ws.id) {
            $0.tree.nudgeDivider(
                near: $0.focused, direction, by: points,
                in: CGRect(origin: .zero, size: size), gap: gap)
        }
    }

    public mutating func equalize() {
        guard let ws = selected else { return }
        update(ws.id) { $0.tree = $0.tree.equalized() }
    }

    /// Zoom the focused pane, or unzoom. A single pane can't zoom.
    public mutating func toggleZoom() {
        guard let ws = selected else { return }
        update(ws.id) { $0.zoomed = $0.panes.count > 1 ? !$0.zoomed : false }
        markSeen(ws.id)
    }

    /// Close a pane (the user closed it, or its shell exited), and forget its
    /// agent. Closing a workspace's last pane closes the workspace, and
    /// selection moves to the workspace that took its place in the list (or
    /// the previous one).
    public mutating func close(pane: PaneID) -> CloseResult {
        guard let index = workspaces.firstIndex(where: { $0.tree.contains(pane) }) else { return .notFound }
        let ws = workspaces[index]
        let (tree, nearest) = ws.tree.removing(pane)
        guard let tree else {
            workspaces.remove(at: index)
            if selectedID == ws.id {
                selectedID = workspaces.isEmpty ? nil : workspaces[min(index, workspaces.count - 1)].id
            }
            return .workspaceClosed(ws.id)
        }
        let focus = ws.focused == pane ? (nearest ?? tree.panes[0]) : ws.focused
        update(ws.id) {
            $0.tree = tree
            $0.focused = focus
            $0.agents[pane] = nil
            $0.browsers[pane] = nil
            if $0.panes.count < 2 { $0.zoomed = false }
            if ws.focused == pane { $0.zoomed = false }
        }
        return .paneClosed(workspace: ws.id, focus: focus)
    }

    public mutating func setRatio(_ ratio: Double, at path: [Bool], in id: WorkspaceID) {
        update(id) { $0.tree.setRatio(ratio, at: path) }
    }

    /// Remember the conversation an agent is in.
    public mutating func setSessionID(_ id: String, forAgent name: String) {
        guard let (ws, pane, agent) = agent(named: name), agent.sessionID != id else { return }
        update(ws.id) { $0.agents[pane]?.sessionID = id }
    }

    /// An agent in `pane` is starting again (Restart Agent).
    public mutating func markAgentStarting(_ pane: PaneID, now: Date = Date()) {
        guard let ws = workspace(containing: pane), let agent = ws.agents[pane] else { return }
        update(ws.id) {
            $0.agents[pane]?.status = StatusInfo(
                status: .starting, detail: "starting \(agent.launch.agent)",
                since: now, updated: now, needsAttention: false)
        }
    }

    // MARK: - Restoring (see Session.swift)

    mutating func allocatePaneID() -> PaneID { newPaneID() }

    mutating func appendRestored(
        name: String, tree: SplitNode, focused: PaneID, zoomed: Bool, agents: [PaneID: PaneAgent],
        browsers: [PaneID: BrowserPane]
    ) -> WorkspaceID {
        lastWorkspace += 1
        var ws = Workspace(id: lastWorkspace, name: name, tree: tree, focused: focused)
        ws.zoomed = zoomed
        ws.agents = agents
        ws.browsers = browsers
        workspaces.append(ws)
        return ws.id
    }

    // MARK: - Helpers

    private mutating func newPaneID() -> PaneID {
        lastPane += 1
        return lastPane
    }

    private mutating func update(_ id: WorkspaceID, _ body: (inout Workspace) -> Void) {
        guard let index = workspaces.firstIndex(where: { $0.id == id }) else { return }
        body(&workspaces[index])
    }

    /// "shell", then "shell-2", "shell-3"… (valid names, so the CLI can
    /// address them).
    private func uniqueName(_ base: String) -> String {
        if !isNameTaken(base) { return base }
        var n = 2
        while isNameTaken("\(base)-\(n)") { n += 1 }
        return "\(base)-\(n)"
    }
}
