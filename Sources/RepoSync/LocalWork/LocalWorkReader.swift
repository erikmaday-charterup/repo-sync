import Foundation

enum LocalWorkReader {
    private static let countCommits = ["rev-list", "--count"]
    private static let notOnAnyRemote = ["--not", "--remotes"]
    private static let commitCheck = ["cat-file", "-e"]
    private static let commitSuffix = "^{commit}"
    private static let remoteBranchNames = ["for-each-ref", "--format=%(refname:lstrip=2)", LocalBranches.remoteRefsPrefix]
    private static let timeout: TimeInterval = 20
    private static let countFailureReason = "Couldn't count the commits"

    static func commitsOffRemotes(tip: String, in repo: URL, excluding heads: [String] = []) async -> Int? {
        var known: [String] = []
        for head in heads where await commitExists(head, in: repo) { known.append(head) }
        let result = await Git.run(countCommits + [tip] + notOnAnyRemote + known, in: repo, timeout: timeout)
        guard result.ok else { return nil }
        return Int(result.trimmed)
    }

    static func branchWork(
        repoName: String, repo: URL, listing: LocalBranches.Listing, proofs: [String: MergedProof]
    ) async -> LocalWork {
        switch listing {
        case .unreadable(let reason):
            return LocalWork(items: [], failures: [failure(repoName, repo, reason)])
        case .listed(let branches):
            return await branchWork(repoName: repoName, repo: repo, branches: branches, proofs: proofs)
        }
    }

    private static func branchWork(
        repoName: String, repo: URL, branches: [LocalBranch], proofs: [String: MergedProof]
    ) async -> LocalWork {
        var work = LocalWork()
        var remoteNames: [String]?
        for branch in branches where branch.mayHaveLocalCommits && proofs[branch.name]?.merged != true {
            let heads = branch.state == .gone ? proofs[branch.name]?.mergedHeads ?? [] : []
            guard let count = await commitsOffRemotes(tip: branch.tip, in: repo, excluding: heads) else {
                if work.failures.isEmpty { work.failures.append(failure(repoName, repo, countFailureReason)) }
                continue
            }
            guard count > 0 else { continue }
            if branch.state != .gone, branch.state != .ahead, remoteNames == nil {
                remoteNames = await remoteBranches(in: repo)
            }
            guard let kind = kind(for: branch, count: count, remoteNames: remoteNames) else {
                if work.failures.isEmpty { work.failures.append(failure(repoName, repo, countFailureReason)) }
                continue
            }
            work.items.append(LocalWorkItem(
                repoName: repoName, repoPath: repo.path, folder: repo.path, branch: branch.name,
                worktreeName: nil, kind: kind, lastTouched: branch.tipDate
            ))
        }
        return work
    }

    private static func kind(for branch: LocalBranch, count: Int, remoteNames: [String]?) -> LocalWorkKind? {
        switch branch.state {
        case .gone: return .goneOnGitHub(count)
        case .none, .local:
            guard let remoteNames else { return nil }
            return remoteNames.contains { $0.hasSuffix("/" + branch.name) } ? .commits(count) : .neverPushed(count)
        case .inStep, .behind, .ahead: return .commits(count)
        }
    }

    private static func remoteBranches(in repo: URL) async -> [String]? {
        let result = await Git.run(remoteBranchNames, in: repo, timeout: timeout)
        guard result.ok else { return nil }
        return result.stdout.split(separator: "\n").map(String.init)
    }

    private static func commitExists(_ sha: String, in repo: URL) async -> Bool {
        await Git.run(commitCheck + [sha + commitSuffix], in: repo, timeout: timeout).ok
    }

    private static func failure(_ name: String, _ repo: URL, _ reason: String) -> LocalWorkFailure {
        LocalWorkFailure(name: name, path: repo.path, part: .branches, reason: reason)
    }
}
