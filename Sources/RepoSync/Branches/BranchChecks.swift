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

    static func isBehind(_ tip: String, _ head: String, in repo: URL) async -> Bool {
        guard await Git.run(["cat-file", "-e", "\(head)^{commit}"], in: repo, timeout: 10).ok else { return false }
        return await Git.run(["merge-base", "--is-ancestor", tip, head], in: repo, timeout: 10).ok
    }
}
