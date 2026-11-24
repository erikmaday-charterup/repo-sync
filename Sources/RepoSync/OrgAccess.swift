import Foundation

enum OrgProblem: Equatable {
    case ssoRequired(URL?)
    case accessRefused(String)
    case unreachable
}

struct AccessCheck: Equatable {
    // The org row's lowercased owner, or nil for the repos outside every org row.
    let group: String?
    let repo: RepoRef
    let state: AccessState
}

struct AccessReport: Equatable {
    let orgs: Set<String>
    let checks: [AccessCheck]

    var allFailed: Bool { !checks.contains { $0.state.isWorking } }

    // One working org keeps the whole check working; the failing ones show on their own rows.
    var overall: AccessState { guidingCheck?.state ?? .unknown }

    var guidingCheck: AccessCheck? { checks.first { $0.state.isWorking } ?? checks.first }

    var problems: [String: OrgProblem] {
        var result: [String: OrgProblem] = [:]
        for check in checks {
            guard let group = check.group, let problem = OrgAccess.problem(for: check.state) else { continue }
            result[group] = problem
        }
        return result
    }

    func blocks(_ repo: RepoRef) -> Bool {
        let group = OrgAccess.group(of: repo.owner, orgs: orgs)
        return checks.first { $0.group == group }.map { !$0.state.isWorking } ?? false
    }

    func blocks(org owner: String) -> Bool {
        checks.first { $0.group == owner.lowercased() }.map { !$0.state.isWorking } ?? false
    }
}

enum OrgAccess {
    static func group(of owner: String, orgs: Set<String>) -> String? {
        let key = owner.lowercased()
        return orgs.contains(key) ? key : nil
    }

    // One repo per org row, in row order, then one for the repos outside every row.
    static func repoPerGroup(_ repos: [RepoRef], orgs: [String]) -> [(group: String?, repo: RepoRef)] {
        let keys = Set(orgs.map { $0.lowercased() })
        var firstRepo: [String: RepoRef] = [:]
        var other: RepoRef?
        for repo in repos {
            if let group = group(of: repo.owner, orgs: keys) {
                if firstRepo[group] == nil { firstRepo[group] = repo }
            } else if other == nil {
                other = repo
            }
        }
        var seen = Set<String>()
        let ordered = orgs.map { $0.lowercased() }.filter { seen.insert($0).inserted }
        let picked: [(group: String?, repo: RepoRef)] = ordered.compactMap { key in firstRepo[key].map { (key, $0) } }
        return picked + (other.map { [(nil, $0)] } ?? [])
    }

    static func problem(for state: AccessState) -> OrgProblem? {
        switch state {
        case .unknown, .working: return nil
        case .refused(let detail): return .accessRefused(detail)
        case .unreachable: return .unreachable
        }
    }

    static func problem(listing error: Error, description: String) -> OrgProblem {
        if case GitHubError.ssoRequired(let url) = error { return .ssoRequired(url) }
        if error is URLError { return .unreachable }
        return .accessRefused(description)
    }

    // An org with a repo here is judged by git's access check, plus single sign-on from its listing; one without lets its listing stand in.
    static func updated(
        previous: [String: OrgProblem],
        orgs: [String],
        access: AccessReport?,
        listing: CloneStepResult?
    ) -> [String: OrgProblem] {
        let listed = Set(listing?.listings.keys.map { $0.lowercased() } ?? [])
        var result: [String: OrgProblem] = [:]
        for key in Set(orgs.map { $0.lowercased() }) {
            let listingProblem = listing?.listingProblems[key]
            let listingTried = listed.contains(key) || listingProblem != nil
            if let check = access?.checks.first(where: { $0.group == key }) {
                // git and gh log in separately, so a working git check says nothing about gh's single sign-on.
                let singleSignOn = listingTried ? listingProblem : previous[key]
                if let problem = problem(for: check.state) {
                    result[key] = problem
                } else if case .ssoRequired = singleSignOn {
                    result[key] = singleSignOn
                }
            } else if let listingProblem {
                result[key] = listingProblem
            } else if !listed.contains(key) {
                result[key] = previous[key]
            }
        }
        return result
    }
}
