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

    var list = WorkspaceList()
    var panes: [PaneID: TerminalPane] = [:]
    var containers: [WorkspaceID: PaneContainer] = [:]
    private var ageTimer: guint = 0

    let paths = Paths()
    let store: EventStore?
    let notifier = Notifier()
    var socketServer: SocketServer?
    /// The open New Agent dialog, if any.
    var agentDialog: NewAgentDialog?
    /// What was last written to the session file (to skip identical saves).
    var lastSavedSession: [SessionSnapshot.WorkspaceSnapshot]?
    /// How to clean up an agent once its pane is gone. A pane that closes
    /// without an entry (its shell exited) keeps its worktree: never
    /// discard an agent's work without asking.
    var cleanupOnClose: [PaneID: AgentWorkspace.CleanupOptions] = [:]

    /// The `glassmux` CLI that hooks and agents call: built and installed
    /// next to the app's own executable.
    let cliPath =
        (Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0]))
        .deletingLastPathComponent().appendingPathComponent("glassmux").path

    init() {
        do {
            store = try EventStore(path: paths.database)
        } catch {
            log("event log off: \(error)")
            store = nil
        }
        widget = gtk_stack_new()!
        g_object_ref_sink(widget.raw)
        sidebar.onSelect = { [weak self] id in self?.selectWorkspace(id) }
        sidebar.onFocusAgent = { [weak self] _, pane in self?.focus(pane: pane) }
        sidebar.onRename = { [weak self] id, name in self?.rename(id, to: name) }
        sidebar.onClose = { [weak self] id in self?.closeWorkspace(id) }
        sidebar.onNew = { [weak self] in self?.newWorkspace() }
        sidebar.onAgentAction = { [weak self] pane, action in self?.agentAction(action, pane: pane) }
        Notifier.shared = notifier
        notifier.onOpen = { [weak self] name, token in
            guard let self, let window = self.window else { return }
            if let token { gtk_window_set_startup_id(window, token) }
            self.show(target: name)
        }
        // Ages in the sidebar ("working · 3m") need to tick; the session is
        // saved on the same beat, so a crash loses little.
        ageTimer = g_timeout_add_seconds(
            15,
            { data in
                MainActor.assumeIsolated {
                    let controller = Unmanaged<WorkspaceController>.fromOpaque(data!).takeUnretainedValue()
                    controller.renderSidebar()
                    controller.saveSession()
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
        case .newAgent: newAgent()
        case .jumpToWaitingAgent: jumpToWaitingAgent()
        case .quit:
            // The window asks first if programs are running.
            if let window { gtk_window_close(window) }
        case .closeWindow, .toggleTraceInspector, .toggleFullScreen, .openBrowser, .focusAddressBar, .find,
            .findNext, .findPrevious, .useSelectionForFind:
            break  // macOS only so far; the config parser refuses them here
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

    func focus(pane: PaneID) {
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

    func closeWorkspace(_ id: WorkspaceID) {
        guard let ws = list.workspaces.first(where: { $0.id == id }) else { return }
        requestClose(panes: ws.panes, what: .workspace)
    }

    /// Directory for a new pane: wherever the focused pane's shell is.
    var currentDirectory: String {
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
    ///
    /// Agents with a worktree are asked about one by one afterwards (what
    /// to do with their work), and Cancel stops there.
    func requestClose(panes ids: [PaneID], what: Closing) {
        let agents = ids.filter { list.agent(in: $0)?.launch.workdir.repo != nil }
        let others = ids.filter { !agents.contains($0) }
        confirmBusy(others, what) { [weak self] in
            for id in others { self?.closePane(id) }
            self?.closeAgents(agents)
        }
    }

    private func confirmBusy(_ ids: [PaneID], _ what: Closing, then proceed: @escaping () -> Void) {
        let busy = busyPanes(ids)
        guard !busy.isEmpty else { return proceed() }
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
        ) { choice in
            if choice == 1 { proceed() }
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
        let agent = list.agent(in: id)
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
        if let agent { finishAgent(agent, pane: id) }
        if list.workspaces.isEmpty {
            onEmpty?()
        } else {
            render()
        }
    }

    /// Frees every pane; the window is going away. The session is saved
    /// first, so the panes come back next time.
    func closeAll() {
        saveSession()
        socketServer?.stop()
        socketServer = nil
        g_source_remove(ageTimer)
        for pane in panes.values { pane.close() }
        panes = [:]
    }

    // MARK: - Panes

    func makeContainer(for workspace: WorkspaceID) {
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
        container.onAgentAction = { [weak self] pane, action in self?.agentAction(action, pane: pane) }
        gtk_stack_add_child(widget.cast(), container.widget)
        containers[workspace] = container
    }

    /// Every terminal knows which workspace it's in and how to reach the
    /// app, so `glassmux report` and hooks work from inside it. An agent's
    /// pane also gets `GLASSMUX_AGENT`, so a report there is that agent's.
    private func environment(for workspace: WorkspaceID, agent: String?) -> [String: String] {
        var env = [
            "GLASSMUX": "1",
            "GLASSMUX_WORKSPACE": list.workspaces.first { $0.id == workspace }?.name ?? "",
            "GLASSMUX_SOCKET": paths.socket.path,
        ]
        if let agent { env["GLASSMUX_AGENT"] = agent }
        // So `glassmux` in a pane is this app's CLI.
        let bin = (cliPath as NSString).deletingLastPathComponent
        if FileManager.default.isExecutableFile(atPath: cliPath) {
            env["PATH"] = CommandPath.prepending(bin, to: ProcessInfo.processInfo.environment["PATH"])
        }
        return env
    }

    /// A terminal for pane `id`: the user's shell, or `command` (an agent).
    func makePane(
        _ id: PaneID, in workspace: WorkspaceID, cwd: String, command: String? = nil, agent: String? = nil
    ) {
        let pane = TerminalPane(
            id: id, workingDirectory: cwd, command: command,
            environment: environment(for: workspace, agent: agent))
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
            for pane in ws.agentPanes where ws.isVisible(pane) {
                notifier.clear(ws.agents[pane]!.name)
            }
            notifier.clear(ws.name)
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
                        focused: list.selectedID == ws.id && ws.focused == pane,
                        resumes: agent.resumeConversation != nil)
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

    /// Each pane's header: an agent's name and status, or a shell's title
    /// (or directory) and directory.
    private func headers(for ws: Workspace) -> [PaneID: PaneHeaderInfo] {
        let now = Date()
        var out: [PaneID: PaneHeaderInfo] = [:]
        for id in ws.panes {
            if let agent = ws.agents[id] {
                let status = agent.status
                out[id] = PaneHeaderInfo(
                    title: agent.name, detail: status.detail, focused: id == ws.focused,
                    agent: AgentHeaderInfo(
                        status: status.status, attention: status.attention,
                        label: "\(status.label) · \(RelativeAge.format(since: status.since, now: now))",
                        branch: agent.launch.workdir.branch, resumes: agent.resumeConversation != nil))
                continue
            }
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

    func beep() {
        if let window { gtk_widget_error_bell(window.cast()) }
    }
}
