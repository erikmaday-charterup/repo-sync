import Foundation

@MainActor
extension AppModel {
    // `live` and `listings` hold each repo's entry at the same index, as `loadLive` reads them.
    func readLocalWork(
        _ repos: [RepoRef], live: [RepoLive], listings: [LocalBranches.Listing], folders: [String], inspect: @escaping @Sendable (String) -> Bool
    ) async -> LocalWork {
        guard !isPreview else { return LocalWork() }
        let reads = zip(zip(repos, live), listings).map { pair, listing in
            (repo: pair.0, entry: pair.1, listing: listing, proofs: mergedProofs(repoPath: pair.0.url.path, branches: Self.branches(in: listing)))
        }
        let found = await concurrentMap(reads, limit: Self.inspectionConcurrency) { read in
            await LocalWorkReader.read(
                repoName: read.repo.name, repo: read.repo.url, entry: read.entry, listing: read.listing, proofs: read.proofs, inspect: inspect
            )
        }
        return LocalWork(items: found.flatMap(\.items), failures: found.flatMap(\.failures) + folderFailures(folders))
    }

    func staleLocalBranches(now: Date = Date()) -> Int {
        LocalWorkRules.staleBranchCount(localWork.items, now: now)
    }

    func mergedProofs(repoPath: String, branches: [LocalBranch]) -> [String: MergedProof] {
        let proofs = branches.compactMap { branch -> (String, MergedProof)? in
            guard let check = branchChecks[BranchCheckCache.key(repoPath: repoPath, branch: branch.name)], check.tip == branch.tip else { return nil }
            let merged: Bool
            if case .merged = check.verdict { merged = true } else { merged = false }
            let heads = check.mergedHeads ?? []
            guard merged || !heads.isEmpty else { return nil }
            return (branch.name, MergedProof(merged: merged, mergedHeads: heads))
        }
        return Dictionary(proofs, uniquingKeysWith: { first, _ in first })
    }

    // Detached rows and the other kinds don't come from the branch listing, so they stay as they were read.
    func refreshBranchWork(repoKeys: Set<String>) async {
        guard !isPreview, !repoKeys.isEmpty else { return }
        let shown = localWorkShownFromRead
        let targets = repos.filter { repoKeys.contains(RepoPaths.key($0.url.path)) }
        let listings = await concurrentMap(targets, limit: Self.inspectionConcurrency) { await LocalBranches.list(in: $0.url) }
        let reads = zip(targets, listings).map { repo, listing in
            (repo: repo, listing: listing, proofs: mergedProofs(repoPath: repo.url.path, branches: Self.branches(in: listing)))
        }
        let found = await concurrentMap(reads, limit: Self.inspectionConcurrency) { read in
            await LocalWorkReader.branchWork(repoName: read.repo.name, repo: read.repo.url, listing: read.listing, proofs: read.proofs)
        }
        guard localWorkShownFromRead == shown else { return }
        let refreshed = Set(targets.map { RepoPaths.key($0.url.path) })
        let keptItems = localWork.items.filter { !(refreshed.contains(RepoPaths.key($0.repoPath)) && Self.isBranchRow($0.kind)) }
        let keptFailures = localWork.failures.filter { !(refreshed.contains(RepoPaths.key($0.path)) && $0.part == .branches) }
        localWork = LocalWork(items: keptItems + found.flatMap(\.items), failures: keptFailures + found.flatMap(\.failures))
    }

    private static func isBranchRow(_ kind: LocalWorkKind) -> Bool {
        if case .detached = kind { return false }
        return kind.isCommits
    }

    private func folderFailures(_ folders: [String]) -> [LocalWorkFailure] {
        folders.filter { missingFolders.contains(RepoPaths.key($0)) }.map { folder in
            let reason = unreadableFolders.contains(RepoPaths.key(folder)) ? LocalWorkCopy.folderUnreadable : LocalWorkCopy.folderMissing
            return LocalWorkFailure(name: RepoPaths.normalized(folder).abbreviatingHome, path: folder, part: .folder, reason: reason)
        }
    }

    private static func branches(in listing: LocalBranches.Listing) -> [LocalBranch] {
        guard case .listed(let branches) = listing else { return [] }
        return branches
    }
}
