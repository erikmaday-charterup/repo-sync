import Foundation

@MainActor
extension AppModel {
    // Preview never scans folders, so its renders only ever show the samples.
    func settingsChanged() {
        guard !isPreview else { return }
        discoveryTask?.cancel()
        discoveryTask = Task {
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard !Task.isCancelled, actionGate.requestDiscovery(isActing: isActing) else { return }
            await refreshRepos()
        }
    }

    func refreshRepos() async {
        guard !isPreview else { return }
        let scanned = sources
        let folders = scanned.folders
        guard !folders.isEmpty else {
            repos = []
            scannedFolders = []
            repoCount = 0
            live = []
            clearActionState()
            missingFolders = []
            unreadableFolders = []
            folderMissing = false
            leftRepos = [:]
            lastSeen = []
            return
        }
        let unread = folders.filter { !CloneStep.folderIsReadable(URL(fileURLWithPath: $0)) }
        missingFolders = Set(unread.map(RepoPaths.key))
        unreadableFolders = Set(unread.filter { CloneStep.directoryExists(URL(fileURLWithPath: $0)) }.map(RepoPaths.key))
        folderMissing = missingFolders.count == Set(folders.map(RepoPaths.key)).count
        lastSeen = LastSeen.kept(lastSeen, synced: statuses.map(\.path) + repos.map(\.url.path), missing: missingFolders)
        repos = await SyncEngine.discover(sources: scanned, resolvedOwners: resolvedOwners, excluded: exclusions)
        scannedFolders = folders
        pruneLeftFolders()
        updateLeftRepos()
        repoCount = repos.count
        statuses = RepoStatuses.pruned(statuses, keeping: repos.filter { !$0.excluded })
        await loadLive()
    }

    func pruneLeftFolders() {
        let pruned = LeftFolders.pruned(
            sources, scanned: scannedFolders, repos: repos, knownPaths: knownPaths, pendingDeletionPaths: pendingDeletionPaths,
            busy: isSyncing || isActing,
            exists: { FileManager.default.fileExists(atPath: $0) }, readable: { CloneStep.folderIsReadable(URL(fileURLWithPath: $0)) }
        )
        if pruned != sources { sources = pruned }
    }

    func loadLive() async {
        let read = beginLocalWorkRead()
        // The menu can ask before the launch has looked for repos.
        let wasScanned = !scannedFolders.isEmpty
        let snapshot = repos
        let folders = sources.folders
        let scope: @Sendable (String) -> Bool = { path in FolderScope.contains(anyOf: folders, path) }
        let results = await concurrentMap(snapshot, limit: 12) { await SyncEngine.live($0) }
        live = results

        let stashListings = await concurrentMap(snapshot, limit: Self.inspectionConcurrency) { await Stashes.list(in: $0.url) }
        let loadedStashes = await concurrentMap(Array(zip(snapshot, stashListings)), limit: Self.inspectionConcurrency) { repo, listing in
            await Stashes.load(repoName: repo.name, repo: repo.url, from: listing)
        }.flatMap { $0 }
        let modes = await concurrentMap(loadedStashes, limit: Self.inspectionConcurrency) { stash -> (String, RestoreMode) in
            let read = await RestorePlanner.facts(for: stash, mayRead: scope)
            return (stash.hash, RestorePlanner.mode(for: stash, facts: read.0, commitsSinceStash: read.commitsSinceStash))
        }
        stashes = Stashes.newestFirst(loadedStashes)
        let listings = await concurrentMap(snapshot, limit: Self.inspectionConcurrency) { await LocalBranches.list(in: $0.url) }
        goneBranches = Self.goneBranches(snapshot, live: results, listings: listings)
        publishLocalWork(
            await readLocalWork(snapshot, live: results, listings: listings, stashes: stashListings, folders: folders, inspect: scope), from: read
        )
        restoreModes = Dictionary(modes, uniquingKeysWith: { first, _ in first })

        let names = Dictionary(snapshot.map { ($0.url.path, $0.name) }, uniquingKeysWith: { first, _ in first })
        let pairs = results.flatMap { entry in entry.worktrees.map { (entry, $0) } }
        let folderDetails = await concurrentMap(pairs, limit: Self.inspectionConcurrency) { pair in
            await WorktreeActions.details(
                repoName: names[pair.0.path] ?? pair.0.name, repo: URL(fileURLWithPath: pair.0.path), worktree: pair.1, others: pair.0.worktrees,
                inspect: scope(pair.1.path)
            )
        }
        showWorktrees(folderDetails)

        backToMainPlan = await inspectedPlan(paths: BackToMainPlanner.inspectionPaths(results))
        liveLoaded = true
        await loadCleanUp(snapshot, live: results, listings: listings, stashes: stashListings, folders: folderDetails, from: read)
        if wasScanned { cleanUpLoaded = true }
    }

    private func clearActionState() {
        stashes = []
        restoreModes = [:]
        worktreeDetails = []
        backToMainPlan = nil
        goneBranches = [:]
        cleanUpReads = [:]
        cleanUpItems = []
        let read = beginLocalWorkRead()
        cleanUpShownFromRead = read
        publishLocalWork(LocalWork(), from: read)
    }

    func inspectedPlan(paths: Set<String>) async -> BackToMainPlan {
        let targets = repos.filter { !$0.excluded && paths.contains($0.url.path) }
        let checkouts = await concurrentMap(targets, limit: Self.inspectionConcurrency) { repo -> (name: String, checkout: RepoCheckout) in
            (repo.name, await RepoInspector.inspect(repo.url))
        }
        let unpushed = await unpushedCommits(checkouts.map(\.checkout))
        return BackToMainPlanner.plan(checkouts, excludedPaths: exclusions, unpushed: unpushed)
    }

    // The count is only a note on the move, so one that can't be read counts as none; Local work reports the failure.
    private func unpushedCommits(_ checkouts: [RepoCheckout]) async -> [String: Int] {
        let reads = checkouts.compactMap { checkout -> (path: String, tip: String, mergedHeads: [String])? in
            guard let branch = checkout.branch, branch != checkout.defaultBranch else { return nil }
            let proof = mergedProof(repoPath: checkout.path, branch: branch, tip: checkout.head)
            guard proof?.merged != true else { return nil }
            return (checkout.path, checkout.head, proof?.mergedHeads ?? [])
        }
        let counts = await concurrentMap(reads, limit: Self.inspectionConcurrency) { read -> (String, Int) in
            let count = await LocalWorkReader.commitsOffRemotes(tip: read.tip, in: URL(fileURLWithPath: read.path), excluding: read.mergedHeads)
            return (read.path, count ?? 0)
        }
        return Dictionary(counts, uniquingKeysWith: { first, _ in first })
    }

    func refreshLive() {
        guard !isPreview, actionGate.allowsBackgroundRefresh(isActing: isActing) else { return }
        Task { await loadLive() }
    }
}
