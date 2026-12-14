import Foundation

@MainActor
extension AppModel {
    // `live` and `listings` hold each repo's entry at the same index, as `loadLive` reads them.
    func readLocalWork(_ repos: [RepoRef], live: [RepoLive], listings: [LocalBranches.Listing]) async -> LocalWork {
        guard !isPreview else { return LocalWork() }
        let folders = sources.folders
        let scope: @Sendable (String) -> Bool = { path in FolderScope.contains(anyOf: folders, path) }
        let reads = zip(zip(repos, live), listings).map { pair, listing in
            (repo: pair.0, entry: pair.1, listing: listing, proofs: mergedProofs(repoPath: pair.0.url.path, branches: Self.branches(in: listing)))
        }
        let found = await concurrentMap(reads, limit: Self.inspectionConcurrency) { read in
            await LocalWorkReader.read(
                repoName: read.repo.name, repo: read.repo.url, entry: read.entry, listing: read.listing, proofs: read.proofs, inspect: scope
            )
        }
        return LocalWork(items: found.flatMap(\.items), failures: found.flatMap(\.failures) + folderFailures(folders))
    }

    func mergedProofs(repoPath: String, branches: [LocalBranch]) -> [String: MergedProof] {
        let proofs = branches.compactMap { branch -> (String, MergedProof)? in
            guard let check = branchChecks[BranchCheckCache.key(repoPath: repoPath, branch: branch.name)], check.tip == branch.tip else { return nil }
            let merged: Bool
            if case .merged = check.verdict { merged = true } else { merged = false }
            return (branch.name, MergedProof(merged: merged, mergedHeads: []))
        }
        return Dictionary(proofs, uniquingKeysWith: { first, _ in first })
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
