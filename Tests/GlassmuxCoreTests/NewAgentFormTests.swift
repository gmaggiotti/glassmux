import Foundation
import Testing

@testable import GlassmuxCore

struct NewAgentFormTests {
    private func form(
        _ dir: URL, taken: Set<String> = [], worktrees: URL = URL(fileURLWithPath: "/w"), canSplit: Bool = true
    ) -> NewAgentForm {
        NewAgentForm(directory: dir, takenNames: taken, worktreesDir: worktrees, canSplit: canSplit, home: "/home/u")
    }

    @Test func picksTheFirstFreeName() {
        let f = form(URL(fileURLWithPath: "/tmp"), taken: ["agent-1", "agent-2"])
        #expect(f.name == "agent-3")
    }

    @Test func checksTheName() {
        var f = form(URL(fileURLWithPath: "/tmp"), taken: ["auth"])
        f.name = "has space"
        #expect(f.nameProblem != nil)
        #expect(!f.canCreate)
        #expect(f.request == nil)
        f.name = "auth"
        #expect(f.nameProblem == "auth is already used by a workspace or agent.")
        f.name = "fix-login"
        #expect(f.nameProblem == nil)
        #expect(f.canCreate)
        f.name = ""
        #expect(f.nameProblem == nil)  // nothing to complain about yet
        #expect(!f.canCreate)
    }

    @Test func agentCommandFollowsTheKind() {
        var f = form(URL(fileURLWithPath: "/tmp"))
        #expect(f.agentCommand == "claude")
        f.kind = .gemini
        #expect(f.agentCommand == "gemini")
        f.kind = .custom
        #expect(!f.canCreate)  // no command yet
        f.customCommand = "  aider --model sonnet "
        #expect(f.agentCommand == "aider --model sonnet")
        #expect(f.canCreate)
    }

    @Test func outsideARepoThereIsNoWorktree() throws {
        let tmp = try TempDir()
        var f = form(tmp.url)
        #expect(f.repoRoot == nil)
        #expect(f.placementNote.hasPrefix("Not a git repository"))
        f.useWorktree = true
        #expect(f.request?.useWorktree == false)
    }

    @Test func inARepoItDescribesTheWorktree() throws {
        let tmp = try TempDir()
        let repo = try makeRepo(in: tmp)
        var f = NewAgentForm(
            directory: repo, takenNames: [], worktreesDir: tmp.url.appendingPathComponent("wt"), canSplit: true,
            home: tmp.url.path)
        f.name = "fix"
        #expect(f.repoRoot?.standardizedFileURL.path == repo.standardizedFileURL.path)
        #expect(f.placementNote.contains("~/wt/repo/fix on branch glassmux/fix"))
        #expect(f.request?.useWorktree == true)
        f.useWorktree = false
        #expect(f.placementNote.hasPrefix("Runs in repo itself"))
    }

    @Test func startsFromTheMainCheckoutWhenInAnAgentsWorktree() throws {
        let tmp = try TempDir()
        let repo = try makeRepo(in: tmp)
        let worktrees = tmp.url.appendingPathComponent("wt")
        let dest = worktrees.appendingPathComponent("repo/other")
        try Git.addWorktree(repo: repo, dest: dest, branch: "glassmux/other")
        let f = NewAgentForm(directory: dest, takenNames: [], worktreesDir: worktrees, canSplit: true)
        #expect(f.directory.standardizedFileURL.path == repo.standardizedFileURL.path)
    }

    @Test func requestTrimsThePromptAndHonorsSplitting() {
        var f = form(URL(fileURLWithPath: "/tmp"), canSplit: false)
        f.prompt = "  \n"
        f.placement = .splitRight
        #expect(f.request?.prompt == nil)
        #expect(f.request?.placement == .newWorkspace)
        var g = form(URL(fileURLWithPath: "/tmp"))
        g.prompt = " fix it \n"
        g.placement = .splitDown
        #expect(g.request?.prompt == "fix it")
        #expect(g.request?.placement == .splitDown)
    }

    @Test func tilde() {
        let f = form(URL(fileURLWithPath: "/tmp"))
        #expect(f.tilde("/home/u") == "~")
        #expect(f.tilde("/home/u/src") == "~/src")
        #expect(f.tilde("/home/user2") == "/home/user2")
    }

    @Test func loginShell() {
        #expect(LoginShell.command("claude 'hi'", shell: "/bin/zsh") == #"/bin/zsh -l -i -c 'claude '\''hi'\'''"#)
    }

    @Test func notifiesWhenAnAgentNeedsYouFinishesOrExits() {
        func t(_ from: AgentStatus?, _ to: AgentStatus) -> StatusTransition {
            StatusTransition(workspace: 1, pane: 2, name: "fix", from: from, to: to, detail: "d")
        }
        #expect(AgentNotification(t(.working, .waiting))?.title == "fix needs you")
        #expect(AgentNotification(t(.working, .waiting))?.urgent == true)
        #expect(AgentNotification(t(.working, .idle))?.title == "fix finished")
        #expect(AgentNotification(t(.working, .exited))?.title == "fix exited")
        #expect(AgentNotification(t(.working, .exited))?.target == "fix")
        // A fresh session's first idle, and plain work, aren't news.
        #expect(AgentNotification(t(.starting, .idle)) == nil)
        #expect(AgentNotification(t(.idle, .working)) == nil)
    }
}
