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
    static let originPrefix = LocalBranches.remoteRefsPrefix + "origin/"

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
    // GitHub no longer had the branch when it was asked.
    let wasGone: Bool
    let checked: Date
    let pulls: [Pull]

    // Merged pull requests stay merged, whatever happens to the branch after. An open one can still change.
    var isSettled: Bool {
        pulls.contains { $0.ref.state == .merged && $0.containsTip } && !pulls.contains { $0.ref.state == .open }
    }

    func isDue(now: Date) -> Bool {
        now.timeIntervalSince(checked) >= (isSettled ? Self.mergedAfter : Self.otherAfter)
    }
}

enum BranchCheckCache {
    private static let keySeparator = "\n"

    static func key(repoPath: String, branch: String) -> String {
        RepoPaths.key(repoPath) + keySeparator + branch
    }

    // Each branch's commit by its key, with the repo's path worked out once.
    static func tips(of branches: [LocalBranch], repoPath: String) -> [String: String] {
        let start = RepoPaths.key(repoPath) + keySeparator
        return Dictionary(branches.map { (start + $0.name, $0.tip) }, uniquingKeysWith: { first, _ in first })
    }

    // A due answer is still returned; due only means it is asked again at the next sync.
    static func check(repoPath: String, branch: String, tip: String, in cache: [String: BranchCheck]) -> BranchCheck? {
        guard let saved = cache[key(repoPath: repoPath, branch: branch)], saved.tip == tip else { return nil }
        return saved
    }

    // A pull request can merge just as its branch is deleted, so an answer from before the branch went only counts when it already proves it.
    static func check(
        repoPath: String, branch: String, tip: String, askedAs name: String, isGone: Bool, in cache: [String: BranchCheck]
    ) -> BranchCheck? {
        guard let saved = check(repoPath: repoPath, branch: branch, tip: tip, in: cache), saved.askedAs == name,
              !isGone || saved.wasGone || saved.isSettled else { return nil }
        return saved
    }

    static func check(repoPath: String, for branch: LocalBranch, defaultBranch: String, in cache: [String: BranchCheck]) -> BranchCheck? {
        check(
            repoPath: repoPath, branch: branch.name, tip: branch.tip, askedAs: BranchAskName.name(for: branch, defaultBranch: defaultBranch),
            isGone: branch.state == .gone, in: cache
        )
    }

    static func pruned(_ cache: [String: BranchCheck], keeping tips: [String: String]) -> [String: BranchCheck] {
        cache.filter { tips[$0.key] == $0.value.tip }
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
            // A leftover is one GitHub no longer has.
            if let saved = check(repoPath: branch.repoPath, branch: branch.name, tip: branch.tip, askedAs: branch.askName, isGone: true, in: cache) {
                settled.verdict = BranchChecks.verdict(pulls: saved.pulls, defaultBranch: defaultBranch)
            } else if failedTips[key(repoPath: branch.repoPath, branch: branch.name)] == branch.tip {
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
