import Foundation

enum ArchivedRepos {
    // Marks follow what the listings say; a repo whose owner wasn't listed this run, or that its listing doesn't hold, keeps what it had,
    // and so does a known repo this run didn't find, like one in a folder that is briefly missing.
    static func updated(_ archived: Set<String>, repos: [RepoRef], listings: [String: [GitHubRepo]], known: Set<String>?) -> Set<String> {
        let byOwner = Dictionary(listings.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { first, _ in first })
        let found = Set(repos.compactMap { repo -> String? in
            let key = RepoPaths.key(repo.url.path)
            let name = repo.renamedTo ?? repo.githubName
            guard let listed = byOwner[repo.owner.lowercased()]?.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else {
                return archived.contains(key) ? key : nil
            }
            return listed.archived ? key : nil
        })
        let scannedKeys = Set(repos.map { RepoPaths.key($0.url.path) })
        let knownKeys = Set((known ?? []).map(RepoPaths.key))
        return found.union(archived.filter { !scannedKeys.contains($0) && knownKeys.contains($0) })
    }

    // Excluded repos keep their marks but get no History line.
    static func newlyArchived(before: Set<String>, after: Set<String>, repos: [RepoRef]) -> [String] {
        repos.filter { repo in
            let key = RepoPaths.key(repo.url.path)
            return !repo.excluded && after.contains(key) && !before.contains(key)
        }.map(\.name).sorted()
    }
}

enum GitHubMoves {
    // A note for each repo, excluded ones aside, whose rename or move on GitHub is new since `before`. A repo whose folder moved since
    // `before` is matched by its owner and GitHub name.
    static func notes(before: [RepoRef], after: [RepoRef]) -> [String] {
        let byPath = Dictionary(before.map { (RepoPaths.key($0.url.path), $0) }, uniquingKeysWith: { first, _ in first })
        let byIdentity = Dictionary(before.map { (identity($0), $0) }, uniquingKeysWith: { first, _ in first })
        return after.filter { !$0.excluded }.flatMap { repo -> [String] in
            let old = byPath[RepoPaths.key(repo.url.path)] ?? byIdentity[identity(repo)]
            let renamed = repo.renamedTo.flatMap { $0 == old?.renamedTo ? nil : GitHubChangeCopy.renamedNote(repo.name, to: $0) }
            let moved = repo.movedTo.flatMap { $0 == old?.movedTo ? nil : GitHubChangeCopy.movedNote(repo.name, to: $0) }
            return [renamed, moved].compactMap { $0 }
        }
    }

    private static let identitySeparator = "/"

    private static func identity(_ repo: RepoRef) -> String {
        repo.owner.lowercased() + identitySeparator + repo.githubName.lowercased()
    }
}

struct GitHubChange: Equatable {
    var archived = false
    var renamedTo: String?
    var movedTo: String?

    var isEmpty: Bool { !archived && renamedTo == nil && movedTo == nil }

    var status: String {
        if let movedTo { return GitHubChangeCopy.movedStatus(to: movedTo) }
        if let renamedTo { return GitHubChangeCopy.renamedStatus(to: renamedTo) }
        return GitHubChangeCopy.archivedStatus
    }
}

extension AppModel {
    // By RepoPaths.key(path); only repos GitHub has something to say about.
    var githubChanges: [String: GitHubChange] {
        Dictionary(repos.compactMap { repo -> (String, GitHubChange)? in
            let key = RepoPaths.key(repo.url.path)
            let change = GitHubChange(archived: archivedPaths.contains(key), renamedTo: repo.renamedTo, movedTo: repo.movedTo)
            return change.isEmpty ? nil : (key, change)
        }, uniquingKeysWith: { first, _ in first })
    }
}

enum GitHubChangeCopy {
    static let archivedStatus = "Archived on GitHub"
    static let useNewAddress = "Use the new address"

    static func renamedStatus(to name: String) -> String { "Renamed to \(name) on GitHub" }
    static func movedStatus(to owner: String) -> String { "Moved to \(owner) on GitHub" }
    static let archivedScopeTitle = "Archived"
    static let archivedNote = "Archived on GitHub, so nothing new arrives. The folders stay on this Mac until you delete them."

    static func archivedNote(_ name: String) -> String {
        "\(name) was archived on GitHub."
    }

    static func renamedNote(_ name: String, to newName: String) -> String {
        "\(name) was renamed to \(newName) on GitHub."
    }

    static func movedNote(_ name: String, to owner: String) -> String {
        "\(name) moved to \(owner) on GitHub."
    }
}
