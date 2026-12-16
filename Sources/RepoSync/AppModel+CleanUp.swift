import Foundation

// One repo as the last refresh read it, kept so its rows can be made again when only an answer changed.
struct CleanUpRead {
    let repo: RepoRef
    let entry: RepoLive
    let branches: [LocalBranch]
    // Read from the same listing as `entry.worktrees`.
    let folders: [WorktreeDetails]
    // Nil when git couldn't list them, so any branch could have one.
    let stashed: Set<String>?

    func without(_ item: CleanUpItem) -> CleanUpRead {
        CleanUpRead(
            repo: repo, entry: entry, branches: branches.filter { $0.name != item.branch }, folders: folders.filter { $0.key != item.folder?.key },
            stashed: stashed
        )
    }
}

// A delete or a put back that the page counts as it goes.
struct CountedRun: Equatable {
    enum Kind { case deleting, puttingBack }

    let kind: Kind
    let started: Date
}

struct RefusedFolder {
    let worktree: Worktree
    let count: Int
}

@MainActor
extension AppModel {
    static let pullRequestConcurrency = 4
    // For a branch about to be deleted; a sync leaves a merged answer alone for a day.
    static let askAgainAfter: TimeInterval = 60 * 60
    // More than this measured no faster, with one repo or eight.
    nonisolated static let cleanUpReadsAtOnce = 8

    var readyToCleanUp: Int { cleanUpItems.filter(\.startsTicked).count }

    var canAskGitHub: Bool { githubReach == .reachable }

    private var githubReach: GitHubReach {
        if let setup, !setup.ghSignedIn { return .signedOut }
        if case .unreachable = access { return .offline }
        return isNetworkPathUp ? .reachable : .offline
    }

    // MARK: Reading

    // `live` and `listings` hold each repo's entry at the same index, as `loadLive` reads them.
    func loadCleanUp(_ repos: [RepoRef], live: [RepoLive], listings: [LocalBranches.Listing], folders: [WorktreeDetails], from read: Int) async {
        guard !isPreview else { return }
        let foldersByRepo = Dictionary(grouping: folders, by: \.repoPath)
        let listed = zip(zip(repos, live), listings).compactMap { pair, listing -> (repo: RepoRef, entry: RepoLive, branches: [LocalBranch])? in
            guard !pair.0.excluded, case .listed(let branches) = listing else { return nil }
            return (pair.0, pair.1, branches)
        }
        let reads = await concurrentMap(listed, limit: Self.inspectionConcurrency) { read in
            CleanUpRead(
                repo: read.repo, entry: read.entry, branches: read.branches, folders: foldersByRepo[read.repo.url.path] ?? [],
                stashed: await Stashes.stashedBranches(in: read.repo.url)
            )
        }
        // A slower, older read shows nothing once a newer one has.
        guard read > cleanUpShownFromRead else {
            await cleanUpBuild?.value
            return
        }
        cleanUpShownFromRead = read
        cleanUpReads = Dictionary(reads.map { ($0.repo.url.path, $0) }, uniquingKeysWith: { first, _ in first })
        await rebuildCleanUp(in: Set(cleanUpReads.keys)).value
    }

    // One at a time, each from what's known as it starts, so the last one to finish always has the newest answers.
    @discardableResult
    func rebuildCleanUp(in repoPaths: Set<String>) -> Task<Void, Never> {
        let earlier = cleanUpBuild
        let build = Task {
            await earlier?.value
            await makeCleanUpItems(in: repoPaths)
        }
        cleanUpBuild = build
        return build
    }

    private func makeCleanUpItems(in changed: Set<String>) async {
        let reach = githubReach
        // Every row rests on whether GitHub can be asked, so a change in that makes them all again.
        let repoPaths = reach == cleanUpReach ? changed : Set(cleanUpReads.keys)
        let reads = repoPaths.compactMap { cleanUpReads[$0] }
        let others = cleanUpItems.filter { !repoPaths.contains($0.repoPath) }
        let checks = branchChecks, failed = failedBranchTips, checked = checkedFolders
        let same = sameChanges, memory = cleanUpMemory, limit = cleanUpReadLimit, now = Date()
        let found = await concurrentMap(reads, limit: Self.inspectionConcurrency) { read -> [CleanUpItem] in
            guard let stashed = read.stashed else { return [] }
            return await CleanUpReader.items(
                repo: read.repo, entry: read.entry, branches: read.branches, worktrees: Self.withCheckedFolders(read.folders, checked), stashed: stashed,
                checks: checks, failedTips: failed, reach: reach, same: same, memory: memory, limit: limit, now: now
            )
        }
        let items = await Self.ordered(others + found.flatMap { $0 })
        // A repo can have left the list meanwhile.
        cleanUpItems = items.filter { cleanUpReads[$0.repoPath] != nil }.map(withRefusal)
        cleanUpReach = reach
        // It can change while the rows are made, and back to what the rows before them said.
        if githubReach != reach { await makeCleanUpItems(in: changed) }
    }

    private func withRefusal(_ item: CleanUpItem) -> CleanUpItem {
        guard let folder = item.folder, let refused = refusedFolders[folder.key], refused.worktree == folder.worktree else { return item }
        return item.refused(refused.count)
    }

    private func noteRefusal(of folder: WorktreeDetails) {
        refusedFolders[folder.key] = RefusedFolder(worktree: folder.worktree, count: (refusedFolders[folder.key]?.count ?? 0) + 1)
        cleanUpItems = cleanUpItems.map(withRefusal)
    }

    private nonisolated static func ordered(_ items: [CleanUpItem]) async -> [CleanUpItem] {
        CleanUpRules.ordered(items)
    }

    // The items say whether GitHub could be asked, so signing in or losing the connection changes them with nothing new to read.
    func noteGitHubReach() {
        guard !isPreview, githubReach != cleanUpReach else { return }
        rebuildCleanUp(in: Set(cleanUpReads.keys))
    }

    // MARK: Folders outside the repos folders

    // macOS may ask for access to them, so they're read only when the person asks.
    func checkFolders(_ ids: Set<String>) async {
        guard !ids.isEmpty else { return }
        folderChecks += 1
        defer { folderChecks -= 1 }
        await readFolders(cleanUpItems.filter { ids.contains($0.id) }.compactMap(\.folder).filter { !$0.inspected })
    }

    func readFolders(_ folders: [WorktreeDetails]) async {
        guard !folders.isEmpty else { return }
        let read = await concurrentMap(folders, limit: Self.inspectionConcurrency) {
            await WorktreeActions.details(repoName: $0.repoName, repo: URL(fileURLWithPath: $0.repoPath), worktree: $0.worktree)
        }
        checkedFolders = checkedFolders.merging(read.map { ($0.key, $0) }, uniquingKeysWith: { _, new in new })
        worktreeDetails = Self.withCheckedFolders(worktreeDetails, checkedFolders)
        await rebuildCleanUp(in: Set(folders.map(\.repoPath))).value
    }

    // An answer about a folder that has since changed commit, branch or lock is forgotten, and so is a failure, since access can be allowed later.
    func showWorktrees(_ details: [WorktreeDetails]) {
        let unread = Dictionary(details.filter { !$0.inspected }.map { ($0.key, $0.worktree) }, uniquingKeysWith: { first, _ in first })
        checkedFolders = checkedFolders.filter { $0.value.readError == nil && unread[$0.key] == $0.value.worktree }
        let listed = Dictionary(details.map { ($0.key, $0.worktree) }, uniquingKeysWith: { first, _ in first })
        refusedFolders = refusedFolders.filter { (listed[$0.key] ?? $0.value.worktree) == $0.value.worktree }
        worktreeDetails = Self.withCheckedFolders(details, checkedFolders)
    }

    private nonisolated static func withCheckedFolders(_ details: [WorktreeDetails], _ checked: [WorktreeKey: WorktreeDetails]) -> [WorktreeDetails] {
        details.map { details in
            guard let read = checked[details.key], read.worktree == details.worktree else { return details }
            return details.withFolder(from: read)
        }
    }

    // MARK: Deleting

    // The items are what the person saw and chose. Each is read again right before it goes, and only that decides.
    @discardableResult
    func cleanUp(_ items: [CleanUpItem]) -> Task<Void, Never>? {
        guard !items.isEmpty else { return nil }
        return runAction(total: items.count, counting: .deleting, recordsSummary: false) { [self] in
            // In a task of its own, so Quit can let the item being deleted finish and start no more.
            let deleting = Task {
                await askAgain(about: items)
                var results: [(item: CleanUpItem, outcome: CleanUpOutcome)] = []
                for item in items {
                    if Task.isCancelled { break }
                    let result = await CleanUpRunner.run(item) { await reread(item) }
                    recordCleanUp(of: item, result)
                    if case .deleted = result.outcome { dropRow(of: item) }
                    if result.foundRepoInside, let folder = item.folder { noteRefusal(of: folder) }
                    results.append((item, result.outcome))
                    advanceActionProgress(done: results.count, total: items.count)
                }
                return results
            }
            cleanUpTask = deleting
            let results = await deleting.value
            cleanUpTask = nil
            lastDeleted = results.compactMap { if case .deleted(let branch) = $0.outcome { return branch } else { return nil } }
            return ActionSummary.cleanUp(results)
        }
    }

    // The list is read again once every item has had its turn; until then a row that went shouldn't look as if it's still there.
    private func dropRow(of item: CleanUpItem) {
        cleanUpReads[item.repoPath] = cleanUpReads[item.repoPath]?.without(item)
        cleanUpItems = cleanUpItems.filter { $0.id != item.id }
    }

    // Saved at once, since a quit before the next item would leave a saved commit that nothing offers.
    private func recordCleanUp(of item: CleanUpItem, _ result: CleanUpResult) {
        let line = ActionSummary.cleanUpLine(item, outcome: result.outcome)
        if case .deleted(let branch) = result.outcome {
            recordAction(ActionRun(started: Date(), summary: line, deleted: branch))
            log(branch.map { ActionSummary.deletedBranchLog($0.branch, repo: $0.repoName, commit: $0.tip) } ?? line)
        } else {
            recordAction(ActionRun(started: Date(), summary: line, failed: true, deleted: result.savedCommit))
            if result.outcome != .changed { log(line) }
        }
        if let gitSaid = result.gitSaid { log("git said: \(gitSaid)") }
    }

    private func reread(_ shown: CleanUpItem) async -> CleanUpReread {
        guard let repo = syncedRepo(at: shown.repoPath) else { return .notListed }
        let entry = await SyncEngine.live(repo)
        guard entry.worktreesListed else { return .unreadable(ActionSummary.worktreesNotListed) }
        guard case .listed(let branches) = await LocalBranches.list(in: repo.url) else { return .unreadable(ActionSummary.branchesNotListed) }
        guard let stashed = await Stashes.stashedBranches(in: repo.url) else { return .unreadable(ActionSummary.stashesNotListed) }
        // Only its own folders matter, and only the one that was shown may be read.
        let shownPath = shown.folder?.worktree.path
        let own = entry.worktrees.filter { $0.path == shownPath || (shown.branch != nil && $0.branch == shown.branch) }
        var folders: [WorktreeDetails] = []
        for worktree in own {
            folders.append(await WorktreeActions.details(
                repoName: repo.name, repo: repo.url, worktree: worktree, others: entry.worktrees, inspect: worktree.path == shownPath
            ))
        }
        // The page shows a folder outside the repos folders as it was last read.
        for folder in folders where folder.inspected && checkedFolders[folder.key] != nil { checkedFolders[folder.key] = folder }
        return await CleanUpReader.reread(
            shown, repo: repo, entry: entry, branches: branches, worktrees: folders, stashed: stashed, checks: branchChecks, failedTips: failedBranchTips,
            reach: githubReach, now: Date()
        )
    }

    // Nil for a repo that isn't among those found at the last scan, or that the person left out of syncing, maybe since.
    func syncedRepo(at path: String) -> RepoRef? {
        syncedRepos.first { RepoPaths.key($0.url.path) == RepoPaths.key(path) }
    }

    private var syncedRepos: [RepoRef] {
        repos.filter { !$0.excluded && !RepoPaths.contains(exclusions, $0.url.path) }
    }

    // MARK: Deleted branches

    @discardableResult
    func putBack(_ branches: [DeletedBranch]) -> Task<Void, Never>? {
        guard !branches.isEmpty else { return nil }
        return runAction(total: branches.count, counting: .puttingBack) { [self] in
            var results: [(branch: String, repo: String, result: DeletedBranches.PutBack)] = []
            for given in branches {
                // History follows a repo that moves, and the copy handed in may not have.
                let branch = actionHistory.compactMap(\.deleted).first { $0.ref == given.ref } ?? given
                let result = await DeletedBranches.putBack(branch)
                if result.isBack { stopOffering(branch) }
                if result != .done { log(ActionSummary.putBackLine(branch.branch, repo: branch.repoName, result: result)) }
                results.append((branch.branch, branch.repoName, result))
                advanceActionProgress(done: results.count, total: branches.count)
            }
            return ActionSummary.putBack(results)
        }
    }

    private func stopOffering(_ branch: DeletedBranch) {
        actionHistory = actionHistory.map { run in
            guard run.deleted?.ref == branch.ref else { return run }
            var used = run
            used.deleted = nil
            return used
        }
        saveActionHistory()
    }

    func followMove(_ result: MoveResult) {
        lastDeleted = lastDeleted.map { MoveBookkeeping.following(result, $0) }
        let followed = MoveBookkeeping.following(result, in: actionHistory)
        guard followed != actionHistory else { return }
        actionHistory = followed
        saveActionHistory()
    }

    // What fails is only logged, since the next sync tries it again.
    func expireDeletedBranches(now: Date = Date()) async {
        let failures = await concurrentMap(syncedRepos, limit: Self.inspectionConcurrency) { repo in
            await DeletedBranches.expire(in: repo.url, now: now).map { ActionSummary.savedCommitNotDropped(repo: repo.name, reason: $0) }
        }
        failures.compactMap { $0 }.forEach(log)
    }

    // MARK: Asking GitHub

    private struct BranchAsk {
        let repo: RepoRef
        let branch: LocalBranch
        let defaultBranch: String
        let key: String

        var isGoneFromGitHub: Bool { branch.isGoneFromGitHub(defaultBranch: defaultBranch) }

        func saved(in checks: [String: BranchCheck]) -> BranchCheck? {
            BranchCheckCache.check(repoPath: repo.url.path, for: branch, defaultBranch: defaultBranch, in: checks)
        }
    }

    private struct BranchAnswer {
        let ask: BranchAsk
        // Nil when the request failed.
        let check: BranchCheck?
    }

    // Runs on what was read after this sync's fetch and publishes the answers; a failed request fails nothing in the sync.
    func askAboutBranches(now: Date = Date()) async {
        guard !isPreview else { return }
        let asking = branchesToAsk(now: now)
        let answers = asking.isEmpty ? [] : await ask(about: asking, now: now)

        let before = branchChecks, failedBefore = failedBranchTips
        save(answers)

        let changed = answers.filter { answer in
            let pulls = answer.ask.saved(in: before)?.pulls
            guard let check = answer.check else { return pulls == nil && failedBefore[answer.ask.key] != answer.ask.branch.tip }
            return check.pulls != pulls
        }
        // Local work and the back to main note read answers only about branches that went from GitHub.
        let gone = changed.filter { $0.ask.isGoneFromGitHub && $0.check != nil }.map(\.ask)
        await refreshBranchWork(repoKeys: Set(gone.map { RepoPaths.key($0.repo.url.path) }))
        if gone.contains(where: { ask in live.contains { $0.path == ask.repo.url.path && $0.branch == ask.branch.name } }) {
            backToMainPlan = await inspectedPlan(paths: BackToMainPlanner.inspectionPaths(live))
        }
        let changedPaths = Set(changed.map(\.ask.repo.url.path))
        if !changedPaths.isEmpty { await rebuildCleanUp(in: changedPaths).value }
    }

    // Only a branch that is still as it was shown; the lists are read again once the delete is done.
    private func askAgain(about items: [CleanUpItem]) async {
        let now = Date()
        let tips = Dictionary(grouping: items, by: \.repoPath).mapValues { items in
            Dictionary(items.compactMap { item in item.branch.map { ($0, item.tip) } }, uniquingKeysWith: { first, _ in first })
        }
        var asking: [BranchAsk] = []
        for (path, tips) in tips {
            guard let repo = syncedRepo(at: path), case .listed(let branches) = await LocalBranches.list(in: repo.url) else { continue }
            let defaultBranch = await SyncEngine.defaultBranch(of: repo.url)
            asking += branches.filter { tips[$0.name] == $0.tip }.map {
                BranchAsk(repo: repo, branch: $0, defaultBranch: defaultBranch, key: BranchCheckCache.key(repoPath: repo.url.path, branch: $0.name))
            }.filter { ask in ask.saved(in: branchChecks).map { now.timeIntervalSince($0.checked) >= Self.askAgainAfter } ?? true }
        }
        guard !asking.isEmpty else { return }
        save(await ask(about: asking, now: now))
    }

    private func save(_ answers: [BranchAnswer]) {
        let before = branchChecks
        let listed = cleanUpReads.values.reduce(into: [String: String]()) { tips, read in
            tips.merge(BranchCheckCache.tips(of: read.branches, repoPath: read.repo.url.path), uniquingKeysWith: { first, _ in first })
        }
        let found = answers.compactMap { answer in answer.check.map { (answer.ask.key, $0) } }
        let failures = answers.filter { $0.check == nil }.map { ($0.ask.key, $0.ask.branch.tip) }
        let asked = Set(answers.map(\.ask.key))
        // An answer for a branch that has moved since is dropped, and a branch not asked about this time keeps the failure it had.
        let kept = BranchCheckCache.pruned(before.merging(found, uniquingKeysWith: { _, new in new }), keeping: listed)
        failedBranchTips = failedBranchTips.filter { !asked.contains($0.key) && listed[$0.key] == $0.value }
            .merging(failures, uniquingKeysWith: { _, new in new })
        if kept != before {
            branchChecks = kept
            branchCheckStore.save(kept)
        }
    }

    // Every listed branch that git alone doesn't keep. One it does keep is asked about only so Local work can leave out commits that were merged.
    private func branchesToAsk(now: Date) -> [BranchAsk] {
        let rows = Dictionary(grouping: cleanUpItems.filter(\.reason.dependsOnGitHub), by: \.repoPath).mapValues { Set($0.compactMap(\.branch)) }
        let committed = Dictionary(grouping: localWork.items.filter(\.kind.isCommits), by: \.repoPath).mapValues { Set($0.compactMap(\.branch)) }
        return repos.filter { !$0.excluded }.flatMap { repo -> [BranchAsk] in
            let path = repo.url.path
            guard let read = cleanUpReads[path], read.entry.worktreesListed else { return [] }
            return read.branches.map { branch in
                BranchAsk(
                    repo: repo, branch: branch, defaultBranch: read.entry.defaultBranch, key: BranchCheckCache.key(repoPath: path, branch: branch.name)
                )
            }.filter { ask in
                let name = ask.branch.name
                guard rows[path]?.contains(name) == true || (ask.isGoneFromGitHub && committed[path]?.contains(name) == true) else { return false }
                return ask.saved(in: branchChecks)?.isDue(now: now) ?? true
            }
        }
    }

    // With no token it asks nothing. Once GitHub won't answer, no further lookup starts; the branches left are asked at the next sync.
    private func ask(about asking: [BranchAsk], now: Date) async -> [BranchAnswer] {
        guard let client = await githubClient() else { return [] }
        let stop = StopAsking()
        let answers = await concurrentMap(asking, limit: Self.pullRequestConcurrency) { ask -> BranchAnswer? in
            let repo = ask.repo, branch = ask.branch
            let owner = repo.movedTo ?? repo.owner
            guard !stop.covers(owner) else { return nil }
            let name = BranchAskName.name(for: branch, defaultBranch: ask.defaultBranch)
            do {
                let refs = try await client.pullRequests(owner: owner, repo: repo.renamedTo ?? repo.githubName, head: name)
                let pulls = await BranchChecks.pulls(refs, tip: branch.tip, in: repo.url)
                return BranchAnswer(
                    ask: ask, check: BranchCheck(tip: branch.tip, askedAs: name, wasGone: branch.state == .gone, checked: now, pulls: pulls)
                )
            } catch {
                stop.note(error, from: owner)
                self.log("Couldn't check \(branch.name) in \(repo.name) with GitHub: \(Self.describe(error))")
                return BranchAnswer(ask: ask, check: nil)
            }
        }
        return answers.compactMap { $0 }
    }
}

@MainActor
private final class StopAsking {
    private var isForAll = false
    private var owners: Set<String> = []

    func covers(_ owner: String) -> Bool {
        isForAll || owners.contains(owner.lowercased())
    }

    func note(_ error: Error, from owner: String) {
        if error is URLError { isForAll = true }
        switch error as? GitHubError {
        case .unauthorized, .rateLimited: isForAll = true
        // Other organizations may have approved gh's login.
        case .ssoRequired: owners.insert(owner.lowercased())
        case .notFound, .http, .malformed, nil: break
        }
    }
}
