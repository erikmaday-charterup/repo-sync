import Foundation

// What the readers found for one branch, or for a folder on no branch. Anything not filled in reads as unknown.
struct CleanUpFacts {
    let branch: String?
    let defaultBranch: String
    // Nil when it has none, or the folder is gone for good.
    var folder: WorktreeDetails?
    // How many folders have the branch checked out; `folder` is the one shown.
    var folderCount = 0
    var isCheckedOut = false
    var isRebasing = false
    var isRebaseUnknown = false
    var isStashed = false
    // Nil until GitHub has answered about this commit.
    var pulls: [BranchCheck.Pull]?
    var hasAskFailed = false
    // Nil when git couldn't list the merged branches.
    var isMergedIntoDefault: Bool?
    var hasSameChanges = false
    // Nil when git couldn't count them.
    var onlyHereCommits: Int?
    var isGoneFromGitHub = false
    var isNeverPushed = false
    var lastMoved: Date?

    var openPull: PullRequestRef? { newest { $0.ref.state == .open } }
    var mergedPull: PullRequestRef? { newest { $0.ref.state == .merged && $0.containsTip && $0.ref.base == defaultBranch } }
    var pullMergedElsewhere: PullRequestRef? { newest { $0.ref.state == .merged && $0.containsTip && $0.ref.base != defaultBranch } }

    var closedPull: PullRequestRef? {
        guard let pulls, pulls.allSatisfy({ $0.ref.state == .closed }) else { return nil }
        return newest { _ in true }
    }

    private func newest(_ matches: (BranchCheck.Pull) -> Bool) -> PullRequestRef? {
        pulls?.filter(matches).map(\.ref).max { $0.number < $1.number }
    }
}

enum CleanUpRules {
    static let recentWithin: TimeInterval = 24 * 60 * 60
    private static let longLived: Set<String> = ["main", "master", "develop"]

    static func isLongLived(_ branch: String, defaultBranch: String) -> Bool {
        branch == defaultBranch || longLived.contains(branch)
    }

    static func reason(_ facts: CleanUpFacts) -> CleanUpReason {
        if let reason = reasonWithoutComparing(facts) { return reason }
        if facts.hasSameChanges { return .sameChanges(facts.defaultBranch) }
        return unprovenReason(facts)
    }

    // Nil when only comparing its changes with the default branch's could still prove the branch.
    static func reasonWithoutComparing(_ facts: CleanUpFacts) -> CleanUpReason? {
        if let reason = inUseReason(facts) { return reason }
        if facts.branch != nil, facts.isMergedIntoDefault == nil { return .notCompared(facts.defaultBranch) }
        if let folder = facts.folder, !folder.inspected { return .folderNotChecked }
        guard facts.branch != nil else { return .noBranch }
        if let pull = facts.mergedPull { return .mergedInPullRequest(pull.number) }
        return facts.isMergedIntoDefault == true ? .mergedInto(facts.defaultBranch) : nil
    }

    private static func inUseReason(_ facts: CleanUpFacts) -> CleanUpReason? {
        if facts.isCheckedOut { return .checkedOut }
        if facts.isRebasing || facts.folder?.isRebasing == true { return .rebasing }
        if facts.isRebaseUnknown || facts.folder?.isRebaseUnknown == true { return .rebaseUnknown }
        if let reason = facts.folder.flatMap(folderReason) { return reason }
        if facts.folderCount > 1 { return .inSeveralFolders(facts.folderCount) }
        if facts.isStashed { return .stashed }
        return facts.openPull.map { .openPullRequest($0.number) }
    }

    private static func folderReason(_ folder: WorktreeDetails) -> CleanUpReason? {
        if !folder.changes.isEmpty { return .changedFiles(folder.changes.count) }
        if folder.worktree.locked != nil { return .locked }
        switch WorktreeAbsence(folder) {
        case .driveNotConnected: return .driveNotConnected
        case .cantTell, .folderGone: return .folderUnreadable
        case nil: break
        }
        if folder.readError != nil { return .folderUnreadable }
        if folder.hasSubmodules { return .hasSubmodules }
        if folder.keepsUnusedSubmodule { return .keepsUnusedSubmodule }
        return folder.holdsWorktree ? .holdsRepo : nil
    }

    private static func unprovenReason(_ facts: CleanUpFacts) -> CleanUpReason {
        if facts.pulls == nil, !facts.hasAskFailed { return .notAskedYet }
        if let count = facts.onlyHereCommits, count > 0 { return .onlyHere(count) }
        if facts.pulls == nil { return .couldNotAsk }
        if let pull = facts.pullMergedElsewhere {
            return .mergedElsewhere(number: pull.number, base: pull.base, defaultBranch: facts.defaultBranch)
        }
        return facts.closedPull.map { .closedUnmerged($0.number) } ?? .notMerged
    }

    static func startsTicked(_ facts: CleanUpFacts, reason: CleanUpReason, now: Date) -> Bool {
        guard reason.group == .ready, facts.pulls != nil, facts.openPull == nil else { return false }
        guard let lastMoved = facts.lastMoved, now.timeIntervalSince(lastMoved) > recentWithin else { return false }
        guard facts.isGoneFromGitHub || facts.isNeverPushed else { return false }
        if case .sameChanges = reason { return facts.mergedPull != nil }
        return true
    }

    // Whether what the person chose to delete is still what's there: the same commit and folder, no less settled, and no more to lose.
    static func isAsShown(_ fresh: CleanUpItem, _ shown: CleanUpItem) -> Bool {
        let isSettledSince = shown.reason.group == .lookFirst && fresh.reason.group == .ready
        guard fresh.reason.group != .inUse, fresh.reason.group == shown.reason.group || isSettledSince else { return false }
        return fresh.id == shown.id && fresh.tip == shown.tip && hasSameFolder(fresh, shown)
            && fresh.unmergedCommits <= shown.unmergedCommits && fresh.onlyHereCommits <= shown.onlyHereCommits
    }

    private static func hasSameFolder(_ fresh: CleanUpItem, _ shown: CleanUpItem) -> Bool {
        guard fresh.missingEntry?.worktree == shown.missingEntry?.worktree else { return false }
        guard let now = fresh.folder, let before = shown.folder else { return fresh.folder == nil && shown.folder == nil }
        return now.inspected && before.inspected && now.worktree == before.worktree && !WorktreeActions.decisionChanged(from: before, to: now)
    }

    // By repo, then branch, with folders on no branch last.
    static func ordered(_ items: [CleanUpItem]) -> [CleanUpItem] {
        items.sorted { lhs, rhs in
            let byRepo = lhs.repoName.localizedStandardCompare(rhs.repoName)
            if byRepo != .orderedSame { return byRepo == .orderedAscending }
            if lhs.repoPath != rhs.repoPath { return lhs.repoPath < rhs.repoPath }
            if (lhs.branch == nil) != (rhs.branch == nil) { return rhs.branch == nil }
            let byBranch = (lhs.branch ?? "").localizedStandardCompare(rhs.branch ?? "")
            return byBranch == .orderedSame ? lhs.id < rhs.id : byBranch == .orderedAscending
        }
    }
}
