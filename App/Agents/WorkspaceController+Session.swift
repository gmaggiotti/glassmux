import AppKit
import GlassmuxCore

/// Session restore: save the window's workspaces and rebuild them on launch.
extension WorkspaceController {
    /// Write the session if it changed since the last save. Called on quit
    /// and by the periodic timer, so a crash loses little.
    func saveSession() {
        let snapshot = SessionSnapshot(list: list, directory: { [panes] in panes[$0]?.workingDirectory })
        guard snapshot.workspaces != lastSavedSession else { return }
        do {
            try snapshot.save(to: paths.session)
            lastSavedSession = snapshot.workspaces
        } catch {
            NSLog("glassmux: could not save the session: %@", error.localizedDescription)
        }
    }

    /// Rebuild the last session. Returns false when there's nothing to
    /// restore (first launch, or the last workspace was closed).
    func restoreSession() -> Bool {
        guard let snapshot = SessionSnapshot.load(from: paths.session) else { return false }
        let restored = list.restore(snapshot)
        guard !restored.isEmpty else { return false }
        var toResume: [(PaneID, PaneAgent)] = []
        for item in restored {
            if containers[item.workspace] == nil { makeContainer(for: item.workspace) }
            if let browser = item.browser {
                makeBrowser(item.pane, in: item.workspace, url: browser.url)
                continue
            }
            let (dir, note) = Self.directoryToReopen(item)
            makePane(item.pane, in: item.workspace, cwd: dir, agent: item.agent?.name)
            guard let agent = item.agent else { continue }
            if note == nil, agent.resumeConversation != nil {
                // Claude Code, Codex and Gemini agents pick their conversation
                // back up on their own: resuming only reopens it, nothing runs
                // until you type.
                toResume.append((item.pane, agent))
            } else {
                // Other agents never restart behind your back.
                list.report(
                    target: agent.name, status: nil,
                    detail: note ?? "not running since the app restarted · Restart Agent from the ⋯ menu")
            }
        }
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

    /// Start an agent again in its pane: worktree and hooks are prepared
    /// again (which resumes the existing worktree and branch), then the
    /// agent runs, without re-sending its original prompt.
    func restartAgent(_ pane: PaneID) {
        guard let window = view.window, let agent = list.agent(in: pane) else { return }
        guard agent.status.status == .exited else {
            let alert = NSAlert()
            alert.messageText = "\(agent.resumeConversation == nil ? "Restart" : "Resume") “\(agent.name)”?"
            alert.informativeText =
                "It's still \(agent.status.status.label). Restarting ends what's running in its pane."
            alert.addButton(withTitle: agent.resumeConversation == nil ? "Restart" : "Resume")
            alert.addButton(withTitle: "Cancel")
            alert.beginSheetModal(for: window) { [weak self] response in
                if response == .alertFirstButtonReturn { self?.relaunch(pane, agent) }
            }
            return
        }
        relaunch(pane, agent)
    }

    func relaunch(_ pane: PaneID, _ agent: PaneAgent) {
        let launch = agent.launch
        let paths = paths
        let cli = cliPath
        let hookKind = launch.agent.split(separator: " ").first.map(String.init) ?? launch.agent
        let from = launch.workdir.repo ?? launch.workdir.dir
        let useWorktree = launch.workdir.repo != nil
        Task.detached {
            let result = Result {
                try AgentWorkspace.prepare(
                    name: agent.name, agent: hookKind, from: from,
                    worktree: useWorktree, paths: paths, cli: cli)
            }
            await MainActor.run {
                switch result {
                case let .success(prepared):
                    guard let ws = self.list.workspace(containing: pane) else { return }
                    self.panes.removeValue(forKey: pane)?.close()
                    self.containers[ws.id]?.removePane(pane)
                    // Known agents resume their conversation; others start again.
                    let script = AgentWorkspace.agentCommand(
                        agent: launch.agent, prompt: nil, cli: cli,
                        conversation: agent.resumeConversation)
                    self.makePane(
                        pane, in: ws.id, cwd: prepared.dir.path,
                        command: Self.inLoginShell(script), agent: agent.name)
                    self.list.markAgentStarting(pane)
                    self.record(agent.name, kind: "restarted", detail: prepared.dir.path)
                    self.render()
                case let .failure(error):
                    if let window = self.view.window { NSAlert(error: error).beginSheetModal(for: window) }
                }
            }
        }
    }
}
