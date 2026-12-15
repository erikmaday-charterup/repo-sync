import Foundation

// What the menu lists under Not pulled: a row per repo, or one line for an org whose every repo failed the same access check.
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
    static func rows(_ statuses: [RepoStatus], owners: [String: String], orgs: [String]) -> [NotPulledRow] {
        let owner = { (status: RepoStatus) in owners[RepoPaths.key(status.path)]?.lowercased() }
        var seen = Set<String>()
        let lines = orgs.filter { seen.insert($0.lowercased()).inserted }.compactMap { org -> NotPulledRow? in
            let reasons = statuses.filter { owner($0) == org.lowercased() }.map { status -> String? in
                if case .failed(let reason) = status.outcome { return reason } else { return nil }
            }
            guard let reason = reasons.first ?? nil, accessReasons.contains(reason), reasons.allSatisfy({ $0 == reason }) else { return nil }
            return .org(owner: org, count: reasons.count, reason: reason)
        }
        let grouped = Set(lines.map(\.id))
        let rest = statuses.filter { status in
            status.outcome.needsAttention && !(owner(status).map { grouped.contains("org:" + $0) } ?? false)
        }
        return lines + rest.map(NotPulledRow.repo)
    }

    static func count(_ count: Int) -> String {
        count == 1 ? "1 repo not pulled" : "\(count) repos not pulled"
    }
}
