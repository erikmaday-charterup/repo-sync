import Foundation

struct RepoRef: Hashable {
    let name: String
    let url: URL
    let owner: String
    let folder: String
    var excluded: Bool = false
    var usesHTTPS: Bool = true
    var originName: String? = nil
    var renamedTo: String? = nil
    var movedTo: String? = nil

    var githubName: String { originName ?? name }
}

enum RepoOutcome: Codable, Equatable {
    case current
    case pulled(commits: Int)
    case skipped(reason: String, behind: Int)
    case failed(reason: String)

    var needsAttention: Bool {
        switch self {
        case .current, .pulled: return false
        case .skipped, .failed: return true
        }
    }

    var isFailed: Bool {
        if case .failed = self { return true }
        return false
    }

    // The fetch got through, so GitHub was answering.
    var reachedGitHub: Bool {
        switch self {
        case .current, .pulled: return true
        case .skipped, .failed: return false
        }
    }

    // The fetch never reached GitHub, which says nothing about the repo itself.
    var isUnreachable: Bool { self == .failed(reason: SyncEngine.unreachableReason) }
}

struct RepoStatus: Codable, Equatable, Identifiable {
    let name: String
    let path: String
    var outcome: RepoOutcome
    var lastPulled: Date?
    // When the failure it shows began; nil for a repo that isn't failing, and for one saved before this was kept.
    var failingSince: Date?

    var id: String { path }
}

enum AccessState: Codable, Equatable {
    case unknown
    case working
    case refused(detail: String)
    case unreachable(detail: String)

    var isWorking: Bool { self == .working }
}

struct Worktree: Identifiable, Hashable {
    let path: String
    let branch: String
    var head: String = ""
    var locked: String? = nil
    var prunable: Bool = false

    var id: String { path }
    var folderName: String { URL(fileURLWithPath: path).lastPathComponent }

    var showsFolder: Bool {
        let shortBranch = branch.split(separator: "/").last.map(String.init) ?? branch
        return !folderName.localizedCaseInsensitiveContains(shortBranch)
    }
}

struct RepoLive: Identifiable {
    let name: String
    let path: String
    let branch: String
    let defaultBranch: String
    let worktrees: [Worktree]
    // False when git couldn't list the worktrees, which would otherwise read as having none.
    var worktreesListed = true

    var id: String { path }
    var isOffDefault: Bool { branch != defaultBranch || !worktrees.isEmpty }
}

// Only read from the old settings when they're migrated.
enum RepoFilter: String {
    case allGitHub
    case organizations
}

struct Commit: Codable, Hashable {
    let sha: String
    let subject: String
}

struct SyncResult {
    let outcome: RepoOutcome
    let commits: [Commit]
}

enum SyncTrigger: String, Codable {
    case schedule, manual
}

// Runs saved before paths were kept have none, and an org that couldn't be listed has no path.
struct PulledRepo: Codable, Hashable {
    let name: String
    let count: Int
    let commits: [Commit]
    var path: String?
}

struct SkippedRepo: Codable, Hashable {
    let name: String
    let reason: String
    let behind: Int
    var path: String?

    var key: String { path ?? name }
}

struct FailedRepo: Codable, Hashable, Identifiable {
    let name: String
    let reason: String
    var path: String?

    // Two orgs can each report a repo with one name, so the path or reason keeps them apart.
    var id: String { (path ?? name) + "\n" + reason }
}

struct ClonesStopped: Codable, Hashable {
    let done: Int
    let total: Int
}

struct NamedRepo: Hashable {
    let name: String
    let path: String?
}

struct SyncRun: Codable, Identifiable {
    var id = UUID()
    let started: Date
    let duration: TimeInterval
    let trigger: SyncTrigger
    let repoCount: Int
    var stopped: String?
    var pulled: [PulledRepo] = []
    var skipped: [SkippedRepo] = []
    var failed: [FailedRepo] = []
    var cloned: [String] = []
    var clonedPaths: [String] = []
    // Stop was pressed while cloning, after `done` of `total` clones; unlike `stopped`, the run still pulled.
    var clonesStopped: ClonesStopped?
    // Changes on GitHub worth a line in history, like a repo that was archived; they never make a run a problem.
    var notes: [String] = []
    // 1.0.1 saved runs without folders or clonedPaths, and worded its reasons differently.
    private(set) var savedBy101 = false

    var stoppedCloning: Bool { clonesStopped != nil }

    var listedPaths: [String] {
        clonedPaths + pulled.compactMap(\.path) + skipped.compactMap(\.path) + failed.compactMap(\.path)
    }

    var clonedRepos: [NamedRepo] {
        guard !clonedPaths.isEmpty else { return cloned.map { NamedRepo(name: $0, path: nil) } }
        return clonedPaths.map { NamedRepo(name: URL(fileURLWithPath: $0).lastPathComponent, path: $0) }
    }

    var summary: String {
        if let stopped { return stopped }
        var parts: [String] = []
        if let clonesStopped {
            parts.append("Cloning stopped after \(clonesStopped.done) of \(clonesStopped.total)")
        } else if !cloned.isEmpty {
            parts.append("\(cloned.count) cloned")
        }
        if !pulled.isEmpty { parts.append("\(pulled.count) pulled") }
        if !skipped.isEmpty { parts.append("\(skipped.count) skipped") }
        if !failed.isEmpty { parts.append("\(failed.count) failed") }
        return parts.isEmpty ? "No changes" : parts.joined(separator: ", ")
    }

    // A run is worth listing when something happened that the previous run didn't already show, so a failure that lasts is listed once.
    func isNotable(after previous: SyncRun?) -> Bool {
        if stopped != nil || stoppedCloning || !cloned.isEmpty || !pulled.isEmpty || !notes.isEmpty { return true }
        guard previous?.savedBy101 == true else {
            if Set(failed.map(\.id)) != Set(previous?.failed.map(\.id) ?? []) { return true }
            return Set(skipped.map(\.key)) != Set(previous?.skipped.map(\.key) ?? [])
        }
        // The run before was 1.0.1's, which named repos only, so the first run after the update matches by name.
        return Set(failed.map(\.name)) != Set(previous?.failed.map(\.name) ?? [])
            || Set(skipped.map(\.name)) != Set(previous?.skipped.map(\.name) ?? [])
    }
}

extension SyncRun {
    private enum CodingKeys: String, CodingKey {
        case id, started, duration, trigger, repoCount, stopped, pulled, skipped, failed, cloned, clonedPaths, clonesStopped, notes
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        started = try container.decode(Date.self, forKey: .started)
        duration = try container.decode(TimeInterval.self, forKey: .duration)
        trigger = try container.decode(SyncTrigger.self, forKey: .trigger)
        repoCount = try container.decode(Int.self, forKey: .repoCount)
        stopped = try container.decodeIfPresent(String.self, forKey: .stopped)
        pulled = try container.decode([PulledRepo].self, forKey: .pulled)
        skipped = try container.decode([SkippedRepo].self, forKey: .skipped)
        failed = try container.decode([FailedRepo].self, forKey: .failed)
        cloned = try container.decodeIfPresent([String].self, forKey: .cloned) ?? []
        clonedPaths = try container.decodeIfPresent([String].self, forKey: .clonedPaths) ?? []
        clonesStopped = try container.decodeIfPresent(ClonesStopped.self, forKey: .clonesStopped)
        notes = (try? container.decodeIfPresent([String].self, forKey: .notes)) ?? []
        savedBy101 = !container.contains(.clonedPaths)
    }

    // 1.0.1's runs are written without clonedPaths again, which is how they're told apart.
    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(started, forKey: .started)
        try container.encode(duration, forKey: .duration)
        try container.encode(trigger, forKey: .trigger)
        try container.encode(repoCount, forKey: .repoCount)
        try container.encodeIfPresent(stopped, forKey: .stopped)
        try container.encode(pulled, forKey: .pulled)
        try container.encode(skipped, forKey: .skipped)
        try container.encode(failed, forKey: .failed)
        try container.encode(cloned, forKey: .cloned)
        if !savedBy101 { try container.encode(clonedPaths, forKey: .clonedPaths) }
        try container.encodeIfPresent(clonesStopped, forKey: .clonesStopped)
        if !notes.isEmpty { try container.encode(notes, forKey: .notes) }
    }
}

enum Pane: Equatable {
    case main, history, run(UUID), settings, moveRepos(org: String)
    case backToMainAll, backToMainOne(path: String), restore(hash: String), deleteStash(hash: String), removeWorktree(WorktreeKey)
}

struct PersistedState: Codable {
    var lastSync: Date?
    var statuses: [RepoStatus]
    var access: AccessState
    var accessChecked: Date?
    var knownRepos: Set<String>?
    var pendingDeletions: [String] = []
    var knownPaths: Set<String>?
    var pendingDeletionPaths: [String] = []
    var resolvedOwners: [String: ResolvedOwner] = [:]
    var lastSeen: Set<String> = []
    // Lowercased owners whose repo listing has worked, so a later 404 means the organization was renamed or deleted.
    var listedOwners: Set<String> = []
    var cloneHold: CloneHold?
    // Path to GitHub name, for known repos whose folder has another name, so one that's deleted is asked about under its GitHub name.
    var githubNames: [String: String] = [:]
    // Keys of repo paths whose repo is archived on GitHub.
    var archivedPaths: Set<String> = []
    // Read, never written: the file had clone records that couldn't be decoded.
    var cloneRecordsLost = false
}

// Cloning waits for Choose repos after the record of deleted repos was lost. `listedNames` are the names the orgs listed meanwhile.
struct CloneHold: Codable, Equatable {
    // Lowercased owners still waiting; nil in a file saved before owners were kept, which holds every org that clones.
    var heldOwners: Set<String>?
    var listedNames: Set<String> = []
    // Repos the person asked to clone again from the Deleted list, which clone even while their org is held.
    var allowedPaths: Set<String> = []

    func holds(_ owner: String) -> Bool {
        heldOwners?.contains(owner.lowercased()) ?? true
    }
}

extension CloneHold {
    private enum CodingKeys: String, CodingKey {
        case heldOwners, listedNames, allowedPaths
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        func strings(_ key: CodingKeys) -> [String]? {
            (try? container.decodeIfPresent([Lossy<String>].self, forKey: key))?.compactMap(\.value)
        }
        heldOwners = strings(.heldOwners).map { Set($0.map { $0.lowercased() }) }
        listedNames = Set(strings(.listedNames) ?? [])
        allowedPaths = Set(strings(.allowedPaths) ?? [])
    }
}

extension PersistedState {
    private enum CodingKeys: String, CodingKey {
        case lastSync, statuses, access, accessChecked, knownRepos, pendingDeletions, knownPaths, pendingDeletionPaths, resolvedOwners, lastSeen
        case listedOwners, cloneHold, githubNames, archivedPaths
    }

    // An older version decides what not to re-clone from the name fields, so they're always written.
    static func saving(
        lastSync: Date?, statuses: [RepoStatus], access: AccessState, accessChecked: Date?,
        knownPaths: Set<String>?, pendingDeletionPaths: [String], legacy: LegacyMirror, resolvedOwners: [String: ResolvedOwner],
        lastSeen: Set<String> = [], listedOwners: Set<String> = [], cloneHold: CloneHold? = nil, githubNames: [String: String] = [:],
        archivedPaths: Set<String> = []
    ) -> PersistedState {
        PersistedState(
            lastSync: lastSync, statuses: statuses, access: access, accessChecked: accessChecked,
            knownRepos: legacy.knownRepos,
            pendingDeletions: legacy.pendingDeletions,
            knownPaths: knownPaths,
            pendingDeletionPaths: pendingDeletionPaths,
            resolvedOwners: resolvedOwners,
            lastSeen: lastSeen,
            listedOwners: listedOwners,
            cloneHold: cloneHold,
            githubNames: githubNames,
            archivedPaths: archivedPaths
        )
    }

    // An older version rewrites the file without the path fields, so the names are the latest; a name may be any folder's, and a known repo that's gone is asked about, never cloned.
    func cloneRecords(folders: [String]) -> (known: Set<String>?, pending: [String]) {
        if let knownPaths { return (knownPaths, pendingDeletionPaths) }
        guard let first = folders.first else { return (nil, []) }
        return (
            knownRepos.map { names in Set(folders.flatMap { folder in names.map { RepoPaths.path(of: $0, in: folder) } }) },
            pendingDeletions.map { RepoPaths.path(of: $0, in: first) }
        )
    }

    // Field by field, clone records first, so one bad field never drops the records that keep deleted repos from coming back.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        knownPaths = try? container.decodeIfPresent(Set<String>.self, forKey: .knownPaths)
        pendingDeletionPaths = (try? container.decodeIfPresent([String].self, forKey: .pendingDeletionPaths)) ?? []
        knownRepos = try? container.decodeIfPresent(Set<String>.self, forKey: .knownRepos)
        let pathsLost = container.contains(.knownPaths) && knownPaths == nil
        // Names stand in for paths only when no paths were written, so a bad names field matters only then.
        cloneRecordsLost = pathsLost || (knownPaths == nil && container.contains(.knownRepos) && knownRepos == nil)
        pendingDeletions = (try? container.decodeIfPresent([String].self, forKey: .pendingDeletions)) ?? []
        lastSync = try? container.decodeIfPresent(Date.self, forKey: .lastSync)
        statuses = ((try? container.decodeIfPresent([Lossy<RepoStatus>].self, forKey: .statuses)) ?? []).compactMap(\.value)
        access = (try? container.decodeIfPresent(AccessState.self, forKey: .access)) ?? .unknown
        accessChecked = try? container.decodeIfPresent(Date.self, forKey: .accessChecked)
        resolvedOwners = ((try? container.decodeIfPresent([String: Lossy<ResolvedOwner>].self, forKey: .resolvedOwners)) ?? [:])
            .compactMapValues(\.value)
        lastSeen = (try? container.decodeIfPresent(Set<String>.self, forKey: .lastSeen)) ?? []
        listedOwners = (try? container.decodeIfPresent(Set<String>.self, forKey: .listedOwners)) ?? []
        githubNames = ((try? container.decodeIfPresent([String: Lossy<String>].self, forKey: .githubNames)) ?? [:]).compactMapValues(\.value)
        archivedPaths = Set(((try? container.decodeIfPresent([Lossy<String>].self, forKey: .archivedPaths)) ?? []).compactMap(\.value))
        // A hold that can't be read still holds, since dropping it could clone what the person deleted.
        if container.contains(.cloneHold) { cloneHold = (try? container.decode(CloneHold.self, forKey: .cloneHold)) ?? CloneHold() }
    }
}

enum RepoCount {
    static func text(_ count: Int) -> String {
        count == 1 ? "1 repo" : "\(count) repos"
    }
}

// Decodes to nil instead of throwing, so one bad element is skipped rather than failing everything around it.
struct Lossy<Value: Decodable>: Decodable {
    let value: Value?

    init(from decoder: Decoder) throws {
        value = try? Value(from: decoder)
    }
}
