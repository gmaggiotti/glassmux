import Foundation

/// Agent workspaces: setting up (and tearing down) the directory an agent
/// works in — normally a fresh git worktree on its own branch — and the
/// command line its terminal runs.
public enum AgentWorkspace {
    /// The directory an agent runs in.
    public struct Prepared: Codable, Equatable, Sendable {
        public var dir: URL
        /// Repository the worktree belongs to (nil when not using a worktree).
        public var repo: URL?
        public var branch: String?

        public init(dir: URL, repo: URL? = nil, branch: String? = nil) {
            self.dir = dir
            self.repo = repo
            self.branch = branch
        }
    }

    public struct CleanupOptions: Sendable {
        /// Discard uncommitted changes in the worktree.
        public var force = false
        public var keepWorktree = false
        /// Delete the branch too. Off by default: an agent's commits are
        /// never lost by accident.
        public var deleteBranch = false

        public init(force: Bool = false, keepWorktree: Bool = false, deleteBranch: Bool = false) {
            self.force = force
            self.keepWorktree = keepWorktree
            self.deleteBranch = deleteBranch
        }
    }

    public static func validateName(_ name: String) throws {
        let allowed = name.unicodeScalars.allSatisfy { scalar in
            scalar.isASCII
                && (CharacterSet.alphanumerics.contains(scalar) || scalar == "-" || scalar == "_")
        }
        guard !name.isEmpty, name.utf8.count <= 40, allowed, !name.hasPrefix("-") else {
            throw GlassmuxError("names use letters, digits, '-' and '_' (max 40), e.g. fix-login")
        }
    }

    /// The branch an agent workspace's worktree is on.
    public static func branchName(for name: String) -> String {
        "glassmux/\(name)"
    }

    /// Create the worktree (when asked and `from` is inside a repo) and wire
    /// up status hooks for the agents that have them (`AgentKind`), and the
    /// browser skill for Claude Code and Codex.
    ///
    /// - Parameter cli: path of the `glassmux` CLI the hooks should call.
    public static func prepare(
        name: String,
        agent: String,
        from: URL,
        worktree: Bool,
        paths: Paths,
        cli: String
    ) throws -> Prepared {
        try validateName(name)
        var prepared = Prepared(dir: from)
        // From inside another agent's worktree, still branch off the main
        // checkout: worktrees are named after the real repository.
        if worktree, let repo = Git.mainRepoRoot(from) {
            let dest = paths.worktrees
                .appendingPathComponent(repo.lastPathComponent, isDirectory: true)
                .appendingPathComponent(name, isDirectory: true)
            let branch = branchName(for: name)
            if FileManager.default.fileExists(atPath: dest.path) {
                // A worktree kept from an earlier session: resume it as is.
                guard Git.currentBranch(dest) == branch, Git.commonDir(dest) == Git.commonDir(repo) else {
                    throw GlassmuxError(
                        "\(dest.path) already exists and isn't this repo's \(branch) worktree; remove it or pick another name"
                    )
                }
            } else {
                try Git.addWorktree(repo: repo, dest: dest, branch: branch)
            }
            prepared = Prepared(dir: dest, repo: repo, branch: branch)
        }

        let hook = hookCommand(cli: cli, name: name)
        let inRepo = Git.repoRoot(prepared.dir) != nil
        switch AgentKind(command: agent) {
        case .claude:
            try Hooks.installClaudeHooks(in: prepared.dir, hookCommand: hook)
            try BrowserSkill.install(in: prepared.dir, cli: cli)
            if inRepo {
                try Git.exclude(prepared.dir, pattern: Hooks.settingsPath)
                try Git.exclude(prepared.dir, pattern: BrowserSkill.directory + "/")
            }
        case .gemini:
            // A settings file the repository tracks is the team's: editing it
            // would start the agent with a dirty worktree. Go without status.
            if !(inRepo && Git.isTracked(prepared.dir, Hooks.geminiSettingsPath)) {
                try Hooks.installGeminiHooks(in: prepared.dir, hookCommand: hook + " --reply-json")
                if inRepo { try Git.exclude(prepared.dir, pattern: Hooks.geminiSettingsPath) }
            }
        case .codex:
            // Its hooks ride on the command line (`agentCommand`); only the
            // skill is a file.
            try BrowserSkill.install(in: prepared.dir, cli: cli, at: BrowserSkill.codexDirectory)
            if inRepo { try Git.exclude(prepared.dir, pattern: BrowserSkill.codexDirectory + "/") }
        case nil:
            break
        }
        return prepared
    }

    /// Whether a command line runs Claude Code ("claude", "claude --model x").
    public static func isClaude(_ agent: String) -> Bool {
        AgentKind(command: agent) == .claude
    }

    /// True when a custom command line already picks its conversation
    /// (`claude --continue`, `codex resume …`, `gemini -r …`).
    public static func choosesOwnConversation(_ agent: String) -> Bool {
        AgentKind(command: agent)?.choosesOwnConversation(agent) ?? false
    }

    /// What an agent runs for each hook event.
    static func hookCommand(cli: String, name: String?) -> String {
        "\(shellQuote(cli)) hook" + (name.map { " --agent \($0)" } ?? "")
    }

    /// How to start or resume an agent's conversation (`AgentKind`).
    public enum Conversation: Equatable, Sendable {
        /// Start a new conversation with this id (Claude Code's
        /// `--session-id`), so it can be resumed exactly later.
        case new(id: String)
        /// Resume this conversation.
        case resume(id: String)
        /// Resume the latest conversation in this folder: before a hook has
        /// told glassmux the conversation's id (and for Claude Code agents
        /// from before ids were tracked). Each agent has its own worktree,
        /// so "latest here" is its own.
        case continueLatest
    }

    /// Command line for an agent's terminal. When the agent exits, glassmux
    /// records it and leaves a shell open so you can look around.
    /// `conversation` only applies to the agents glassmux knows
    /// (`AgentKind`), and only when the command line doesn't pick its own.
    public static func agentCommand(
        agent: String, prompt: String?, cli: String, conversation: Conversation? = nil
    ) -> String {
        let agentCmd: String
        if agent == "shell" {
            agentCmd = "\"${SHELL:-sh}\""
        } else if let kind = AgentKind(command: agent) {
            agentCmd = kind.commandLine(
                agent, prompt: prompt,
                conversation: kind.choosesOwnConversation(agent) ? nil : conversation,
                // No `--agent`: the hook finds its agent from the pane's
                // $GLASSMUX_AGENT. Codex only runs hooks the user approved
                // in /hooks, keyed by their content, so one command for
                // every agent is approved once, not once per agent.
                hookCommand: hookCommand(cli: cli, name: nil))
        } else {
            agentCmd = agent + (prompt.map { " " + shellQuote($0) } ?? "")
        }
        return "\(agentCmd); \(shellQuote(cli)) report exited 'agent exited' >/dev/null 2>&1; \(fallbackShell)"
    }

    /// The shell left open after the agent exits. libghostty only injects
    /// its shell integration into shells it starts itself, and this one is
    /// started by our command, so it follows libghostty-spm's injection
    /// contract by hand (see the headers of `shell-integration/bash/ghostty.bash`
    /// and `shell-integration/zsh/.zshenv`). Without the integration the
    /// prompt garbles when the window resizes.
    ///
    /// POSIX sh, because it runs inside whatever login shell the user has.
    /// ENV, HISTFILE and ZDOTDIR are read with `printenv`: what matters is
    /// what the new shell inherits, not the running shell's own variables
    /// (an interactive bash always has a non-exported HISTFILE).
    /// Helper variables carry a `_glassmux_` prefix.
    static let fallbackShell = [
        #"_glassmux_si="${GHOSTTY_RESOURCES_DIR:-}/shell-integration";"#,
        #"case "${SHELL:-}" in"#,
        // macOS's /bin/bash 3.2 ignores ENV under --posix, so it would skip the
        // user's startup files and load nothing: it keeps the plain shell.
        #"*/bash|bash) if [ -n "${GHOSTTY_RESOURCES_DIR:-}" ] && [ -r "$_glassmux_si/bash/ghostty.bash" ]"#,
        #"&& "$SHELL" -c '[ "${BASH_VERSINFO:-0}" -ge 4 ]' 2>/dev/null; then"#,
        #"if _glassmux_v=$(printenv ENV) && [ -n "$_glassmux_v" ]; then export GHOSTTY_BASH_ENV="$_glassmux_v"; fi;"#,
        // POSIX mode would otherwise switch history to ~/.sh_history.
        #"if ! printenv HISTFILE >/dev/null; then export HISTFILE="$HOME/.bash_history" GHOSTTY_BASH_UNEXPORT_HISTFILE=1; fi;"#,
        #"export GHOSTTY_BASH_INJECT=1 ENV="$_glassmux_si/bash/ghostty.bash"; exec "$SHELL" --posix -l;"#,
        #"fi;;"#,
        #"*/zsh|zsh) if [ -n "${GHOSTTY_RESOURCES_DIR:-}" ] && [ -r "$_glassmux_si/zsh/.zshenv" ]; then"#,
        #"if _glassmux_v=$(printenv ZDOTDIR) && [ "$_glassmux_v" != "$_glassmux_si/zsh" ]; then export GHOSTTY_ZSH_ZDOTDIR="$_glassmux_v"; else unset GHOSTTY_ZSH_ZDOTDIR; fi;"#,
        #"export ZDOTDIR="$_glassmux_si/zsh"; exec "$SHELL" -l;"#,
        #"fi;;"#,
        #"esac;"#,
        #"exec "${SHELL:-sh}" -l"#,
    ].joined(separator: " ")

    /// Remove a workspace's worktree. The branch is kept unless asked.
    /// Returns notes for the user describing what was done.
    public static func cleanup(_ prepared: Prepared, options: CleanupOptions) throws -> [String] {
        var notes: [String] = []
        guard let repo = prepared.repo else { return notes }
        if options.keepWorktree {
            notes.append("kept worktree \(prepared.dir.path)")
            return notes
        }
        if FileManager.default.fileExists(atPath: prepared.dir.path) {
            if !options.force, let dirty = Git.dirtySummary(prepared.dir) {
                throw GlassmuxError(
                    "worktree has uncommitted work (\(dirty)); commit it, or force the close to discard it"
                )
            }
            try Git.removeWorktree(repo: repo, dest: prepared.dir, force: options.force)
            notes.append("removed worktree \(prepared.dir.path)")
        }
        if let branch = prepared.branch {
            if options.deleteBranch {
                try Git.deleteBranch(repo: repo, branch: branch)
                notes.append("deleted branch \(branch)")
            } else {
                notes.append("kept branch \(branch)")
            }
        }
        return notes
    }

    /// Quote a value for a POSIX shell command line.
    public static func shellQuote(_ text: String) -> String {
        let safe = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_./=:@,+")
        if !text.isEmpty, text.allSatisfy({ safe.contains($0) }) {
            return text
        }
        return "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
