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

enum GitHubChangeCopy {
    static func archivedNote(_ name: String) -> String {
        "\(name) was archived on GitHub."
    }
}
