import Foundation

/// The New Agent dialog's state and rules, without any UI: the Linux app's
/// dialog shows it (the macOS sheet has its own model, with the same rules).
public struct NewAgentForm: Equatable, Sendable {
    public enum Kind: String, CaseIterable, Sendable {
        case claude = "Claude Code"
        case codex = "Codex"
        case gemini = "Gemini"
        case custom = "Custom"
    }

    public enum Placement: String, CaseIterable, Sendable {
        case newWorkspace = "New Workspace"
        case splitRight = "Split Right"
        case splitDown = "Split Down"
    }

    /// What the user asked for.
    public struct Request: Equatable, Sendable {
        public var name: String
        /// "claude", "codex", "gemini", or the custom command line.
        public var agent: String
        public var prompt: String?
        public var directory: URL
        public var useWorktree: Bool
        public var placement: Placement
    }

    public var name: String
    public var kind: Kind = .claude
    public var customCommand = ""
    public var prompt = ""
    public var useWorktree = true
    public var placement: Placement = .newWorkspace
    public private(set) var directory: URL
    public private(set) var repoRoot: URL?
    public private(set) var repoBranch: String?

    public let takenNames: Set<String>
    public let worktreesDir: URL
    /// Whether there's a pane to split (otherwise only "New Workspace").
    public let canSplit: Bool
    let home: String

    public init(
        directory: URL, takenNames: Set<String>, worktreesDir: URL, canSplit: Bool,
        home: String = NSHomeDirectory()
    ) {
        self.takenNames = takenNames
        self.worktreesDir = worktreesDir
        self.canSplit = canSplit
        self.home = home
        self.directory = Self.startDirectory(directory, worktrees: worktreesDir)
        var n = 1
        while takenNames.contains("agent-\(n)") { n += 1 }
        name = "agent-\(n)"
        refreshRepo()
    }

    /// From an agent's pane, offer the real repository rather than that
    /// agent's worktree.
    static func startDirectory(_ directory: URL, worktrees: URL) -> URL {
        let inWorktrees = directory.standardizedFileURL.path.hasPrefix(worktrees.standardizedFileURL.path + "/")
        if inWorktrees, let main = Git.mainRepoRoot(directory) { return main }
        return directory
    }

    public mutating func setDirectory(_ url: URL) {
        directory = url
        refreshRepo()
    }

    private mutating func refreshRepo() {
        repoRoot = Git.mainRepoRoot(directory)
        repoBranch = repoRoot.flatMap { Git.currentBranch($0) }
    }

    public var agentCommand: String {
        switch kind {
        case .claude: "claude"
        case .codex: "codex"
        case .gemini: "gemini"
        case .custom: customCommand.trimmingCharacters(in: .whitespaces)
        }
    }

    /// What's wrong with the name, to show under its field.
    public var nameProblem: String? {
        if name.isEmpty { return nil }
        if (try? AgentWorkspace.validateName(name)) == nil {
            return "Use letters, digits, '-' and '_' (max 40)."
        }
        if takenNames.contains(name) { return "\(name) is already used by a workspace or agent." }
        return nil
    }

    public var canCreate: Bool {
        !name.isEmpty && nameProblem == nil && !agentCommand.isEmpty
    }

    /// One line explaining where the agent will run.
    public var placementNote: String {
        guard let repo = repoRoot else {
            return "Not a git repository: the agent runs directly in this folder."
        }
        guard useWorktree else {
            return
                "Runs in \(repo.lastPathComponent) itself, on its current branch\(repoBranch.map { " (\($0))" } ?? "")."
        }
        let shown = name.isEmpty ? "<name>" : name
        let dest = worktreesDir.appendingPathComponent(repo.lastPathComponent).appendingPathComponent(shown)
        return
            "New worktree \(tilde(dest.path)) on branch glassmux/\(shown), from \(repoBranch ?? "HEAD"). Your checkout isn't touched."
    }

    /// The request, or nil while the form can't be submitted.
    public var request: Request? {
        guard canCreate else { return nil }
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        return Request(
            name: name, agent: agentCommand, prompt: trimmed.isEmpty ? nil : trimmed,
            directory: directory, useWorktree: useWorktree && repoRoot != nil,
            placement: canSplit ? placement : .newWorkspace)
    }

    public func tilde(_ path: String) -> String {
        if path == home { return "~" }
        return path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }
}

/// Running an agent's command line the way the user's terminal would.
public enum LoginShell {
    /// `script` in the user's login shell, interactively, so the agent sees
    /// the same PATH (nvm, ~/.local/bin …) as their own terminal.
    public static func command(_ script: String, shell: String) -> String {
        "\(AgentWorkspace.shellQuote(shell)) -l -i -c \(AgentWorkspace.shellQuote(script))"
    }
}

/// What a desktop notification about an agent says, and when to send one.
public struct AgentNotification: Equatable, Sendable {
    public var title: String
    public var body: String
    /// The agent (or workspace) to bring into view when it's clicked.
    public var target: String
    /// Needs the user now (an agent is blocked), rather than news.
    public var urgent: Bool

    /// The notification for a status change, or nil when it isn't worth
    /// one: only when an agent needs you, finished a turn, or exited.
    public init?(_ t: StatusTransition) {
        switch t.to {
        case .waiting:
            title = "\(t.name) needs you"
            urgent = true
        case .idle where t.from == .working:
            title = "\(t.name) finished"
            urgent = false
        case .exited:
            title = "\(t.name) exited"
            urgent = false
        default:
            return nil
        }
        body = t.detail
        target = t.name
    }
}
