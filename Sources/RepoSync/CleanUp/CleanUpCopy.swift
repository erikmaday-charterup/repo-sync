import Foundation

enum CleanUpCopy {
    static let title = "Clean up"
    static let filterHelp = "Filter branches or repos"
    static let emptyTitle = "Nothing to clean up"
    static let emptyNote = "Branches show up here as you make them."
    static let nothingReady = "Nothing is ready to delete."
    static let pullsNotChecked = "Pull requests weren't checked."
    static let nothingTickedWithoutPulls = "Pull requests weren't checked, so nothing is ticked."
    static let commitsUnreadable = "Couldn't read its commits."
    static let nothingTicked = "Tick branches to delete them"
    static let canBePutBack = "Branches can be put back for 30 days."
    static let cancel = "Cancel"
    static let delete = "Delete"
    static let copyBranchName = "Copy branch name"
    static let putBack = "Put branches back"
    static let tick = "Tick"
    static let untick = "Untick"
    static let showCommits = "Show commits"
    static let hideCommits = "Hide commits"
    static let tickGroup = "Everything ready to delete"
    static let expanded = "Expanded"
    static let collapsed = "Collapsed"

    static let repoHead = "Repo"
    static let branchHead = "Branch"
    static let reasonHead = "Status"
    static let folderHead = "Folder"
    static let ageHead = "Age"

    private static let separator = ", "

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
        case .keepsUnusedSubmodule: return "Its folder keeps an unused submodule"
        case .holdsRepo, .foundRepoInside: return WorktreeRemoval.holdsRepo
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
        case .notCompared(let branch): return "Couldn't compare it with \(branch)"
        case .noBranch: return "No branch"
        }
    }

    static func group(_ group: CleanUpGroup) -> String {
        switch group {
        case .ready: return "Ready to delete"
        case .lookFirst: return "Look first"
        case .inUse: return "In use"
        }
    }

    static func menuRow(_ count: Int) -> String? {
        count > 0 ? "\(BranchCopy.branches(count)) ready to clean up" : nil
    }

    // The quiet line above the list.
    static func note(_ items: [CleanUpItem], canAskGitHub: Bool, startedEmpty: Bool, hasTicks: Bool) -> String? {
        guard !items.isEmpty else { return nil }
        if !canAskGitHub, startedEmpty { return hasTicks ? pullsNotChecked : nothingTickedWithoutPulls }
        return items.contains { $0.reason.group == .ready } ? nil : nothingReady
    }

    // Nil for one, which its own tick reads.
    static func checkFolders(_ count: Int) -> String? {
        count > 1 ? "Check \(LocalWorkCopy.plural(count, "folder"))" : nil
    }

    // Nil when git couldn't count the rest.
    static func moreCommits(_ count: Int?) -> String {
        count.map { "and \($0) more" } ?? "and more"
    }

    // MARK: The bar

    static func running(_ kind: CountedRun.Kind, done: Int, total: Int) -> String {
        let verb: String
        switch kind {
        case .deleting: verb = "Deleting"
        case .puttingBack: verb = "Putting back"
        }
        return "\(verb) \(done) of \(total)"
    }

    static func delete(branches: Int, folders: Int) -> String {
        let parts = [branches > 0 ? BranchCopy.branches(branches) : nil, folders > 0 ? LocalWorkCopy.plural(folders, "folder") : nil]
        return "\(delete) \(parts.compactMap { $0 }.joined(separator: " and "))"
    }

    // Names its repo too, since the same branch is often in several.
    static func delete(_ item: CleanUpItem) -> String {
        let name = item.branch == nil ? "the folder \(item.name)" : item.folder == nil ? item.name : "\(item.name) and its folder"
        return "\(delete) \(name) from \(item.repoName)"
    }

    static func onlyHere(_ count: Int?) -> String {
        guard let count else { return "Some commits may exist only on this Mac" }
        return "\(LocalWorkCopy.plural(count, "commit")) \(count == 1 ? "exists" : "exist") only on this Mac"
    }

    static func unmerged(_ count: Int?) -> String {
        guard let count else { return "Some commits aren't merged." }
        return "\(LocalWorkCopy.plural(count, "commit")) \(count == 1 ? "isn't" : "aren't") merged."
    }

    static func foldersGo(_ count: Int, ignored: String?) -> String {
        let start = count == 1 ? "The folder goes for good" : "The folders go for good"
        return ignored.map { "\(start), with the files git ignores in \(count == 1 ? "it" : "them"), such as \($0)." } ?? "\(start)."
    }

    static func missingFolders(_ count: Int) -> String {
        count == 1 ? "Git's record of a missing folder goes too. If you moved that folder, git won't work in it afterwards."
            : "Git's records of \(count) missing folders go too. If you moved one of them, git won't work in it afterwards."
    }

    static func hidden(_ count: Int) -> String {
        "\(count) hidden by the filter"
    }

    // MARK: VoiceOver

    static func spoken(_ item: CleanUpItem, repo: String, isTicked: Bool) -> String {
        let parts = [
            repo, item.name, reason(item.reason), item.folder == nil ? nil : "has a folder", item.canBeTicked ? spoken(isTicked ? .all : .none) : nil
        ]
        return parts.compactMap { $0 }.joined(separator: separator)
    }

    static func spoken(_ commits: OpenedCommits) -> String {
        (commits.lines + [commits.note].compactMap { $0 }).joined(separator: separator)
    }

    static func spoken(_ mark: CleanUpTicks.Mark) -> String {
        switch mark {
        case .none: return "not ticked"
        case .some: return "partly ticked"
        case .all: return "ticked"
        }
    }

    static func spokenGroup(_ group: CleanUpGroup, count: Int) -> String {
        "\(self.group(group)), \(count)"
    }

    static func spokenQuestion(_ content: CleanUpBarContent) -> String? {
        content.question.map { question in
            ([question.title] + [content.warning, content.hiddenNote].compactMap { $0.map { "\($0)." } } + question.details).joined(separator: " ")
        }
    }
}
