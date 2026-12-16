import Foundation

enum CleanUpOutcome: Equatable {
    // Nil when the item was only a folder.
    case deleted(DeletedBranch?)
    case changed
    // The folder went, but its branch couldn't, with why.
    case folderOnly(String)
    case failed(String)
}

enum CleanUpReread {
    case item(CleanUpItem)
    case notListed
    case unreadable(String)
}

// Deletes one item. A folder can't be brought back, so everything that could stop the branch is checked, and its commit saved, before the folder goes.
enum CleanUpRunner {
    static func run(_ shown: CleanUpItem, reread: () async -> CleanUpReread) async -> CleanUpOutcome {
        // Nobody has seen what's in a folder that was never checked, so there is nothing to compare it with.
        guard shown.folder?.inspected != false else { return .changed }
        switch await reread() {
        case .notListed: return .changed
        case .unreadable(let reason): return .failed(reason)
        case .item(let fresh): return CleanUpRules.isAsShown(fresh, shown) ? await delete(fresh) : .changed
        }
    }

    private static func delete(_ item: CleanUpItem) async -> CleanUpOutcome {
        guard let branch = item.branch else { return await deleteFolder(item) }
        let repo = URL(fileURLWithPath: item.repoPath)
        guard let saved = await DeletedBranches.keep(branch: branch, tip: item.tip, repoName: item.repoName, repo: repo, now: Date()) else {
            return .failed(ActionSummary.commitNotSaved)
        }
        if let problem = await removeFolder(of: item) {
            await DeletedBranches.forget(saved)
            return problem
        }
        let outcome = await BranchDelete.delete(branch, tip: item.tip, repo: repo)
        if outcome == .deleted { return .deleted(saved) }
        // git can fail with the branch already gone, and then the saved commit is all that's left of it.
        switch await isThere(branch, in: repo) {
        case true?: await DeletedBranches.forget(saved)
        case false?: return .deleted(saved)
        case nil: break
        }
        if item.folder != nil { return .folderOnly(ActionSummary.whyNotDeleted(outcome)) }
        if case .failed(let reason) = outcome { return .failed(reason) }
        return .changed
    }

    private static func deleteFolder(_ item: CleanUpItem) async -> CleanUpOutcome {
        switch await removeFolder(of: item) {
        case nil, .folderOnly?: return .deleted(nil)
        case let problem?: return problem
        }
    }

    // Nil once the folder, and git's entry for one that was already gone, are out of the branch's way.
    private static func removeFolder(of item: CleanUpItem) async -> CleanUpOutcome? {
        if let entry = item.missingEntry {
            switch await WorktreeActions.clearEntry(entry) {
            case .cleared: break
            case .changed, .keptCommits: return .changed
            case .failed(let reason): return .failed(reason)
            }
        }
        guard let folder = item.folder else { return nil }
        switch await WorktreeActions.remove(confirmed: folder, allowsForce: false) {
        case .removed: return nil
        case .changed: return .changed
        case .failed(let reason): return FolderCheck.of(folder.worktree.path) == .gone ? .folderOnly(reason) : .failed(reason)
        }
    }

    // Nil when git couldn't say.
    private static func isThere(_ branch: String, in repo: URL) async -> Bool? {
        guard case .listed(let branches) = await LocalBranches.list(in: repo) else { return nil }
        return branches.contains { $0.name == branch }
    }
}
