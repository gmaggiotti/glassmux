import Foundation
import Testing

@testable import GlassmuxCore

struct CommitsOnlyOnTests {
    @Test func countsOnlyCommitsNoOtherBranchHas() throws {
        let tmp = try TempDir()
        let repo = try makeRepo(in: tmp)
        try git(repo, "branch", "glassmux/a")
        #expect(Git.commitsOnlyOn("glassmux/a", in: repo) == 0)

        try git(repo, "checkout", "-q", "glassmux/a")
        try git(repo, "commit", "-q", "--allow-empty", "-m", "one")
        try git(repo, "commit", "-q", "--allow-empty", "-m", "two")
        #expect(Git.commitsOnlyOn("glassmux/a", in: repo) == 2)

        // Once merged elsewhere, deleting the branch loses nothing.
        try git(repo, "branch", "keep")
        #expect(Git.commitsOnlyOn("glassmux/a", in: repo) == 0)
    }

    @Test func missingBranchIsNil() throws {
        let tmp = try TempDir()
        let repo = try makeRepo(in: tmp)
        #expect(Git.commitsOnlyOn("nope", in: repo) == nil)
    }
}

struct CloseAgentTextTests {
    @Test func noChangesSaysSoAndReassuresAboutTheCheckout() {
        let t = CloseAgentText(
            agent: "agent-1", worktree: "~/wt/agent-1", checkout: "~/src/brodex",
            branch: "glassmux/agent-1", dirty: nil, commits: 0)
        #expect(t.title == "Close agent “agent-1”?")
        #expect(
            t.message
                == "agent-1 made no changes. Its worktree (its own copy of the repo) ~/wt/agent-1 is removed. Your checkout ~/src/brodex isn't affected."
        )
        #expect(t.deleteBranchLabel == "Also delete branch glassmux/agent-1 (it has no commits of its own)")
    }

    @Test func commitsAreCountedAndKept() {
        let t = CloseAgentText(
            agent: "fix", worktree: "~/wt/fix", checkout: "~/src/app",
            branch: "glassmux/fix", dirty: nil, commits: 3)
        #expect(t.message.hasPrefix("It made 3 commits on glassmux/fix."))
        #expect(t.message.contains("git merge glassmux/fix"))
        #expect(t.deleteBranchLabel == "Also delete branch glassmux/fix and its 3 commits")
    }

    @Test func uncommittedChangesMentionCommitsToo() {
        let t = CloseAgentText(
            agent: "fix", worktree: "~/wt/fix", checkout: nil,
            branch: "glassmux/fix", dirty: "2 files changed", commits: 1)
        #expect(t.title == "Agent “fix” has uncommitted changes")
        #expect(
            t.message
                == "2 files changed in its worktree ~/wt/fix, plus 1 commit on glassmux/fix. Keep the worktree to come back to them, or discard them."
        )
        #expect(t.deleteBranchLabel == "Also delete branch glassmux/fix and its 1 commit")
    }

    @Test func unknownCommitCountStaysCautious() {
        let t = CloseAgentText(
            agent: "a", worktree: "~/wt/a", checkout: nil,
            branch: "glassmux/a", dirty: nil, commits: nil)
        #expect(t.message == "Its worktree (its own copy of the repo) ~/wt/a is removed.")
        #expect(t.deleteBranchLabel == "Also delete branch glassmux/a (its commits will be lost)")
    }
}
