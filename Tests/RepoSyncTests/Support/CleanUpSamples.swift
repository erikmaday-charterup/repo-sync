import Foundation
@testable import RepoSync

extension WorktreeDetails {
    static func sample(repo: String = "api", branch: String = "fix/rate-limits", ignored: [String] = [], inspected: Bool = true) -> WorktreeDetails {
        WorktreeDetails(
            repoName: repo, repoPath: "/code/\(repo)", worktree: Worktree(path: "/code/\(repo)-worktree", branch: branch, head: "abc"), changes: [],
            ignored: ignored, hasSubmodules: false, headIsKept: true, lastCommit: nil, driveConnected: true, readError: nil, inspected: inspected
        )
    }
}

extension CleanUpItem {
    static func sample(
        _ branch: String? = "fix/rate-limits", repo: String = "api", path: String? = nil, tip: String = "abc", folder: WorktreeDetails? = nil, missingEntry: WorktreeDetails? = nil,
        reason: CleanUpReason = .mergedInto("main"), startsTicked: Bool = false, unmerged: Int = 0, onlyHere: Int = 0,
        isUnmergedCounted: Bool = true, isOnlyHereCounted: Bool = true, isAnswered: Bool = true
    ) -> CleanUpItem {
        CleanUpItem(
            repoName: repo, repoPath: path ?? "/code/\(repo)", branch: branch, tip: tip, tracking: nil, folder: folder, missingEntry: missingEntry, reason: reason,
            startsTicked: startsTicked, unmergedCommits: unmerged, onlyHereCommits: onlyHere, lastMoved: nil,
            isUnmergedCounted: isUnmergedCounted, isOnlyHereCounted: isOnlyHereCounted, isAnswered: isAnswered
        )
    }
}
