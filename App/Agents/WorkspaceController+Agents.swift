import AppKit
import GlassmuxCore
import SwiftUI

/// Agents: the New Agent sheet, launching (in a new workspace or a split),
/// status from hooks and `glassmux report`, notifications, and safe close.
extension WorkspaceController {
    // MARK: - Socket

    /// Listen for the CLI (hooks, `glassmux report`). Requests are handled
    /// on the main thread, where all state lives.
    func startSocketServer() {
        let box = WeakBox(self)
        let server = SocketServer(path: paths.socket) { request in
            // Browser commands await page loads and JavaScript, so they run
            // as a main-actor task while this connection's thread waits.
            if case let .browser(browserRequest) = request.command {
                let answer = ResponseSlot()
                Task { @MainActor in
                    answer.set(await box.value?.handleBrowser(browserRequest) ?? .failure("glassmux is shutting down"))
                }
                return answer.wait()
            }
            return DispatchQueue.main.sync {
                MainActor.assumeIsolated {
                    box.value?.handle(request) ?? .failure("glassmux is shutting down")
                }
            }
        }
        do {
            try server.start()
            socketServer = server
            NSLog("glassmux: listening on %@", paths.socket.path)
        } catch {
            NSLog("glassmux: socket: %@", error.localizedDescription)
            if let window = view.window {
                let alert = NSAlert()
                alert.messageText = "Agents in this window can't report status"
                alert.informativeText = error.localizedDescription
                alert.beginSheetModal(for: window)
            }
        }
    }

    func handle(_ request: Request) -> Response {
        switch request.command {
        case .ping:
            return .ok
        case let .hook(target, payload):
            let update = Hooks.interpret(json: payload.data)
            record(target, kind: update.kind, detail: update.detail)
            if let id = update.sessionID { list.setSessionID(id, forAgent: target) }
            let response = apply(target, status: update.status, detail: update.detail, logOnly: update.logOnly)
            if let agent = list.agent(named: target)?.agent {
                if let path = update.transcriptPath { traces.noteTranscript(path, forAgent: target) }
                traces.refresh(agent)
            }
            return response
        case let .report(target, status, message):
            record(target, kind: "report", detail: "\(status.rawValue)\(message.map { ": \($0)" } ?? "")")
            return apply(target, status: status, detail: message ?? "")
        case .list:
            return Response(ok: true, workspaces: list.summaries { panes[$0]?.workingDirectory })
        case .browser:
            return .failure("browser commands are handled asynchronously")
        case let .focus(target):
            guard show(target: target) else { return .failure("no agent or workspace named \(target)") }
            // Asked for explicitly, so it's fine to take focus from another app.
            NSApp.activate()
            return .ok
        case let .send(sendRequest):
            return send(sendRequest)
        }
    }

    /// Type text into a terminal for `glassmux send` (and voice). The text
    /// goes in as a bracketed paste, so newlines in it stay text and no
    /// control keys slip through; only the explicit Enter submits. Focus
    /// never moves: the user may be typing somewhere else.
    private func send(_ request: SendRequest) -> Response {
        let destination: WorkspaceList.SendDestination
        switch list.resolveSend(request) {
        case let .success(d): destination = d
        case let .failure(error): return .failure(error)
        }
        guard let terminal = panes[destination.pane] else {
            return .failure("pane \(destination.pane) has no terminal yet; try again in a moment")
        }
        if !request.text.isEmpty, !terminal.view.paste(text: request.text) {
            return .failure("the terminal in pane \(destination.pane) isn't ready yet; try again in a moment")
        }
        if request.submit { terminal.view.sendKey(.enter) }
        record(destination.name, kind: "send", detail: request.logDetail)
        return .ok
    }

    private func apply(_ target: String, status: AgentStatus?, detail: String, logOnly: Bool = false) -> Response {
        guard list.isKnownTarget(target) else {
            return .failure("no agent or workspace named \(target)")
        }
        if logOnly { return .ok }
        if let transition = list.report(target: target, status: status, detail: detail) {
            render()
            notifyIfUseful(transition)
        } else {
            renderSidebar()
        }
        return .ok
    }

    /// Tell the user when an agent needs them, finished a turn, or exited,
    /// unless they're already looking at it.
    private func notifyIfUseful(_ t: StatusTransition) {
        let finishedTurn = t.to == .idle && t.from == .working
        guard t.to == .waiting || finishedTurn || t.to == .exited else { return }
        let ws = list.selected
        let visible = ws?.id == t.workspace && (t.pane.map { ws?.isVisible($0) ?? false } ?? true)
        let looking = NSApp.isActive && view.window?.isKeyWindow == true && visible
        if !looking { notifier.notify(t) }
    }

    func record(_ target: String, kind: String, detail: String) {
        do {
            try store?.record(workspace: target, kind: kind, detail: detail)
        } catch {
            NSLog("glassmux: %@", error.localizedDescription)
        }
    }

    // MARK: - Navigation

    /// Bring an agent (or workspace) into view: select its workspace and
    /// focus its pane. Returns false when nothing has that name.
    @discardableResult
    func show(target name: String) -> Bool {
        if let (_, pane, _) = list.agent(named: name) {
            list.focus(pane: pane)
        } else if let ws = list.workspace(named: name) {
            list.select(id: ws.id)
        } else {
            return false
        }
        view.window?.makeKeyAndOrderFront(nil)
        render()
        return true
    }

    func focusAgent(workspace: WorkspaceID, pane: PaneID) {
        list.focus(pane: pane)
        render()
    }

    @objc func jumpToWaitingAgent(_: Any?) {
        guard let hit = list.nextNeedingAttention() else {
            NSSound.beep()
            return
        }
        if let pane = hit.pane {
            list.focus(pane: pane)
        } else {
            list.select(id: hit.workspace)
        }
        render()
    }

    // MARK: - New Agent sheet

    @objc func newAgent(_: Any?) {
        guard let window = view.window, agentSheet == nil else { return }
        let taken = Set(list.workspaces.flatMap { ws in [ws.name] + ws.agents.values.map(\.name) })
        // From an agent's pane, offer the real repository rather than that
        // agent's worktree.
        var directory = URL(fileURLWithPath: currentDirectory)
        if directory.standardizedFileURL.path.hasPrefix(paths.worktrees.standardizedFileURL.path + "/"),
            let main = Git.mainRepoRoot(directory)
        {
            directory = main
        }
        let model = NewAgentModel(
            directory: directory, takenNames: taken,
            worktreesDir: paths.worktrees, canSplit: list.selected != nil)
        let sheet = NSWindow(contentViewController: NSHostingController(rootView: NewAgentSheet(model: model)))
        model.onCancel = { [weak self] in self?.dismissAgentSheet() }
        model.onCreate = { [weak self] request in self?.launchAgent(request, model: model) }
        agentSheet = sheet
        window.beginSheet(sheet)
    }

    private func dismissAgentSheet() {
        if let sheet = agentSheet { view.window?.endSheet(sheet) }
        agentSheet = nil
    }

    /// Create the worktree and hooks (git work, off the main thread), then
    /// open the agent's pane.
    func launchAgent(_ request: AgentRequest, model: NewAgentModel) {
        model.isWorking = true
        let paths = paths
        let cli = cliPath
        // Hooks are wired for the agents glassmux knows, including custom
        // command lines that run one ("claude --model opus").
        let hookKind = request.agent.split(separator: " ").first.map(String.init) ?? request.agent
        let reportsStatus = AgentKind(command: request.agent) != nil
        Task.detached {
            let result = Result {
                try AgentWorkspace.prepare(
                    name: request.name, agent: hookKind, from: request.directory,
                    worktree: request.useWorktree, paths: paths, cli: cli)
            }
            await MainActor.run {
                model.isWorking = false
                switch result {
                case let .success(prepared):
                    self.dismissAgentSheet()
                    self.openAgent(request, prepared: prepared, hooks: reportsStatus)
                case let .failure(error):
                    model.error = error.localizedDescription
                }
            }
        }
    }

    private func openAgent(_ request: AgentRequest, prepared: AgentWorkspace.Prepared, hooks: Bool) {
        let launch = AgentLaunch(agent: request.agent, prompt: request.prompt, workdir: prepared)
        // Claude Code gets a conversation id chosen here, so Resume Agent can
        // reopen exactly this conversation later. Other agents report theirs
        // in their hooks.
        let kind = AgentKind(command: request.agent)
        let sessionID =
            kind?.choosesConversationID == true && kind?.choosesOwnConversation(request.agent) == false
            ? UUID().uuidString.lowercased() : nil
        let workspace: WorkspaceID
        let pane: PaneID
        switch request.placement {
        case .newWorkspace:
            (workspace, pane) = list.add(name: request.name, agent: launch, sessionID: sessionID)
            makeContainer(for: workspace)
        case .splitRight, .splitDown:
            guard let ws = list.selectedID,
                let p = list.splitFocused(
                    request.placement == .splitRight ? .right : .down,
                    agent: launch, agentName: request.name, sessionID: sessionID)
            else { return }
            (workspace, pane) = (ws, p)
        }
        if !hooks {
            list.report(
                target: request.name, status: nil,
                detail: "running \(request.agent) (it doesn't report status)")
        }
        let script = AgentWorkspace.agentCommand(
            agent: request.agent, prompt: request.prompt, cli: cliPath,
            conversation: sessionID.map { .new(id: $0) })
        makePane(pane, in: workspace, cwd: prepared.dir.path, command: Self.inLoginShell(script), agent: request.name)
        notifier.requestPermissionIfNeeded()
        record(
            request.name, kind: "created",
            detail: "\(request.agent) in \(prepared.dir.path)\(prepared.branch.map { " on \($0)" } ?? "")")
        render()
    }

    /// Run a script in the user's login shell, interactively, so the agent
    /// sees the same PATH (nvm, Homebrew, ~/.local/bin…) as their terminal.
    static func inLoginShell(_ script: String) -> String {
        let shell = getpwuid(getuid()).flatMap { String(validatingCString: $0.pointee.pw_shell) } ?? "/bin/zsh"
        return "\(AgentWorkspace.shellQuote(shell)) -l -i -c \(AgentWorkspace.shellQuote(script))"
    }

    // MARK: - Agent pane actions

    /// The menu behind an agent pane's header.
    func agentMenu(for pane: PaneID) -> NSMenu? {
        guard let agent = list.agent(in: pane) else { return nil }
        let menu = NSMenu()
        let reveal = menu.addItem(
            withTitle: "Reveal Worktree in Finder", action: #selector(revealAgentWorktree(_:)), keyEquivalent: "")
        reveal.image = NSImage(systemSymbolName: "folder", accessibilityDescription: nil)
        reveal.representedObject = pane
        reveal.target = self
        if let branch = agent.launch.workdir.branch {
            let copy = menu.addItem(
                withTitle: "Copy Branch Name (\(branch))", action: #selector(copyAgentBranch(_:)), keyEquivalent: "")
            copy.image = NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: nil)
            copy.representedObject = pane
            copy.target = self
        }
        menu.addItem(.separator())
        let close = menu.addItem(withTitle: "Close Agent…", action: #selector(closeAgentPane(_:)), keyEquivalent: "")
        close.image = NSImage(systemSymbolName: "xmark.square", accessibilityDescription: nil)
        close.representedObject = pane
        close.target = self
        return menu
    }

    /// The pane a menu item is about: its `representedObject`, else the
    /// focused pane (menu bar).
    private func pane(from sender: Any?) -> PaneID? {
        sender as? PaneID ?? (sender as? NSMenuItem)?.representedObject as? PaneID ?? list.focusedPane
    }

    @objc func revealAgentWorktree(_ sender: Any?) {
        guard let pane = pane(from: sender), let agent = list.agent(in: pane) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([agent.launch.workdir.dir])
    }

    @objc func copyAgentBranch(_ sender: Any?) {
        guard let pane = pane(from: sender), let branch = list.agent(in: pane)?.launch.workdir.branch else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(branch, forType: .string)
    }

    @objc func closeAgentPane(_ sender: Any?) {
        guard let pane = pane(from: sender) else { return }
        closePanes([pane])
    }

    // MARK: - Closing

    /// Ask how to close an agent that has a worktree. Uncommitted changes
    /// are only discarded on an explicit, destructive choice, and the branch
    /// is kept unless the user ticks "delete branch".
    func confirmAgentClose(_ agent: PaneAgent, then proceed: @escaping (AgentWorkspace.CleanupOptions) -> Void) {
        guard let window = view.window else { return }
        let dir = agent.launch.workdir.dir
        let dirty = FileManager.default.fileExists(atPath: dir.path) ? Git.dirtySummary(dir) : nil

        let commits = agent.launch.workdir.branch.flatMap { branch in
            agent.launch.workdir.repo.flatMap { Git.commitsOnlyOn(branch, in: $0) }
        }
        let text = CloseAgentText(
            agent: agent.name, worktree: abbreviate(dir.path),
            checkout: agent.launch.workdir.repo.map { abbreviate($0.path) },
            branch: agent.launch.workdir.branch, dirty: dirty, commits: commits)

        let alert = NSAlert()
        alert.messageText = text.title
        alert.informativeText = text.message
        if let label = text.deleteBranchLabel {
            alert.showsSuppressionButton = true
            alert.suppressionButton?.title = label
            alert.suppressionButton?.state = .off
        }
        if dirty != nil {
            alert.alertStyle = .critical
            alert.addButton(withTitle: "Keep Worktree")
            alert.addButton(withTitle: "Discard Changes").hasDestructiveAction = true
        } else {
            alert.addButton(withTitle: "Close")
            alert.addButton(withTitle: "Keep Worktree")
        }
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { response in
            let deleteBranch = alert.showsSuppressionButton && alert.suppressionButton?.state == .on
            switch (dirty != nil, response) {
            case (true, .alertFirstButtonReturn), (false, .alertSecondButtonReturn):
                proceed(.init(keepWorktree: true))
            case (true, .alertSecondButtonReturn):
                proceed(.init(force: true, deleteBranch: deleteBranch))
            case (false, .alertFirstButtonReturn):
                proceed(.init(deleteBranch: deleteBranch))
            default:
                break  // Cancel
            }
        }
    }

    /// An agent's pane is gone: clean up its worktree as the user chose, or
    /// keep everything if they weren't asked (the shell exited).
    func finishAgent(_ agent: PaneAgent, pane: PaneID) {
        traces.forget(agent.name)
        let options = cleanupOnClose.removeValue(forKey: pane) ?? .init(keepWorktree: true)
        do {
            let notes = try AgentWorkspace.cleanup(agent.launch.workdir, options: options)
            record(agent.name, kind: "closed", detail: notes.joined(separator: "; "))
        } catch {
            record(agent.name, kind: "closed", detail: "cleanup failed: \(error.localizedDescription)")
            if let window = view.window {
                NSAlert(error: error).beginSheetModal(for: window)
            }
        }
    }
}

/// Lets a `@Sendable` closure refer to a main-actor object without keeping
/// it alive; only dereferenced on the main thread.
final class WeakBox<T: AnyObject>: @unchecked Sendable {
    weak var value: T?
    init(_ value: T) { self.value = value }
}

/// Hands one response from a main-actor task to the waiting socket thread.
private final class ResponseSlot: @unchecked Sendable {
    private let done = DispatchSemaphore(value: 0)
    private var response = Response.failure("no answer")

    func set(_ value: Response) {
        response = value
        done.signal()
    }

    /// The semaphore orders the write before this read.
    func wait() -> Response {
        done.wait()
        return response
    }
}
