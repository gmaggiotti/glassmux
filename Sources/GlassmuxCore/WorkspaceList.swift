import CoreGraphics
import Foundation

public typealias WorkspaceID = Int

/// A named split tree of terminal panes.
public struct Workspace: Identifiable, Equatable, Codable, Sendable {
    public let id: WorkspaceID
    public var name: String
    public var tree: SplitNode
    /// Always a pane in `tree`.
    public var focused: PaneID
    /// When true, only `focused` is shown, filling the workspace.
    public var zoomed = false
    /// Set for agent workspaces (started from the New Agent sheet).
    public var agent: AgentLaunch?
    /// Last status an agent (or `glassmux report`) reported, if any.
    public var status: StatusInfo?

    public var panes: [PaneID] { tree.panes }

    /// Waiting and not yet looked at.
    public var needsAttention: Bool { status?.needsAttention ?? false }
}

/// How an agent workspace was started; enough to clean it up and, later,
/// to restore it.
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
    /// Became waiting and the user hasn't looked at it since.
    public var needsAttention: Bool
}

/// A status change worth telling the user about.
public struct StatusTransition: Equatable, Sendable {
    public var workspace: WorkspaceID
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
/// mirrors this into views; all rules about focus live here so they can be
/// tested without AppKit.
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

    public func isNameTaken(_ name: String) -> Bool {
        workspaces.contains { $0.name == name }
    }

    public func workspace(containing pane: PaneID) -> Workspace? {
        workspaces.first { $0.tree.contains(pane) }
    }

    /// The pane that should have keyboard focus right now.
    public var focusedPane: PaneID? { selected?.focused }

    // MARK: - Workspaces

    /// Add a workspace with one pane and select it. Agent workspaces start
    /// in the `starting` state.
    @discardableResult
    public mutating func add(name: String? = nil, agent: AgentLaunch? = nil, now: Date = Date())
        -> (workspace: WorkspaceID, pane: PaneID)
    {
        lastWorkspace += 1
        let pane = newPaneID()
        var workspace = Workspace(id: lastWorkspace, name: name ?? uniqueName("shell"),
                                  tree: .leaf(pane), focused: pane)
        if let agent {
            workspace.agent = agent
            workspace.status = StatusInfo(status: .starting, detail: "starting \(agent.agent)",
                                          since: now, updated: now, needsAttention: false)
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

    /// Agent workspaces keep their name: it's their branch, worktree folder
    /// and the address their hooks report to.
    public mutating func rename(_ id: WorkspaceID, to name: String) throws {
        guard let ws = workspaces.first(where: { $0.id == id }) else { return }
        guard ws.agent == nil else {
            throw GlassmuxError("agent workspaces can't be renamed: the name is their branch and worktree")
        }
        try AgentWorkspace.validateName(name)
        guard !workspaces.contains(where: { $0.name == name && $0.id != id }) else {
            throw GlassmuxError("a workspace named \(name) already exists")
        }
        update(id) { $0.name = name }
    }

    // MARK: - Status

    /// Record what a workspace's agent reported. `status == nil` updates the
    /// detail only (e.g. a PostToolUse event). Returns the transition when
    /// the status actually changed.
    @discardableResult
    public mutating func report(
        workspace name: String, status: AgentStatus?, detail: String, now: Date = Date()
    ) -> StatusTransition? {
        guard let ws = workspace(named: name) else { return nil }
        let old = ws.status
        guard let newStatus = status ?? old?.status else { return nil }
        let changed = old?.status != newStatus
        // Looking at the workspace right now counts as having seen it.
        let seen = selectedID == ws.id
        update(ws.id) {
            $0.status = StatusInfo(
                status: newStatus,
                detail: detail.isEmpty ? (old?.detail ?? "") : detail,
                since: changed ? now : (old?.since ?? now),
                updated: now,
                needsAttention: newStatus == .waiting && (changed ? !seen : (old?.needsAttention ?? false))
            )
        }
        guard changed else { return nil }
        return StatusTransition(workspace: ws.id, name: ws.name, from: old?.status, to: newStatus, detail: detail)
    }

    /// The next workspace that needs attention after the selected one
    /// (wrapping), or any waiting one if none is unseen.
    public func nextNeedingAttention() -> WorkspaceID? {
        guard !workspaces.isEmpty else { return nil }
        let start = (selectedIndex ?? -1) + 1
        let order = (0 ..< workspaces.count).map { workspaces[(start + $0) % workspaces.count] }
        return order.first(where: \.needsAttention)?.id
            ?? order.first(where: { $0.status?.status == .waiting && $0.id != selectedID })?.id
    }

    private mutating func markSeen(_ id: WorkspaceID?) {
        guard let id else { return }
        update(id) { $0.status?.needsAttention = false }
    }

    // MARK: - Panes

    /// Split the selected workspace's focused pane; the new pane gets focus.
    @discardableResult
    public mutating func splitFocused(_ axis: SplitAxis) -> PaneID? {
        guard let ws = selected else { return nil }
        let pane = newPaneID()
        update(ws.id) {
            $0.tree.split($0.focused, axis: axis, new: pane)
            $0.focused = pane
            $0.zoomed = false
        }
        return pane
    }

    /// Focus a pane (e.g. it was clicked), selecting its workspace.
    public mutating func focus(pane: PaneID) {
        guard let ws = workspace(containing: pane) else { return }
        selectedID = ws.id
        markSeen(ws.id)
        update(ws.id) { $0.focused = pane }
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
            $0.tree.nudgeDivider(near: $0.focused, direction, by: points,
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
    }

    /// Close a pane (the user closed it, or its shell exited). Closing a
    /// workspace's last pane closes the workspace, and selection moves to
    /// the workspace that took its place in the list (or the previous one).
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
            if $0.panes.count < 2 { $0.zoomed = false }
            if ws.focused == pane { $0.zoomed = false }
        }
        return .paneClosed(workspace: ws.id, focus: focus)
    }

    public mutating func setRatio(_ ratio: Double, at path: [Bool], in id: WorkspaceID) {
        update(id) { $0.tree.setRatio(ratio, at: path) }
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

    /// "shell", then "shell-2", "shell-3"… (valid agent-workspace names, so
    /// the CLI can address them later).
    private func uniqueName(_ base: String) -> String {
        let taken = Set(workspaces.map(\.name))
        if !taken.contains(base) { return base }
        var n = 2
        while taken.contains("\(base)-\(n)") { n += 1 }
        return "\(base)-\(n)"
    }
}
