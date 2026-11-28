import AppKit
import GlassmuxCore
import SwiftUI

/// Agent workspaces: the New Agent sheet, launching, status from hooks and
/// `glassmux report`, notifications, and the safe close.
extension WorkspaceController {
    // MARK: - Socket

    /// Listen for the CLI (hooks, `glassmux report`). Requests are handled
    /// on the main thread, where all state lives.
    func startSocketServer() {
        let box = WeakBox(self)
        let server = SocketServer(path: paths.socket) { request in
            DispatchQueue.main.sync {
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
        case let .hook(name, payload):
            let update = Hooks.interpret(json: payload.data)
            record(name, kind: update.kind, detail: update.detail)
            return apply(name, status: update.status, detail: update.detail)
        case let .report(name, status, message):
            record(name, kind: "report", detail: "\(status.rawValue)\(message.map { ": \($0)" } ?? "")")
            return apply(name, status: status, detail: message ?? "")
        }
    }

    private func apply(_ name: String, status: AgentStatus?, detail: String) -> Response {
        guard list.workspace(named: name) != nil else {
            return .failure("no workspace named \(name)")
        }
        if let transition = list.report(workspace: name, status: status, detail: detail) {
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
        let looking = NSApp.isActive && view.window?.isKeyWindow == true && list.selectedID == t.workspace
        if !looking { notifier.notify(t) }
    }

    func record(_ workspace: String, kind: String, detail: String) {
        do {
            try store?.record(workspace: workspace, kind: kind, detail: detail)
        } catch {
            NSLog("glassmux: %@", error.localizedDescription)
        }
    }

    // MARK: - Navigation

    func showWorkspace(named name: String) {
        guard let ws = list.workspace(named: name) else { return }
        list.select(id: ws.id)
        view.window?.makeKeyAndOrderFront(nil)
        render()
    }

    @objc func jumpToWaitingAgent(_: Any?) {
        guard let id = list.nextNeedingAttention() else {
            NSSound.beep()
            return
        }
        list.select(id: id)
        render()
    }

    // MARK: - New Agent sheet

    @objc func newAgent(_: Any?) {
        guard let window = view.window, agentSheet == nil else { return }
        let model = NewAgentModel(directory: URL(fileURLWithPath: currentDirectory),
                                  takenNames: Set(list.workspaces.map(\.name)),
                                  worktreesDir: paths.worktrees)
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
    /// open the agent's workspace.
    func launchAgent(_ request: AgentRequest, model: NewAgentModel) {
        model.isWorking = true
        let paths = paths
        let cli = cliPath
        // Hooks are installed for Claude Code, including custom command
        // lines that run it ("claude --model opus").
        let hookKind = request.agent.split(separator: " ").first.map(String.init) ?? request.agent
        Task.detached {
            let result = Result {
                try AgentWorkspace.prepare(name: request.name, agent: hookKind, from: request.directory,
                                           worktree: request.useWorktree, paths: paths, cli: cli)
            }
            await MainActor.run {
                model.isWorking = false
                switch result {
                case let .success(prepared):
                    self.dismissAgentSheet()
                    self.openAgentWorkspace(request, prepared: prepared, hooks: hookKind == "claude")
                case let .failure(error):
                    model.error = error.localizedDescription
                }
            }
        }
    }

    private func openAgentWorkspace(_ request: AgentRequest, prepared: AgentWorkspace.Prepared, hooks: Bool) {
        let launch = AgentLaunch(agent: request.agent, prompt: request.prompt, workdir: prepared)
        let (ws, pane) = list.add(name: request.name, agent: launch)
        if !hooks {
            list.report(workspace: request.name, status: nil,
                        detail: "running \(request.agent) (it doesn't report status)")
        }
        makeContainer(for: ws)
        let script = AgentWorkspace.agentCommand(agent: request.agent, prompt: request.prompt, cli: cliPath)
        makePane(pane, in: ws, cwd: prepared.dir.path, command: Self.inLoginShell(script))
        agentPanes[ws] = pane
        notifier.requestPermissionIfNeeded()
        record(request.name, kind: "created",
               detail: "\(request.agent) in \(prepared.dir.path)\(prepared.branch.map { " on \($0)" } ?? "")")
        render()
    }

    /// Run a script in the user's login shell, interactively, so the agent
    /// sees the same PATH (nvm, Homebrew, ~/.local/bin…) as their terminal.
    static func inLoginShell(_ script: String) -> String {
        let shell = getpwuid(getuid()).flatMap { String(validatingCString: $0.pointee.pw_shell) } ?? "/bin/zsh"
        return "\(AgentWorkspace.shellQuote(shell)) -l -i -c \(AgentWorkspace.shellQuote(script))"
    }

    // MARK: - Closing

    /// Ask how to close an agent workspace that has a worktree. Uncommitted
    /// changes are only discarded on an explicit, destructive choice, and
    /// the branch is kept unless the user ticks "delete branch".
    func confirmAgentClose(
        _ ws: Workspace, _ agent: AgentLaunch,
        then proceed: @escaping (AgentWorkspace.CleanupOptions) -> Void
    ) {
        guard let window = view.window else { return }
        let dir = agent.workdir.dir
        let branch = agent.workdir.branch ?? "its branch"
        let dirty = FileManager.default.fileExists(atPath: dir.path) ? Git.dirtySummary(dir) : nil

        let alert = NSAlert()
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = "Also delete branch \(branch) (its commits will be lost)"
        alert.suppressionButton?.state = .off
        if let dirty {
            alert.alertStyle = .critical
            alert.messageText = "“\(ws.name)” has uncommitted changes"
            alert.informativeText = "\(dirty) in \(abbreviate(dir.path)). Keep the worktree to come back to them, or discard them. Commits on \(branch) are kept either way, unless you delete the branch."
            alert.addButton(withTitle: "Keep Worktree")
            alert.addButton(withTitle: "Discard Changes").hasDestructiveAction = true
        } else {
            alert.messageText = "Close agent “\(ws.name)”?"
            alert.informativeText = "Its worktree \(abbreviate(dir.path)) is removed. The branch \(branch) and its commits are kept, so you can resume or merge it later."
            alert.addButton(withTitle: "Close")
            alert.addButton(withTitle: "Keep Worktree")
        }
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { response in
            let deleteBranch = alert.suppressionButton?.state == .on
            switch (dirty != nil, response) {
            case (true, .alertFirstButtonReturn), (false, .alertSecondButtonReturn):
                proceed(.init(keepWorktree: true))
            case (true, .alertSecondButtonReturn):
                proceed(.init(force: true, deleteBranch: deleteBranch))
            case (false, .alertFirstButtonReturn):
                proceed(.init(deleteBranch: deleteBranch))
            default:
                break // Cancel
            }
        }
    }

    /// The workspace's last pane is gone: clean up its worktree as the user
    /// chose, or keep everything if they weren't asked (the shell exited).
    func finishAgentWorkspace(_ ws: Workspace) {
        guard let agent = ws.agent else { return }
        let options = cleanupOnClose.removeValue(forKey: ws.id) ?? .init(keepWorktree: true)
        do {
            let notes = try AgentWorkspace.cleanup(agent.workdir, options: options)
            record(ws.name, kind: "closed", detail: notes.joined(separator: "; "))
        } catch {
            record(ws.name, kind: "closed", detail: "cleanup failed: \(error.localizedDescription)")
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
