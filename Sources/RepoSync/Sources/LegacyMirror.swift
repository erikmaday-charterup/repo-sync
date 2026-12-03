import Foundation

// What 1.0.1 reads after a downgrade: one folder, the orgs that clone into it, and repo names where this version keeps paths.
struct LegacyMirror: Equatable {
    let folderPath: String?
    let cloneOrgs: [String]
    let exclusions: [String]
    let knownRepos: Set<String>?
    let pendingDeletions: [String]

    // 1.0.1 clones every listed repo that isn't in its folder, excluded or known, so it's told about every folder's repos and only the orgs that clone into its own.
    // `syncedPaths` are the repos that sync now, which covers one that was never in a cloning org's folder; nothing is known before the first listing.
    // `heldNames` is set while cloning is held: every name the orgs listed meanwhile is known, so 1.0.1 asks about any that's missing instead of cloning it.
    static func of(
        sources: RepoSources, lastFolder: String?, exclusions: Set<String>, knownPaths: Set<String>?, pendingDeletionPaths: [String],
        syncedPaths: [String], heldNames: Set<String>? = nil
    ) -> LegacyMirror {
        let folder = (sources.folders.first ?? lastFolder).map(RepoPaths.normalized)
        let folderKey = folder.map(RepoPaths.key)
        let known = knownPaths ?? (heldNames == nil ? nil : [])
        return LegacyMirror(
            folderPath: folder,
            cloneOrgs: sources.cloneTargets().filter { RepoPaths.key($0.folderPath) == folderKey }.map(\.owner),
            exclusions: names(of: exclusions),
            knownRepos: known.map { Set(names(of: $0) + names(of: syncedPaths)).union(heldNames ?? []) },
            pendingDeletions: folder.map { RepoPaths.names(in: $0, of: pendingDeletionPaths) } ?? []
        )
    }

    static func names<Paths: Sequence>(of paths: Paths) -> [String] where Paths.Element == String {
        Set(paths.map { URL(fileURLWithPath: RepoPaths.normalized($0)).lastPathComponent }).sorted()
    }
}
