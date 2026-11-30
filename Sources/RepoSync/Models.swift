import Foundation

struct RepoRef: Hashable {
    let name: String
    let url: URL
    let owner: String
    let folder: String
    var excluded: Bool = false
    var usesHTTPS: Bool = true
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
}

struct RepoStatus: Codable, Equatable, Identifiable {
    let name: String
    let path: String
    var outcome: RepoOutcome
    var lastPulled: Date?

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
        if !cloned.isEmpty { parts.append("\(cloned.count) cloned") }
        if !pulled.isEmpty { parts.append("\(pulled.count) pulled") }
        if !skipped.isEmpty { parts.append("\(skipped.count) skipped") }
        if !failed.isEmpty { parts.append("\(failed.count) failed") }
        return parts.isEmpty ? "No changes" : parts.joined(separator: ", ")
    }

    // A run is worth listing when something happened that the previous run didn't already show, so a failure that lasts is listed once.
    func isNotable(after previous: SyncRun?) -> Bool {
        if stopped != nil || !cloned.isEmpty || !pulled.isEmpty { return true }
        let failedBefore = previous?.failed ?? []
        let skippedBefore = previous?.skipped ?? []
        return !Self.sameRepos(failed, failedBefore, path: \.path, name: \.name, id: \.id)
            || !Self.sameRepos(skipped, skippedBefore, path: \.path, name: \.name, id: \.key)
    }

    // A run saved before folders were kept names its repos only, with older wording, so a named repo matches by name.
    private static func sameRepos<Entry>(
        _ entries: [Entry], _ before: [Entry], path: (Entry) -> String?, name: (Entry) -> String, id: (Entry) -> String
    ) -> Bool {
        func matches(_ entry: Entry, _ earlier: Entry) -> Bool {
            path(earlier) == nil && path(entry) != nil ? name(entry) == name(earlier) : id(entry) == id(earlier)
        }
        return entries.allSatisfy { entry in before.contains { matches(entry, $0) } }
            && before.allSatisfy { earlier in entries.contains { matches($0, earlier) } }
    }
}

extension SyncRun {
    private enum CodingKeys: String, CodingKey {
        case id, started, duration, trigger, repoCount, stopped, pulled, skipped, failed, cloned, clonedPaths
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
    }
}

enum Pane: Equatable {
    case main, history, run(UUID), settings, moveRepos(org: String)
    case backToMainAll, backToMainOne(path: String), restore(hash: String), deleteStash(hash: String), removeWorktree(path: String)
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
    var resolvedOwners: [String: String] = [:]
}

extension PersistedState {
    private enum CodingKeys: String, CodingKey {
        case lastSync, statuses, access, accessChecked, knownRepos, pendingDeletions, knownPaths, pendingDeletionPaths, resolvedOwners
    }

    // An older version decides what not to re-clone from the name fields, so they're always written.
    static func saving(
        lastSync: Date?, statuses: [RepoStatus], access: AccessState, accessChecked: Date?,
        knownPaths: Set<String>?, pendingDeletionPaths: [String], legacy: LegacyMirror, resolvedOwners: [String: String]
    ) -> PersistedState {
        PersistedState(
            lastSync: lastSync, statuses: statuses, access: access, accessChecked: accessChecked,
            knownRepos: legacy.knownRepos,
            pendingDeletions: legacy.pendingDeletions,
            knownPaths: knownPaths,
            pendingDeletionPaths: pendingDeletionPaths,
            resolvedOwners: resolvedOwners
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

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        lastSync = try container.decodeIfPresent(Date.self, forKey: .lastSync)
        statuses = try container.decode([RepoStatus].self, forKey: .statuses)
        access = try container.decode(AccessState.self, forKey: .access)
        accessChecked = try container.decodeIfPresent(Date.self, forKey: .accessChecked)
        knownRepos = try container.decodeIfPresent(Set<String>.self, forKey: .knownRepos)
        pendingDeletions = try container.decodeIfPresent([String].self, forKey: .pendingDeletions) ?? []
        knownPaths = try container.decodeIfPresent(Set<String>.self, forKey: .knownPaths)
        pendingDeletionPaths = try container.decodeIfPresent([String].self, forKey: .pendingDeletionPaths) ?? []
        resolvedOwners = try container.decodeIfPresent([String: String].self, forKey: .resolvedOwners) ?? [:]
    }
}

enum RepoCount {
    static func text(_ count: Int) -> String {
        count == 1 ? "1 repo" : "\(count) repos"
    }
}
