import Foundation

/// Git worktree helpers: every agent workspace gets its own checkout and
/// branch so parallel agents never edit the same files.
public enum Git {
    /// Run `git -C <dir> <args>` and return its trimmed stdout.
    @discardableResult
    static func run(_ dir: URL, _ args: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["git", "-C", dir.path] + args
        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr
        process.standardInput = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            throw GlassmuxError("could not run git (\(error.localizedDescription)); is git installed?")
        }
        // Read stdout to EOF before waiting, or a large output would fill the
        // pipe and deadlock. Git's stderr is small enough to read afterwards.
        let out = stdout.fileHandleForReading.readDataToEndOfFile()
        let err = stderr.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let message = String(decoding: err, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            throw GlassmuxError("git \(args.joined(separator: " ")) failed: \(message)")
        }
        return String(decoding: out, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Top-level directory of the repository containing `dir`, if any.
    public static func repoRoot(_ dir: URL) -> URL? {
        guard let path = try? run(dir, ["rev-parse", "--show-toplevel"]) else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    public static func hasCommits(_ repo: URL) -> Bool {
        (try? run(repo, ["rev-parse", "--verify", "HEAD"])) != nil
    }

    public static func branchExists(_ repo: URL, _ branch: String) -> Bool {
        (try? run(repo, ["rev-parse", "--verify", "--quiet", "refs/heads/\(branch)"])) != nil
    }

    /// Create `dest` as a worktree on `branch`: a new branch from HEAD, or
    /// the existing branch if there is one (so a closed workspace can be
    /// resumed).
    public static func addWorktree(repo: URL, dest: URL, branch: String) throws {
        guard hasCommits(repo) else {
            throw GlassmuxError(
                "\(repo.path) has no commits yet; make a first commit or turn off \"use git worktree\""
            )
        }
        try FileManager.default.createDirectory(
            at: dest.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        // Forget worktrees whose directories were deleted by hand, or git
        // refuses to reuse their branch.
        _ = try? run(repo, ["worktree", "prune"])
        if branchExists(repo, branch) {
            try run(repo, ["worktree", "add", dest.path, branch])
        } else {
            try run(repo, ["worktree", "add", "-b", branch, dest.path, "HEAD"])
        }
    }

    /// Remove a worktree. Uncommitted changes make git refuse unless `force`.
    public static func removeWorktree(repo: URL, dest: URL, force: Bool) throws {
        var args = ["worktree", "remove"]
        if force { args.append("--force") }
        args.append(dest.path)
        try run(repo, args)
    }

    public static func deleteBranch(repo: URL, branch: String) throws {
        try run(repo, ["branch", "-D", branch])
    }

    /// The main checkout of the repository containing `dir`, even when `dir`
    /// is inside one of its linked worktrees (such as another agent's).
    /// Falls back to the toplevel for layouts without a `.git` directory.
    public static func mainRepoRoot(_ dir: URL) -> URL? {
        guard let common = commonDir(dir) else { return nil }
        if common.lastPathComponent == ".git" {
            return common.deletingLastPathComponent().standardizedFileURL
        }
        return repoRoot(dir)
    }

    /// Branch checked out in `dir`, or nil (detached HEAD, not a repo).
    public static func currentBranch(_ dir: URL) -> String? {
        guard let name = try? run(dir, ["symbolic-ref", "--short", "-q", "HEAD"]), !name.isEmpty else { return nil }
        return name
    }

    /// The repository's shared git directory (the same for all its worktrees).
    public static func commonDir(_ dir: URL) -> URL? {
        guard let rel = try? run(dir, ["rev-parse", "--git-common-dir"]) else { return nil }
        let url = rel.hasPrefix("/") ? URL(fileURLWithPath: rel) : dir.appendingPathComponent(rel)
        return url.standardizedFileURL.resolvingSymlinksInPath()
    }

    /// Add `pattern` to the repository's local exclude file (shared by all
    /// worktrees), so files glassmux writes don't show up as changes.
    public static func exclude(_ dir: URL, pattern: String) throws {
        let rel = try run(dir, ["rev-parse", "--git-common-dir"])
        let common =
            rel.hasPrefix("/")
            ? URL(fileURLWithPath: rel, isDirectory: true)
            : dir.appendingPathComponent(rel, isDirectory: true)
        let path = common.appendingPathComponent("info").appendingPathComponent("exclude")
        let existing = (try? String(contentsOf: path, encoding: .utf8)) ?? ""
        let lines = existing.split(separator: "\n", omittingEmptySubsequences: false)
        if lines.contains(where: { $0.trimmingCharacters(in: .whitespaces) == pattern }) {
            return
        }
        try FileManager.default.createDirectory(
            at: path.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        let separator = existing.isEmpty || existing.hasSuffix("\n") ? "" : "\n"
        try (existing + separator + pattern + "\n").write(to: path, atomically: true, encoding: .utf8)
    }

    /// Whether `path` (relative to `dir`) is tracked by the repository.
    public static func isTracked(_ dir: URL, _ path: String) -> Bool {
        (try? run(dir, ["ls-files", "--error-unmatch", "--", path])) != nil
    }

    /// One-line summary of uncommitted changes, e.g. "3 files changed", or
    /// nil when the tree is clean (or isn't a repository).
    public static func dirtySummary(_ dir: URL) -> String? {
        guard let out = try? run(dir, ["status", "--porcelain"]) else { return nil }
        let count = out.split(separator: "\n").filter { !$0.isEmpty }.count
        guard count > 0 else { return nil }
        return "\(count) file\(count == 1 ? "" : "s") changed"
    }

    /// Commits reachable from `branch` and from no other local branch:
    /// exactly what deleting the branch would lose. Nil if git fails.
    public static func commitsOnlyOn(_ branch: String, in repo: URL) -> Int? {
        let ref = "refs/heads/\(branch)"
        guard let out = try? run(repo, ["rev-list", "--count", ref, "--not", "--exclude=\(branch)", "--branches"])
        else {
            return nil
        }
        return Int(out.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}
