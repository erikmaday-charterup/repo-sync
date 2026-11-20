import Foundation

enum WorktreeChanges: Equatable {
    case driveNotConnected
    case folderGone
    case unreadable(String)
    case clean
    case files(Int)

    init(_ details: WorktreeDetails) {
        if !details.driveConnected {
            self = .driveNotConnected
        } else if details.worktree.prunable {
            self = .folderGone
        } else if let error = details.readError {
            self = .unreadable(error)
        } else if details.changes.isEmpty {
            self = .clean
        } else {
            self = .files(details.changes.count)
        }
    }

    var text: String {
        switch self {
        case .driveNotConnected: return "Drive not connected"
        case .folderGone: return WorktreeRemoval.folderGone
        case .unreadable: return "Couldn't read"
        case .clean: return "Clean"
        case .files(let count): return count == 1 ? "1 file" : "\(count) files"
        }
    }

    var sortRank: Int {
        switch self {
        case .clean: return 0
        case .files(let count): return count
        case .unreadable: return Int.max - 2
        case .driveNotConnected: return Int.max - 1
        case .folderGone: return Int.max
        }
    }
}

enum WorktreeListing {
    static func matches(_ details: WorktreeDetails, query: String) -> Bool {
        let needle = query.trimmingCharacters(in: .whitespaces)
        guard !needle.isEmpty else { return true }
        return details.repoName.localizedCaseInsensitiveContains(needle)
            || details.worktree.branch.localizedCaseInsensitiveContains(needle)
            || details.worktree.path.abbreviatingHome.localizedCaseInsensitiveContains(needle)
    }

    // Matches what `cleanUpStale` can clear: entries on an unmounted drive are left alone.
    static func staleCount(_ all: [WorktreeDetails]) -> Int {
        all.filter { $0.worktree.prunable && $0.driveConnected }.count
    }

    static func footer(shown: Int, all: [WorktreeDetails]) -> String {
        let repos = Set(all.map(\.repoPath)).count
        let total = all.count
        let noun = total == 1 ? "worktree" : "worktrees"
        var text = shown == total
            ? "\(total) \(noun) in \(repos) \(repos == 1 ? "repo" : "repos")"
            : "Showing \(shown) of \(total) \(noun)"
        let stale = staleCount(all)
        if stale > 0 { text += " · \(stale == 1 ? "1 folder is" : "\(stale) folders are") gone" }
        return text
    }

    static func cleanUpTitle(stale: Int) -> String {
        "Clean up \(stale) stale \(stale == 1 ? "entry" : "entries")"
    }
}
