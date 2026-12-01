import Foundation

enum WorktreeChanges: Equatable {
    case driveNotConnected
    case folderGone
    case notChecked
    case unreadable(String)
    case clean
    case files(Int)

    init(_ details: WorktreeDetails) {
        if !details.driveConnected {
            self = .driveNotConnected
        } else if details.worktree.prunable {
            self = .folderGone
        } else if !details.inspected {
            self = .notChecked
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
        case .notChecked: return "Not checked"
        case .unreadable: return "Couldn't read"
        case .clean: return "Clean"
        case .files(let count): return count == 1 ? "1 file" : "\(count) files"
        }
    }

    var sortRank: Int {
        switch self {
        case .clean: return 0
        case .files(let count): return count
        case .notChecked: return Int.max - 3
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

    // Mirrors `cleanUpStale`, which skips a whole repo that has any stale entry on an unmounted drive.
    static func staleCount(_ all: [WorktreeDetails]) -> Int {
        let stale = all.filter { $0.worktree.prunable && $0.worktree.locked == nil }
        return Dictionary(grouping: stale, by: \.repoPath).values
            .filter { $0.allSatisfy(\.driveConnected) }
            .reduce(0) { $0 + $1.count }
    }

    static func singlePath(_ paths: Set<String>) -> String? {
        paths.count == 1 ? paths.first : nil
    }

    // Only a worktree still shown can be the target; the selection may hold ones a filter has hidden.
    static func singlePath(_ paths: Set<String>, among shown: [String]) -> String? {
        singlePath(paths.intersection(shown))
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

    static func notCheckedHelp(folderCount: Int) -> String {
        "Outside your repos \(folderCount > 1 ? "folders" : "folder"), so Repo Sync only looks inside when you remove it"
    }

    static func cleanUpTitle(stale: Int) -> String {
        stale == 1 ? "Clear 1 entry whose folder is gone" : "Clear \(stale) entries whose folders are gone"
    }
}
