import Foundation

@MainActor
extension AppModel {
    static let pullRequestConcurrency = 4

    var deletableBranches: [LeftoverBranch] {
        leftoverBranches.filter(\.verdict.isDeletable)
    }

    // `live` holds each repo's entry at the same index, as `loadLive` reads them.
    func readLeftoverBranches(_ repos: [RepoRef], live: [RepoLive], stashes: [RepoSyncStash], now: Date = Date()) async -> [LeftoverBranch] {
        guard !isPreview else { return [] }
        let stashed = Dictionary(
            stashes.compactMap { stash in stash.branch.map { (RepoPaths.key(stash.repoPath), Set([$0])) } }, uniquingKeysWith: { $0.union($1) }
        )
        // An excluded repo isn't fetched, so whether its branches are gone on GitHub isn't known.
        let pairs = zip(repos, live).filter { !$0.0.excluded }
        let cache = branchChecks
        let failed = failedBranchTips
        let found = await concurrentMap(pairs, limit: Self.inspectionConcurrency) { repo, entry -> [LeftoverBranch] in
            let checkedOut = Worktree(path: entry.path, branch: entry.branch)
            let read = await LeftoverBranches.read(
                repoName: repo.name, repo: repo.url, defaultBranch: entry.defaultBranch,
                worktrees: [checkedOut] + entry.worktrees, stashedBranches: stashed[RepoPaths.key(repo.url.path)] ?? []
            )
            return BranchCheckCache.settled(read, worktreesListed: entry.worktreesListed, cache: cache, failedTips: failed, now: now)
        }
        unlistedWorktreeRepos = Set(pairs.filter { !$0.1.worktreesListed }.map { RepoPaths.key($0.0.url.path) })
        return found.flatMap { $0 }.sorted { ($0.repoName, $0.name, $0.repoPath) < ($1.repoName, $1.name, $1.repoPath) }
    }

    // Runs on the leftovers read after this sync's fetch and publishes the answers; a failed request fails nothing in the sync.
    func checkLeftoverBranches(now: Date = Date()) async {
        guard !isPreview else { return }
        let synced = Dictionary(repos.filter { !$0.excluded }.map { (RepoPaths.key($0.url.path), $0) }, uniquingKeysWith: { first, _ in first })
        let asking = leftoverBranches.compactMap { branch -> (LeftoverBranch, RepoRef)? in
            let key = RepoPaths.key(branch.repoPath)
            guard branch.verdict == .notChecked || branch.verdict == .couldNotCheck, !unlistedWorktreeRepos.contains(key),
                  let repo = synced[key] else { return nil }
            return (branch, repo)
        }
        let answers = asking.isEmpty ? [] : await ask(about: asking)
        var updated = branchChecks
        for (branch, verdict) in answers {
            guard let saved = SavedVerdict(verdict) else { continue }
            updated[BranchCheckCache.key(branch)] = BranchCheck(tip: branch.tip, verdict: saved, checked: now)
        }
        failedBranchTips = Dictionary(
            answers.filter { $0.1 == .couldNotCheck }.map { (BranchCheckCache.key($0.0), $0.0.tip) }, uniquingKeysWith: { first, _ in first }
        )
        let answered = Dictionary(answers.map { (BranchCheckCache.key($0.0), $0) }, uniquingKeysWith: { first, _ in first })
        leftoverBranches = leftoverBranches.map { branch in
            guard let answer = answered[BranchCheckCache.key(branch)], answer.0.tip == branch.tip else { return branch }
            var settled = branch
            settled.verdict = answer.1
            return settled
        }
        let kept = BranchCheckCache.pruned(updated, keeping: leftoverBranches)
        guard kept != branchChecks else { return }
        branchChecks = kept
        branchCheckStore.save(kept)
    }

    // With no token it asks nothing.
    private func ask(about asking: [(LeftoverBranch, RepoRef)]) async -> [(LeftoverBranch, BranchVerdict)] {
        guard let client = await githubClient() else { return [] }
        return await concurrentMap(asking, limit: Self.pullRequestConcurrency) { branch, repo -> (LeftoverBranch, BranchVerdict) in
            do {
                let pulls = try await client.closedPullRequests(owner: repo.movedTo ?? repo.owner, repo: repo.renamedTo ?? repo.githubName, head: branch.upstream)
                return (branch, await BranchChecks.verdict(tip: branch.tip, pulls: pulls) { await BranchChecks.isBehind($0, $1, in: repo.url) })
            } catch {
                self.log("Couldn't check \(branch.name) in \(branch.repoName) with GitHub: \(Self.describe(error))")
                return (branch, .couldNotCheck)
            }
        }
    }
}
