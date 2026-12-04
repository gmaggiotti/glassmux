import Foundation
import Testing

@testable import GlassmuxCore

struct AgentWorkspaceTests {
    @Test func validatesNames() throws {
        try AgentWorkspace.validateName("fix-login_2")
        for bad in ["", "has space", "-flag", "a/b", "ünïcode", String(repeating: "a", count: 41)] {
            #expect(throws: GlassmuxError.self, "\(bad)") { try AgentWorkspace.validateName(bad) }
        }
    }

    @Test func agentCommandQuotesPromptAndReportsExit() {
        let c = AgentWorkspace.agentCommand(agent: "claude", prompt: "fix the 'login' bug", cli: "/x/glassmux")
        #expect(c.hasPrefix(#"claude 'fix the '\''login'\'' bug'"#))
        #expect(c.contains("/x/glassmux report exited"))
        #expect(!AgentWorkspace.agentCommand(agent: "shell", prompt: "ignored", cli: "g").contains("ignored"))
    }

    @Test func quotesOnlyWhenNeeded() {
        #expect(AgentWorkspace.shellQuote("/usr/bin/glassmux") == "/usr/bin/glassmux")
        #expect(AgentWorkspace.shellQuote("a b") == "'a b'")
        #expect(AgentWorkspace.shellQuote("") == "''")
    }

    @Test func prepareWithoutRepoUsesDir() throws {
        let tmp = try TempDir()
        let dir = try tmp.sub("plain")
        let p = try AgentWorkspace.prepare(
            name: "t", agent: "codex", from: dir, worktree: true, paths: tmp.paths, cli: "glassmux"
        )
        #expect(p.dir == dir)
        #expect(p.branch == nil)
        #expect(p.repo == nil)
    }

    @Test func prepareCreatesWorktreeWithHooksAndExclude() throws {
        let tmp = try TempDir()
        let repo = try makeRepo(in: tmp)
        let p = try AgentWorkspace.prepare(
            name: "auth", agent: "claude", from: repo, worktree: true, paths: tmp.paths,
            cli: "/Apps/Glassmux.app/Contents/MacOS/glassmux-cli"
        )
        #expect(p.dir.path == tmp.paths.worktrees.appendingPathComponent("repo/auth").path)
        #expect(p.branch == "glassmux/auth")
        #expect(Git.branchExists(repo, "glassmux/auth"))
        #expect(FileManager.default.fileExists(atPath: p.dir.appendingPathComponent(Hooks.settingsPath).path))

        let skill = try String(contentsOf: p.dir.appendingPathComponent(BrowserSkill.path), encoding: .utf8)
        #expect(skill.hasPrefix("---\nname: glassmux-browser\n"))
        #expect(skill.contains("/Apps/Glassmux.app/Contents/MacOS/glassmux-cli browser"))

        let exclude = try String(contentsOf: repo.appendingPathComponent(".git/info/exclude"), encoding: .utf8)
        #expect(exclude.contains(Hooks.settingsPath + "\n"))
        #expect(exclude.contains(BrowserSkill.directory + "/\n"))
        // The hook file and skill are excluded, so the fresh worktree is clean.
        #expect(Git.dirtySummary(p.dir) == nil)
    }

    @Test func prepareResumesAKeptWorktree() throws {
        let tmp = try TempDir()
        let repo = try makeRepo(in: tmp)
        let first = try AgentWorkspace.prepare(
            name: "a", agent: "codex", from: repo, worktree: true,
            paths: tmp.paths, cli: "g")
        try "wip\n".write(to: first.dir.appendingPathComponent("wip.txt"), atomically: true, encoding: .utf8)
        let again = try AgentWorkspace.prepare(
            name: "a", agent: "codex", from: repo, worktree: true,
            paths: tmp.paths, cli: "g")
        #expect(again == first)
        #expect(
            FileManager.default.fileExists(atPath: again.dir.appendingPathComponent("wip.txt").path),
            "uncommitted work is still there")
    }

    @Test func prepareFromInsideAnotherAgentsWorktreeUsesTheMainRepo() throws {
        let tmp = try TempDir()
        let repo = try makeRepo(in: tmp)
        let first = try AgentWorkspace.prepare(
            name: "agent-1", agent: "claude", from: repo, worktree: true,
            paths: tmp.paths, cli: "g")
        // Started from agent-1's pane: still the main repo's worktree folder,
        // branched from the main checkout's HEAD, not from glassmux/agent-1.
        try "x\n".write(to: first.dir.appendingPathComponent("only-in-agent-1"), atomically: true, encoding: .utf8)
        try git(first.dir, "add", "only-in-agent-1")
        try git(first.dir, "commit", "-q", "-m", "agent-1 work")
        let second = try AgentWorkspace.prepare(
            name: "agent-2", agent: "claude", from: first.dir, worktree: true,
            paths: tmp.paths, cli: "g")
        #expect(second.dir.path == tmp.paths.worktrees.appendingPathComponent("repo/agent-2").path)
        #expect(second.repo?.path == repo.path)
        #expect(!FileManager.default.fileExists(atPath: second.dir.appendingPathComponent("only-in-agent-1").path))
        // And again (e.g. a retry): resumes instead of failing.
        let again = try AgentWorkspace.prepare(
            name: "agent-2", agent: "claude", from: first.dir, worktree: true,
            paths: tmp.paths, cli: "g")
        #expect(again == second)
    }

    @Test func prepareRefusesAForeignDirectoryInTheWay() throws {
        let tmp = try TempDir()
        let repo = try makeRepo(in: tmp)
        let dest = tmp.paths.worktrees.appendingPathComponent("repo/b")
        try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)
        #expect(throws: GlassmuxError.self) {
            try AgentWorkspace.prepare(
                name: "b", agent: "codex", from: repo, worktree: true,
                paths: tmp.paths, cli: "g")
        }
    }

    @Test func prepareRefusesRepoWithoutCommits() throws {
        let tmp = try TempDir()
        let repo = try tmp.sub("empty")
        try git(repo, "init", "-q")
        #expect(throws: GlassmuxError.self) {
            try AgentWorkspace.prepare(
                name: "a", agent: "codex", from: repo, worktree: true,
                paths: tmp.paths, cli: "g")
        }
    }

    @Test func cleanupRefusesDirtyWorktreeAndKeepsBranch() throws {
        let tmp = try TempDir()
        let repo = try makeRepo(in: tmp)
        let p = try AgentWorkspace.prepare(
            name: "w", agent: "codex", from: repo, worktree: true,
            paths: tmp.paths, cli: "g")
        try "change\n".write(to: p.dir.appendingPathComponent("README"), atomically: true, encoding: .utf8)

        #expect(throws: GlassmuxError.self) { try AgentWorkspace.cleanup(p, options: .init()) }
        #expect(FileManager.default.fileExists(atPath: p.dir.path), "dirty worktree left alone")

        let notes = try AgentWorkspace.cleanup(p, options: .init(force: true))
        #expect(notes == ["removed worktree \(p.dir.path)", "kept branch glassmux/w"])
        #expect(!FileManager.default.fileExists(atPath: p.dir.path))
        #expect(Git.branchExists(repo, "glassmux/w"))
    }

    @Test func resumesExistingBranchAfterCleanup() throws {
        let tmp = try TempDir()
        let repo = try makeRepo(in: tmp)
        var p = try AgentWorkspace.prepare(
            name: "r", agent: "codex", from: repo, worktree: true,
            paths: tmp.paths, cli: "g")
        try "agent work\n".write(to: p.dir.appendingPathComponent("work.txt"), atomically: true, encoding: .utf8)
        try git(p.dir, "add", "work.txt")
        try git(p.dir, "commit", "-q", "-m", "agent commit")
        _ = try AgentWorkspace.cleanup(p, options: .init())

        p = try AgentWorkspace.prepare(
            name: "r", agent: "codex", from: repo, worktree: true,
            paths: tmp.paths, cli: "g")
        #expect(FileManager.default.fileExists(atPath: p.dir.appendingPathComponent("work.txt").path))
    }

    @Test func resumesAfterWorktreeDeletedByHand() throws {
        let tmp = try TempDir()
        let repo = try makeRepo(in: tmp)
        let p = try AgentWorkspace.prepare(
            name: "h", agent: "codex", from: repo, worktree: true,
            paths: tmp.paths, cli: "g")
        try FileManager.default.removeItem(at: p.dir)
        // `git worktree prune` runs first, so the branch can be checked out again.
        _ = try AgentWorkspace.prepare(
            name: "h", agent: "codex", from: repo, worktree: true,
            paths: tmp.paths, cli: "g")
    }

    @Test func cleanupDeletesBranchOnlyWhenAsked() throws {
        let tmp = try TempDir()
        let repo = try makeRepo(in: tmp)
        let p = try AgentWorkspace.prepare(
            name: "d", agent: "codex", from: repo, worktree: true,
            paths: tmp.paths, cli: "g")
        let notes = try AgentWorkspace.cleanup(p, options: .init(deleteBranch: true))
        #expect(notes.last == "deleted branch glassmux/d")
        #expect(!Git.branchExists(repo, "glassmux/d"))
    }

    @Test func cleanupCanKeepWorktree() throws {
        let tmp = try TempDir()
        let repo = try makeRepo(in: tmp)
        let p = try AgentWorkspace.prepare(
            name: "k", agent: "codex", from: repo, worktree: true,
            paths: tmp.paths, cli: "g")
        let notes = try AgentWorkspace.cleanup(p, options: .init(keepWorktree: true, deleteBranch: true))
        #expect(notes == ["kept worktree \(p.dir.path)"])
        #expect(Git.branchExists(repo, "glassmux/k"))
    }
}

struct GitTests {
    @Test func excludeIsIdempotentAndAddsMissingNewline() throws {
        let tmp = try TempDir()
        let repo = try makeRepo(in: tmp)
        let file = repo.appendingPathComponent(".git/info/exclude")
        try "*.log".write(to: file, atomically: true, encoding: .utf8)
        try Git.exclude(repo, pattern: "a.json")
        try Git.exclude(repo, pattern: "a.json")
        #expect(try String(contentsOf: file, encoding: .utf8) == "*.log\na.json\n")
    }

    @Test func dirtySummaryCountsFiles() throws {
        let tmp = try TempDir()
        let repo = try makeRepo(in: tmp)
        #expect(Git.dirtySummary(repo) == nil)
        try "x".write(to: repo.appendingPathComponent("a"), atomically: true, encoding: .utf8)
        #expect(Git.dirtySummary(repo) == "1 file changed")
        try "y".write(to: repo.appendingPathComponent("b"), atomically: true, encoding: .utf8)
        #expect(Git.dirtySummary(repo) == "2 files changed")
    }
}

struct PathsAndStatusTests {
    @Test func pathsHonorOverrides() {
        let p = Paths(environment: ["GLASSMUX_HOME": "/tmp/gh", "GLASSMUX_SOCKET": "/tmp/s.sock"])
        #expect(p.stateDirectory.path == "/tmp/gh")
        #expect(p.socket.path == "/tmp/s.sock")
        #expect(p.worktrees.path == "/tmp/gh/worktrees")
        #expect(Paths(environment: ["GLASSMUX_HOME": "/tmp/gh"]).socket.path == "/tmp/gh/glassmux.sock")
    }

    @Test func statusParsesDoneAlias() {
        #expect(AgentStatus(parsing: "done") == .idle)
        #expect(AgentStatus(parsing: "waiting") == .waiting)
        #expect(AgentStatus(parsing: "bogus") == nil)
    }
}
