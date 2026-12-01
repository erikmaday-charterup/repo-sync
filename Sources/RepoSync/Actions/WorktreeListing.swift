import Foundation

// The one check that tells a drive that isn't connected from a folder that's gone; the Worktrees tab, Remove worktree and Restore all read it.
enum WorktreeAbsence: Equatable {
    case driveNotConnected(drive: String?)
    case folderGone
    // Missing, but Repo Sync can't rule out a share, another drive or a folder it isn't allowed to read.
    case cantTell

    init?(_ details: WorktreeDetails) {
        if !details.driveConnected {
            self = .driveNotConnected(drive: WorktreeActions.volumeName(of: details.worktree.path))
        } else if details.worktree.prunable {
            self = details.folderCheck == .gone ? .folderGone : .cantTell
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
        case .cantTell: return "Folder not found"
        }
    }
}

enum WorktreeChanges: Equatable {
    case driveNotConnected
    case cantTell
    case folderGone
    case notChecked
    case unreadable(String)
    case clean
    case files(Int)

    init(_ details: WorktreeDetails) {
        if let absence = WorktreeAbsence(details) {
            switch absence {
            case .driveNotConnected: self = .driveNotConnected
            case .cantTell: self = .cantTell
            case .folderGone: self = .folderGone
            }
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
        case .cantTell: return WorktreeAbsence.cantTell.text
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
        case .notChecked: return Int.max - 4
        case .unreadable: return Int.max - 3
        case .driveNotConnected: return Int.max - 2
        case .cantTell: return Int.max - 1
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
        WorktreeAbsence(details) == .folderGone && details.worktree.locked == nil && !losesCommits(details)
    }

    // A detached worktree's entry holds the only record of commits no branch keeps, so clearing it would lose them.
    static func losesCommits(_ details: WorktreeDetails) -> Bool {
        details.worktree.branch == WorktreeActions.detached && !details.headIsKept
    }

    static let cantTellHelp = ActionPaneCopy.cantTell

    static func keptCount(_ all: [WorktreeDetails]) -> Int {
        all.filter { WorktreeAbsence($0) == .folderGone && $0.worktree.locked == nil && losesCommits($0) }.count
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
        let gone = all.filter { WorktreeAbsence($0) == .folderGone && $0.worktree.locked == nil }.count
        if gone > 0 { text += " · \(gone == 1 ? "1 folder is" : "\(gone) folders are") gone" }
        return text
    }

    static func notCheckedHelp(folderCount: Int) -> String {
        "Outside your repos \(folderCount > 1 ? "folders" : "folder"), so Repo Sync only looks inside when you remove it"
    }

    static func cleanUpTitle(stale: Int) -> String {
        stale == 1 ? "Clear 1 entry whose folder is gone" : "Clear \(stale) entries whose folders are gone"
    }
}
