import Foundation

@MainActor
extension AppModel {
    var deletableBranches: [LeftoverBranch] {
        leftoverBranches.filter(\.verdict.isDeletable)
    }

    // `live` and `listings` hold each repo's entry at the same index, as `loadLive` reads them.
    func readLeftoverBranches(
        _ repos: [RepoRef], live: [RepoLive], listings: [LocalBranches.Listing], stashes: [RepoSyncStash]
    ) async -> [LeftoverBranch] {
        guard !isPreview else { return [] }
        let stashed = Dictionary(
            stashes.compactMap { stash in stash.branch.map { (RepoPaths.key(stash.repoPath), Set([$0])) } }, uniquingKeysWith: { $0.union($1) }
        )
        // An excluded repo isn't fetched, so whether its branches are gone on GitHub isn't known.
        let reads = zip(zip(repos, live), listings).filter { !$0.0.0.excluded }.map { (repo: $0.0.0, entry: $0.0.1, listing: $0.1) }
        let cache = branchChecks
        let failed = failedBranchTips
        let found = await concurrentMap(reads, limit: Self.inspectionConcurrency) { read -> [LeftoverBranch] in
            guard case .listed(let branches) = read.listing else { return [] }
            let stashedHere = stashed[RepoPaths.key(read.repo.url.path)] ?? []
            let leftovers = await LeftoverBranches.leftovers(
                from: branches, repoName: read.repo.name, repo: read.repo.url, defaultBranch: read.entry.defaultBranch,
                worktrees: Self.checkouts(of: read.entry), stashedBranches: stashedHere
            )
            return BranchCheckCache.settled(
                leftovers, defaultBranch: read.entry.defaultBranch, worktreesListed: read.entry.worktreesListed, cache: cache, failedTips: failed
            )
        }
        return found.flatMap { $0 }.sorted { ($0.repoName, $0.name, $0.repoPath) < ($1.repoName, $1.name, $1.repoPath) }
    }

    private nonisolated static func leftovers(
        in repo: RepoRef, entry: RepoLive, stashed: Set<String>, cache: [String: BranchCheck], failedTips: [String: String]
    ) async -> [LeftoverBranch] {
        let read = await LeftoverBranches.read(
            repoName: repo.name, repo: repo.url, defaultBranch: entry.defaultBranch, worktrees: checkouts(of: entry), stashedBranches: stashed
        )
        return BranchCheckCache.settled(read, defaultBranch: entry.defaultBranch, worktreesListed: entry.worktreesListed, cache: cache, failedTips: failedTips)
    }

    private nonisolated static func checkouts(of entry: RepoLive) -> [Worktree] {
        [Worktree(path: entry.path, branch: entry.branch)] + entry.worktrees
    }

    @discardableResult
    func deleteBranch(_ branch: LeftoverBranch) -> Task<Void, Never>? {
        runAction(total: 1, recordsSummary: false) { [self] in
            let outcome = await deleteRecordingEach([branch]).first ?? .changed
            return (ActionSummary.branchLine(branch.name, repo: branch.repoName, commit: branch.tip, outcome: outcome), outcome != .deleted)
        }
    }

    @discardableResult
    func deleteMergedBranches(_ branches: [LeftoverBranch]) -> Task<Void, Never>? {
        guard !branches.isEmpty else { return nil }
        return runAction(total: branches.count, recordsSummary: false) { [self] in
            let outcomes = await deleteRecordingEach(branches)
            let deleted = outcomes.filter { $0 == .deleted }.count
            return (ActionSummary.deletedBranches(deleted), deleted < branches.count)
        }
    }

    private enum FreshLeftovers {
        case listed([LeftoverBranch])
        case unreadable(String)
    }

    // The branches handed in are only what was shown; each is deleted only if a fresh read still lists it, at the same tip, as deletable.
    private func deleteRecordingEach(_ branches: [LeftoverBranch]) async -> [BranchDelete.Outcome] {
        var fresh: [String: FreshLeftovers] = [:]
        var outcomes: [BranchDelete.Outcome] = []
        for branch in branches {
            let key = RepoPaths.key(branch.repoPath)
            let read: FreshLeftovers
            if let known = fresh[key] {
                read = known
            } else {
                read = await freshLeftovers(at: branch.repoPath)
                fresh[key] = read
            }
            let outcome = await deleteIfStillDeletable(branch, fresh: read)
            let line = ActionSummary.branchLine(branch.name, repo: branch.repoName, commit: branch.tip, outcome: outcome)
            switch outcome {
            case .deleted: log(ActionSummary.deletedBranchLog(branch.name, repo: branch.repoName, commit: branch.tip))
            case .failed: log(line)
            case .changed, .inUse: break
            }
            recordAction(ActionRun(started: Date(), summary: line, failed: outcome != .deleted))
            outcomes.append(outcome)
            advanceActionProgress(done: outcomes.count, total: branches.count)
        }
        return outcomes
    }

    private func deleteIfStillDeletable(_ branch: LeftoverBranch, fresh: FreshLeftovers) async -> BranchDelete.Outcome {
        switch fresh {
        case .unreadable(let reason):
            return .failed(reason)
        case .listed(let leftovers):
            guard let current = leftovers.first(where: { $0.name == branch.name }), current.tip == branch.tip, current.verdict.isDeletable else {
                return .changed
            }
            return await BranchDelete.delete(current, repo: URL(fileURLWithPath: current.repoPath))
        }
    }

    // An excluded or unknown repo lists nothing, so its branches are kept as changed.
    private func freshLeftovers(at path: String) async -> FreshLeftovers {
        let key = RepoPaths.key(path)
        guard let repo = repos.first(where: { RepoPaths.key($0.url.path) == key }), !repo.excluded,
              !exclusions.contains(where: { RepoPaths.key($0) == key }) else { return .listed([]) }
        let entry = await SyncEngine.live(repo)
        guard entry.worktreesListed else { return .unreadable(ActionSummary.worktreesNotListed) }
        guard let stashed = await Stashes.stashedBranches(in: repo.url) else { return .unreadable(ActionSummary.stashesNotListed) }
        return .listed(await Self.leftovers(in: repo, entry: entry, stashed: stashed, cache: branchChecks, failedTips: failedBranchTips))
    }
}
