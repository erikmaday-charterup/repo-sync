import Foundation

// A transferred repo keeps its old owner in `origin`; GitHub's redirect tells us the current one.
enum OwnerResolver {
    static func candidates(local: [RepoRef], listings: [String: [GitHubRepo]], cached: [String: String]) -> [RepoRef] {
        let cachedByKey = keyed(cached)
        let listedOwners = Dictionary(
            listings.values.flatMap { $0 }.map { ($0.name.lowercased(), [$0.owner.lowercased()]) },
            uniquingKeysWith: { $0 + $1 }
        )
        return local.filter { repo in
            guard let owners = listedOwners[repo.name.lowercased()] else { return false }
            let known = cachedByKey[RepoPaths.key(repo.url.path)] ?? repo.owner
            return !owners.contains(known.lowercased())
        }
    }

    static func resolve(_ candidates: [RepoRef], lookup: (String, String) async throws -> String) async -> [String: String] {
        var resolved: [String: String] = [:]
        for repo in candidates {
            guard let fullName = try? await lookup(repo.owner, repo.name),
                  let owner = fullName.split(separator: "/").first, fullName.contains("/") else { continue }
            resolved[RepoPaths.key(repo.url.path)] = String(owner)
        }
        return resolved
    }

    static func merge(cached: [String: String], resolved: [String: String]) -> [String: String] {
        keyed(cached).merging(keyed(resolved)) { _, new in new }
    }

    private static func keyed(_ owners: [String: String]) -> [String: String] {
        Dictionary(owners.map { (RepoPaths.key($0.key), $0.value) }, uniquingKeysWith: { first, _ in first })
    }
}
