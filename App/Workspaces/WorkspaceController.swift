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
    private(set) var list = WorkspaceList()
    private var panes: [PaneID: TerminalPane] = [:]
    private var containers: [WorkspaceID: PaneContainerView] = [:]

    init(runtime: GhosttyRuntime) {
        self.runtime = runtime
        super.init(nibName: nil, bundle: nil)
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
            container.apply(ws, dimColor: dimColor)
            if let pane = panes[ws.focused] {
                // Let a click on the sidebar finish before taking focus.
                DispatchQueue.main.async { pane.focus() }
            }
        }
        sidebar.rows = list.workspaces.enumerated().map { index, ws in
            SidebarModel.Row(id: ws.id, name: ws.name,
                             detail: abbreviate(panes[ws.focused]?.workingDirectory ?? "~"),
                             paneCount: ws.panes.count, position: index)
        }
        sidebar.selection = selectedID
        updateWindowTitle()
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

    private func abbreviate(_ path: String) -> String {
        let home = NSHomeDirectory()
        if path == home { return "~" }
        return path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }

    // MARK: - Panes

    private func makePane(_ id: PaneID, in workspace: WorkspaceID, cwd: String) {
        let pane = TerminalPane(id: id, controller: runtime.controller, workingDirectory: cwd)
        pane.onFocus = { [weak self] in self?.paneGotFocus(id) }
        pane.onExit = { [weak self] in self?.closePane(id) }
        pane.onTitleChange = { [weak self] in
            if self?.list.focusedPane == id { self?.updateWindowTitle() }
        }
        pane.onWorkingDirectoryChange = { [weak self] in self?.render() }
        panes[id] = pane
        containers[workspace]?.addPane(id, view: pane.view)
    }

    private func makeContainer(for workspace: WorkspaceID) {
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
    private var currentDirectory: String {
        list.focusedPane.flatMap { panes[$0]?.workingDirectory } ?? NSHomeDirectory()
    }

    private func closePane(_ id: PaneID) {
        let result = list.close(pane: id)
        guard result != .notFound else { return }
        panes.removeValue(forKey: id)?.close()
        for container in containers.values { container.removePane(id) }
        if case let .workspaceClosed(ws) = result {
            containers.removeValue(forKey: ws)?.removeFromSuperview()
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
        if let pane = list.focusedPane { closePane(pane) }
    }

    @objc func closeSelectedWorkspace(_: Any?) {
        if let id = list.selectedID { closeWorkspace(id) }
    }

    private func closeWorkspace(_ id: WorkspaceID) {
        guard let ws = list.workspaces.first(where: { $0.id == id }) else { return }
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
                try AgentWorkspace.validateName(name)
                guard !self.list.workspaces.contains(where: { $0.name == name && $0.id != id }) else {
                    throw GlassmuxError("a workspace named \(name) already exists")
                }
                self.list.rename(id, to: name)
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
