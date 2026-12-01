import Foundation

// The one check that tells a drive that isn't connected from a folder that's gone; the Worktrees tab, Remove worktree and Restore all read it.
enum WorktreeAbsence: Equatable {
    case driveNotConnected(drive: String?)
    case folderGone

    init?(_ details: WorktreeDetails) {
        if !details.driveConnected {
            self = .driveNotConnected(drive: WorktreeActions.volumeName(of: details.worktree.path))
        } else if details.worktree.prunable {
            self = .folderGone
        } else {
            return nil
        }
    }

    static func of(_ key: WorktreeKey, in all: [WorktreeDetails]) -> WorktreeAbsence? {
        WorktreeListing.entry(key, in: all).flatMap(WorktreeAbsence.init)
    }

    static func of(_ mode: RestoreMode, repoPath: String, in all: [WorktreeDetails]) -> WorktreeAbsence? {
        guard case .inWorktree(_, let path) = mode else { return nil }
        return of(WorktreeKey(repoPath: repoPath, path: path), in: all)
    }

    var text: String {
        switch self {
        case .driveNotConnected: return "Drive not connected"
        case .folderGone: return WorktreeRemoval.folderGone
        }
    }
}

enum WorktreeChanges: Equatable {
    case driveNotConnected
    case folderGone
    case notChecked
    case unreadable(String)
    case clean
    case files(Int)

    init(_ details: WorktreeDetails) {
        if let absence = WorktreeAbsence(details) {
            self = absence == .folderGone ? .folderGone : .driveNotConnected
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
        case .driveNotConnected: return WorktreeAbsence.driveNotConnected(drive: nil).text
        case .folderGone: return WorktreeAbsence.folderGone.text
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

    // Only a folder gone from a connected drive; one on a drive that isn't plugged in is only away, and git keeps a locked entry.
    static func canClear(_ details: WorktreeDetails) -> Bool {
        WorktreeAbsence(details) == .folderGone && details.worktree.locked == nil
    }

    static func staleCount(_ all: [WorktreeDetails]) -> Int {
        all.filter(canClear).count
    }

    static func entry(_ key: WorktreeKey, in all: [WorktreeDetails]) -> WorktreeDetails? {
        all.first { $0.key == key }
    }

    static func singlePath<Key: Hashable>(_ paths: Set<Key>) -> Key? {
        paths.count == 1 ? paths.first : nil
    }

    // Only a worktree still shown can be the target; the selection may hold ones a filter has hidden.
    static func singlePath<Key: Hashable>(_ paths: Set<Key>, among shown: [Key]) -> Key? {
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
