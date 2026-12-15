import Foundation

enum BranchDelete {
    enum Outcome: Equatable { case deleted, changed, inUse, failed(String) }

    private static let headsPrefix = "refs/heads/"
    private static let configSectionPrefix = "branch."
    private static let commitIdLengths: Set<Int> = [40, 64]
    private static let commitIdCharacters = Set("0123456789abcdef")

    // Deletes only if the branch still points at `branch.tip` and no worktree has it checked out.
    static func delete(_ branch: LeftoverBranch, repo: URL) async -> Outcome {
        guard isCommitId(branch.tip) else { return .changed }
        guard let listed = await SyncEngine.listedWorktrees(in: repo) else { return .failed(ActionSummary.worktreesNotListed) }
        if ([listed.own] + listed.others).contains(where: { $0.branch == branch.name }) { return .inUse }
        guard let rebases = await RebaseState.read(in: repo) else { return .failed(ActionSummary.worktreeStateUnreadable) }
        if rebases.branches.contains(branch.name) { return .inUse }

        let ref = headsPrefix + branch.name
        let deleted = await Git.run(["update-ref", "--no-deref", "-d", ref, branch.tip], in: repo, timeout: 10)
        guard deleted.ok else {
            let current = await Git.run(["rev-parse", "--verify", "--quiet", ref], in: repo, timeout: 10)
            let stillThere = current.ok && current.trimmed == branch.tip
            let unreadable = !current.ok && !current.stderr.isEmpty
            return stillThere || unreadable ? .failed(ActionSummary.gitRefusedDelete) : .changed
        }
        // As `git branch -d` does; a section left behind does no harm.
        _ = await Git.run(["config", "--remove-section", configSectionPrefix + branch.name], in: repo, timeout: 10)
        return .deleted
    }

    private static func isCommitId(_ text: String) -> Bool {
        commitIdLengths.contains(text.count) && text.allSatisfy(commitIdCharacters.contains)
    }
}
