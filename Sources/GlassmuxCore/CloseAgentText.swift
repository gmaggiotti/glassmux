import Foundation

/// The wording of the "close agent" dialog. It has to answer the questions
/// people actually have: did the agent change anything, what gets removed,
/// and is my own checkout safe? Paths are passed in already abbreviated.
public struct CloseAgentText: Equatable, Sendable {
    public var title: String
    public var message: String
    /// Label of the "also delete branch" checkbox; nil when there's no branch.
    public var deleteBranchLabel: String?

    public init(
        agent: String, worktree: String, checkout: String?, branch: String?,
        dirty: String?, commits: Int?
    ) {
        let yourCheckout = checkout.map { " Your checkout \($0) isn't affected." } ?? ""
        let commitsPhrase: String? = {
            guard let commits, commits > 0, let branch else { return nil }
            return "\(commits) commit\(commits == 1 ? "" : "s") on \(branch)"
        }()

        if let dirty {
            title = "Agent “\(agent)” has uncommitted changes"
            let alsoCommits = commitsPhrase.map { ", plus \($0)" } ?? ""
            message =
                "\(dirty) in its worktree \(worktree)\(alsoCommits). Keep the worktree to come back to them, or discard them.\(yourCheckout)"
        } else if let commitsPhrase, let branch {
            title = "Close agent “\(agent)”?"
            message =
                "It made \(commitsPhrase). Its worktree \(worktree) is removed; the branch is kept so you can resume it or merge it (git merge \(branch)).\(yourCheckout)"
        } else {
            title = "Close agent “\(agent)”?"
            let changes = commits == 0 ? "\(agent) made no changes. " : ""
            message = "\(changes)Its worktree (its own copy of the repo) \(worktree) is removed.\(yourCheckout)"
        }

        deleteBranchLabel = branch.map { branch in
            switch commits {
            case 0?: "Also delete branch \(branch) (it has no commits of its own)"
            case let n?: "Also delete branch \(branch) and its \(n) commit\(n == 1 ? "" : "s")"
            case nil: "Also delete branch \(branch) (its commits will be lost)"
            }
        }
    }
}
