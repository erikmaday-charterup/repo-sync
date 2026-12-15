import Foundation

@MainActor
extension AppModel {
    static let pullRequestConcurrency = 4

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
        unlistedWorktreeRepos = Set(reads.filter { !$0.entry.worktreesListed }.map { RepoPaths.key($0.repo.url.path) })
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

    func defaultBranch(ofRepoAt path: String) -> String? {
        live.first { RepoPaths.key($0.path) == RepoPaths.key(path) }?.defaultBranch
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

    // Runs on the leftovers read after this sync's fetch and publishes the answers; a failed request fails nothing in the sync.
    func checkLeftoverBranches(now: Date = Date()) async {
        guard !isPreview else { return }
        let synced = Dictionary(repos.filter { !$0.excluded }.map { (RepoPaths.key($0.url.path), $0) }, uniquingKeysWith: { first, _ in first })
        let committed = Set(localWork.items.filter(\.kind.isCommits).compactMap { item in
            item.branch.map { BranchCheckCache.key(repoPath: item.repoPath, branch: $0) }
        })
        let cache = branchChecks
        let asking = leftoverBranches.compactMap { branch -> (LeftoverBranch, RepoRef, String)? in
            let key = RepoPaths.key(branch.repoPath)
            guard !unlistedWorktreeRepos.contains(key), let repo = synced[key], let defaultBranch = defaultBranch(ofRepoAt: branch.repoPath) else { return nil }
            if Self.isSettledByAnswer(branch.verdict) { return (branch, repo, defaultBranch) }
            guard BranchCheckCache.check(for: branch, in: cache)?.isDue(now: now) ?? true else { return nil }
            if Self.isAnsweredByGitHub(branch.verdict) { return (branch, repo, defaultBranch) }
            guard Self.isKeptWhateverTheAnswer(branch.verdict), committed.contains(BranchCheckCache.key(branch)) else { return nil }
            return (branch, repo, defaultBranch)
        }
        let answers = asking.isEmpty ? [] : await ask(about: asking, now: now)
        var updated = branchChecks
        for answer in answers {
            guard let check = answer.check else { continue }
            updated[BranchCheckCache.key(answer.branch)] = check
        }
        let settling = answers.filter { Self.isSettledByAnswer($0.branch.verdict) }
        let answered = Dictionary(settling.map { (BranchCheckCache.key($0.branch), $0) }, uniquingKeysWith: { first, _ in first })
        // A failed new request leaves a branch the answer it already had.
        let renewed = Dictionary(
            answers.filter { Self.isAnsweredByGitHub($0.branch.verdict) && $0.check != nil }.map { (BranchCheckCache.key($0.branch), $0) },
            uniquingKeysWith: { first, _ in first }
        )
        // A branch not asked about this sync keeps the failure it had.
        let unasked = failedBranchTips.filter { answered[$0.key] == nil }
        failedBranchTips = unasked.merging(
            settling.filter { $0.verdict == .couldNotCheck }.map { (BranchCheckCache.key($0.branch), $0.branch.tip) }, uniquingKeysWith: { _, new in new }
        )
        leftoverBranches = leftoverBranches.map { branch in
            guard Self.isSettledByAnswer(branch.verdict) || Self.isAnsweredByGitHub(branch.verdict),
                  let answer = answered[BranchCheckCache.key(branch)] ?? renewed[BranchCheckCache.key(branch)], answer.branch.tip == branch.tip else {
                return branch
            }
            var settled = branch
            settled.verdict = answer.verdict
            return settled
        }
        let kept = BranchCheckCache.pruned(updated, keeping: leftoverBranches)
        guard kept != branchChecks else { return }
        branchChecks = kept
        branchCheckStore.save(kept)
        let saved = answers.filter { $0.check != nil }
        await refreshBranchWork(repoKeys: Set(saved.map { RepoPaths.key($0.branch.repoPath) }))
        if saved.contains(where: { $0.branch.verdict == .checkedOut }) {
            backToMainPlan = await inspectedPlan(paths: BackToMainPlanner.inspectionPaths(live))
        }
    }

    private static func isSettledByAnswer(_ verdict: BranchVerdict) -> Bool {
        verdict == .notChecked || verdict == .couldNotCheck
    }

    private static func isAnsweredByGitHub(_ verdict: BranchVerdict) -> Bool {
        switch verdict {
        case .mergedInPullRequest, .neverPushed, .notMerged: return true
        case .checkedOut, .inWorktree, .hasStash, .mergedIntoDefault, .couldNotCheck, .notChecked: return false
        }
    }

    // Asked about only so local work can leave merged work out; no answer ever makes such a branch deletable.
    private static func isKeptWhateverTheAnswer(_ verdict: BranchVerdict) -> Bool {
        verdict == .checkedOut || verdict == .inWorktree || verdict == .hasStash
    }

    private struct BranchAnswer {
        let branch: LeftoverBranch
        let verdict: BranchVerdict
        // Nil when the request failed.
        let check: BranchCheck?
    }

    // With no token it asks nothing. Once GitHub can't be reached, no further lookup starts; the branches left are asked at the next sync.
    private func ask(about asking: [(LeftoverBranch, RepoRef, String)], now: Date) async -> [BranchAnswer] {
        guard let client = await githubClient() else { return [] }
        let reach = ReachLost()
        let answers = await concurrentMap(asking, limit: Self.pullRequestConcurrency) { branch, repo, defaultBranch -> BranchAnswer? in
            guard !reach.lost else { return nil }
            do {
                let refs = try await client.pullRequests(owner: repo.movedTo ?? repo.owner, repo: repo.renamedTo ?? repo.githubName, head: branch.upstream)
                let pulls = await BranchChecks.pulls(refs, tip: branch.tip, in: repo.url)
                let check = BranchCheck(tip: branch.tip, askedAs: branch.upstream, checked: now, pulls: pulls)
                return BranchAnswer(branch: branch, verdict: BranchChecks.verdict(pulls: pulls, defaultBranch: defaultBranch), check: check)
            } catch {
                if error is URLError { reach.lost = true }
                self.log("Couldn't check \(branch.name) in \(branch.repoName) with GitHub: \(Self.describe(error))")
                return BranchAnswer(branch: branch, verdict: .couldNotCheck, check: nil)
            }
        }
        return answers.compactMap { $0 }
    }
}

@MainActor
private final class ReachLost {
    var lost = false
}
