import CGtk
import Foundation
import GlassmuxCore

/// What an agent's pane header and sidebar row offer.
enum AgentAction {
    case openFolder
    case copyBranch
    case restart
    case close
}

/// Agents, as on macOS (`App/Agents/WorkspaceController+Agents.swift`): the
/// socket the CLI and hooks talk to, status and notifications, the New
/// Agent dialog and launching, and the agent pane actions.
extension WorkspaceController {
    // MARK: - Socket

    /// Listens for the CLI (hooks, `glassmux report`). Each connection has
    /// its own thread; requests are handled on the main thread, where all
    /// state lives.
    func startSocketServer() {
        let server = SocketServer(path: paths.socket) { request in
            if case .browser = request.command {
                return .failure("the Linux app has no browser panes yet")
            }
            return onMainLoopAndWait {
                MainWindow.all.first?.workspaces.handle(request) ?? .failure("glassmux is shutting down")
            }
        }
        do {
            try server.start()
            socketServer = server
            log("listening on \(paths.socket.path)")
        } catch {
            log("socket: \(error)")
            showChoice(
                parent: window, message: "Agents in this window can't report status",
                detail: "\(error)", buttons: ["OK"], cancel: 0, default: 0
            ) { _ in }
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
            return apply(target, status: update.status, detail: update.detail, logOnly: update.logOnly)
        case let .report(target, status, message):
            record(target, kind: "report", detail: "\(status.rawValue)\(message.map { ": \($0)" } ?? "")")
            return apply(target, status: status, detail: message ?? "")
        case .list:
            return Response(ok: true, workspaces: list.summaries { self.panes[$0]?.workingDirectory })
        case .browser:
            return .failure("the Linux app has no browser panes yet")
        case let .focus(target):
            guard show(target: target) else { return .failure("no agent or workspace named \(target)") }
            return .ok
        case let .send(sendRequest):
            return send(sendRequest)
        }
    }

    /// Types text into a terminal for `glassmux send`, as a bracketed
    /// paste; only the explicit Enter submits. Focus never moves: the user
    /// may be typing somewhere else.
    private func send(_ request: SendRequest) -> Response {
        let destination: WorkspaceList.SendDestination
        switch list.resolveSend(request) {
        case let .success(d): destination = d
        case let .failure(error): return .failure(error)
        }
        guard let terminal = panes[destination.pane] else {
            return .failure("pane \(destination.pane) has no terminal yet; try again in a moment")
        }
        if !request.text.isEmpty, !terminal.paste(request.text) {
            return .failure("the terminal in pane \(destination.pane) isn't ready yet; try again in a moment")
        }
        if request.submit { terminal.pressEnter() }
        record(destination.name, kind: "send", detail: request.logDetail)
        return .ok
    }

    private func apply(_ target: String, status: AgentStatus?, detail: String, logOnly: Bool = false) -> Response {
        guard list.isKnownTarget(target) else {
            return .failure("no agent or workspace named \(target)")
        }
        if logOnly { return .ok }
        if let transition = list.report(target: target, status: status, detail: detail) {
            render(focus: false)
            notifyIfUseful(transition)
        } else {
            renderSidebar()
        }
        return .ok
    }

    /// Tells the user when an agent needs them, finished a turn, or exited,
    /// unless they're already looking at it.
    private func notifyIfUseful(_ t: StatusTransition) {
        guard let notification = AgentNotification(t) else { return }
        let ws = list.selected
        let visible = ws?.id == t.workspace && (t.pane.map { ws?.isVisible($0) ?? false } ?? true)
        let looking = (window.map { gtk_window_is_active($0) != 0 } ?? false) && visible
        if !looking { notifier.notify(notification) }
    }

    func record(_ target: String, kind: String, detail: String) {
        do {
            try store?.record(workspace: target, kind: kind, detail: detail)
        } catch {
            log("event log: \(error)")
        }
    }

    // MARK: - Navigation

    /// Brings an agent (or workspace) into view and the window forward.
    /// Returns false when nothing has that name.
    @discardableResult
    func show(target name: String) -> Bool {
        if let (_, pane, _) = list.agent(named: name) {
            list.focus(pane: pane)
        } else if let ws = list.workspace(named: name) {
            list.select(id: ws.id)
        } else {
            return false
        }
        if let window { gtk_window_present(window) }
        render()
        return true
    }

    func jumpToWaitingAgent() {
        guard let hit = list.nextNeedingAttention() else { return beep() }
        if let pane = hit.pane {
            list.focus(pane: pane)
        } else {
            list.select(id: hit.workspace)
        }
        render()
    }

    // MARK: - New Agent

    func newAgent() {
        if let agentDialog { return agentDialog.present() }
        let taken = Set(list.workspaces.flatMap { ws in [ws.name] + ws.agents.values.map(\.name) })
        let form = NewAgentForm(
            directory: URL(fileURLWithPath: currentDirectory), takenNames: taken,
            worktreesDir: paths.worktrees, canSplit: list.selected != nil)
        let dialog = NewAgentDialog(form: form, parent: window)
        dialog.onStart = { [weak self] request in self?.launchAgent(request) }
        dialog.onClose = { [weak self] in self?.agentDialog = nil }
        agentDialog = dialog
        dialog.present()
    }

    /// Creates the worktree and hooks (git work, off the main thread), then
    /// opens the agent's pane.
    private func launchAgent(_ request: NewAgentForm.Request) {
        agentDialog?.setWorking(true)
        let (paths, cli) = (paths, cliPath)
        // Hooks are wired for the agents glassmux knows, including custom
        // command lines that run one ("claude --model opus").
        let hookKind = request.agent.split(separator: " ").first.map(String.init) ?? request.agent
        DispatchQueue.global().async {
            let result = Result {
                try AgentWorkspace.prepare(
                    name: request.name, agent: hookKind, from: request.directory,
                    worktree: request.useWorktree, paths: paths, cli: cli)
            }
            onMainLoop {
                guard let controller = MainWindow.all.first?.workspaces else { return }
                controller.agentDialog?.setWorking(false)
                switch result {
                case let .success(prepared):
                    controller.agentDialog?.close()
                    controller.openAgent(request, prepared: prepared)
                case let .failure(error):
                    controller.agentDialog?.showError("\(error.localizedDescription)")
                }
            }
        }
    }

    private func openAgent(_ request: NewAgentForm.Request, prepared: AgentWorkspace.Prepared) {
        let launch = AgentLaunch(agent: request.agent, prompt: request.prompt, workdir: prepared)
        // Claude Code gets a conversation id chosen here, so Resume Agent
        // can reopen exactly this conversation. Others report theirs.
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
        if kind == nil {
            list.report(
                target: request.name, status: nil,
                detail: "running \(request.agent) (it doesn't report status)")
        }
        let script = AgentWorkspace.agentCommand(
            agent: request.agent, prompt: request.prompt, cli: cliPath,
            conversation: sessionID.map { .new(id: $0) })
        makePane(pane, in: workspace, cwd: prepared.dir.path, command: loginShell(script), agent: request.name)
        record(
            request.name, kind: "created",
            detail: "\(request.agent) in \(prepared.dir.path)\(prepared.branch.map { " on \($0)" } ?? "")")
        render()
    }

    func loginShell(_ script: String) -> String {
        let shell = getpwuid(getuid()).flatMap { String(validatingCString: $0.pointee.pw_shell) } ?? "/bin/sh"
        return LoginShell.command(script, shell: shell)
    }

    // MARK: - Agent pane actions

    func agentAction(_ action: AgentAction, pane: PaneID) {
        guard let agent = list.agent(in: pane) else { return }
        switch action {
        case .openFolder:
            let file = g_file_new_for_path(agent.launch.workdir.dir.path)
            let launcher = gtk_file_launcher_new(file)
            gtk_file_launcher_launch(launcher, window, nil, nil, nil)
            g_object_unref(launcher.map { UnsafeMutableRawPointer($0) })
            g_object_unref(file.map { UnsafeMutableRawPointer($0) })
        case .copyBranch:
            guard let branch = agent.launch.workdir.branch, let window else { return }
            gdk_clipboard_set_text(gtk_widget_get_clipboard(window.cast()), branch)
        case .restart:
            restartAgent(pane)
        case .close:
            requestClose(panes: [pane], what: .pane)
        }
    }

    /// Closes agents one by one, asking each how (see `CloseAgentDialog`).
    func closeAgents(_ ids: [PaneID]) {
        guard let id = ids.first else { return }
        guard let agent = list.agent(in: id) else { return closeAgents(Array(ids.dropFirst())) }
        list.focus(pane: id)
        render()
        let workdir = agent.launch.workdir
        let dirty = FileManager.default.fileExists(atPath: workdir.dir.path) ? Git.dirtySummary(workdir.dir) : nil
        let commits = workdir.branch.flatMap { branch in workdir.repo.flatMap { Git.commitsOnlyOn(branch, in: $0) } }
        let text = CloseAgentText(
            agent: agent.name, worktree: abbreviate(workdir.dir.path),
            checkout: workdir.repo.map { abbreviate($0.path) },
            branch: workdir.branch, dirty: dirty, commits: commits)
        CloseAgentDialog.ask(text, dirty: dirty != nil, parent: window) { [weak self] options in
            guard let self, let options else { return }  // Cancel: leave the rest open
            self.cleanupOnClose[id] = options
            self.closePane(id)
            self.closeAgents(Array(ids.dropFirst()))
        }
    }

    /// An agent's pane is gone: clean up its worktree as the user chose, or
    /// keep everything if they weren't asked (its shell exited).
    func finishAgent(_ agent: PaneAgent, pane: PaneID) {
        let options = cleanupOnClose.removeValue(forKey: pane) ?? .init(keepWorktree: true)
        do {
            let notes = try AgentWorkspace.cleanup(agent.launch.workdir, options: options)
            record(agent.name, kind: "closed", detail: notes.joined(separator: "; "))
        } catch {
            record(agent.name, kind: "closed", detail: "cleanup failed: \(error.localizedDescription)")
            showChoice(
                parent: window, message: "Couldn't clean up “\(agent.name)”", detail: error.localizedDescription,
                buttons: ["OK"], cancel: 0, default: 0
            ) { _ in }
        }
    }
}
