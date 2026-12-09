import CGtk
import CLibghostty
import Foundation
import GlassmuxCore

/// Owns the window's workspaces, like the macOS `WorkspaceController`: the
/// pure `WorkspaceList` model, a `TerminalPane` per pane id and a
/// `PaneContainer` per workspace. Every action changes the model first,
/// then `render()` mirrors it into widgets, so the model is the truth.
@MainActor
final class WorkspaceController {
    /// Points one keyboard resize step moves a divider (held keys repeat).
    static let resizeStep = 20.0

    /// A `GtkStack` holding one `PaneContainer` per workspace.
    let widget: UnsafeMutablePointer<GtkWidget>
    let sidebar = Sidebar()
    var window: UnsafeMutablePointer<GtkWindow>?
    /// The window's title and subtitle changed.
    var onTitleChange: ((String, String) -> Void)?
    /// The last workspace closed.
    var onEmpty: (() -> Void)?
    var onToggleSidebar: (() -> Void)?
    /// Show the sidebar if it's hidden (renaming happens there).
    var onRevealSidebar: (() -> Void)?

    private(set) var list = WorkspaceList()
    private var panes: [PaneID: TerminalPane] = [:]
    private var containers: [WorkspaceID: PaneContainer] = [:]
    private var ageTimer: guint = 0

    init() {
        widget = gtk_stack_new()!
        g_object_ref_sink(widget.raw)
        sidebar.onSelect = { [weak self] id in self?.selectWorkspace(id) }
        sidebar.onFocusAgent = { [weak self] _, pane in self?.focus(pane: pane) }
        sidebar.onRename = { [weak self] id, name in self?.rename(id, to: name) }
        sidebar.onClose = { [weak self] id in self?.closeWorkspace(id) }
        sidebar.onNew = { [weak self] in self?.newWorkspace() }
        // Ages in the sidebar ("working · 3m") need to tick.
        ageTimer = g_timeout_add_seconds(
            15,
            { data in
                MainActor.assumeIsolated {
                    Unmanaged<WorkspaceController>.fromOpaque(data!).takeUnretainedValue().renderSidebar()
                }
                return 1  // G_SOURCE_CONTINUE
            }, Unmanaged.passUnretained(self).toOpaque())
    }

    // MARK: - Commands

    func perform(_ command: WorkspaceCommand) {
        switch command {
        case .newWorkspace: newWorkspace()
        case .renameWorkspace: if let id = list.selectedID { startRename(id) }
        case .closePane: if let pane = list.focusedPane { requestClose(panes: [pane], what: .pane) }
        case .closeWorkspace: if let id = list.selectedID { closeWorkspace(id) }
        case .toggleSidebar: onToggleSidebar?()
        case let .split(axis): split(axis)
        case .toggleZoom:
            list.toggleZoom()
            render()
        case .equalize:
            list.equalize()
            render()
        case let .focus(direction):
            if list.moveFocus(direction) != nil { render() } else { beep() }
        case let .swap(direction):
            if list.swapFocused(direction) { render() } else { beep() }
        case let .resize(direction):
            guard let ws = list.selectedID, let container = containers[ws] else { return }
            list.resizeFocused(direction, by: Self.resizeStep, in: container.size, gap: PaneContainer.gap)
            render()
        case let .focusPane(index):
            if list.focusPane(at: index) != nil { render() } else { beep() }
        case let .selectWorkspace(index):
            if list.select(index: index) { render() } else { beep() }
        case .nextWorkspace:
            list.selectNext()
            render()
        case .previousWorkspace:
            list.selectPrevious()
            render()
        case .quit:
            // The window asks first if programs are running.
            if let window { gtk_window_close(window) }
        }
    }

    func newWorkspace() {
        let cwd = currentDirectory
        let (ws, pane) = list.add()
        makeContainer(for: ws)
        makePane(pane, in: ws, cwd: cwd)
        render()
    }

    private func split(_ axis: SplitAxis) {
        let cwd = currentDirectory
        guard let ws = list.selectedID, let pane = list.splitFocused(axis) else { return }
        makePane(pane, in: ws, cwd: cwd)
        render()
    }

    private func selectWorkspace(_ id: WorkspaceID) {
        guard id != list.selectedID, list.select(id: id) else {
            render()  // give the terminal its focus back
            return
        }
        render()
    }

    private func focus(pane: PaneID) {
        list.focus(pane: pane)
        render()
    }

    private func startRename(_ id: WorkspaceID) {
        onRevealSidebar?()
        sidebar.startRename(id)
    }

    /// Returns why the name was refused, or nil once renamed.
    private func rename(_ id: WorkspaceID, to name: String) -> String? {
        do {
            try list.rename(id, to: name)
            render()
            return nil
        } catch {
            return "\(error)"
        }
    }

    private func closeWorkspace(_ id: WorkspaceID) {
        guard let ws = list.workspaces.first(where: { $0.id == id }) else { return }
        requestClose(panes: ws.panes, what: .workspace)
    }

    /// Directory for a new pane: wherever the focused pane's shell is.
    private var currentDirectory: String {
        list.focusedPane.flatMap { panes[$0]?.workingDirectory }
            ?? FileManager.default.homeDirectoryForCurrentUser.path
    }

    // MARK: - Closing

    enum Closing { case pane, workspace, window }

    /// Panes whose programs would be ended by closing them: not just an
    /// idle shell, by Ghostty's own judgment.
    func busyPanes(_ ids: [PaneID]) -> [PaneID] {
        ids.filter { panes[$0]?.needsConfirmClose ?? false }
    }

    var allPanes: [PaneID] { list.workspaces.flatMap(\.panes) }

    /// Closes panes, asking first if any is running something.
    private func requestClose(panes ids: [PaneID], what: Closing) {
        let busy = busyPanes(ids)
        guard !busy.isEmpty else {
            for id in ids { closePane(id) }
            return
        }
        if busy.count == 1 {
            list.focus(pane: busy[0])
            render()
        }
        let (message, button) = Self.confirmation(what)
        showChoice(
            parent: window, message: message,
            detail: busy.count == 1
                ? "A program is still running in the terminal. Closing ends it."
                : "Programs are still running in \(busy.count) terminals. Closing ends them.",
            buttons: ["Cancel", button], cancel: 0, default: 0
        ) { [weak self] choice in
            guard let self, choice == 1 else { return }
            for id in ids { self.closePane(id) }
        }
    }

    static func confirmation(_ closing: Closing) -> (message: String, button: String) {
        switch closing {
        case .pane: ("Close this pane?", "Close")
        case .workspace: ("Close this workspace?", "Close")
        case .window: ("Quit glassmux?", "Quit")
        }
    }

    /// Removes a pane now (its shell exited, or the user agreed). Focus
    /// goes where the model says: the pane that was next to it.
    func closePane(_ id: PaneID) {
        let result = list.close(pane: id)
        guard result != .notFound else { return }
        let pane = panes.removeValue(forKey: id)
        for container in containers.values { container.removePane(id) }
        // After it left the window: leaving sends focus-leave, which needs
        // the surface.
        pane?.close()
        if case let .workspaceClosed(ws) = result, let container = containers.removeValue(forKey: ws) {
            gtk_stack_remove(widget.cast(), container.widget)
        }
        if list.workspaces.isEmpty {
            onEmpty?()
        } else {
            render()
        }
    }

    /// Frees every pane; the window is going away.
    func closeAll() {
        g_source_remove(ageTimer)
        for pane in panes.values { pane.close() }
        panes = [:]
    }

    // MARK: - Panes

    private func makeContainer(for workspace: WorkspaceID) {
        let container = PaneContainer()
        container.onRatioChange = { [weak self] path, ratio in
            self?.list.setRatio(ratio, at: path, in: workspace)
            self?.render(focus: false)
        }
        container.onResetSplit = { [weak self] path in
            self?.list.setRatio(0.5, at: path, in: workspace)
            self?.render(focus: false)
        }
        container.onHeaderClick = { [weak self] pane in self?.focus(pane: pane) }
        gtk_stack_add_child(widget.cast(), container.widget)
        containers[workspace] = container
    }

    private func makePane(_ id: PaneID, in workspace: WorkspaceID, cwd: String) {
        let pane = TerminalPane(id: id, workingDirectory: cwd)
        pane.window = window
        pane.onFocus = { [weak self] in self?.paneGotFocus(id) }
        pane.onClose = { [weak self] in self?.closePane(id) }
        pane.onTitleChange = { [weak self] in
            self?.updateTitle()
            self?.renderSidebar()
        }
        pane.onWorkingDirectoryChange = { [weak self] in
            self?.updateTitle()
            self?.renderSidebar()
        }
        panes[id] = pane
        containers[workspace]?.addPane(id, view: pane.view)
        pane.start()
    }

    /// A click (or GTK) focused a terminal: make the model agree.
    private func paneGotFocus(_ id: PaneID) {
        guard list.focusedPane != id, list.workspace(containing: id) != nil else { return }
        list.focus(pane: id)
        render(focus: false)
    }

    func setColorScheme(_ scheme: ghostty_color_scheme_e) {
        for pane in panes.values { pane.setColorScheme(scheme) }
    }

    // MARK: - Rendering

    /// Mirrors the model: shows the selected workspace, lays out its panes,
    /// focuses the focused pane, refreshes the sidebar and the title.
    func render(focus: Bool = true) {
        let selected = list.selected
        for ws in list.workspaces {
            let shown = ws.id == selected?.id
            for id in ws.panes { panes[id]?.setVisible(shown && ws.isVisible(id)) }
        }
        if let ws = selected, let container = containers[ws.id] {
            gtk_stack_set_visible_child(widget.cast(), container.widget)
            container.apply(ws, headers: headers(for: ws))
            if focus, let pane = panes[ws.focused] {
                // After the current event: a click on the sidebar finishes
                // first, then the terminal takes the keyboard.
                onIdle { pane.focus() }
            }
        }
        renderSidebar()
        updateTitle()
    }

    /// Sidebar rows and pane headers: cheap; the age timer and title
    /// changes call this.
    func renderSidebar() {
        let now = Date()
        let rows = list.workspaces.enumerated().map { index, ws in
            SidebarRow(
                id: ws.id, name: ws.name, detail: abbreviate(directory(in: ws)),
                paneCount: ws.panes.count, position: index,
                statusDetail: ws.status?.detail ?? "", attention: ws.attention,
                agents: ws.agentPanes.map { pane in
                    let agent = ws.agents[pane]!
                    return SidebarAgentRow(
                        pane: pane, name: agent.name, status: agent.status.status, detail: agent.status.detail,
                        age: RelativeAge.format(since: agent.status.since, now: now), label: agent.status.label,
                        attention: agent.status.attention, branch: agent.launch.workdir.branch,
                        focused: list.selectedID == ws.id && ws.focused == pane)
                })
        }
        var selectedItem: Sidebar.Item?
        if let ws = list.selected {
            let row = rows.first { $0.id == ws.id }
            if row?.soloAgent == nil, ws.agents[ws.focused] != nil {
                selectedItem = .agent(ws.id, ws.focused)
            } else {
                selectedItem = .workspace(ws.id)
            }
        }
        sidebar.update(rows, selected: selectedItem)
        if let ws = list.selected { containers[ws.id]?.updateHeaders(headers(for: ws)) }
    }

    /// Each terminal pane's header: its title (or directory) and directory.
    private func headers(for ws: Workspace) -> [PaneID: PaneHeaderInfo] {
        var out: [PaneID: PaneHeaderInfo] = [:]
        for id in ws.panes {
            guard let pane = panes[id] else { continue }
            let dir = abbreviate(pane.workingDirectory)
            let title = pane.title.isEmpty ? dir : pane.title
            out[id] = PaneHeaderInfo(title: title, detail: title == dir ? "" : dir, focused: id == ws.focused)
        }
        return out
    }

    private func directory(in ws: Workspace) -> String {
        panes[ws.focused]?.workingDirectory ?? FileManager.default.homeDirectoryForCurrentUser.path
    }

    private func updateTitle() {
        let ws = list.selected
        let title = ws.flatMap { panes[$0.focused]?.title } ?? ""
        var subtitle = ws?.name ?? ""
        if let ws, let agent = ws.agents[ws.focused] { subtitle += " · \(agent.name) \(agent.status.status.label)" }
        if ws?.zoomed == true { subtitle += " · zoomed" }
        onTitleChange?(title.isEmpty ? (ws?.name ?? "glassmux") : title, subtitle)
    }

    func abbreviate(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if path == home { return "~" }
        return path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }

    private func beep() {
        if let window { gtk_widget_error_bell(window.cast()) }
    }
}
