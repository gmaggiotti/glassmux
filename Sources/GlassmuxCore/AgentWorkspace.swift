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
    /// up status hooks and the browser skill for Claude Code.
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

        if agent == "claude" {
            let hook = "\(shellQuote(cli)) hook --agent \(name)"
            try Hooks.installClaudeHooks(in: prepared.dir, hookCommand: hook)
            try BrowserSkill.install(in: prepared.dir, cli: cli)
            if Git.repoRoot(prepared.dir) != nil {
                try Git.exclude(prepared.dir, pattern: Hooks.settingsPath)
                try Git.exclude(prepared.dir, pattern: BrowserSkill.directory + "/")
            }
        }
        return prepared
    }

    /// Whether a command line runs Claude Code ("claude", "claude --model x").
    public static func isClaude(_ agent: String) -> Bool {
        agent.split(separator: " ").first == "claude"
    }

    /// True when a custom Claude Code command line already picks its
    /// conversation (`--continue`, `--resume`, `--session-id`…). Adding
    /// our own `--session-id` would make Claude Code refuse to start.
    public static func choosesOwnConversation(_ agent: String) -> Bool {
        let flags: Set<Substring> = ["-c", "--continue", "-r", "--resume", "--session-id", "--from-pr"]
        return agent.split(separator: " ").contains { arg in
            flags.contains(arg) || flags.contains(arg.split(separator: "=").first ?? "")
        }
    }

    /// How to start or resume a Claude Code conversation.
    public enum Conversation: Equatable, Sendable {
        /// Start a new conversation with this id (`--session-id`), so it can
        /// be resumed exactly later.
        case new(id: String)
        /// Resume this conversation (`--resume`).
        case resume(id: String)
        /// Resume the latest conversation in this folder (`--continue`):
        /// for agents started before glassmux tracked session ids. Each
        /// agent has its own worktree, so "latest here" is its own.
        case continueLatest
    }

    /// Command line for an agent's terminal. When the agent exits, glassmux
    /// records it and leaves a shell open so you can look around.
    /// `conversation` only applies to Claude Code.
    public static func agentCommand(
        agent: String, prompt: String?, cli: String, conversation: Conversation? = nil
    ) -> String {
        let base = agent == "shell" ? "\"${SHELL:-sh}\"" : agent
        var agentCmd = base
        var sendPrompt = true
        if isClaude(agent), !choosesOwnConversation(agent), let conversation {
            switch conversation {
            case let .new(id): agentCmd += " --session-id \(shellQuote(id))"
            case let .resume(id):
                agentCmd += " --resume \(shellQuote(id))"
                sendPrompt = false
            case .continueLatest:
                agentCmd += " --continue"
                sendPrompt = false
            }
        }
        if let prompt, agent != "shell", sendPrompt {
            agentCmd += " " + shellQuote(prompt)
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
