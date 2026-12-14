import Foundation

enum LeftoverBranches {
    private static let remotePrefix = "refs/remotes/origin/"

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
        let candidates = branches.compactMap { candidate(from: $0, defaultBranch: defaultBranch) }
        guard !candidates.isEmpty else { return [] }

        let ownPath = repo.resolvingSymlinksInPath().path
        let checkedOut = Set(worktrees.filter { URL(fileURLWithPath: $0.path).resolvingSymlinksInPath().path == ownPath }.map(\.branch))
        let linked = Set(worktrees.filter { URL(fileURLWithPath: $0.path).resolvingSymlinksInPath().path != ownPath }.map(\.branch))
        let defaultTip = await Git.run(["rev-parse", "--verify", "--quiet", "\(remotePrefix)\(defaultBranch)^{commit}"], in: repo, timeout: 10)

        var found: [LeftoverBranch] = []
        for candidate in candidates {
            let verdict: BranchVerdict
            if checkedOut.contains(candidate.name) {
                verdict = .checkedOut
            } else if linked.contains(candidate.name) {
                verdict = .inWorktree
            } else if stashedBranches.contains(candidate.name) {
                verdict = .hasStash
            } else if defaultTip.ok, await isAncestor(candidate.tip, of: "\(remotePrefix)\(defaultBranch)", in: repo) {
                verdict = .mergedIntoDefault(defaultBranch)
            } else {
                verdict = .notChecked
            }
            found.append(LeftoverBranch(
                repoName: repoName, repoPath: repo.path, name: candidate.name, upstream: candidate.upstream, tip: candidate.tip, verdict: verdict
            ))
        }
        return found
    }

    private static func candidate(from branch: LocalBranch, defaultBranch: String) -> (name: String, upstream: String, tip: String)? {
        guard branch.state == .gone, branch.upstream.hasPrefix(remotePrefix), branch.name != defaultBranch else { return nil }
        let upstream = String(branch.upstream.dropFirst(remotePrefix.count))
        guard !upstream.isEmpty else { return nil }
        return (branch.name, upstream, branch.tip)
    }

    private static func isAncestor(_ tip: String, of ref: String, in repo: URL) async -> Bool {
        await Git.run(["merge-base", "--is-ancestor", tip, ref], in: repo, timeout: 10).ok
    }
}
