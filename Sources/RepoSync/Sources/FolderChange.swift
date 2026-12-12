import Foundation

enum FolderChange {
    // Gone repos, exclusions and pending deletions follow the org so its new folder never clones them; a folder another row uses keeps its own record.
    static func carrying(
        from oldFolders: [String], to newFolder: String, state: MovePathState, entries: (String) -> Set<String>?, sharedFolders: [String]
    ) -> MovePathState {
        let newKey = RepoPaths.key(newFolder)
        // The new folder may not exist yet, so nothing is in it.
        let newEntries = entries(newFolder) ?? []
        let sharedKeys = Set(sharedFolders.map(RepoPaths.key))
        let githubNamesByKey = RepoPaths.keyed(state.githubNames)
        var result = state
        for old in oldFolders where RepoPaths.key(old) != newKey {
            // Copying never loses an exclusion, so one from a folder that can't be read is copied as it is.
            guard let onDisk = entries(old) else {
                let names = RepoPaths.names(in: old, of: state.exclusions)
                result.exclusions = RepoPaths.union(result.exclusions, names.map { RepoPaths.path(of: $0, in: newFolder) })
                continue
            }
            let shared = sharedKeys.contains(RepoPaths.key(old))
            let movable = { (path: String) -> String? in
                guard let name = RepoPaths.name(of: path, in: old), !onDisk.containsRepo(name), !newEntries.containsRepo(name) else { return nil }
                let githubName = githubNamesByKey[RepoPaths.key(path)]
                return githubName.map(newEntries.containsRepo) == true ? nil : name
            }
            // A repo whose folder had another name follows the org under its GitHub name, the name the next sync plans it by.
            let moved = { (path: String) -> String? in
                movable(path).map { RepoPaths.path(of: githubNamesByKey[RepoPaths.key(path)] ?? $0, in: newFolder) }
            }
            result.exclusions = RepoPaths.union(result.exclusions, state.exclusions.compactMap(moved))

            let gone = (state.knownPaths ?? []).filter { movable($0) != nil }
            if let known = result.knownPaths, !gone.isEmpty {
                let goneKeys = Set(gone.map(RepoPaths.key))
                let kept = shared ? known : known.filter { !goneKeys.contains(RepoPaths.key($0)) }
                result.knownPaths = RepoPaths.union(kept, gone.compactMap(moved))
            }

            // A deletion in a folder another row uses may be that row's, so its prompt stays where it is.
            if !shared {
                result.pendingDeletionPaths = result.pendingDeletionPaths.map { path in moved(path) ?? path }
            }
        }
        var seen = Set<String>()
        result.pendingDeletionPaths = result.pendingDeletionPaths.filter { seen.insert(RepoPaths.key($0)).inserted }
        return result
    }
}

enum LeftFolders {
    // Drops a left folder `repos` were scanned from once it holds none of the org's repos, gone known repos or pending deletions; others stay.
    // Clones in flight land in the folder they started for, so nothing is dropped while a sync or a move is `busy`.
    static func pruned(
        _ sources: RepoSources, scanned: [String], repos: [RepoRef], knownPaths: Set<String>?, pendingDeletionPaths: [String], busy: Bool,
        exists: (String) -> Bool, readable: (String) -> Bool
    ) -> RepoSources {
        guard !busy else { return sources }
        let scannedKeys = Set(scanned.map(RepoPaths.key))
        let orgs = sources.orgs.map { org -> OrgFolder in
            guard org.enabled, !org.leftIn.isEmpty else { return org }
            var pruned = org
            pruned.leftIn = org.leftIn.filter { folder in
                let key = RepoPaths.key(folder)
                guard scannedKeys.contains(key) else { return true }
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

    // A gone repo can also be remembered under a folder its org left, which would bring its prompt straight back.
    static func remembered(with path: String, in sources: RepoSources) -> [String] {
        let folderKey = RepoPaths.key(RepoPaths.folder(of: path))
        let name = URL(fileURLWithPath: RepoPaths.normalized(path)).lastPathComponent
        let left = sources.orgs.filter { RepoPaths.key($0.folderPath) == folderKey }.flatMap(\.leftIn)
        return [path] + left.map { RepoPaths.path(of: name, in: $0) }
    }

    // What was known in the forgotten folder becomes known-but-gone in the org's own folder, so the next sync asks about it and never clones.
    // `listed` names the org's repos on GitHub, so only those are carried; nil, when the listing couldn't be read, carries every name.
    static func forgetting(
        _ folder: String, of owner: String, in sources: RepoSources, state: MovePathState, listed: Set<String>? = nil
    ) -> (sources: RepoSources, state: MovePathState) {
        let key = RepoPaths.key(folder)
        guard let org = sources.orgs.first(where: { $0.id == owner.lowercased() }),
              org.leftIn.contains(where: { RepoPaths.key($0) == key }) else { return (sources, state) }
        let orgs = sources.orgs.map { other -> OrgFolder in
            guard other.id == org.id else { return other }
            var kept = other
            kept.leftIn = other.leftIn.filter { RepoPaths.key($0) != key }
            return kept
        }
        let githubNamesByKey = RepoPaths.keyed(state.githubNames)
        // A repo whose folder had another name is listed and carried under its GitHub name.
        let listedName = { (path: String) -> String? in
            RepoPaths.name(of: path, in: folder).map { githubNamesByKey[RepoPaths.key(path)] ?? $0 }
        }
        let rebased = { (path: String) -> String? in
            listedName(path).map { RepoPaths.path(of: $0, in: org.folderPath) }
        }
        // A folder another row uses keeps its own record, as it does when an org's folder changes.
        let shared = OrganizationRows.foldersUsed(byOthersThan: owner, in: sources).contains { RepoPaths.key($0) == key }
        let listedKeys = listed.map(RepoName.keys)
        let carried = { (path: String) -> String? in
            guard let name = listedName(path), listedKeys?.contains(RepoName.key(name)) ?? true else { return nil }
            return rebased(path)
        }
        var seen = Set<String>()
        let pending = state.pendingDeletionPaths.map { shared ? $0 : rebased($0) ?? $0 }.filter { seen.insert(RepoPaths.key($0)).inserted }
        return (
            RepoSources(orgs: orgs, other: sources.other),
            MovePathState(
                statuses: state.statuses,
                knownPaths: state.knownPaths.map { known in
                    RepoPaths.union(shared ? known : known.filter { rebased($0) == nil }, known.compactMap(carried))
                },
                pendingDeletionPaths: pending,
                exclusions: RepoPaths.union(state.exclusions, state.exclusions.compactMap(rebased)),
                resolvedOwners: state.resolvedOwners,
                githubNames: shared ? state.githubNames : state.githubNames.filter { RepoPaths.name(of: $0.key, in: folder) == nil },
                archivedPaths: state.archivedPaths
            )
        )
    }
}
