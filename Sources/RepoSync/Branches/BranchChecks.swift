import Foundation

enum BranchChecks {
    // Only a merged pull request's own commits count, so a tip beyond every one of them is never called merged.
    static func verdict(tip: String, pulls: [PullRequestRef], isBehind: (String, String) async -> Bool) async -> BranchVerdict {
        let mergedPulls = pulls.filter(\.merged)
        guard !mergedPulls.isEmpty else { return .notMerged }
        if let exact = mergedPulls.first(where: { $0.headSHA == tip }) { return .mergedInPullRequest(exact.number) }
        for pull in mergedPulls where await isBehind(tip, pull.headSHA) {
            return .mergedInPullRequest(pull.number)
        }
        return .neverPushed
    }

    static func mergedHeads(_ pulls: [PullRequestRef]) -> [String] {
        pulls.filter(\.merged).map(\.headSHA)
    }

    static func isBehind(_ tip: String, _ head: String, in repo: URL) async -> Bool {
        guard await Git.run(["cat-file", "-e", "\(head)^{commit}"], in: repo, timeout: 10).ok else { return false }
        return await Git.run(["merge-base", "--is-ancestor", tip, head], in: repo, timeout: 10).ok
    }
}

enum SavedVerdict: Codable, Equatable {
    case merged(Int), neverPushed, notMerged

    init?(_ verdict: BranchVerdict) {
        switch verdict {
        case .mergedInPullRequest(let number): self = .merged(number)
        case .neverPushed: self = .neverPushed
        case .notMerged: self = .notMerged
        case .checkedOut, .inWorktree, .hasStash, .mergedIntoDefault, .couldNotCheck, .notChecked: return nil
        }
    }

    var verdict: BranchVerdict {
        switch self {
        case .merged(let number): return .mergedInPullRequest(number)
        case .neverPushed: return .neverPushed
        case .notMerged: return .notMerged
        }
    }
}

struct BranchCheck: Codable, Equatable {
    let tip: String
    let verdict: SavedVerdict
    let checked: Date
    var mergedHeads: [String]? = nil
}

enum BranchCheckCache {
    static let recheckAfter: TimeInterval = 24 * 60 * 60
    private static let keySeparator = "\n"

    static func key(repoPath: String, branch: String) -> String {
        RepoPaths.key(repoPath) + keySeparator + branch
    }

    static func key(_ branch: LeftoverBranch) -> String {
        key(repoPath: branch.repoPath, branch: branch.name)
    }

    // The saved verdict, when it is for this tip and still good: merged for ever, the other two for a day.
    static func verdict(for branch: LeftoverBranch, in cache: [String: BranchCheck], now: Date) -> BranchVerdict? {
        guard let saved = cache[key(branch)], saved.tip == branch.tip else { return nil }
        if case .merged = saved.verdict { return saved.verdict.verdict }
        return now.timeIntervalSince(saved.checked) < recheckAfter ? saved.verdict.verdict : nil
    }

    static func pruned(_ cache: [String: BranchCheck], keeping branches: [LeftoverBranch]) -> [String: BranchCheck] {
        let tips = Dictionary(branches.map { (key($0), $0.tip) }, uniquingKeysWith: { first, _ in first })
        return cache.filter { tips[$0.key] == $0.value.tip }
    }

    // Unlisted worktrees could hide a checked-out branch, so nothing in that repo is deletable or settled.
    static func settled(
        _ branches: [LeftoverBranch], worktreesListed: Bool, cache: [String: BranchCheck], failedTips: [String: String], now: Date
    ) -> [LeftoverBranch] {
        branches.map { branch in
            var settled = branch
            if !worktreesListed {
                if branch.verdict.isDeletable { settled.verdict = .notChecked }
                return settled
            }
            guard branch.verdict == .notChecked else { return settled }
            if let saved = verdict(for: branch, in: cache, now: now) {
                settled.verdict = saved
            } else if failedTips[key(branch)] == branch.tip {
                settled.verdict = .couldNotCheck
            }
            return settled
        }
    }
}

struct BranchCheckStore {
    static let fileName = "branch-checks.json"
    let url: URL

    func load() -> [String: BranchCheck] {
        guard let data = try? Data(contentsOf: url), let cache = try? JSONDecoder().decode([String: BranchCheck].self, from: data) else { return [:] }
        return cache
    }

    func save(_ cache: [String: BranchCheck]) {
        if let data = try? JSONEncoder().encode(cache) {
            try? data.write(to: url, options: .atomic)
        }
    }
}
