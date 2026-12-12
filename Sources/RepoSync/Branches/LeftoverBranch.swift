import Foundation

enum BranchVerdict: Equatable {
    case checkedOut, inWorktree, hasStash
    case mergedIntoDefault(String)
    case mergedInPullRequest(Int)
    case neverPushed, notMerged
    case couldNotCheck
    case notChecked

    var isDeletable: Bool {
        switch self {
        case .mergedIntoDefault, .mergedInPullRequest: return true
        case .checkedOut, .inWorktree, .hasStash, .neverPushed, .notMerged, .couldNotCheck, .notChecked: return false
        }
    }
}

struct LeftoverBranch: Equatable, Identifiable {
    let repoName: String
    let repoPath: String
    let name: String
    let upstream: String
    let tip: String
    var verdict: BranchVerdict

    var id: String { repoPath + "\n" + name }
}

enum BranchCopy {
    private static let shortCommitLength = 7

    static func status(_ verdict: BranchVerdict) -> String {
        switch verdict {
        case .checkedOut: return "Checked out here"
        case .inWorktree: return "Open in a worktree"
        case .hasStash: return "Has stashed changes"
        case .mergedIntoDefault(let branch): return "Merged into \(branch)"
        case .mergedInPullRequest(let number): return "Merged in #\(number)"
        case .neverPushed: return "Has commits that were never pushed"
        case .notMerged: return "Not merged"
        case .couldNotCheck: return "Couldn't check with GitHub"
        case .notChecked: return "Checks at the next sync"
        }
    }

    static func shortCommit(_ id: String) -> String {
        String(id.prefix(shortCommitLength))
    }
}
