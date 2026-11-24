import Foundation

enum FolderChange {
    // Gone repos, exclusions and pending deletions follow the org so its new folder never clones them; known paths stay where another row uses the folder.
    static func carrying(
        from oldFolders: [String], to newFolder: String, state: MovePathState, entries: (String) -> Set<String>?, sharedFolders: [String]
    ) -> MovePathState {
        let newKey = RepoPaths.key(newFolder)
        // The new folder may not exist yet, so nothing is in it.
        let newEntries = entries(newFolder) ?? []
        let sharedKeys = Set(sharedFolders.map(RepoPaths.key))
        var result = state
        for old in oldFolders where RepoPaths.key(old) != newKey {
            guard let onDisk = entries(old) else { continue }
            let movable = { (path: String) -> String? in
                guard let name = RepoPaths.name(of: path, in: old), !onDisk.containsRepo(name), !newEntries.containsRepo(name) else { return nil }
                return name
            }
            let excludedNames = state.exclusions.compactMap(movable)
            result.exclusions = RepoPaths.union(result.exclusions, excludedNames.map { RepoPaths.path(of: $0, in: newFolder) })

            let gone = (state.knownPaths ?? []).filter { movable($0) != nil }
            if let known = result.knownPaths, !gone.isEmpty {
                let goneKeys = Set(gone.map(RepoPaths.key))
                let kept = sharedKeys.contains(RepoPaths.key(old)) ? known : known.filter { !goneKeys.contains(RepoPaths.key($0)) }
                result.knownPaths = RepoPaths.union(kept, gone.compactMap(movable).map { RepoPaths.path(of: $0, in: newFolder) })
            }

            result.pendingDeletionPaths = result.pendingDeletionPaths.map { path in
                movable(path).map { RepoPaths.path(of: $0, in: newFolder) } ?? path
            }
        }
        var seen = Set<String>()
        result.pendingDeletionPaths = result.pendingDeletionPaths.filter { seen.insert(RepoPaths.key($0)).inserted }
        return result
    }
}

enum LeftFolders {
    // A left folder goes once it holds none of the org's repos, no known repo that's gone and no pending deletion; one that can't be read always stays.
    static func pruned(
        _ sources: RepoSources, repos: [RepoRef], knownPaths: Set<String>?, pendingDeletionPaths: [String],
        exists: (String) -> Bool, readable: (String) -> Bool
    ) -> RepoSources {
        let orgs = sources.orgs.map { org -> OrgFolder in
            guard org.enabled, !org.leftIn.isEmpty else { return org }
            var pruned = org
            pruned.leftIn = org.leftIn.filter { folder in
                let key = RepoPaths.key(folder)
                let inFolder = { (path: String) in RepoPaths.key(RepoPaths.folder(of: path)) == key }
                return !readable(folder)
                    || repos.contains { RepoPaths.key($0.folder) == key && $0.owner.caseInsensitiveCompare(org.owner) == .orderedSame }
                    || (knownPaths ?? []).contains { inFolder($0) && !exists($0) }
                    || pendingDeletionPaths.contains(where: inFolder)
            }
            return pruned
        }
        return RepoSources(orgs: orgs, other: sources.other)
    }
}
