import Foundation

enum CleanUpCopy {
    static func reason(_ reason: CleanUpReason) -> String {
        switch reason {
        case .checkedOut: return "Checked out in its main folder"
        case .rebasing: return WorktreeRemoval.rebasing
        case .rebaseUnknown: return WorktreeRemoval.rebaseUnknown
        case .changedFiles(let count): return LocalWorkCopy.plural(count, "changed file")
        case .locked: return "Worktree is locked"
        case .driveNotConnected: return WorktreeAbsence.driveNotConnected(drive: nil).text
        case .folderUnreadable: return "Couldn't read its folder"
        case .hasSubmodules: return "Its folder has submodules"
        case .holdsRepo: return WorktreeRemoval.holdsRepo
        case .inSeveralFolders(let count): return "Checked out in \(LocalWorkCopy.plural(count, "folder"))"
        case .stashed: return "Has stashed changes"
        case .openPullRequest(let number): return "#\(number) is open"
        case .folderNotChecked: return "Its folder hasn't been checked"
        case .mergedInto(let branch): return "Merged into \(branch)"
        case .mergedInPullRequest(let number): return "Merged in #\(number)"
        case .sameChanges(let branch): return "Same changes are on \(branch)"
        case .notAskedYet: return "Checks at the next sync"
        case .onlyHere(let count): return "\(LocalWorkCopy.plural(count, "commit")) only on this Mac"
        case .couldNotAsk: return "Couldn't check with GitHub"
        case .mergedElsewhere(let number, let base, let defaultBranch): return "#\(number) merged into \(base), not \(defaultBranch)"
        case .closedUnmerged(let number): return "#\(number) was closed, not merged"
        case .notMerged: return "Not merged"
        case .noBranch: return "No branch"
        }
    }
}
