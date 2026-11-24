import Foundation

// Statuses are matched by path, since two folders can hold repos with the same name.
enum RepoStatuses {
    static func byPath(_ statuses: [RepoStatus]) -> [String: RepoStatus] {
        Dictionary(statuses.map { (RepoPaths.key($0.path), $0) }, uniquingKeysWith: { first, _ in first })
    }

    static func status(at path: String, in statuses: [RepoStatus]) -> RepoStatus? {
        byPath(statuses)[RepoPaths.key(path)]
    }

    static func pruned(_ statuses: [RepoStatus], keeping repos: [RepoRef]) -> [RepoStatus] {
        let kept = Set(repos.map { RepoPaths.key($0.url.path) })
        return statuses.filter { kept.contains(RepoPaths.key($0.path)) }
    }

    static func sorted(_ statuses: [RepoStatus]) -> [RepoStatus] {
        statuses.sorted {
            let order = $0.name.localizedCaseInsensitiveCompare($1.name)
            return order == .orderedSame ? RepoPaths.key($0.path) < RepoPaths.key($1.path) : order == .orderedAscending
        }
    }
}
