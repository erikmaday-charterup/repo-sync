import Foundation

enum CleanUpGroup: CaseIterable { case ready, lookFirst, inUse }

enum CleanUpReason: Equatable {
    case checkedOut, rebasing, rebaseUnknown, changedFiles(Int), locked, driveNotConnected, folderUnreadable, hasSubmodules, holdsRepo
    // git won't remove the folder unless it's forced, which this page never does.
    case keepsUnusedSubmodule
    case inSeveralFolders(Int), stashed, openPullRequest(Int)
    case folderNotChecked
    case mergedInto(String), mergedInPullRequest(Int), sameChanges(String)
    case onlyHere(Int), notAskedYet, couldNotAsk
    case mergedElsewhere(number: Int, base: String, defaultBranch: String)
    case closedUnmerged(Int), notMerged
    // origin's default branch couldn't be read, so nothing could show what deleting would lose.
    case notCompared(String)
    case noBranch

    var group: CleanUpGroup {
        switch self {
        case .checkedOut, .rebasing, .rebaseUnknown, .changedFiles, .locked, .driveNotConnected, .folderUnreadable, .hasSubmodules, .holdsRepo,
             .keepsUnusedSubmodule, .inSeveralFolders, .stashed, .openPullRequest:
            return .inUse
        case .mergedInto, .mergedInPullRequest, .sameChanges:
            return .ready
        case .folderNotChecked, .onlyHere, .notAskedYet, .couldNotAsk, .mergedElsewhere, .closedUnmerged, .notMerged, .notCompared,
             .noBranch:
            return .lookFirst
        }
    }

    // False when git alone keeps it, whatever its pull requests say.
    var dependsOnGitHub: Bool {
        if case .openPullRequest = self { return true }
        return group != .inUse
    }
}

// A branch with its worktree folder, or a folder on no branch.
struct CleanUpItem: Identifiable, Equatable {
    let repoName: String
    let repoPath: String
    let branch: String?
    let tip: String
    // The full ref it tracks.
    let tracking: String?
    let folder: WorktreeDetails?
    // git's leftover entry for a worktree whose folder is gone.
    let missingEntry: WorktreeDetails?
    let reason: CleanUpReason
    let startsTicked: Bool
    let unmergedCommits: Int
    let onlyHereCommits: Int
    let lastMoved: Date?
    // False when git couldn't count them, and then the count above only stands for some.
    var isUnmergedCounted = true
    var isOnlyHereCounted = true

    // A path can't contain a NUL, and a branch name can't start with a slash, so no two items share an id.
    private static let idSeparator = "\u{0}"

    // Its branch, or the folder itself when it's on none.
    var name: String { branch ?? folder?.worktree.folderName ?? "" }

    var canBeTicked: Bool {
        if case .notCompared = reason { return false }
        return reason.group != .inUse
    }

    // Its folder is outside the chosen ones and hasn't been read.
    var needsFolderCheck: Bool { folder?.inspected == false }

    var id: String { repoPath + Self.idSeparator + (branch ?? folder?.worktree.path ?? "") }
}
