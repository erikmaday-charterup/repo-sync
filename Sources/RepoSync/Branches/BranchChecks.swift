import Foundation

enum BranchChecks {
    // Only a pull request merged into the default branch counts; one that has the tip proves the branch, one that lacks it means commits never pushed.
    static func verdict(pulls: [BranchCheck.Pull], defaultBranch: String) -> BranchVerdict {
        let merged = pulls.filter { $0.ref.state == .merged && $0.ref.base == defaultBranch }
        if let proof = merged.first(where: \.containsTip) { return .mergedInPullRequest(proof.ref.number) }
        return merged.isEmpty ? .notMerged : .neverPushed
    }

    static func pulls(_ refs: [PullRequestRef], tip: String, in repo: URL) async -> [BranchCheck.Pull] {
        var pulls: [BranchCheck.Pull] = []
        for ref in refs {
            let contains = ref.headSHA == tip ? true : await isBehind(tip, ref.headSHA, in: repo)
            pulls.append(BranchCheck.Pull(ref: ref, containsTip: contains))
        }
        return pulls
    }

    static func isBehind(_ tip: String, _ head: String, in repo: URL) async -> Bool {
        guard await Git.run(["cat-file", "-e", "\(head)^{commit}"], in: repo, timeout: 10).ok else { return false }
        return await Git.run(["merge-base", "--is-ancestor", tip, head], in: repo, timeout: 10).ok
    }
}

enum BranchAskName {
    private static let originPrefix = LocalBranches.remoteRefsPrefix + "origin/"

    // The tracked name on origin, else the branch's own when it tracks nothing, another remote, or the default branch.
    static func name(for branch: LocalBranch, defaultBranch: String) -> String {
        guard branch.upstream.hasPrefix(originPrefix) else { return branch.name }
        let tracked = String(branch.upstream.dropFirst(originPrefix.count))
        return tracked.isEmpty || tracked == defaultBranch ? branch.name : tracked
    }
}

struct BranchCheck: Codable, Equatable {
    struct Pull: Codable, Equatable {
        let ref: PullRequestRef
        let containsTip: Bool
    }

    static let mergedAfter: TimeInterval = 24 * 60 * 60
    // Under an hour, so an hourly sync never skips a turn.
    static let otherAfter: TimeInterval = 50 * 60

    let tip: String
    let askedAs: String
    let checked: Date
    let pulls: [Pull]

    func isDue(now: Date) -> Bool {
        let provesTip = pulls.contains { $0.ref.state == .merged && $0.containsTip }
        return now.timeIntervalSince(checked) >= (provesTip ? Self.mergedAfter : Self.otherAfter)
    }
}

enum BranchCheckCache {
    private static let keySeparator = "\n"

    static func key(repoPath: String, branch: String) -> String {
        RepoPaths.key(repoPath) + keySeparator + branch
    }

    static func key(_ branch: LeftoverBranch) -> String {
        key(repoPath: branch.repoPath, branch: branch.name)
    }

    // A due answer is still returned; due only means it is asked again at the next sync.
    static func check(repoPath: String, branch: String, tip: String, in cache: [String: BranchCheck]) -> BranchCheck? {
        guard let saved = cache[key(repoPath: repoPath, branch: branch)], saved.tip == tip else { return nil }
        return saved
    }

    static func check(for branch: LeftoverBranch, in cache: [String: BranchCheck]) -> BranchCheck? {
        check(repoPath: branch.repoPath, branch: branch.name, tip: branch.tip, in: cache).flatMap { $0.askedAs == branch.upstream ? $0 : nil }
    }

    static func check(repoPath: String, for branch: LocalBranch, defaultBranch: String, in cache: [String: BranchCheck]) -> BranchCheck? {
        check(repoPath: repoPath, branch: branch.name, tip: branch.tip, in: cache).flatMap {
            $0.askedAs == BranchAskName.name(for: branch, defaultBranch: defaultBranch) ? $0 : nil
        }
    }

    static func pruned(_ cache: [String: BranchCheck], keeping branches: [LeftoverBranch]) -> [String: BranchCheck] {
        let tips = Dictionary(branches.map { (key($0), $0.tip) }, uniquingKeysWith: { first, _ in first })
        return cache.filter { tips[$0.key] == $0.value.tip }
    }

    // Unlisted worktrees could hide a checked-out branch, so nothing in that repo is deletable or settled.
    static func settled(
        _ branches: [LeftoverBranch], defaultBranch: String, worktreesListed: Bool, cache: [String: BranchCheck], failedTips: [String: String]
    ) -> [LeftoverBranch] {
        branches.map { branch in
            var settled = branch
            if !worktreesListed {
                if branch.verdict.isDeletable { settled.verdict = .notChecked }
                return settled
            }
            guard branch.verdict == .notChecked else { return settled }
            if let saved = check(for: branch, in: cache) {
                settled.verdict = BranchChecks.verdict(pulls: saved.pulls, defaultBranch: defaultBranch)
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
