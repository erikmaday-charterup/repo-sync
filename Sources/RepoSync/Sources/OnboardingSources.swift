import Foundation

// Onboarding still picks one folder and works in the old settings' terms, so each of its choices becomes a direct edit of the sources.
enum OnboardingSources {
    // The one folder onboarding knows about: everything that used the old one goes with it, and a new install syncs every GitHub repo in it.
    static func choosingFolder(_ folder: String, from oldFolder: String?, in sources: RepoSources) -> RepoSources {
        let path = RepoPaths.normalized(folder)
        guard !sources.orgs.isEmpty || sources.other != nil else {
            return RepoSources(orgs: [], other: OtherRepos(enabled: true, folderPath: path))
        }
        let oldKey = oldFolder.map(RepoPaths.key)
        let repoint = { (current: String) in RepoPaths.key(current) == oldKey ? path : current }
        return RepoSources(
            orgs: sources.orgs.map { org in
                var moved = org
                moved.folderPath = repoint(org.folderPath)
                return moved
            },
            other: sources.other.map { OtherRepos(enabled: $0.enabled, folderPath: repoint($0.folderPath)) }
        )
    }

    // Listed owners sync and clone; the rest keep syncing as they were but stop cloning.
    static func cloning(_ owners: [String], folder: String?, in sources: RepoSources) -> RepoSources {
        let listed = Set(owners.map { $0.lowercased() })
        let orgs = sources.orgs.map { org in
            var updated = org
            if listed.contains(org.id) { updated.enabled = true }
            updated.clones = listed.contains(org.id)
            return updated
        }
        return RepoSources(orgs: orgs + added(owners, to: sources, folder: folder, clones: true), other: sources.other)
    }

    // Only listed owners sync; ones not saved yet are added without cloning, as the old field never cloned.
    static func syncing(_ owners: [String], folder: String?, in sources: RepoSources) -> RepoSources {
        let listed = Set(owners.map { $0.lowercased() })
        let orgs = sources.orgs.map { org in
            var updated = org
            updated.enabled = listed.contains(org.id)
            return updated
        }
        return RepoSources(orgs: orgs + added(owners, to: sources, folder: folder, clones: false), other: sources.other)
    }

    static func syncingOtherRepos(_ enabled: Bool, folder: String?, in sources: RepoSources) -> RepoSources {
        guard let path = sources.other?.folderPath ?? folder else { return sources }
        return RepoSources(orgs: sources.orgs, other: OtherRepos(enabled: enabled, folderPath: RepoPaths.normalized(path)))
    }

    private static func added(_ owners: [String], to sources: RepoSources, folder: String?, clones: Bool) -> [OrgFolder] {
        guard let folder else { return [] }
        var seen = Set(sources.orgs.map(\.id))
        return owners.filter { seen.insert($0.lowercased()).inserted }.map {
            OrgFolder(owner: $0, folderPath: RepoPaths.normalized(folder), enabled: true, clones: clones)
        }
    }
}
