import Foundation

enum LeftoverBranches {
    // A ref name can't contain control characters, so the unit separator splits fields safely.
    private static let fieldSeparator: Character = "\u{1F}"
    // for-each-ref takes the separator as a hex escape.
    private static let formatSeparator = String(format: "%%%02x", Int(fieldSeparator.asciiValue ?? 0))
    private static let format = ["%(refname:lstrip=2)", "%(objectname)", "%(upstream)", "%(upstream:track)"].joined(separator: formatSeparator)
    private static let remotePrefix = "refs/remotes/origin/"
    private static let goneTrack = "[gone]"

    static func read(
        repoName: String, repo: URL, defaultBranch: String, worktrees: [Worktree], stashedBranches: Set<String>
    ) async -> [LeftoverBranch] {
        let listing = await Git.run(["for-each-ref", "--format=\(format)", "refs/heads"], in: repo, timeout: 10)
        guard listing.ok else { return [] }
        let candidates = listing.stdout.split(separator: "\n").compactMap { parse(String($0), defaultBranch: defaultBranch) }
        guard !candidates.isEmpty else { return [] }

        let ownPath = repo.resolvingSymlinksInPath().path
        let checkedOut = Set(worktrees.filter { URL(fileURLWithPath: $0.path).resolvingSymlinksInPath().path == ownPath }.map(\.branch))
        let linked = Set(worktrees.filter { URL(fileURLWithPath: $0.path).resolvingSymlinksInPath().path != ownPath }.map(\.branch))
        let defaultTip = await Git.run(["rev-parse", "--verify", "--quiet", "\(remotePrefix)\(defaultBranch)^{commit}"], in: repo, timeout: 10)

        var found: [LeftoverBranch] = []
        for candidate in candidates {
            let verdict: BranchVerdict
            if checkedOut.contains(candidate.name) {
                verdict = .checkedOut
            } else if linked.contains(candidate.name) {
                verdict = .inWorktree
            } else if stashedBranches.contains(candidate.name) {
                verdict = .hasStash
            } else if defaultTip.ok, await isAncestor(candidate.tip, of: "\(remotePrefix)\(defaultBranch)", in: repo) {
                verdict = .mergedIntoDefault(defaultBranch)
            } else {
                verdict = .notChecked
            }
            found.append(LeftoverBranch(
                repoName: repoName, repoPath: repo.path, name: candidate.name, upstream: candidate.upstream, tip: candidate.tip, verdict: verdict
            ))
        }
        return found
    }

    private static func parse(_ line: String, defaultBranch: String) -> (name: String, upstream: String, tip: String)? {
        let fields = line.split(separator: fieldSeparator, omittingEmptySubsequences: false).map(String.init)
        guard fields.count == 4, fields[3] == goneTrack, fields[2].hasPrefix(remotePrefix), fields[0] != defaultBranch else { return nil }
        let upstream = String(fields[2].dropFirst(remotePrefix.count))
        guard !fields[0].isEmpty, !fields[1].isEmpty, !upstream.isEmpty else { return nil }
        return (fields[0], upstream, fields[1])
    }

    private static func isAncestor(_ tip: String, of ref: String, in repo: URL) async -> Bool {
        await Git.run(["merge-base", "--is-ancestor", tip, ref], in: repo, timeout: 10).ok
    }
}
