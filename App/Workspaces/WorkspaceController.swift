import AppKit
import GhosttyTerminal
import GlassmuxCore
import SwiftUI

/// Owns the window's workspaces: the pure `WorkspaceList` model, a
/// `TerminalPane` or `WebPane` per pane id, and a `PaneContainerView` per
/// workspace.
/// Every action mutates the model first, then `render()` mirrors it into
/// views, so the model is always the truth.
@MainActor
final class WorkspaceController: NSViewController {
    /// Points one keyboard resize step moves a divider (held keys repeat).
    static let resizeStep: CGFloat = 20

    let sidebar = SidebarModel()
    let inspector = TraceInspectorModel()
    let traces: TraceStore
    /// Called when the last workspace closes.
    var onEmpty: (() -> Void)?

    private let runtime: GhosttyRuntime
    var list = WorkspaceList()
    var panes: [PaneID: TerminalPane] = [:]
    var browsers: [PaneID: WebPane] = [:]
    var containers: [WorkspaceID: PaneContainerView] = [:]

    let paths = Paths()
    let store: EventStore?
    let notifier = AgentNotifier()
    /// How to clean up an agent once its pane is gone. A pane that closes
    /// without an entry (its shell exited) keeps its worktree: never
    /// discard an agent's work without asking.
    var cleanupOnClose: [PaneID: AgentWorkspace.CleanupOptions] = [:]
    private var ageTimer: Timer?
    var agentSheet: NSWindow?
    var socketServer: SocketServer?
    /// What was last written to session.json (to skip identical saves).
    var lastSavedSession: [SessionSnapshot.WorkspaceSnapshot]?

    /// The bundled CLI that hooks and agents call (Contents/MacOS/glassmux-cli).
    let cliPath = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/glassmux-cli").path

    init(runtime: GhosttyRuntime) {
        self.runtime = runtime
        let (pricing, pricingWarning) = Pricing.load(overrides: paths.pricing)
        if let pricingWarning { NSLog("glassmux: pricing: %@", pricingWarning) }
        traces = TraceStore(pricing: pricing)
        do {
            store = try EventStore(path: paths.database)
        } catch {
            NSLog("glassmux: event log disabled: %@", error.localizedDescription)
            store = nil
        }
        super.init(nibName: nil, bundle: nil)
        notifier.onOpen = { [weak self] name in self?.show(target: name) }
        traces.onChange = { [weak self] in self?.renderSidebar() }
        inspector.onAppear = { [weak self] in self?.refreshAllTraces() }
        // Ages in the sidebar ("working · 3m") need to tick.
        ageTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.renderSidebar()
                self?.saveSession()
                self?.refreshAllTraces()
            }
        }
        sidebar.onSelect = { [weak self] id in self?.selectWorkspace(id) }
        sidebar.onRename = { [weak self] id in self?.rename(id) }
        sidebar.onClose = { [weak self] id in self?.closeWorkspace(id) }
        sidebar.onNew = { [weak self] in self?.newWorkspace(nil) }
        sidebar.onFocusAgent = { [weak self] ws, pane in self?.focusAgent(workspace: ws, pane: pane) }
        sidebar.onAgentAction = { [weak self] pane, action in
            switch action {
            case .reveal: self?.revealAgentWorktree(pane)
            case .copyBranch: self?.copyAgentBranch(pane)
            case .close: self?.closePanes([pane])
            case .restart: self?.restartAgent(pane)
            }
        }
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
            container.apply(ws, dimColor: dimColor, headers: headers(for: ws))
            // Let a click on the sidebar finish before taking focus.
            DispatchQueue.main.async { [weak self] in self?.focusCurrentPane() }
            for pane in ws.agentPanes where ws.isVisible(pane) {
                notifier.clear(agent: ws.agents[pane]!.name)
            }
            notifier.clear(agent: ws.name)
        }
        renderSidebar()
        updateWindowTitle()
    }

    /// Gives the keyboard to the pane that's focused now, not the one that
    /// was when `render()` asked. Taking focus selects a pane, so two
    /// queued calls for different panes would reselect each other forever.
    private func focusCurrentPane() {
        guard let id = list.focusedPane else { return }
        if let pane = panes[id] {
            pane.focus()
        } else {
            browsers[id]?.focus()
        }
    }

    /// Header contents for each terminal pane of a workspace: agents get
    /// their status bar, plain shells a terminal icon, title and directory.
    private func headers(for ws: Workspace) -> [PaneID: PaneHeaderInfo] {
        let now = Date()
        var out: [PaneID: PaneHeaderInfo] = [:]
        for pane in ws.agentPanes {
            let agent = ws.agents[pane]!
            out[pane] = PaneHeaderInfo(
                name: agent.name, status: agent.status.status, label: agent.status.label,
                attention: agent.status.attention,
                detail: agent.status.detail,
                age: RelativeAge.format(since: agent.status.since, now: now),
                branch: agent.launch.workdir.branch,
                worktree: abbreviate(agent.launch.workdir.dir.path),
                checkout: agent.launch.workdir.repo.map { abbreviate($0.path) },
                focused: pane == ws.focused,
                resumes: agent.resumeConversation != nil)
        }
        for pane in ws.panes where ws.agents[pane] == nil && ws.kind(of: pane) == .terminal {
            guard let shell = panes[pane] else { continue }
            let dir = abbreviate(shell.workingDirectory)
            let title = shell.title.isEmpty ? dir : shell.title
            out[pane] = PaneHeaderInfo(
                name: title, status: .idle, label: "", attention: nil,
                detail: title == dir ? "" : dir, age: "", branch: nil,
                worktree: dir, checkout: nil, focused: pane == ws.focused,
                resumes: false, kind: .shell)
        }
        return out
    }

    /// Sidebar rows, pane headers' ages and the Dock badge (cheap; the age
    /// timer calls this).
    func renderSidebar() {
        let now = Date()
        func age(_ info: StatusInfo) -> String { RelativeAge.format(since: info.since, now: now) }
        sidebar.rows = list.workspaces.enumerated().map { index, ws in
            let agents = ws.agentPanes.map { pane -> SidebarModel.AgentRow in
                let a = ws.agents[pane]!
                return SidebarModel.AgentRow(
                    workspace: ws.id, pane: pane, name: a.name,
                    status: a.status.status, detail: a.status.detail,
                    age: age(a.status), label: a.status.label, attention: a.status.attention,
                    branch: a.launch.workdir.branch,
                    focused: list.selectedID == ws.id && ws.focused == pane,
                    resumes: a.resumeConversation != nil,
                    usage: usageText(a.name).map { SidebarModel.Usage(cost: $0.cost, tokens: $0.tokens) })
            }
            return SidebarModel.Row(
                id: ws.id, name: ws.name,
                detail: sidebarDetail(ws),
                paneCount: ws.panes.count, position: index,
                status: ws.summaryStatus,
                statusDetail: ws.status?.detail ?? "",
                age: ws.status.map(age) ?? "",
                attention: ws.attention,
                agents: agents,
                cost: workspaceCost(ws)
            )
        }
        sidebar.selection = list.selectedID
        if let ws = list.selected { containers[ws.id]?.updateHeaders(headers(for: ws)) }
        let waiting = list.workspaces.reduce(0) { n, ws in
            n + ws.agents.values.filter { $0.status.status == .waiting }.count
                + (ws.status?.status == .waiting ? 1 : 0)
        }
        NSApp.dockTile.badgeLabel = waiting > 0 ? "\(waiting)" : nil
        updateInspector()
    }

    // MARK: - Traces

    /// Show or hide the trace inspector. Targeted explicitly so it works
    /// from the menu even when nothing in the window has focus yet.
    @objc func toggleTraceInspector(_ sender: Any?) {
        (view.window?.contentViewController as? NSSplitViewController)?.toggleInspector(sender)
    }

    /// Re-read every Claude Code agent's transcripts (only new bytes).
    func refreshAllTraces() {
        for ws in list.workspaces {
            for agent in ws.agents.values { traces.refresh(agent) }
        }
    }

    /// Under a workspace's name: the focused terminal's folder, or the
    /// focused browser's page.
    private func sidebarDetail(_ ws: Workspace) -> String {
        if let browser = browsers[ws.focused] {
            return browser.currentURL.isEmpty ? "blank page" : browser.currentURL
        }
        return abbreviate(directory(in: ws) ?? "~")
    }

    /// The focused terminal's directory, else the first terminal's in the
    /// workspace (when a browser is focused).
    private func directory(in ws: Workspace) -> String? {
        panes[ws.focused]?.workingDirectory ?? ws.panes.lazy.compactMap { self.panes[$0]?.workingDirectory }.first
    }

    /// Estimated cost for an agent's sidebar row (tokens go in the tooltip),
    /// or its tokens when none of its models has a price.
    private func usageText(_ agent: String) -> (cost: String, tokens: String)? {
        guard let trace = traces.traces[agent], !trace.usage.isZero else { return nil }
        let tokens = TraceFormat.tokens(trace.usage.total)
        return (trace.costIsUnknown ? "\(tokens) tok" : TraceFormat.cost(trace.cost), tokens)
    }

    private func workspaceCost(_ ws: Workspace) -> String? {
        let known = ws.agents.values.compactMap { traces.traces[$0.name] }
            .filter { !$0.usage.isZero && !$0.costIsUnknown }
        return known.isEmpty ? nil : TraceFormat.cost(known.reduce(0) { $0 + $1.cost })
    }

    /// Point the inspector at the focused agent, or the workspace's first.
    private func updateInspector() {
        let content: TraceInspectorModel.Content
        if let ws = list.selected,
            let agent = ws.agents[ws.focused] ?? ws.agentPanes.first.flatMap({ ws.agents[$0] })
        {
            if AgentKind(command: agent.launch.agent)?.hasTraces == true {
                content = .agent(name: agent.name, trace: traces.traces[agent.name])
            } else {
                content = .notClaude(name: agent.name, command: agent.launch.agent)
            }
        } else {
            content = .noAgent
        }
        if inspector.content != content { inspector.content = content }
    }

    private var dimColor: NSColor {
        // Like Ghostty's unfocused-split-opacity: veil unfocused panes with
        // the terminal background so they recede without changing hue.
        let bg = runtime.controller.backgroundColor
        return NSColor(
            srgbRed: CGFloat(bg.red) / 255, green: CGFloat(bg.green) / 255,
            blue: CGFloat(bg.blue) / 255, alpha: 0.4)
    }

    private func updateWindowTitle() {
        guard let window = view.window else { return }
        let ws = list.selected
        let title = ws.flatMap { panes[$0.focused]?.title ?? browsers[$0.focused]?.title } ?? ""
        window.title = title.isEmpty ? (ws?.name ?? "Glassmux") : title
        var subtitle = ws?.name ?? ""
        if let ws, let agent = ws.agents[ws.focused] { subtitle += " · \(agent.name) \(agent.status.status.label)" }
        if ws?.zoomed == true { subtitle += " · zoomed" }
        window.subtitle = subtitle
    }

    func abbreviate(_ path: String) -> String {
        let home = NSHomeDirectory()
        if path == home { return "~" }
        return path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }

    // MARK: - Panes

    /// Every terminal knows which workspace it's in and how to reach the
    /// app, so `glassmux report` and hooks work from inside it.
    /// An agent's pane also gets `GLASSMUX_AGENT`, so `glassmux report`
    /// run there reports for that agent.
    private func environment(for workspace: WorkspaceID, agent: String?) -> [String: String] {
        var env = [
            "GLASSMUX": "1",
            "GLASSMUX_WORKSPACE": list.workspaces.first { $0.id == workspace }?.name ?? "",
            "GLASSMUX_SOCKET": paths.socket.path,
        ]
        if let agent { env["GLASSMUX_AGENT"] = agent }
        // So `glassmux` in a pane is the CLI, not the app (see CommandPath).
        let bin = Bundle.main.bundleURL.appendingPathComponent(CommandPath.bundleBinDir).path
        if FileManager.default.fileExists(atPath: bin + "/glassmux") {
            env["PATH"] = CommandPath.prepending(bin, to: ProcessInfo.processInfo.environment["PATH"])
        }
        return env
    }

    func makePane(_ id: PaneID, in workspace: WorkspaceID, cwd: String, command: String? = nil, agent: String? = nil) {
        let pane = TerminalPane(
            id: id, controller: runtime.controller, workingDirectory: cwd,
            command: command, environment: environment(for: workspace, agent: agent))
        pane.onFocus = { [weak self] in self?.paneGotFocus(id) }
        pane.onExit = { [weak self] in self?.closePane(id) }
        pane.onTitleChange = { [weak self] in
            if self?.list.focusedPane == id { self?.updateWindowTitle() }
            self?.renderSidebar()  // refreshes the shell headers' titles
        }
        pane.onWorkingDirectoryChange = { [weak self] in self?.render() }
        pane.onSearchActiveChange = { [weak self, weak pane] in
            guard let self, let pane, let ws = self.list.workspace(containing: id) else { return }
            let bar = pane.find.search.isActive ? NSHostingView(rootView: FindBar(model: pane.find)) : nil
            pane.findBarView = bar
            self.containers[ws.id]?.setFindBar(bar, for: id)
        }
        panes[id] = pane
        containers[workspace]?.addPane(id, view: pane.view)
    }

    func makeBrowser(_ id: PaneID, in workspace: WorkspaceID, url: String) {
        let browser = WebPane(id: id, url: url)
        browser.onFocus = { [weak self] in self?.paneGotFocus(id) }
        browser.onTitleChange = { [weak self] in
            if self?.list.focusedPane == id { self?.updateWindowTitle() }
        }
        browser.onClose = { [weak self] in self?.closePanes([id]) }
        browser.onURLChange = { [weak self] url in
            self?.list.setBrowserURL(url, pane: id)
            self?.renderSidebar()
        }
        browsers[id] = browser
        containers[workspace]?.addPane(id, view: browser.view)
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
        container.onHeaderClick = { [weak self] pane in
            self?.list.focus(pane: pane)
            self?.render()
        }
        container.onHeaderAction = { [weak self] pane, action in
            self?.sidebar.onAgentAction?(pane, action)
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

    /// Directory for a new pane: wherever the focused pane's shell is (or,
    /// from a browser, a terminal's beside it).
    var currentDirectory: String {
        list.selected.flatMap { directory(in: $0) } ?? NSHomeDirectory()
    }

    func closePane(_ id: PaneID) {
        let agent = list.agent(in: id)
        let result = list.close(pane: id)
        guard result != .notFound else { return }
        panes.removeValue(forKey: id)?.close()
        browsers.removeValue(forKey: id)?.close()
        for container in containers.values { container.removePane(id) }
        if case let .workspaceClosed(ws) = result {
            containers.removeValue(forKey: ws)?.removeFromSuperview()
        }
        if let agent { finishAgent(agent, pane: id) }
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

    /// ⇧⌘B: a blank browser beside the focused pane, typing in its URL field.
    @objc func openBrowser(_: Any?) {
        guard let ws = list.selectedID, let pane = list.openBrowser(.right) else { return }
        makeBrowser(pane, in: ws, url: "")
        render()
        DispatchQueue.main.async { [weak self] in self?.browsers[pane]?.focusAddressBar() }
    }

    /// ⌘L: the focused browser's URL field.
    @objc func focusAddressBar(_: Any?) {
        guard let pane = list.focusedPane, let browser = browsers[pane] else { return NSSound.beep() }
        browser.focusAddressBar()
    }

    @objc func closeFocusedPane(_: Any?) {
        guard let pane = list.focusedPane else { return }
        closePanes([pane])
    }

    /// Close panes one by one, asking first for each agent that has a
    /// worktree. Cancel stops there and leaves the rest open.
    func closePanes(_ ids: [PaneID]) {
        guard let id = ids.first else { return }
        let rest = Array(ids.dropFirst())
        if let agent = list.agent(in: id), agent.launch.workdir.repo != nil {
            list.focus(pane: id)
            render()
            confirmAgentClose(agent) { [weak self] options in
                self?.cleanupOnClose[id] = options
                self?.closePane(id)
                self?.closePanes(rest)
            }
        } else {
            closePane(id)
            closePanes(rest)
        }
    }

    @objc func closeSelectedWorkspace(_: Any?) {
        if let id = list.selectedID { closeWorkspace(id) }
    }

    private func closeWorkspace(_ id: WorkspaceID) {
        guard let ws = list.workspaces.first(where: { $0.id == id }) else { return }
        closePanes(ws.panes)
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
        alert.informativeText = "Letters, digits, '-' and '_'. Agents in it keep their own names."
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
        case #selector(focusAddressBar(_:)):
            return list.focusedPane.map { browsers[$0] != nil } ?? false
        case #selector(findInTerminal(_:)), #selector(findNextInTerminal(_:)),
            #selector(findPreviousInTerminal(_:)), #selector(useSelectionForFind(_:)):
            return focusedTerminal != nil
        case #selector(revealAgentWorktree(_:)):
            return ws.flatMap { $0.agents[$0.focused] } != nil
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
