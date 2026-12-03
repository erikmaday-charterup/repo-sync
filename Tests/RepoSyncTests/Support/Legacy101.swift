import Foundation
@testable import RepoSync

// How 1.0.1 decodes state.json, kept here so a new state file is checked against the decoder an older version runs.
struct LegacyPersistedState: Decodable {
    var lastSync: Date?
    var statuses: [RepoStatus]
    var access: AccessState
    var accessChecked: Date?
    var knownRepos: Set<String>?
    var pendingDeletions: [String] = []

    private enum CodingKeys: String, CodingKey {
        case lastSync, statuses, access, accessChecked, knownRepos, pendingDeletions
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        lastSync = try container.decodeIfPresent(Date.self, forKey: .lastSync)
        statuses = try container.decode([RepoStatus].self, forKey: .statuses)
        access = try container.decode(AccessState.self, forKey: .access)
        accessChecked = try container.decodeIfPresent(Date.self, forKey: .accessChecked)
        knownRepos = try container.decodeIfPresent(Set<String>.self, forKey: .knownRepos)
        pendingDeletions = try container.decodeIfPresent([String].self, forKey: .pendingDeletions) ?? []
    }
}

struct LegacyClonePlan: Equatable {
    let toClone: [GitHubRepo]
    let deleted: Set<String>
}

// 1.0.1's clone planner, copied from `git show v1.0.1:Sources/RepoSync/ClonePlanner.swift` with only the type names changed.
enum LegacyClonePlanner {
    static func plan(orgRepos: [GitHubRepo], present: Set<String>, known: Set<String>?, excluded: Set<String>) -> LegacyClonePlan {
        let orgKeys = RepoName.keys(orgRepos.map(\.name))
        let presentKeys = RepoName.keys(present)
        let excludedKeys = RepoName.keys(excluded)
        let deleted = (known ?? []).filter { name in
            let key = RepoName.key(name)
            return orgKeys.contains(key) && !presentKeys.contains(key) && !excludedKeys.contains(key)
        }
        let deletedKeys = RepoName.keys(deleted)

        var seen = Set<String>()
        let toClone = orgRepos.filter { repo in
            let key = RepoName.key(repo.name)
            return !presentKeys.contains(key)
                && !excludedKeys.contains(key)
                && !repo.archived
                && !deletedKeys.contains(key)
                && seen.insert(key).inserted
        }
        return LegacyClonePlan(toClone: toClone, deleted: deleted)
    }
}
