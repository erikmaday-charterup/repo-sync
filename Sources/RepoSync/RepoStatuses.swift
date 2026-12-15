import Foundation

// Statuses are matched by path, since two folders can hold repos with the same name.
enum RepoStatuses {
    // Every repo failed to reach GitHub, like a lid closed mid-sync: an attempt that didn't reach GitHub, not news about each repo.
    static func allUnreachable(_ outcomes: [RepoOutcome]) -> Bool {
        !outcomes.isEmpty && outcomes.allSatisfy { $0 == .failed(reason: SyncEngine.unreachableReason) }
    }

    static func byPath(_ statuses: [RepoStatus]) -> [String: RepoStatus] {
        Dictionary(statuses.map { (RepoPaths.key($0.path), $0) }, uniquingKeysWith: { first, _ in first })
    }

    // What one repo's sync leaves behind, whether it ran in a whole sync or on its own.
    static func status(of repo: RepoRef, outcome: RepoOutcome, before: RepoStatus?, started: Date, now: Date) -> RepoStatus {
        RepoStatus(
            name: repo.name, path: repo.url.path, outcome: outcome,
            lastPulled: outcome.needsAttention ? before?.lastPulled : now,
            failingSince: FailingSince.date(for: outcome, before: before, now: started)
        )
    }

    // Adds the status when that repo has none yet.
    static func replacing(_ status: RepoStatus, in statuses: [RepoStatus]) -> [RepoStatus] {
        let key = RepoPaths.key(status.path)
        return sorted(statuses.filter { RepoPaths.key($0.path) != key } + [status])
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
