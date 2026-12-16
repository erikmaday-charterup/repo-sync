import Foundation

struct ClonePlan: Equatable {
    let toClone: [GitHubRepo]
    let deleted: Set<String>
    let clashes: [GitHubRepo]
}

enum ClonePlanner {
    // `present` is this org's repos in any configured folder; `occupiedBy` maps names in the org's folder to the owners of the repos there.
    static func plan(
        orgRepos: [GitHubRepo], present: Set<String>, occupiedBy: [String: String], known: Set<String>?, excluded: Set<String>
    ) -> ClonePlan {
        let orgKeys = RepoName.keys(orgRepos.map(\.name))
        let excludedKeys = RepoName.keys(excluded)
        let ownerByKey = Dictionary(occupiedBy.map { (RepoName.key($0.key), $0.value) }, uniquingKeysWith: { first, _ in first })
        let isPresent = { (repo: GitHubRepo) -> Bool in
            let key = RepoName.key(repo.name)
            if present.containsRepo(repo.name) { return true }
            return ownerByKey[key].map { $0.caseInsensitiveCompare(repo.owner) == .orderedSame } ?? false
        }
        let available = orgRepos.filter { !isPresent($0) && !excludedKeys.contains(RepoName.key($0.name)) }
        let clashes = available.filter { ownerByKey[RepoName.key($0.name)] != nil && !$0.archived }
        let free = available.filter { ownerByKey[RepoName.key($0.name)] == nil }

        let freeKeys = RepoName.keys(free.map(\.name))
        let deleted = (known ?? []).filter { name in
            let key = RepoName.key(name)
            return orgKeys.contains(key) && freeKeys.contains(key)
        }
        let deletedKeys = RepoName.keys(deleted)

        var seen = Set<String>()
        let toClone = free.filter { repo in
            let key = RepoName.key(repo.name)
            return !repo.archived && !deletedKeys.contains(key) && seen.insert(key).inserted
        }
        return ClonePlan(toClone: toClone, deleted: deleted, clashes: uniqueByName(clashes))
    }

    private static func uniqueByName(_ repos: [GitHubRepo]) -> [GitHubRepo] {
        var seen = Set<String>()
        return repos.filter { seen.insert(RepoName.key($0.name)).inserted }
    }
}

// What was on disk before cloning: the entry names of each clone folder, and every repo in the configured folders with the owner its origin names.
struct CloneDisk: Equatable {
    private let entriesByFolder: [String: Set<String>]
    let repos: [RepoRef]
    // Owners of transferred repos, keyed by path.
    let resolvedOwners: [String: ResolvedOwner]
    // Keys of configured folders that couldn't be read, like one on a drive that isn't plugged in.
    private let unreadKeys: Set<String>
    // Paths of repos that synced from those folders when they were last read.
    let lastSeen: Set<String>

    init(
        entries: [String: Set<String>], repos: [RepoRef], resolvedOwners: [String: ResolvedOwner] = [:], unread: [String] = [],
        lastSeen: Set<String> = []
    ) {
        self.init(
            entriesByFolder: Dictionary(entries.map { (RepoPaths.key($0.key), $0.value) }, uniquingKeysWith: { $0.union($1) }),
            repos: repos,
            resolvedOwners: resolvedOwners,
            unreadKeys: Set(unread.map(RepoPaths.key)),
            lastSeen: lastSeen
        )
    }

    private init(
        entriesByFolder: [String: Set<String>], repos: [RepoRef], resolvedOwners: [String: ResolvedOwner], unreadKeys: Set<String>,
        lastSeen: Set<String>
    ) {
        self.entriesByFolder = entriesByFolder
        self.repos = repos
        self.resolvedOwners = resolvedOwners
        self.unreadKeys = unreadKeys
        self.lastSeen = lastSeen
    }

    var ownedRepos: [RepoRef] {
        SyncEngine.applying(resolvedOwners, to: repos)
    }

    func entries(in folder: String) -> Set<String> {
        entriesByFolder[RepoPaths.key(folder)] ?? []
    }

    // False for a folder that wasn't read, like one on a drive that isn't plugged in.
    func hasEntries(in folder: String) -> Bool {
        entriesByFolder[RepoPaths.key(folder)] != nil
    }

    func resolving(_ owners: [String: ResolvedOwner]) -> CloneDisk {
        CloneDisk(
            entriesByFolder: entriesByFolder, repos: repos, resolvedOwners: OwnerResolver.merge(cached: resolvedOwners, resolved: owners),
            unreadKeys: unreadKeys, lastSeen: lastSeen
        )
    }

    func wasUnread(_ folder: String) -> Bool {
        unreadKeys.contains(RepoPaths.key(folder))
    }

    func entryPaths<Folders: Sequence>(in folders: Folders) -> Set<String> where Folders.Element == String {
        RepoPaths.union([], folders.flatMap { folder in entries(in: folder).map { RepoPaths.path(of: $0, in: folder) } })
    }
}

struct CloneJob: Equatable {
    let repo: GitHubRepo
    let folder: String
    // The planned org's id, which a hold is checked against rather than the owner GitHub's listing names.
    let targetID: String

    var path: String { RepoPaths.path(of: repo.name, in: folder) }
    var folderURL: URL { URL(fileURLWithPath: folder, isDirectory: true) }
}

struct FolderClonePlan: Equatable {
    let jobs: [CloneJob]
    let deleted: Set<String>
    let clashes: [FailedRepo]
}

extension ClonePlanner {
    // Orgs are planned in order, so when two share a folder the earlier one gets a name and the later one reports the clash.
    // `unconfirmed` names are repos that may have been transferred, so no org clones them until their owner is known.
    static func plan(
        listings: [(target: OrgFolder, repos: [GitHubRepo])], disk: CloneDisk, known: Set<String>?, excluded: Set<String>,
        unconfirmed: Set<String> = []
    ) -> FolderClonePlan {
        let owned = disk.ownedRepos
        let unplaced = unplacedNames(disk: disk, known: known)
        var claimed: [String: [String: String]] = [:]
        var jobs: [CloneJob] = []
        var deleted = Set<String>()
        var clashes: [FailedRepo] = []
        for (target, repos) in listings {
            let folder = target.folderPath
            let folderKey = RepoPaths.key(folder)
            let reposHere = owned.filter { RepoPaths.key($0.folder) == folderKey }
            let ownedKeys = RepoName.keys(reposHere.map(\.name))
            // An entry that isn't a GitHub repo can't be another org's, so it quietly keeps the name as before.
            let unowned = disk.entries(in: folder).filter { !ownedKeys.contains(RepoName.key($0)) }
            let orgsRepos = owned.filter { $0.owner.caseInsensitiveCompare(target.owner) == .orderedSame }.flatMap { [$0.name, $0.githubName] + ($0.renamedTo.map { [$0] } ?? []) }
            let occupiedBy = Dictionary(reposHere.map { ($0.name, $0.owner) }, uniquingKeysWith: { first, _ in first })
                .merging(claimed[folderKey] ?? [:]) { current, _ in current }

            let left = leftBehind(target, disk: disk, known: known)

            let orgPlan = plan(
                orgRepos: repos,
                present: Set(orgsRepos).union(unowned).union(unconfirmed).union(left.unplaced).union(unplaced),
                occupiedBy: occupiedBy,
                known: known.map { Set(RepoPaths.names(in: folder, of: $0)).union(left.gone.keys) },
                excluded: Set(RepoPaths.names(in: folder, of: excluded))
            )
            claimed[folderKey, default: [:]].merge(orgPlan.toClone.map { ($0.name, target.owner) }) { current, _ in current }
            jobs += orgPlan.toClone.map { CloneJob(repo: $0, folder: folder, targetID: target.id) }
            let knownHere = RepoName.keys(known.map { RepoPaths.names(in: folder, of: $0) } ?? [])
            deleted.formUnion(orgPlan.deleted.map { name in
                knownHere.contains(RepoName.key(name)) ? RepoPaths.path(of: name, in: folder) : left.gone[name] ?? RepoPaths.path(of: name, in: folder)
            })
            clashes += orgPlan.clashes.map { FailedRepo(name: $0.name, reason: clashReason(name: $0.name, org: target.owner, folder: folder)) }
        }
        return FolderClonePlan(jobs: jobs, deleted: deleted, clashes: clashes)
    }

    // Known repos in folders the org left repos in: gone ones (name to path) are deletions. Ones on a folder that wasn't read, or still
    // there with no owner the scan could read, count as present; one the scan found under another owner is that owner's.
    private static func leftBehind(_ target: OrgFolder, disk: CloneDisk, known: Set<String>?) -> (gone: [String: String], unplaced: Set<String>) {
        let scannedPaths = Set(disk.repos.map { RepoPaths.key($0.url.path) })
        var gone: [String: String] = [:]
        var unplaced = Set<String>()
        for folder in target.leftIn where RepoPaths.key(folder) != RepoPaths.key(target.folderPath) {
            for path in known ?? [] {
                guard let name = RepoPaths.name(of: path, in: folder) else { continue }
                if !disk.hasEntries(in: folder) {
                    unplaced.insert(name)
                } else if !disk.entries(in: folder).containsRepo(name) {
                    if gone[name] == nil { gone[name] = path }
                } else if !scannedPaths.contains(RepoPaths.key(path)) {
                    unplaced.insert(name)
                }
            }
        }
        return (gone, unplaced)
    }

    // Repos known or last seen in a configured folder that wasn't read count as present for every org, so none is cloned a second time.
    private static func unplacedNames(disk: CloneDisk, known: Set<String>?) -> Set<String> {
        Set((known ?? []).union(disk.lastSeen).compactMap { path in
            disk.wasUnread(RepoPaths.folder(of: path)) ? URL(fileURLWithPath: RepoPaths.normalized(path)).lastPathComponent : nil
        })
    }

    static func clashReason(name: String, org: String, folder: String) -> String {
        clashReason(name: name, org: org, path: RepoPaths.path(of: name, in: folder).abbreviatingHome)
    }

    static func clashReason(name: String, org: String, path: String) -> String {
        "\(name) from \(org) wasn't cloned: \(path) is a different repo with the same name. Give one of them its own folder in Settings."
    }
}
