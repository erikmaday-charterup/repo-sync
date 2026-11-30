import Foundation

// A path's owner as GitHub's redirect named it, with the owner its origin named then and the listing owners it was checked against.
struct ResolvedOwner: Codable, Equatable {
    let owner: String
    // nil for an entry saved before origins were kept, which applies to whatever repo is at the path.
    var origin: String?
    // Lowercased.
    var checked: [String] = []

    // A different repo at the path, like a fork cloned where a transferred repo was, names another owner in its origin.
    func applies(to originOwner: String) -> Bool {
        origin.map { $0.caseInsensitiveCompare(originOwner) == .orderedSame } ?? true
    }
}

extension ResolvedOwner {
    private enum CodingKeys: String, CodingKey {
        case owner, origin, checked
    }

    // Older builds saved the owner alone.
    init(from decoder: Decoder) throws {
        if let owner = try? decoder.singleValueContainer().decode(String.self) {
            self.init(owner: owner)
            return
        }
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            owner: try container.decode(String.self, forKey: .owner),
            origin: try container.decodeIfPresent(String.self, forKey: .origin),
            checked: try container.decodeIfPresent([String].self, forKey: .checked) ?? []
        )
    }
}

// A transferred repo keeps its old owner in `origin`; GitHub's redirect tells us the current one.
enum OwnerResolver {
    // A repo is looked up when an owner listing its name isn't its known owner, unless it was already checked against every such owner.
    static func candidates(local: [RepoRef], listings: [String: [GitHubRepo]], cached: [String: ResolvedOwner]) -> [RepoRef] {
        let cachedByKey = keyed(cached)
        let listedOwners = owners(in: listings)
        return local.filter { repo in
            guard let owners = listedOwners[repo.name.lowercased()] else { return false }
            let entry = cachedByKey[RepoPaths.key(repo.url.path)].flatMap { $0.applies(to: repo.owner) ? $0 : nil }
            let known = entry?.owner ?? repo.owner
            guard !owners.contains(known.lowercased()) else { return false }
            return entry.map { !Set(owners).isSubset(of: $0.checked) } ?? true
        }
    }

    static func resolve(
        _ candidates: [RepoRef], listings: [String: [GitHubRepo]], lookup: (String, String) async throws -> String
    ) async -> [String: ResolvedOwner] {
        let listedOwners = owners(in: listings)
        var resolved: [String: ResolvedOwner] = [:]
        for repo in candidates {
            guard let fullName = try? await lookup(repo.owner, repo.name),
                  let owner = fullName.split(separator: "/").first, fullName.contains("/") else { continue }
            resolved[RepoPaths.key(repo.url.path)] = ResolvedOwner(
                owner: String(owner), origin: repo.owner, checked: listedOwners[repo.name.lowercased()] ?? []
            )
        }
        return resolved
    }

    static func merge(cached: [String: ResolvedOwner], resolved: [String: ResolvedOwner]) -> [String: ResolvedOwner] {
        keyed(cached).merging(keyed(resolved)) { _, new in new }
    }

    // Lowercased owners listing each lowercased name.
    private static func owners(in listings: [String: [GitHubRepo]]) -> [String: [String]] {
        Dictionary(listings.values.flatMap { $0 }.map { ($0.name.lowercased(), [$0.owner.lowercased()]) }, uniquingKeysWith: { $0 + $1 })
    }

    private static func keyed(_ owners: [String: ResolvedOwner]) -> [String: ResolvedOwner] {
        Dictionary(owners.map { (RepoPaths.key($0.key), $0.value) }, uniquingKeysWith: { first, _ in first })
    }
}
