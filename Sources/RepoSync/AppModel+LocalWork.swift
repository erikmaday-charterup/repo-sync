import Foundation

@MainActor
extension AppModel {
    // `live`, `listings` and `stashes` hold each repo's entry at the same index, as `loadLive` reads them.
    func readLocalWork(
        _ repos: [RepoRef], live: [RepoLive], listings: [LocalBranches.Listing], stashes: [Stashes.Listing], folders: [String],
        inspect: @escaping @Sendable (String) -> Bool
    ) async -> LocalWork {
        guard !isPreview else { return LocalWork() }
        let reads = zip(zip(repos, live), zip(listings, stashes)).map { pair, lists in
            let proofs = mergedProofs(repoPath: pair.0.url.path, defaultBranch: pair.1.defaultBranch, branches: Self.branches(in: lists.0))
            return (repo: pair.0, entry: pair.1, listing: lists.0, stashes: lists.1, proofs: proofs)
        }
        let found = await concurrentMap(reads, limit: Self.inspectionConcurrency) { read in
            await LocalWorkReader.read(
                repoName: read.repo.name, repo: read.repo.url, entry: read.entry, listing: read.listing, stashes: read.stashes, proofs: read.proofs,
                inspect: inspect
            )
        }
        return LocalWork(items: found.flatMap(\.items), failures: found.flatMap(\.failures) + folderFailures(folders))
    }

    func staleLocalBranches(now: Date = Date()) -> Int {
        LocalWorkRules.staleBranchCount(localWork.items, now: now)
    }

    func mergedProofs(repoPath: String, defaultBranch: String, branches: [LocalBranch]) -> [String: MergedProof] {
        // Commits on a branch GitHub still has, or never had, are listed whatever a pull request says.
        let gone = branches.filter { $0.isGoneFromGitHub(defaultBranch: defaultBranch) }
        let proofs = gone.compactMap { branch -> (String, MergedProof)? in
            guard let check = BranchCheckCache.check(repoPath: repoPath, for: branch, defaultBranch: defaultBranch, in: branchChecks),
                  let proof = Self.proof(from: check) else { return nil }
            return (branch.name, proof)
        }
        return Dictionary(proofs, uniquingKeysWith: { first, _ in first })
    }

    // An excluded repo isn't fetched, so whether its branches went from GitHub isn't known.
    static func goneBranches(_ repos: [RepoRef], live: [RepoLive], listings: [LocalBranches.Listing]) -> [String: Set<String>] {
        let gone = zip(zip(repos, live), listings).filter { !$0.0.0.excluded }.map { pair, listing in
            (pair.0.url.path, Set(Self.branches(in: listing).filter { $0.isGoneFromGitHub(defaultBranch: pair.1.defaultBranch) }.map(\.name)))
        }
        return Dictionary(gone, uniquingKeysWith: { first, _ in first })
    }

    // A merged head is a fact about the tip, whatever name it was asked under. Only a branch that went from GitHub has one, as in local work.
    func mergedProof(repoPath: String, branch: String, tip: String) -> MergedProof? {
        guard goneBranches[repoPath]?.contains(branch) == true else { return nil }
        return BranchCheckCache.check(repoPath: repoPath, branch: branch, tip: tip, in: branchChecks).flatMap(Self.proof)
    }

    // Any merge counts, whatever branch it went into, since those commits are on GitHub.
    private static func proof(from check: BranchCheck) -> MergedProof? {
        let merged = check.pulls.filter { $0.ref.state == .merged }
        guard !merged.isEmpty else { return nil }
        return MergedProof(merged: merged.contains(where: \.containsTip), mergedHeads: merged.map(\.ref.headSHA))
    }

    // Detached rows and the other kinds don't come from the branch listing, so they stay as they were read.
    func refreshBranchWork(repoKeys: Set<String>) async {
        guard !isPreview, !repoKeys.isEmpty else { return }
        let shown = localWorkShownFromRead
        let targets = repos.filter { repoKeys.contains(RepoPaths.key($0.url.path)) }
        let listings = await concurrentMap(targets, limit: Self.inspectionConcurrency) { await LocalBranches.list(in: $0.url) }
        let defaultBranches = Dictionary(live.map { ($0.path, $0.defaultBranch) }, uniquingKeysWith: { first, _ in first })
        let reads = zip(targets, listings).map { repo, listing in
            let proofs = defaultBranches[repo.url.path].map { mergedProofs(repoPath: repo.url.path, defaultBranch: $0, branches: Self.branches(in: listing)) }
            return (repo: repo, listing: listing, proofs: proofs ?? [:])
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
