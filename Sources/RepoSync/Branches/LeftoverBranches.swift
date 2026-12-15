import Foundation

enum LeftoverBranches {
    static func read(
        repoName: String, repo: URL, defaultBranch: String, worktrees: [Worktree], stashedBranches: Set<String>
    ) async -> [LeftoverBranch] {
        guard case .listed(let branches) = await LocalBranches.list(in: repo) else { return [] }
        return await leftovers(
            from: branches, repoName: repoName, repo: repo, defaultBranch: defaultBranch, worktrees: worktrees, stashedBranches: stashedBranches
        )
    }

    static func leftovers(
        from branches: [LocalBranch], repoName: String, repo: URL, defaultBranch: String, worktrees: [Worktree], stashedBranches: Set<String>
    ) async -> [LeftoverBranch] {
        let candidates = branches.filter { isLeftover($0, defaultBranch: defaultBranch) }
        guard !candidates.isEmpty else { return [] }

        let ownPath = repo.resolvingSymlinksInPath().path
        let checkedOut = Set(worktrees.filter { URL(fileURLWithPath: $0.path).resolvingSymlinksInPath().path == ownPath }.map(\.branch))
        let linked = Set(worktrees.filter { URL(fileURLWithPath: $0.path).resolvingSymlinksInPath().path != ownPath }.map(\.branch))
        let defaultTip = await Git.run(["rev-parse", "--verify", "--quiet", "\(BranchAskName.originPrefix)\(defaultBranch)^{commit}"], in: repo, timeout: 10)

        var found: [LeftoverBranch] = []
        for candidate in candidates {
            let verdict: BranchVerdict
            if checkedOut.contains(candidate.name) {
                verdict = .checkedOut
            } else if linked.contains(candidate.name) {
                verdict = .inWorktree
            } else if stashedBranches.contains(candidate.name) {
                verdict = .hasStash
            } else if defaultTip.ok, await isAncestor(candidate.tip, of: "\(BranchAskName.originPrefix)\(defaultBranch)", in: repo) {
                verdict = .mergedIntoDefault(defaultBranch)
            } else {
                verdict = .notChecked
            }
            found.append(LeftoverBranch(
                repoName: repoName, repoPath: repo.path, name: candidate.name,
                askName: BranchAskName.name(for: candidate, defaultBranch: defaultBranch), tip: candidate.tip, verdict: verdict
            ))
        }
        return found
    }

    static func isLeftover(_ branch: LocalBranch, defaultBranch: String) -> Bool {
        branch.state == .gone && branch.upstream.hasPrefix(BranchAskName.originPrefix) && branch.name != defaultBranch
    }

    private static func isAncestor(_ tip: String, of ref: String, in repo: URL) async -> Bool {
        await Git.run(["merge-base", "--is-ancestor", tip, ref], in: repo, timeout: 10).ok
    }
}
