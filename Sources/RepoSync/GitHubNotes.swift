import Foundation

enum ArchivedRepos {
    // Marks follow what the listings say; a repo whose owner wasn't listed this run, or that its listing doesn't hold, keeps what it had.
    static func updated(_ archived: Set<String>, repos: [RepoRef], listings: [String: [GitHubRepo]]) -> Set<String> {
        let byOwner = Dictionary(listings.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { first, _ in first })
        return Set(repos.compactMap { repo -> String? in
            let key = RepoPaths.key(repo.url.path)
            let name = repo.renamedTo ?? repo.githubName
            guard let listed = byOwner[repo.owner.lowercased()]?.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else {
                return archived.contains(key) ? key : nil
            }
            return listed.archived ? key : nil
        })
    }

    static func newlyArchived(before: Set<String>, after: Set<String>, repos: [RepoRef]) -> [String] {
        repos.filter { repo in
            let key = RepoPaths.key(repo.url.path)
            return after.contains(key) && !before.contains(key)
        }.map(\.name).sorted()
    }
}

enum GitHubMoves {
    // A note for each repo whose rename or move on GitHub is new since `before`.
    static func notes(before: [RepoRef], after: [RepoRef]) -> [String] {
        let previous = Dictionary(before.map { (RepoPaths.key($0.url.path), $0) }, uniquingKeysWith: { first, _ in first })
        return after.flatMap { repo -> [String] in
            let old = previous[RepoPaths.key(repo.url.path)]
            let renamed = repo.renamedTo.flatMap { $0 == old?.renamedTo ? nil : GitHubChangeCopy.renamedNote(repo.name, to: $0) }
            let moved = repo.movedTo.flatMap { $0 == old?.movedTo ? nil : GitHubChangeCopy.movedNote(repo.name, to: $0) }
            return [renamed, moved].compactMap { $0 }
        }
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
    static func archivedScope(_ count: Int) -> String { "Archived \(count)" }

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
