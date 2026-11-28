import AppKit
import GhosttyTerminal
import GlassmuxCore

/// Owns the window's workspaces: the pure `WorkspaceList` model, a
/// `TerminalPane` per pane id, and a `PaneContainerView` per workspace.
/// Every action mutates the model first, then `render()` mirrors it into
/// views, so the model is always the truth.
@MainActor
final class WorkspaceController: NSViewController {
    /// Points one keyboard resize step moves a divider (held keys repeat).
    static let resizeStep: CGFloat = 20

    let sidebar = SidebarModel()
    /// Called when the last workspace closes.
    var onEmpty: (() -> Void)?

    private let runtime: GhosttyRuntime
    var list = WorkspaceList()
    var panes: [PaneID: TerminalPane] = [:]
    var containers: [WorkspaceID: PaneContainerView] = [:]

    let paths = Paths()
    let store: EventStore?
    let notifier = AgentNotifier()
    /// The pane each agent runs in (the attention ring goes around it).
    var agentPanes: [WorkspaceID: PaneID] = [:]
    /// How to clean up an agent workspace once its last pane is gone. A
    /// workspace that closes without an entry (its shell exited) keeps its
    /// worktree: never discard an agent's work without asking.
    var cleanupOnClose: [WorkspaceID: AgentWorkspace.CleanupOptions] = [:]
    private var ageTimer: Timer?
    var agentSheet: NSWindow?
    var socketServer: SocketServer?

    /// The bundled CLI that hooks and agents call (Contents/MacOS/glassmux-cli).
    let cliPath = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/glassmux-cli").path

    init(runtime: GhosttyRuntime) {
        self.runtime = runtime
        do {
            store = try EventStore(path: paths.database)
        } catch {
            NSLog("glassmux: event log disabled: %@", error.localizedDescription)
            store = nil
        }
        super.init(nibName: nil, bundle: nil)
        notifier.onOpen = { [weak self] name in self?.showWorkspace(named: name) }
        // Ages in the sidebar ("working · 3m") need to tick.
        ageTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.renderSidebar() }
        }
        sidebar.onSelect = { [weak self] id in self?.selectWorkspace(id) }
        sidebar.onRename = { [weak self] id in self?.rename(id) }
        sidebar.onClose = { [weak self] id in self?.closeWorkspace(id) }
        sidebar.onNew = { [weak self] in self?.newWorkspace(nil) }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError("not used") }

    override func loadView() {
        let host = AppearanceAwareView()
        host.onAppearanceChange = { [weak self] in self?.render() }
        view = host
    }

    // MARK: - Rendering

    /// Mirror the model into views: show the selected workspace, lay out its
    /// panes, focus the focused pane, refresh the sidebar and window title.
    func render() {
        let selectedID = list.selectedID
        for (id, container) in containers {
            container.setShown(id == selectedID)
        }
        if let ws = list.selected, let container = containers[ws.id] {
            let ring = ws.status?.status == .waiting ? (agentPanes[ws.id] ?? ws.focused) : nil
            container.apply(ws, dimColor: dimColor, attentionPane: ring)
            if let pane = panes[ws.focused] {
                // Let a click on the sidebar finish before taking focus.
                DispatchQueue.main.async { pane.focus() }
            }
            notifier.clear(workspace: ws.name)
        }
        renderSidebar()
        updateWindowTitle()
    }

    /// Sidebar rows and the Dock badge (cheap; the age timer calls this).
    func renderSidebar() {
        let now = Date()
        sidebar.rows = list.workspaces.enumerated().map { index, ws in
            SidebarModel.Row(
                id: ws.id, name: ws.name,
                detail: abbreviate(panes[ws.focused]?.workingDirectory ?? "~"),
                paneCount: ws.panes.count, position: index,
                status: ws.status?.status,
                statusDetail: ws.status?.detail ?? "",
                age: ws.status.map { RelativeAge.format(since: $0.since, now: now) } ?? "",
                needsAttention: ws.needsAttention,
                branch: ws.agent?.workdir.branch,
                agent: ws.agent?.agent
            )
        }
        sidebar.selection = list.selectedID
        let waiting = list.workspaces.filter { $0.status?.status == .waiting }.count
        NSApp.dockTile.badgeLabel = waiting > 0 ? "\(waiting)" : nil
    }

    private var dimColor: NSColor {
        // Like Ghostty's unfocused-split-opacity: veil unfocused panes with
        // the terminal background so they recede without changing hue.
        let bg = runtime.controller.backgroundColor
        return NSColor(srgbRed: CGFloat(bg.red) / 255, green: CGFloat(bg.green) / 255,
                       blue: CGFloat(bg.blue) / 255, alpha: 0.4)
    }

    private func updateWindowTitle() {
        guard let window = view.window else { return }
        let ws = list.selected
        let title = ws.flatMap { panes[$0.focused]?.title } ?? ""
        window.title = title.isEmpty ? (ws?.name ?? "Glassmux") : title
        window.subtitle = ws.map { $0.zoomed ? "\($0.name) · zoomed" : $0.name } ?? ""
    }

    func abbreviate(_ path: String) -> String {
        let home = NSHomeDirectory()
        if path == home { return "~" }
        return path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }

    // MARK: - Panes

    /// Every terminal knows which workspace it's in and how to reach the
    /// app, so `glassmux report` and hooks work from inside it.
    private func environment(for workspace: WorkspaceID) -> [String: String] {
        ["GLASSMUX": "1",
         "GLASSMUX_WORKSPACE": list.workspaces.first { $0.id == workspace }?.name ?? "",
         "GLASSMUX_SOCKET": paths.socket.path]
    }

    func makePane(_ id: PaneID, in workspace: WorkspaceID, cwd: String, command: String? = nil) {
        let pane = TerminalPane(id: id, controller: runtime.controller, workingDirectory: cwd,
                                command: command, environment: environment(for: workspace))
        pane.onFocus = { [weak self] in self?.paneGotFocus(id) }
        pane.onExit = { [weak self] in self?.closePane(id) }
        pane.onTitleChange = { [weak self] in
            if self?.list.focusedPane == id { self?.updateWindowTitle() }
        }
        pane.onWorkingDirectoryChange = { [weak self] in self?.render() }
        panes[id] = pane
        containers[workspace]?.addPane(id, view: pane.view)
    }

    func makeContainer(for workspace: WorkspaceID) {
        let container = PaneContainerView(frame: view.bounds)
        container.autoresizingMask = [.width, .height]
        container.onRatioChange = { [weak self] path, ratio in
            self?.list.setRatio(ratio, at: path, in: workspace)
            self?.render()
        }
        container.onResetSplit = { [weak self] path in
            self?.list.setRatio(0.5, at: path, in: workspace)
            self?.render()
        }
        view.addSubview(container)
        containers[workspace] = container
    }

    /// A click (or anything else) focused a terminal: make the model agree.
    private func paneGotFocus(_ id: PaneID) {
        guard list.focusedPane != id, list.workspace(containing: id) != nil else { return }
        list.focus(pane: id)
        render()
    }

    /// Directory for a new pane: wherever the focused pane's shell is.
    var currentDirectory: String {
        list.focusedPane.flatMap { panes[$0]?.workingDirectory } ?? NSHomeDirectory()
    }

    func closePane(_ id: PaneID) {
        let closing = list.workspace(containing: id)
        let result = list.close(pane: id)
        guard result != .notFound else { return }
        panes.removeValue(forKey: id)?.close()
        for container in containers.values { container.removePane(id) }
        if case let .workspaceClosed(ws) = result {
            containers.removeValue(forKey: ws)?.removeFromSuperview()
            agentPanes.removeValue(forKey: ws)
            if let closing { finishAgentWorkspace(closing) }
        }
        if list.workspaces.isEmpty {
            onEmpty?()
        } else {
            render()
        }
    }

    // MARK: - Actions (menu items, toolbar and sidebar)

    @objc func newWorkspace(_: Any?) {
        let cwd = currentDirectory
        let (ws, pane) = list.add()
        makeContainer(for: ws)
        makePane(pane, in: ws, cwd: cwd)
        render()
    }

    @objc func splitRight(_: Any?) { split(.right) }
    @objc func splitDown(_: Any?) { split(.down) }

    private func split(_ axis: SplitAxis) {
        let cwd = currentDirectory
        guard let ws = list.selectedID, let pane = list.splitFocused(axis) else { return }
        makePane(pane, in: ws, cwd: cwd)
        render()
    }

    @objc func closeFocusedPane(_: Any?) {
        guard let ws = list.selected else { return }
        // Closing an agent's last pane closes the agent: ask first.
        if ws.agent != nil, ws.panes.count == 1 {
            closeWorkspace(ws.id)
        } else {
            closePane(ws.focused)
        }
    }

    @objc func closeSelectedWorkspace(_: Any?) {
        if let id = list.selectedID { closeWorkspace(id) }
    }

    private func closeWorkspace(_ id: WorkspaceID) {
        guard let ws = list.workspaces.first(where: { $0.id == id }) else { return }
        if let agent = ws.agent, agent.workdir.repo != nil {
            confirmAgentClose(ws, agent) { [weak self] options in
                self?.cleanupOnClose[id] = options
                for pane in ws.panes { self?.closePane(pane) }
            }
            return
        }
        for pane in ws.panes { closePane(pane) }
    }

    @objc func toggleZoom(_: Any?) {
        list.toggleZoom()
        render()
    }

    @objc func equalizePanes(_: Any?) {
        list.equalize()
        render()
    }

    @objc func focusPaneLeft(_: Any?) { moveFocus(.left) }
    @objc func focusPaneRight(_: Any?) { moveFocus(.right) }
    @objc func focusPaneUp(_: Any?) { moveFocus(.up) }
    @objc func focusPaneDown(_: Any?) { moveFocus(.down) }

    private func moveFocus(_ direction: FocusDirection) {
        if list.moveFocus(direction) != nil { render() } else { NSSound.beep() }
    }

    @objc func swapPaneLeft(_: Any?) { swap(.left) }
    @objc func swapPaneRight(_: Any?) { swap(.right) }
    @objc func swapPaneUp(_: Any?) { swap(.up) }
    @objc func swapPaneDown(_: Any?) { swap(.down) }

    private func swap(_ direction: FocusDirection) {
        if list.swapFocused(direction) { render() } else { NSSound.beep() }
    }

    @objc func resizePaneLeft(_: Any?) { resize(.left) }
    @objc func resizePaneRight(_: Any?) { resize(.right) }
    @objc func resizePaneUp(_: Any?) { resize(.up) }
    @objc func resizePaneDown(_: Any?) { resize(.down) }

    private func resize(_ direction: FocusDirection) {
        list.resizeFocused(direction, by: Self.resizeStep, in: view.bounds.size, gap: PaneContainerView.gap)
        render()
    }

    /// Menu items carry the 0-based index in their tag.
    @objc func selectWorkspaceByTag(_ sender: NSMenuItem) {
        if list.select(index: sender.tag) { render() }
    }

    @objc func focusPaneByTag(_ sender: NSMenuItem) {
        if list.focusPane(at: sender.tag) != nil { render() }
    }

    @objc func selectNextWorkspace(_: Any?) {
        list.selectNext()
        render()
    }

    @objc func selectPreviousWorkspace(_: Any?) {
        list.selectPrevious()
        render()
    }

    private func selectWorkspace(_ id: WorkspaceID) {
        guard id != list.selectedID, list.select(id: id) else { return }
        render()
    }

    @objc func renameSelectedWorkspace(_: Any?) {
        if let id = list.selectedID { rename(id) }
    }

    private func rename(_ id: WorkspaceID) {
        guard let window = view.window, let ws = list.workspaces.first(where: { $0.id == id }) else { return }
        if ws.agent != nil {
            NSAlert(error: GlassmuxError(
                "Agent workspaces can't be renamed: \(ws.name) is also their branch and worktree."
            )).beginSheetModal(for: window)
            return
        }
        let alert = NSAlert()
        alert.messageText = "Rename Workspace"
        alert.informativeText = "Letters, digits, '-' and '_' (scripts and agents address workspaces by name)."
        let field = NSTextField(string: ws.name)
        field.frame = NSRect(x: 0, y: 0, width: 260, height: 24)
        alert.accessoryView = field
        alert.addButton(withTitle: "Rename")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .alertFirstButtonReturn else { return }
            let name = field.stringValue.trimmingCharacters(in: .whitespaces)
            do {
                try self.list.rename(id, to: name)
                self.render()
            } catch {
                let failure = NSAlert(error: error)
                failure.beginSheetModal(for: window)
            }
        }
    }
}

extension WorkspaceController: NSMenuItemValidation {
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        let ws = list.selected
        let multiPane = (ws?.panes.count ?? 0) > 1
        switch item.action {
        case #selector(selectWorkspaceByTag(_:)):
            if list.workspaces.indices.contains(item.tag) {
                item.title = "\(list.workspaces[item.tag].name)"
                item.state = list.selectedIndex == item.tag ? .on : .off
                return true
            }
            item.title = "Workspace \(item.tag + 1)"
            item.state = .off
            return false
        case #selector(focusPaneByTag(_:)):
            return ws.map { $0.panes.indices.contains(item.tag) } ?? false
        case #selector(toggleZoom(_:)):
            item.state = ws?.zoomed == true ? .on : .off
            return multiPane
        case #selector(equalizePanes(_:)),
             #selector(focusPaneLeft(_:)), #selector(focusPaneRight(_:)),
             #selector(focusPaneUp(_:)), #selector(focusPaneDown(_:)),
             #selector(swapPaneLeft(_:)), #selector(swapPaneRight(_:)),
             #selector(swapPaneUp(_:)), #selector(swapPaneDown(_:)),
             #selector(resizePaneLeft(_:)), #selector(resizePaneRight(_:)),
             #selector(resizePaneUp(_:)), #selector(resizePaneDown(_:)):
            return multiPane
        case #selector(selectNextWorkspace(_:)), #selector(selectPreviousWorkspace(_:)):
            return list.workspaces.count > 1
        case #selector(jumpToWaitingAgent(_:)):
            return list.nextNeedingAttention() != nil
        case #selector(renameSelectedWorkspace(_:)):
            return ws?.agent == nil
        default:
            return true
        }
    }
}

/// Tells its owner when light/dark changes (the dim color follows the theme).
private final class AppearanceAwareView: NSView {
    var onAppearanceChange: (() -> Void)?

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        // The terminal background updates in the same pass; read it after.
        DispatchQueue.main.async { [weak self] in self?.onAppearanceChange?() }
    }
}
