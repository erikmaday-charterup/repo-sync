import Foundation

struct OrgFolder: Codable, Equatable, Identifiable {
    let owner: String
    var folderPath: String
    var enabled: Bool
    // An org that was only synced before the update must not start cloning every repo it has.
    var clones: Bool = true
    // Folders still holding this org's repos after its folder changed, so they keep syncing and are never cloned again.
    var leftIn: [String] = []

    var id: String { owner.lowercased() }
}

extension OrgFolder {
    private enum CodingKeys: String, CodingKey {
        case owner, folderPath, enabled, clones, leftIn
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        owner = try container.decode(String.self, forKey: .owner)
        folderPath = try container.decode(String.self, forKey: .folderPath)
        enabled = try container.decode(Bool.self, forKey: .enabled)
        clones = try container.decodeIfPresent(Bool.self, forKey: .clones) ?? true
        leftIn = try container.decodeIfPresent([String].self, forKey: .leftIn) ?? []
    }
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
        let enabled = orgs.filter(\.enabled)
        let paths = enabled.map(\.folderPath) + (other.flatMap { $0.enabled ? [$0.folderPath] : nil } ?? []) + enabled.flatMap(\.leftIn)
        for path in paths where !result.contains(path) { result.append(path) }
        return result
    }

    // Folders that differ only by case or a trailing slash count once.
    var distinctFolderCount: Int { Set(folders.map(RepoPaths.key)).count }

    func syncs(owner: String, inFolder folder: String) -> Bool {
        if let org = orgs.first(where: { $0.owner.caseInsensitiveCompare(owner) == .orderedSame }) {
            return org.enabled
        }
        guard let other = other else { return false }
        return other.enabled && RepoPaths.key(other.folderPath) == RepoPaths.key(folder)
    }

    // The folders a row shows and can change: each ticked org's own folder and the ticked other-repos folder.
    var rowFolders: [String] {
        var seen = Set<String>()
        let paths = orgs.filter(\.enabled).map(\.folderPath) + (other.flatMap { $0.enabled ? [$0.folderPath] : nil } ?? [])
        return paths.filter { seen.insert(RepoPaths.key($0)).inserted }
    }

    // `missing` holds folder keys. A missing left folder isn't here: no row can choose it again, so its org's row offers to forget it.
    func missingRowFolders(_ missing: Set<String>) -> [String] {
        rowFolders.filter { missing.contains(RepoPaths.key($0)) }
    }

    func cloneTargets() -> [OrgFolder] {
        orgs.filter { $0.enabled && $0.clones }
    }
}
