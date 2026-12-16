import Foundation

struct ActionRun: Codable, Identifiable, Equatable {
    var id = UUID()
    let started: Date
    let summary: String
    var failed = false
    var deleted: DeletedBranch? = nil
}

extension ActionRun {
    private enum CodingKeys: String, CodingKey {
        case id, started, summary, failed, deleted
    }

    // actions.json files written before the failure flag or deleted branches existed still load.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        started = try container.decode(Date.self, forKey: .started)
        summary = try container.decode(String.self, forKey: .summary)
        failed = try container.decodeIfPresent(Bool.self, forKey: .failed) ?? false
        deleted = try container.decodeIfPresent(DeletedBranch.self, forKey: .deleted)
    }

    // Nil once its saved commit is due to go, or while its repo's folder isn't there.
    func branchToPutBack(now: Date = Date(), folderExists: (URL) -> Bool = CloneStep.directoryExists) -> DeletedBranch? {
        guard let deleted, now.timeIntervalSince(deleted.deleted) < DeletedBranches.keptFor,
              folderExists(URL(fileURLWithPath: deleted.repoPath)) else { return nil }
        return deleted
    }
}

enum HistoryEntry: Identifiable {
    case sync(SyncRun)
    case action(ActionRun)

    var id: UUID {
        switch self {
        case .sync(let run): return run.id
        case .action(let run): return run.id
        }
    }

    var started: Date {
        switch self {
        case .sync(let run): return run.started
        case .action(let run): return run.started
        }
    }
}

struct UnpushedBranch: Equatable {
    let repo: String
    let branch: String
    let commits: Int
}

enum ActionSummary {
    static func newAddress(repo: String, name: String) -> String { "Pointed \(repo) at \(name) on GitHub" }
    static func couldNotUseNewAddress(repo: String, name: String) -> String { "Couldn't point \(repo) at \(name) on GitHub" }

    // `defaultBranches` are the moved repos' own default branches, so a mixed set reads "the default branch".
    static func backToMain(
        moved: [String], defaultBranches: [String], stashed: [String], skipped: [String],
        notPulled: [String], failed: [FailedRepo], leftUnpushed: [UnpushedBranch] = []
    ) -> String {
        var sentences: [String] = []
        let failedSentence = failureSentence(failed)
        let defaultBranch = BackToMainLabel.sharedName(defaultBranches)

        if moved.count == 1 {
            let suffix = notPulled.isEmpty ? "" : ", not pulled"
            sentences.append("Moved \(moved[0]) back to \(defaultBranch)\(suffix).")
        } else if moved.count > 1 {
            var sentence = "Moved \(moved.count) repos back to \(defaultBranch)."
            if !notPulled.isEmpty { sentence += " \(notPulled.joined(separator: ", ")) not pulled." }
            sentences.append(sentence)
        } else if let failedSentence {
            sentences.append(failedSentence)
        }

        var held: [String] = []
        if !stashed.isEmpty { held.append("stashed \(stashed.joined(separator: ", "))") }
        if !skipped.isEmpty { held.append("skipped \(skipped.joined(separator: ", "))") }
        if !held.isEmpty {
            let text = held.joined(separator: ", ")
            sentences.append(text.prefix(1).uppercased() + text.dropFirst() + ".")
        }
        if let unpushed = unpushedSentence(leftUnpushed) { sentences.append(unpushed) }

        if !moved.isEmpty, let failedSentence { sentences.append(failedSentence) }
        return sentences.isEmpty ? "Nothing to move." : sentences.joined(separator: " ")
    }

    private static func unpushedSentence(_ left: [UnpushedBranch]) -> String? {
        guard let first = left.first else { return nil }
        guard left.count == 1 else { return "\(left.count) branches keep commits that aren't on GitHub." }
        let commits = first.commits == 1 ? "1 commit that isn't" : "\(first.commits) commits that aren't"
        return "\(first.branch) in \(first.repo) keeps \(commits) on GitHub."
    }

    private static func failureSentence(_ failed: [FailedRepo]) -> String? {
        guard let first = failed.first else { return nil }
        let reason = first.reason.trimmingCharacters(in: CharacterSet(charactersIn: ".:").union(.whitespaces))
        if failed.count == 1 { return "\(first.name) failed: \(reason)." }
        return "\(failed.map(\.name).joined(separator: ", ")) failed. \(first.name): \(reason)."
    }

    static func restored(files: Int, branch: String, repo: String) -> String {
        "Put \(files) \(filesWord(files)) back on \(branch) in \(repo)."
    }

    static func restoredAfterSwitch(files: Int, branch: String, repo: String) -> String {
        "Switched \(repo) to \(branch) and put \(files) \(filesWord(files)) back."
    }

    private static func filesWord(_ count: Int) -> String {
        count == 1 ? "file" : "files"
    }

    static func removedWorktree(branch: String, repo: String) -> String {
        "Removed the \(branch) worktree from \(repo)."
    }

    static func worktreeChanged(folder: String) -> String {
        "\(folder) changed while this was open, so nothing was removed."
    }

    private static let worktreeReasonsShown: Set<String> = [
        WorktreeRemoval.holdsRepo, WorktreeRemoval.unusedSubmodule, WorktreeRemoval.notSearched, WorktreeRemoval.rebasing,
        WorktreeRemoval.rebaseUnknown
    ]

    static func worktreeNotRemoved(branch: String, repo: String, reason: String) -> String {
        let summary = "Couldn't remove the \(branch) worktree from \(repo)"
        return worktreeReasonsShown.contains(where: reason.hasPrefix) ? "\(summary). \(reason)." : summary
    }

    static func clearedEntry(branch: String, repo: String) -> String {
        branch == WorktreeActions.detached
            ? "Cleared a detached worktree entry from \(repo). Its commits stay in \(repo)."
            : "Cleared the \(branch) worktree entry from \(repo). The branch stays."
    }

    static func entryChanged(folder: String) -> String {
        "\(folder) changed while this was open, so nothing was cleared."
    }

    static func keptEntry(repo: String) -> String {
        "Nothing was cleared: this worktree in \(repo) has commits that are on no branch."
    }

    static func cleanedUp(_ result: WorktreeCleanUp) -> (summary: String, failed: Bool) {
        let kept = result.kept > 0 ? " Kept \(result.kept) whose commits are on no branch." : ""
        let failed = result.failures.count
        guard result.cleared > 0 else {
            guard failed > 0 else { return ("Nothing was cleared: the worktrees changed while this was open." + kept, true) }
            let entries = failed == 1 ? "1 worktree entry" : "\(failed) worktree entries"
            return ("Couldn't clear \(entries). Repo Sync's log says why." + kept, true)
        }
        guard failed > 0 else { return (clearedStale(count: result.cleared) + kept, false) }
        return (clearedStale(count: result.cleared) + " Couldn't clear \(failed); Repo Sync's log says why." + kept, true)
    }

    static func clearedStale(count: Int) -> String {
        count == 1 ? "Cleared 1 worktree entry whose folder was gone." : "Cleared \(count) worktree entries whose folders were gone."
    }

    static func deletedStash(branch: String, repo: String) -> String {
        "Deleted the stash from \(branch) in \(repo)."
    }

    static func couldNotMoveBack(repo: String, reason: String) -> String {
        "Couldn't move \(repo) back: \(reason)."
    }

    static func nothingToMoveBack(repo: String) -> String {
        "Nothing to move back in \(repo)."
    }

    static func deletedBranch(_ name: String, repo: String, commit: String) -> String {
        "Deleted \(name) in \(repo) (was \(BranchCopy.shortCommit(commit)))"
    }

    static func branchLine(_ name: String, repo: String, commit: String, outcome: BranchDelete.Outcome) -> String {
        switch outcome {
        case .deleted: return deletedBranch(name, repo: repo, commit: commit)
        case .changed: return "Kept \(name) in \(repo): it changed since it was checked"
        case .inUse: return "Kept \(name) in \(repo): it's checked out"
        case .failed(let reason): return "Couldn't delete \(name) in \(repo): \(reason)"
        }
    }

    // The full commit, since a short one can be ambiguous when the branch is made again from it.
    static func deletedBranchLog(_ name: String, repo: String, commit: String) -> String {
        "Deleted \(name) in \(repo), which was at commit \(commit)"
    }

    static func deletedBranches(_ count: Int) -> String {
        switch count {
        case 0: return "No merged branches were deleted"
        case 1: return "Deleted 1 merged branch"
        default: return "Deleted \(count) merged branches"
        }
    }

    static func putBack(_ results: [(branch: String, repo: String, result: DeletedBranches.PutBack)]) -> (summary: String, failed: Bool) {
        let done = results.filter { $0.result == .done }, kept = results.filter { $0.result != .done }
        if results.count == 1, let only = done.first { return ("Put \(only.branch) back in \(only.repo).", false) }
        let putBack = done.isEmpty ? [] : ["Put \(BranchCopy.branches(done.count)) back."]
        if kept.count == 1, let line = notPutBack(kept[0].branch, repo: kept[0].repo, result: kept[0].result) {
            return ((putBack + [line + "."]).joined(separator: " "), true)
        }
        guard !kept.isEmpty else { return (putBack.joined(), false) }
        let count = done.isEmpty ? BranchCopy.branches(kept.count) : "\(kept.count)"
        return ((putBack + ["Couldn't put back \(count); Repo Sync's log says why."]).joined(separator: " "), true)
    }

    // Nil for one that is back.
    static func notPutBack(_ branch: String, repo: String, result: DeletedBranches.PutBack) -> String? {
        let reason: String
        switch result {
        case .done: return nil
        case .nameTaken: reason = "a branch with that name is already there"
        case .gone: reason = "its saved commit is gone"
        case .failed(let why): reason = why
        }
        return "Couldn't put \(branch) back in \(repo): \(reason)"
    }

    static func branchInTheWay(_ name: String) -> String { "the branch \(name) is in the way" }

    static func savedCommitNotDropped(repo: String, reason: String) -> String {
        "Couldn't drop an old deleted branch's commit in \(repo): \(reason)"
    }

    static let repoFolderMissing = "its folder is missing"
    static let savedCommitUnreadable = "git couldn't read its saved commit"
    static let branchesNotListed = "its repo's branches couldn't be listed"
    static let gitRefusedPutBack = "git couldn't make the branch again"
    static let worktreesNotListed = "its worktrees couldn't be listed"
    static let worktreeStateUnreadable = "couldn't tell whether a worktree is rebasing or bisecting it"
    static let stashesNotListed = "its stashes couldn't be listed"
    static let gitRefusedDelete = "git couldn't delete it"

    static let waitingForSync = "A sync is running, so nothing changed. Try again when it finishes."
}

struct ActionHistoryStore {
    let url: URL

    func load() -> [ActionRun] {
        guard let data = try? Data(contentsOf: url),
              let runs = try? JSONDecoder().decode([ActionRun].self, from: data) else { return [] }
        return runs
    }

    func appending(_ run: ActionRun, to runs: [ActionRun], limit: Int) -> [ActionRun] {
        Array(([run] + runs).prefix(limit))
    }

    func save(_ runs: [ActionRun]) {
        if let data = try? JSONEncoder().encode(runs) {
            try? data.write(to: url, options: .atomic)
        }
    }

    static func merged(sync: [SyncRun], actions: [ActionRun]) -> [HistoryEntry] {
        let entries = sync.map(HistoryEntry.sync) + actions.map(HistoryEntry.action)
        return entries.sorted { $0.started > $1.started }
    }
}

struct HistoryDay: Equatable {
    let title: String
    var notable: [HistoryEntry]
    var quiet: Int

    static func == (lhs: HistoryDay, rhs: HistoryDay) -> Bool {
        lhs.title == rhs.title && lhs.quiet == rhs.quiet && lhs.notable.map(\.id) == rhs.notable.map(\.id)
    }

    // Only sync runs can be quiet; an action always has something to say.
    static func group(sync: [SyncRun], actions: [ActionRun], title: (Date) -> String) -> [HistoryDay] {
        let quietIDs = Set(sync.enumerated().compactMap { index, run in
            run.isNotable(after: sync.indices.contains(index + 1) ? sync[index + 1] : nil) ? nil : run.id
        })
        var days: [HistoryDay] = []
        for entry in ActionHistoryStore.merged(sync: sync, actions: actions) {
            let dayTitle = title(entry.started)
            if days.last?.title != dayTitle { days.append(HistoryDay(title: dayTitle, notable: [], quiet: 0)) }
            if quietIDs.contains(entry.id) {
                days[days.count - 1].quiet += 1
            } else {
                days[days.count - 1].notable.append(entry)
            }
        }
        return days
    }
}
