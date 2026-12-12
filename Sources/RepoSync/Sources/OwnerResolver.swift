import Foundation

// A path's owner as GitHub's redirect named it, with the owner its origin named then and the listing owners it was checked against.
struct ResolvedOwner: Codable, Equatable {
    let owner: String
    // nil for an entry saved before origins were kept, which applies to whatever repo is at the path.
    var origin: String?
    // Lowercased.
    var checked: [String] = []
    // The repo's current name on GitHub, when it differs from the one asked for.
    var name: String?

    // A different repo at the path, like a fork cloned where a transferred repo was, names another owner in its origin.
    func applies(to originOwner: String) -> Bool {
        origin.map { $0.caseInsensitiveCompare(originOwner) == .orderedSame } ?? true
    }
}

extension ResolvedOwner {
    private enum CodingKeys: String, CodingKey {
        case owner, origin, checked, name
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
            checked: try container.decodeIfPresent([String].self, forKey: .checked) ?? [],
            name: try container.decodeIfPresent(String.self, forKey: .name)
        )
    }
}

// A transferred repo keeps its old owner in `origin`; GitHub's redirect tells us the current one.
enum OwnerResolver {
    // A repo is looked up when an owner listing its name isn't its known owner, unless it was already checked against every such owner.
    static func candidates(local: [RepoRef], listings: [String: [GitHubRepo]], cached: [String: ResolvedOwner]) -> [RepoRef] {
        let cachedByKey = RepoPaths.keyed(cached)
        let listedOwners = owners(in: listings)
        return local.filter { repo in
            guard let owners = listedOwners[repo.githubName.lowercased()] else { return false }
            let entry = cachedByKey[RepoPaths.key(repo.url.path)].flatMap { $0.applies(to: repo.owner) ? $0 : nil }
            let known = entry?.owner ?? repo.owner
            guard !owners.contains(known.lowercased()) else { return false }
            return entry.map { !Set(owners).isSubset(of: $0.checked) } ?? true
        }
    }

    // Looked up when its own owner's listing worked and holds neither its GitHub name nor the name it was last resolved to,
    // unless it is already known to belong to another owner or was already asked about with nothing new.
    static func renameCandidates(local: [RepoRef], listings: [String: [GitHubRepo]], cached: [String: ResolvedOwner]) -> [RepoRef] {
        let cachedByKey = RepoPaths.keyed(cached)
        let namesByOwner = Dictionary(listings.map { ($0.key.lowercased(), Set($0.value.map { $0.name.lowercased() })) }, uniquingKeysWith: { $0.union($1) })
        return local.filter { repo in
            let owner = repo.owner.lowercased()
            guard let listed = namesByOwner[owner] else { return false }
            let entry = cachedByKey[RepoPaths.key(repo.url.path)].flatMap { $0.applies(to: repo.owner) ? $0 : nil }
            guard !listed.contains(repo.githubName.lowercased()), !(entry?.name.map { listed.contains($0.lowercased()) } ?? false) else { return false }
            guard let entry else { return true }
            guard entry.owner.lowercased() == owner else { return false }
            return entry.name != nil || !entry.checked.contains(owner)
        }
    }

    // A lookup that finds nothing new (GitHub can't find the repo, or names it as before) is saved too, with no `name` and the
    // repo's own owner in `checked`, so it isn't asked again. `unconfirmed` holds the repos whose lookup failed any other way.
    static func resolve(
        _ candidates: [RepoRef], listings: [String: [GitHubRepo]], lookup: (String, String) async throws -> String
    ) async -> (resolved: [String: ResolvedOwner], unconfirmed: [RepoRef]) {
        let listedOwners = owners(in: listings)
        var resolved: [String: ResolvedOwner] = [:]
        var unconfirmed: [RepoRef] = []
        for repo in candidates {
            let checked = listedOwners[repo.githubName.lowercased()] ?? []
            let key = RepoPaths.key(repo.url.path)
            let fullName: String
            do {
                fullName = try await lookup(repo.owner, repo.githubName)
            } catch GitHubError.notFound {
                resolved[key] = unchanged(repo, checked: checked)
                continue
            } catch {
                unconfirmed.append(repo)
                continue
            }
            let parts = fullName.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else {
                unconfirmed.append(repo)
                continue
            }
            let renamed = parts[1].caseInsensitiveCompare(repo.githubName) != .orderedSame
            if parts[0].caseInsensitiveCompare(repo.owner) == .orderedSame, !renamed {
                resolved[key] = unchanged(repo, checked: checked)
            } else {
                resolved[key] = ResolvedOwner(owner: parts[0], origin: repo.owner, checked: checked, name: renamed ? parts[1] : nil)
            }
        }
        return (resolved, unconfirmed)
    }

    private static func unchanged(_ repo: RepoRef, checked: [String]) -> ResolvedOwner {
        let owner = repo.owner.lowercased()
        return ResolvedOwner(owner: repo.owner, origin: repo.owner, checked: checked.contains(owner) ? checked : checked + [owner])
    }

    static func merge(cached: [String: ResolvedOwner], resolved: [String: ResolvedOwner]) -> [String: ResolvedOwner] {
        RepoPaths.keyed(cached).merging(RepoPaths.keyed(resolved)) { _, new in new }
    }

    // Lowercased owners listing each lowercased name.
    private static func owners(in listings: [String: [GitHubRepo]]) -> [String: [String]] {
        Dictionary(listings.values.flatMap { $0 }.map { ($0.name.lowercased(), [$0.owner.lowercased()]) }, uniquingKeysWith: { $0 + $1 })
    }
}
