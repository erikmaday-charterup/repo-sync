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
