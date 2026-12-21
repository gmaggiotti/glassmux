import CGtk
import Foundation
import GlassmuxCore

/// Session restore, as on macOS: the workspaces are saved on quit and on
/// the age timer, and rebuilt at launch.
extension WorkspaceController {
    /// Writes the session if it changed since the last save.
    func saveSession() {
        let snapshot = SessionSnapshot(list: list, directory: { [panes] in panes[$0]?.workingDirectory })
        guard snapshot.workspaces != lastSavedSession else { return }
        do {
            try snapshot.save(to: paths.session)
            lastSavedSession = snapshot.workspaces
        } catch {
            log("couldn't save the session: \(error)")
        }
    }

    /// Rebuilds the last session. Returns false when there's nothing to
    /// restore (first launch, or the last workspace was closed).
    func restoreSession() -> Bool {
        guard let snapshot = SessionSnapshot.load(from: paths.session) else { return false }
        let restored = list.restore(snapshot)
        guard !restored.isEmpty else { return false }
        var toResume: [(PaneID, PaneAgent)] = []
        var browsers: [PaneID] = []
        for item in restored {
            if containers[item.workspace] == nil { makeContainer(for: item.workspace) }
            if item.browser != nil {
                browsers.append(item.pane)
                continue
            }
            let (dir, note) = Self.directoryToReopen(item)
            makePane(item.pane, in: item.workspace, cwd: dir, agent: item.agent?.name)
            guard let agent = item.agent else { continue }
            if note == nil, agent.resumeConversation != nil {
                // Claude Code, Codex and Gemini pick their conversation back
                // up: resuming only reopens it, nothing runs until you type.
                toResume.append((item.pane, agent))
            } else {
                // Other agents never restart behind your back.
                list.report(
                    target: agent.name, status: nil,
                    detail: note ?? "not running since the app restarted · Restart Agent from its ⋯ menu")
            }
        }
        // The Linux app has no browser panes yet; a session only has them
        // if it came from elsewhere.
        for pane in browsers {
            if case let .workspaceClosed(ws) = list.close(pane: pane),
                let container = containers.removeValue(forKey: ws)
            {
                gtk_stack_remove(widget.cast(), container.widget)
            }
        }
        guard !list.workspaces.isEmpty else { return false }
        for (pane, agent) in toResume { relaunch(pane, agent) }
        lastSavedSession = snapshot.workspaces
        render()
        return true
    }

    /// Where to reopen a pane: its last directory, or, if that's gone (a
    /// worktree removed while the app was closed), the repository or home.
    private static func directoryToReopen(_ item: RestoredPane) -> (String, String?) {
        let fm = FileManager.default
        if let dir = item.directory, fm.fileExists(atPath: dir) { return (dir, nil) }
        if let agent = item.agent {
            let workdir = agent.launch.workdir
            if fm.fileExists(atPath: workdir.dir.path) { return (workdir.dir.path, nil) }
            if let repo = workdir.repo, fm.fileExists(atPath: repo.path) {
                return (repo.path, "worktree \(workdir.dir.path) is gone; reopened in the repository")
            }
        }
        return (NSHomeDirectory(), item.agent.map { _ in "its folder is gone; reopened in your home folder" })
    }

    // MARK: - Restart

    /// Starts an agent again in its pane, asking first if it's still
    /// running. Its original prompt isn't sent again.
    func restartAgent(_ pane: PaneID) {
        guard let agent = list.agent(in: pane) else { return }
        guard agent.status.status == .exited else {
            let verb = agent.resumeConversation == nil ? "Restart" : "Resume"
            showChoice(
                parent: window, message: "\(verb) “\(agent.name)”?",
                detail:
                    "It's still \(agent.status.status.label). \(verb == "Restart" ? "Restarting" : "Resuming") ends what's running in its pane.",
                buttons: ["Cancel", verb], cancel: 0, default: 0
            ) { [weak self] choice in
                if choice == 1 { self?.relaunch(pane, agent) }
            }
            return
        }
        relaunch(pane, agent)
    }

    /// Prepares the worktree and hooks again (resuming the existing worktree
    /// and branch), then runs the agent in a fresh terminal in its pane.
    func relaunch(_ pane: PaneID, _ agent: PaneAgent) {
        let launch = agent.launch
        let (paths, cli) = (paths, cliPath)
        let hookKind = launch.agent.split(separator: " ").first.map(String.init) ?? launch.agent
        let from = launch.workdir.repo ?? launch.workdir.dir
        let useWorktree = launch.workdir.repo != nil
        DispatchQueue.global().async {
            let result = Result {
                try AgentWorkspace.prepare(
                    name: agent.name, agent: hookKind, from: from, worktree: useWorktree, paths: paths, cli: cli)
            }
            onMainLoop {
                MainWindow.all.first?.workspaces.finishRelaunch(pane, agent, result)
            }
        }
    }

    private func finishRelaunch(
        _ pane: PaneID, _ agent: PaneAgent, _ result: Result<AgentWorkspace.Prepared, any Error>
    ) {
        switch result {
        case let .success(prepared):
            guard let ws = list.workspace(containing: pane) else { return }
            let old = panes.removeValue(forKey: pane)
            containers[ws.id]?.removePane(pane)
            old?.close()
            // Known agents resume their conversation; others start again.
            let script = AgentWorkspace.agentCommand(
                agent: agent.launch.agent, prompt: nil, cli: cliPath, conversation: agent.resumeConversation)
            makePane(pane, in: ws.id, cwd: prepared.dir.path, command: loginShell(script), agent: agent.name)
            list.markAgentStarting(pane)
            record(agent.name, kind: "restarted", detail: prepared.dir.path)
            render()
        case let .failure(error):
            showChoice(
                parent: window, message: "Couldn't restart “\(agent.name)”", detail: error.localizedDescription,
                buttons: ["OK"], cancel: 0, default: 0
            ) { _ in }
        }
    }
}
