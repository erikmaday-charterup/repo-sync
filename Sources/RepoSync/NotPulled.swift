import Foundation

// What the menu lists under Not pulled: a row per repo, or one line for the repos of an org that failed its access check.
enum NotPulledRow: Equatable, Identifiable {
    case repo(RepoStatus)
    case org(owner: String, count: Int, reason: String)

    var id: String {
        switch self {
        case .repo(let status): return status.id
        case .org(let owner, _, _): return "org:" + owner.lowercased()
        }
    }

    var isFailed: Bool {
        switch self {
        case .repo(let status): return status.outcome.isFailed
        case .org: return true
        }
    }
}

enum NotPulled {
    private static let accessReasons: Set<String> = [OrgAccess.refusedReason, OrgAccess.unreachableReason]

    // `owners` maps a repo's path key to its owner; `orgs` are the ticked org rows, whose order the lines keep.
    // `refused` are the org keys GitHub refuses. Their repos stay on one line when one of them was synced alone and fared differently.
    static func rows(_ statuses: [RepoStatus], owners: [String: String], orgs: [String], refused: Set<String> = []) -> [NotPulledRow] {
        let owner = { (status: RepoStatus) in owners[RepoPaths.key(status.path)]?.lowercased() }
        var seen = Set<String>()
        let lines = orgs.filter { seen.insert($0.lowercased()).inserted }.compactMap { org -> (row: NotPulledRow, repos: [RepoStatus])? in
            let repos = statuses.filter { owner($0) == org.lowercased() }
            let held = repos.filter { Self.accessReason($0) != nil }
            guard let reason = held.first.flatMap(Self.accessReason) else { return nil }
            if refused.contains(org.lowercased()) {
                return (.org(owner: org, count: held.count, reason: OrgAccess.refusedReason), held)
            }
            guard repos.allSatisfy({ Self.accessReason($0) == reason }) else { return nil }
            return (.org(owner: org, count: repos.count, reason: reason), repos)
        }
        let grouped = Set(lines.flatMap(\.repos).map(\.id))
        let rest = statuses.filter { $0.outcome.needsAttention && !grouped.contains($0.id) }
        return lines.map(\.row) + rest.map(NotPulledRow.repo)
    }

    private static func accessReason(_ status: RepoStatus) -> String? {
        guard case .failed(let reason) = status.outcome, accessReasons.contains(reason) else { return nil }
        return reason
    }

    static func count(_ count: Int) -> String {
        count == 1 ? "1 repo not pulled" : "\(count) repos not pulled"
    }
}
