import Foundation

enum UpstreamState: Equatable { case none, local, inStep, behind, ahead, gone }

struct LocalBranch: Equatable {
    let name: String
    let tip: String
    let upstream: String
    let state: UpstreamState
    let tipDate: Date?

    var mayHaveLocalCommits: Bool {
        guard upstream.hasPrefix(LocalBranches.remoteRefsPrefix) else { return true }
        return state != .inStep && state != .behind
    }

    // GitHub had it once and no longer does.
    func isGoneFromGitHub(defaultBranch: String) -> Bool {
        state == .gone && upstream.hasPrefix(BranchAskName.originPrefix) && name != defaultBranch
    }
}

enum LocalBranches {
    enum Listing: Equatable { case listed([LocalBranch]), unreadable(String) }

    // A ref name can't contain control characters, so the unit separator splits fields safely.
    private static let fieldSeparator: Character = "\u{1F}"
    // for-each-ref takes the separator as a hex escape.
    private static let formatSeparator = String(format: "%%%02x", Int(fieldSeparator.asciiValue ?? 0))
    private static let format = [
        "%(refname:lstrip=2)", "%(objectname)", "%(upstream)", "%(upstream:track)", "%(committerdate:unix)",
    ].joined(separator: formatSeparator)
    private static let fieldCount = 5
    static let remoteRefsPrefix = "refs/remotes/"
    static let localRefsPrefix = "refs/heads/"
    private static let goneTrack = "[gone]"
    private static let aheadMarker = "ahead"
    private static let behindMarker = "behind"
    private static let timedOutReason = "Timed out"

    // A full ref's branch, without its remote's name.
    static func shortName(ofRef ref: String) -> String {
        guard ref.hasPrefix(remoteRefsPrefix) else { return ref.hasPrefix(localRefsPrefix) ? String(ref.dropFirst(localRefsPrefix.count)) : ref }
        return String(ref.dropFirst(remoteRefsPrefix.count).drop { $0 != "/" }.dropFirst())
    }

    static func list(in repo: URL) async -> Listing {
        let result = await Git.run(["for-each-ref", "--format=\(format)", localRefsPrefix], in: repo, timeout: 10)
        if result.timedOut { return .unreadable(timedOutReason) }
        guard result.ok else { return .unreadable(SyncEngine.firstLine(result.stderr)) }
        return listing(from: result.stdout)
    }

    static func listing(from output: String) -> Listing {
        var branches: [LocalBranch] = []
        for line in output.split(separator: "\n") {
            guard let branch = parse(String(line)) else { return .unreadable(LocalWorkCopy.branchUnreadable) }
            branches.append(branch)
        }
        return .listed(branches)
    }

    private static func parse(_ line: String) -> LocalBranch? {
        let fields = line.split(separator: fieldSeparator, omittingEmptySubsequences: false).map(String.init)
        guard fields.count == fieldCount, !fields[0].isEmpty, !fields[1].isEmpty else { return nil }
        let tipDate = TimeInterval(fields[4]).map { Date(timeIntervalSince1970: $0) }
        return LocalBranch(name: fields[0], tip: fields[1], upstream: fields[2], state: state(upstream: fields[2], track: fields[3]), tipDate: tipDate)
    }

    private static func state(upstream: String, track: String) -> UpstreamState {
        if upstream.isEmpty { return .none }
        if upstream.hasPrefix(localRefsPrefix) { return .local }
        if track == goneTrack { return .gone }
        if track.contains(aheadMarker) { return .ahead }
        if track.contains(behindMarker) { return .behind }
        return .inStep
    }
}
