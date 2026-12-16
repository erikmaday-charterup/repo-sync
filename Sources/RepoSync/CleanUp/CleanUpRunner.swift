import Foundation

enum CleanUpOutcome: Equatable {
    // Nil when the item was only a folder.
    case deleted(DeletedBranch?)
    case changed
    // The folder went, but its branch couldn't, with why.
    case folderOnly(String)
    // git took the folder off its list but couldn't delete everything in it, so the branch stayed.
    case filesLeft
    // git stopped while it was deleting the folder, so some of it may be gone.
    case unfinished
    case failed(String)
}

struct CleanUpResult: Equatable {
    let outcome: CleanUpOutcome
    // Set when the branch may be gone although nothing could say so.
    var savedCommit: DeletedBranch?
    // git's own words, for the log.
    var gitSaid: String?
    // The folder stayed because another repo is inside it, which only the search right before a delete can find.
    var foundRepoInside = false

    init(_ outcome: CleanUpOutcome, savedCommit: DeletedBranch? = nil, gitSaid: String? = nil, foundRepoInside: Bool = false) {
        self.outcome = outcome
        self.savedCommit = savedCommit
        self.gitSaid = gitSaid
        self.foundRepoInside = foundRepoInside
    }
}

enum CleanUpReread {
    case item(CleanUpItem)
    case notListed
    case unreadable(String)
}

// Deletes one item. A folder can't be brought back, so everything that could stop the branch is checked, and its commit saved, before the folder goes.
enum CleanUpRunner {
    static func run(_ shown: CleanUpItem, reread: () async -> CleanUpReread) async -> CleanUpResult {
        // Nobody has seen what's in a folder that was never checked, so there is nothing to compare it with.
        guard shown.folder?.inspected != false else { return CleanUpResult(.changed) }
        switch await reread() {
        case .notListed: return CleanUpResult(.changed)
        case .unreadable(let reason): return CleanUpResult(.failed(reason))
        case .item(let fresh): return CleanUpRules.isAsShown(fresh, shown) ? await delete(fresh) : CleanUpResult(.changed)
        }
    }

    private static func delete(_ item: CleanUpItem) async -> CleanUpResult {
        guard let branch = item.branch else { return await removeFolder(of: item) ?? CleanUpResult(.deleted(nil)) }
        let repo = URL(fileURLWithPath: item.repoPath)
        guard let saved = await DeletedBranches.keep(branch: branch, tip: item.tip, repoName: item.repoName, repo: repo, now: Date()) else {
            return CleanUpResult(.failed(ActionSummary.commitNotSaved))
        }
        if let problem = await removeFolder(of: item) {
            await DeletedBranches.forget(saved)
            return problem
        }
        let outcome = await BranchDelete.delete(branch, tip: item.tip, repo: repo)
        if outcome == .deleted { return CleanUpResult(.deleted(saved)) }
        var gitSaid: String?
        if case .refused(let said) = outcome { gitSaid = said }
        // git can fail with the branch already gone, and then the saved commit is all that's left of it.
        switch await isThere(branch, in: repo) {
        case false?: return CleanUpResult(.deleted(saved))
        case nil: return CleanUpResult(branchStayed(ActionSummary.branchUnknown, item), savedCommit: saved, gitSaid: gitSaid)
        case true?: await DeletedBranches.forget(saved)
        }
        if item.folder == nil, outcome == .changed || outcome == .inUse { return CleanUpResult(.changed) }
        return CleanUpResult(branchStayed(ActionSummary.whyNotDeleted(outcome), item), gitSaid: gitSaid)
    }

    private static func branchStayed(_ reason: String, _ item: CleanUpItem) -> CleanUpOutcome {
        item.folder == nil ? .failed(reason) : .folderOnly(reason)
    }

    // Nil once the folder, and git's entry for one that was already gone, are out of the branch's way.
    private static func removeFolder(of item: CleanUpItem) async -> CleanUpResult? {
        if let entry = item.missingEntry {
            switch await WorktreeActions.clearEntry(entry) {
            case .cleared: break
            case .changed, .keptCommits: return CleanUpResult(.changed)
            case .failed(let gitSaid): return CleanUpResult(.failed(ActionSummary.gitRefusedEntry), gitSaid: gitSaid)
            }
        }
        guard let folder = item.folder else { return nil }
        switch await WorktreeActions.remove(confirmed: folder, allowsForce: false) {
        case .removed: return nil
        case .changed: return CleanUpResult(.changed)
        case .failed(let reason): return CleanUpResult(.failed(reason))
        case .holdsRepo(let path): return CleanUpResult(.failed(WorktreeRemoval.repoInside(at: path)), foundRepoInside: true)
        case .refused(let gitSaid):
            return CleanUpResult(.failed(item.branch == nil ? ActionSummary.gitRefused : ActionSummary.gitRefusedFolder), gitSaid: gitSaid)
        case .filesLeft(let gitSaid): return CleanUpResult(.filesLeft, gitSaid: gitSaid)
        case .unfinished(let gitSaid): return CleanUpResult(.unfinished, gitSaid: gitSaid)
        case .entryLeft(let gitSaid):
            return CleanUpResult(item.branch == nil ? .deleted(nil) : .folderOnly(ActionSummary.folderStillListed), gitSaid: gitSaid)
        }
    }

    // Nil when git couldn't say.
    private static func isThere(_ branch: String, in repo: URL) async -> Bool? {
        guard case .listed(let branches) = await LocalBranches.list(in: repo) else { return nil }
        return branches.contains { $0.name == branch }
    }
}
