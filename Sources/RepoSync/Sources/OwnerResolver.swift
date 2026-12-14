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
    // GitHub was asked while the owner's listing didn't hold the repo and named nothing new.
    var askedWhileUnlisted = false
    // An owner that isn't configured; `owner` stays the origin's so a build that doesn't know this field keeps syncing the repo there.
    var movedOwner: String?

    var current: String { movedOwner ?? owner }

    // A different repo at the path, like a fork cloned where a transferred repo was, names another owner in its origin.
    func applies(to originOwner: String) -> Bool {
        origin.map { $0.caseInsensitiveCompare(originOwner) == .orderedSame } ?? true
    }
}

extension ResolvedOwner {
    private enum CodingKeys: String, CodingKey {
        case owner, origin, checked, name, askedWhileUnlisted, movedOwner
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
            name: try container.decodeIfPresent(String.self, forKey: .name),
            askedWhileUnlisted: try container.decodeIfPresent(Bool.self, forKey: .askedWhileUnlisted) ?? false,
            movedOwner: try container.decodeIfPresent(String.self, forKey: .movedOwner)
        )
    }
}

// A transferred repo keeps its old owner in `origin`; GitHub's redirect tells us the current one.
enum OwnerResolver {
    // Looked up when a listing names it under an owner other than its known one (any owner, after a move to an unconfigured org), unless checked against them all.
    static func candidates(local: [RepoRef], listings: [String: [GitHubRepo]], cached: [String: ResolvedOwner]) -> [RepoRef] {
        let cachedByKey = RepoPaths.keyed(cached)
        let listedOwners = owners(in: listings)
        return local.filter { repo in
            guard let owners = listedOwners[repo.githubName.lowercased()] else { return false }
            let entry = cachedByKey[RepoPaths.key(repo.url.path)].flatMap { $0.applies(to: repo.owner) ? $0 : nil }
            let known = entry?.owner ?? repo.owner
            guard entry?.movedOwner != nil || !owners.contains(known.lowercased()) else { return false }
            return entry.map { !Set(owners).isSubset(of: $0.checked) } ?? true
        }
    }

    // Looked up when its current owner's listing worked and holds neither its GitHub name nor the name it was last resolved to,
    // unless it was already asked about with nothing new while that listing didn't hold it.
    static func renameCandidates(local: [RepoRef], listings: [String: [GitHubRepo]], cached: [String: ResolvedOwner]) -> [RepoRef] {
        let cachedByKey = RepoPaths.keyed(cached)
        let namesByOwner = listedNames(in: listings)
        return local.filter { repo in
            let entry = applying(cachedByKey, to: repo)
            guard let listed = namesByOwner[(entry?.current ?? repo.owner).lowercased()] else { return false }
            guard !listed.contains(repo.githubName.lowercased()), !(entry?.name.map { listed.contains($0.lowercased()) } ?? false) else { return false }
            return entry.map { $0.name != nil || !$0.askedWhileUnlisted } ?? true
        }
    }

    // A lookup that finds nothing new (GitHub can't find the repo, or names it as before) is saved too, with no `name`: `checked` keeps it
    // from being asked again as a transfer and `askedWhileUnlisted` as a rename. `unconfirmed` holds the repos whose lookup failed any other way.
    static func resolve(
        _ candidates: [RepoRef], listings: [String: [GitHubRepo]], cached: [String: ResolvedOwner] = [:], configured: Set<String>,
        lookup: (String, String) async throws -> String
    ) async -> (resolved: [String: ResolvedOwner], unconfirmed: [RepoRef]) {
        let listedOwners = owners(in: listings)
        let namesByOwner = listedNames(in: listings)
        let cachedByKey = RepoPaths.keyed(cached)
        let configuredKeys = Set(configured.map { $0.lowercased() })
        var resolved: [String: ResolvedOwner] = [:]
        var unconfirmed: [RepoRef] = []
        for repo in candidates {
            let checked = listedOwners[repo.githubName.lowercased()] ?? []
            let key = RepoPaths.key(repo.url.path)
            let owner = applying(cachedByKey, to: repo)?.current ?? repo.owner
            let unlisted = namesByOwner[owner.lowercased()].map { !$0.contains(repo.githubName.lowercased()) } ?? false
            let fullName: String
            do {
                fullName = try await lookup(repo.owner, repo.githubName)
            } catch GitHubError.notFound {
                resolved[key] = unchanged(repo, owner: owner, configured: configuredKeys, checked: checked, unlisted: unlisted)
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
            if parts[0].caseInsensitiveCompare(owner) == .orderedSame, !renamed {
                resolved[key] = unchanged(repo, owner: owner, configured: configuredKeys, checked: checked, unlisted: unlisted)
            } else {
                let unlistedThere = namesByOwner[parts[0].lowercased()].map { !$0.contains(repo.githubName.lowercased()) } ?? false
                resolved[key] = entry(
                    repo, owner: parts[0], configured: configuredKeys, checked: checked, name: renamed ? parts[1] : nil,
                    askedWhileUnlisted: !renamed && unlistedThere
                )
            }
        }
        return (resolved, unconfirmed)
    }

    // The saved owner goes in `checked` except after a move to an unconfigured org, so that org's listing or the origin's (a move back) asks again.
    private static func unchanged(_ repo: RepoRef, owner: String, configured: Set<String>, checked: [String], unlisted: Bool) -> ResolvedOwner {
        let saved = entry(repo, owner: owner, configured: configured, checked: checked, askedWhileUnlisted: unlisted)
        let key = saved.owner.lowercased()
        guard saved.movedOwner == nil, !checked.contains(key) else { return saved }
        return entry(repo, owner: owner, configured: configured, checked: checked + [key], askedWhileUnlisted: unlisted)
    }

    private static func entry(
        _ repo: RepoRef, owner: String, configured: Set<String>, checked: [String], name: String? = nil, askedWhileUnlisted: Bool = false
    ) -> ResolvedOwner {
        let unconfigured = owner.caseInsensitiveCompare(repo.owner) != .orderedSame && !configured.contains(owner.lowercased())
        return ResolvedOwner(
            owner: unconfigured ? repo.owner : owner, origin: repo.owner, checked: checked, name: name, askedWhileUnlisted: askedWhileUnlisted,
            movedOwner: unconfigured ? owner : nil
        )
    }

    private static func applying(_ cachedByKey: [String: ResolvedOwner], to repo: RepoRef) -> ResolvedOwner? {
        cachedByKey[RepoPaths.key(repo.url.path)].flatMap { $0.applies(to: repo.owner) ? $0 : nil }
    }

    // Lowercased names each lowercased owner's listing holds.
    private static func listedNames(in listings: [String: [GitHubRepo]]) -> [String: Set<String>] {
        Dictionary(listings.map { ($0.key.lowercased(), Set($0.value.map { $0.name.lowercased() })) }, uniquingKeysWith: { $0.union($1) })
    }

    static func merge(cached: [String: ResolvedOwner], resolved: [String: ResolvedOwner]) -> [String: ResolvedOwner] {
        RepoPaths.keyed(cached).merging(RepoPaths.keyed(resolved)) { _, new in new }
    }

    // Lowercased owners listing each lowercased name.
    private static func owners(in listings: [String: [GitHubRepo]]) -> [String: [String]] {
        Dictionary(listings.values.flatMap { $0 }.map { ($0.name.lowercased(), [$0.owner.lowercased()]) }, uniquingKeysWith: { $0 + $1 })
    }
}
