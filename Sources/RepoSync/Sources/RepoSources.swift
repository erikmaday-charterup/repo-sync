import Foundation

struct OrgFolder: Codable, Equatable, Identifiable {
    let owner: String
    var folderPath: String
    var enabled: Bool

    var id: String { owner.lowercased() }
}

struct OtherRepos: Codable, Equatable {
    var enabled: Bool
    var folderPath: String
}

struct RepoSources: Codable, Equatable {
    var orgs: [OrgFolder]
    var other: OtherRepos?

    var folders: [String] {
        var result: [String] = []
        let paths = orgs.filter(\.enabled).map(\.folderPath) + (other.flatMap { $0.enabled ? [$0.folderPath] : nil } ?? [])
        for path in paths where !result.contains(path) { result.append(path) }
        return result
    }

    func syncs(owner: String, inFolder folder: String) -> Bool {
        if let org = orgs.first(where: { $0.owner.caseInsensitiveCompare(owner) == .orderedSame }) {
            return org.enabled
        }
        guard let other = other else { return false }
        return other.enabled && RepoPaths.key(other.folderPath) == RepoPaths.key(folder)
    }

    func cloneTargets() -> [OrgFolder] {
        orgs.filter(\.enabled)
    }
}
