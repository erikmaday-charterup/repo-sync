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
    // What GitHub is asked about it as.
    let askName: String
    let tip: String
    var verdict: BranchVerdict

    var id: String { Self.id(repoPath: repoPath, name: name) }

    static func id(repoPath: String, name: String) -> String {
        repoPath + "\n" + name
    }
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

    static let delete = "Delete"

    static func deleteLabel(_ branch: String, repo: String) -> String {
        "Delete \(branch) in \(repo)"
    }
    static let confirmNote = "Only the local branches are deleted. Each one's last commit is recorded in History."
    static let emptyTitle = "No leftover branches"
    static let emptyNote = "A branch shows up here after its branch on GitHub is deleted."

    static let scopeTitle = "Branches"

    static func deleteAll(_ count: Int) -> String {
        "Delete \(count) merged"
    }

    static func confirmTitle(_ count: Int) -> String {
        "Delete \(mergedBranches(count))?"
    }

    static func confirmDelete(_ count: Int) -> String {
        "Delete \(branches(count))"
    }

    static func menuRow(_ count: Int) -> String? {
        count > 0 ? "\(mergedBranches(count)) to clean up" : nil
    }

    private static func mergedBranches(_ count: Int) -> String {
        "\(count) merged \(count == 1 ? "branch" : "branches")"
    }

    private static func branches(_ count: Int) -> String {
        "\(count) \(count == 1 ? "branch" : "branches")"
    }

    static func shortCommit(_ id: String) -> String {
        String(id.prefix(shortCommitLength))
    }
}
