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
        deleted = try? container.decodeIfPresent(DeletedBranch.self, forKey: .deleted)
    }

    func hasSavedCommit(at now: Date) -> Bool {
        deleted.map { now.timeIntervalSince($0.deleted) < DeletedBranches.keptFor } ?? false
    }

    // Nil once its saved commit is due to go, or when its repo isn't among those found at the last scan.
    func branchToPutBack(now: Date = Date(), repoKeys: Set<String>) -> DeletedBranch? {
        guard let deleted, hasSavedCommit(at: now), repoKeys.contains(RepoPaths.key(deleted.repoPath)) else { return nil }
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
        WorktreeRemoval.holdsRepo, WorktreeRemoval.unusedSubmodule, WorktreeRemoval.submoduleNotChecked, WorktreeRemoval.submoduleInTheWay,
        WorktreeRemoval.notSearched, WorktreeRemoval.rebasing, WorktreeRemoval.rebaseUnknown
    ]

    static func worktreeNotRemoved(branch: String, repo: String, reason: String) -> String {
        let summary = "Couldn't remove the \(branch) worktree from \(repo)"
        return worktreeReasonsShown.contains(where: reason.hasPrefix) ? "\(summary). \(reason)." : summary
    }

    static func worktreeRefused(branch: String, repo: String) -> String {
        "Couldn't remove the \(branch) worktree from \(repo): \(gitRefusedFolder)."
    }

    static func worktreeFilesLeft(branch: String, repo: String, path: String) -> String {
        "Removed the \(branch) worktree from \(repo), but some files are left in \(path.abbreviatingHome)."
    }

    static func worktreeStillListed(branch: String, repo: String) -> String {
        "Removed the folder of the \(branch) worktree in \(repo), but \(folderStillListed)."
    }

    static func worktreeUnfinished(branch: String, repo: String, path: String) -> String {
        "Couldn't remove the \(branch) worktree from \(repo): \(unfinished(path))."
    }

    private static func unfinished(_ path: String) -> String {
        "git didn't finish removing its folder, so some files in \(path.abbreviatingHome) may already be gone"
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
        case .changed, .inUse: return "Kept \(name) in \(repo): \(whyNotDeleted(outcome))"
        case .failed: return "Couldn't delete \(name) in \(repo): \(whyNotDeleted(outcome))"
        }
    }

    static func whyNotDeleted(_ outcome: BranchDelete.Outcome) -> String {
        switch outcome {
        case .deleted: return ""
        case .changed: return "it changed since it was checked"
        case .inUse: return "it's checked out"
        case .failed(let reason): return reason
        }
    }

    static func cleanUpLine(_ item: CleanUpItem, outcome: CleanUpOutcome) -> String {
        let folder = item.folder.map { "the folder \($0.worktree.path.abbreviatingHome)" } ?? ""
        switch outcome {
        case .deleted:
            guard let branch = item.branch else { return "Removed \(folder) from \(item.repoName)" }
            return deletedBranch(branch, repo: item.repoName, commit: item.tip) + (item.folder.map { " with its folder \($0.worktree.path.abbreviatingHome)" } ?? "")
        case .changed:
            return "Kept \(item.branch ?? folder) in \(item.repoName): \(whyNotDeleted(.changed))"
        case .folderOnly(let reason):
            return "Removed \(folder) from \(item.repoName), but couldn't delete its branch \(item.branch ?? ""): \(clause(reason))"
        case .filesLeft:
            let left = "Removed \(folder) from \(item.repoName), but some files are left in it"
            return item.branch.map { "\(left), so its branch \($0) was kept" } ?? left
        case .unfinished:
            guard let branch = item.branch else {
                return "Couldn't remove \(folder) from \(item.repoName): git didn't finish, so some of its files may already be gone"
            }
            return "Couldn't delete \(branch) in \(item.repoName): \(unfinished(item.folder?.worktree.path ?? ""))"
        case .failed(let reason):
            guard let branch = item.branch else { return "Couldn't remove \(folder) from \(item.repoName): \(clause(reason))" }
            return "Couldn't delete \(branch) in \(item.repoName): \(clause(reason))"
        }
    }

    private static func paths(_ items: [CleanUpItem]) -> String {
        MoveSummary.names(items.compactMap { $0.folder?.worktree.path.abbreviatingHome })
    }

    // A reason written as a sentence of its own, as the end of another one.
    private static func clause(_ reason: String) -> String {
        let text = reason.trimmingCharacters(in: CharacterSet(charactersIn: ".").union(.whitespaces))
        return text.prefix(1).lowercased() + text.dropFirst()
    }

    static func cleanUp(_ results: [(item: CleanUpItem, outcome: CleanUpOutcome)]) -> (summary: String, failed: Bool) {
        let deleted = results.filter { if case .deleted = $0.outcome { return true } else { return false } }.map(\.item)
        let isPartial = deleted.count < results.count
        guard !results.isEmpty else { return (nothingDeleted, true) }
        if results.count == 1 { return (cleanUpLine(results[0].item, outcome: results[0].outcome) + ".", isPartial) }
        let stayed = results.filter { if case .folderOnly = $0.outcome { return true } else { return false } }.compactMap(\.item.branch)
        let left = results.filter { $0.outcome == .filesLeft }.map(\.item), unfinished = results.filter { $0.outcome == .unfinished }.map(\.item)
        let failed = unfinished.count + results.filter { if case .failed = $0.outcome { return true } else { return false } }.count
        let changed = results.filter { $0.outcome == .changed }.count

        let branches = deleted.filter { $0.branch != nil }.count, folders = deleted.filter { $0.folder != nil }.count
        let gone = [branches > 0 ? BranchCopy.branches(branches) : nil, folders > 0 ? LocalWorkCopy.plural(folders, "folder") : nil].compactMap { $0 }
        var sentences: [String] = []
        if !gone.isEmpty { sentences.append("Deleted \(gone.joined(separator: " and ")).") }
        if changed > 0 { sentences.append("Kept \(changed) that changed.") }
        if !stayed.isEmpty {
            let one = stayed.count == 1
            sentences.append("Removed the \(one ? "folder" : "folders") of \(MoveSummary.names(stayed)), but couldn't delete the \(one ? "branch" : "branches").")
        }
        if !left.isEmpty {
            let one = left.count == 1, kept = left.compactMap(\.branch)
            sentences.append("Removed the \(one ? "folder" : "folders") \(paths(left)), but some files are left in \(one ? "it" : "them").")
            if !kept.isEmpty { sentences.append("Kept \(MoveSummary.names(kept)).") }
        }
        if failed > 0 { sentences.append("Couldn't delete \(failed).") }
        if !unfinished.isEmpty { sentences.append("Some files in \(paths(unfinished)) may already be gone.") }
        if failed > 0 || !stayed.isEmpty || !left.isEmpty { sentences.append("See History.") }
        return (sentences.joined(separator: " "), isPartial)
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
        let failed = results.contains { $0.result != .done }
        if results.count == 1 { return (putBackLine(results[0].branch, repo: results[0].repo, result: results[0].result) + ".", failed) }
        let back = results.filter(\.result.isBack), kept = results.filter { !$0.result.isBack }
        let untracked = back.filter { $0.result == .untracked }
        var sentences: [String] = []
        if !back.isEmpty {
            let which = untracked.count == 1 ? "\(untracked[0].branch) tracks" : "\(untracked.count) of them track"
            sentences.append("Put \(BranchCopy.branches(back.count)) back" + (untracked.isEmpty ? "." : ", but couldn't restore what \(which) on GitHub."))
        }
        if kept.count == 1 {
            sentences.append(putBackLine(kept[0].branch, repo: kept[0].repo, result: kept[0].result) + ".")
        } else if !kept.isEmpty {
            sentences.append("Couldn't put back \(back.isEmpty ? BranchCopy.branches(kept.count) : "\(kept.count)"); Repo Sync's log says why.")
        }
        return (sentences.joined(separator: " "), failed)
    }

    static func putBackLine(_ branch: String, repo: String, result: DeletedBranches.PutBack) -> String {
        let reason: String
        switch result {
        case .done: return "Put \(branch) back in \(repo)"
        case .untracked: return "Put \(branch) back in \(repo), but couldn't restore what it tracks on GitHub"
        case .nameTaken: reason = "a branch with that name is already there"
        case .gone: reason = "its saved commit is gone"
        case .failed(let why): reason = why
        }
        return "Couldn't put \(branch) back in \(repo): \(reason)"
    }

    static func branchInTheWay(_ name: String) -> String { "the branch \(name) is in the way" }

    static func folderSpelledDifferently(_ name: String) -> String { "the branch \(name) spells its folder with different capital letters" }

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
    static let commitsNotCounted = "its commits couldn't be counted"
    static let commitNotSaved = "its last commit couldn't be saved"
    static let branchUnknown = "git couldn't say whether it's gone"
    static let folderStillListed = "git still lists the folder"
    static let gitRefused = "git refused. The log has the details"
    static let gitRefusedFolder = "git wouldn't remove its folder. The log has the details"
    static let gitRefusedEntry = "git wouldn't clear the entry of its missing folder. The log has the details"
    static let nothingDeleted = "Nothing was deleted."
    static let gitRefusedDelete = "git couldn't delete it"

    static let waitingForSync = "A sync is running, so nothing changed. Try again when it finishes."
}

struct ActionHistoryStore {
    let url: URL

    // A line that can't be read loses only itself.
    private struct Line: Decodable {
        let run: ActionRun?

        init(from decoder: Decoder) throws {
            run = try? ActionRun(from: decoder)
        }
    }

    // Nil when the file as a whole can't be read.
    static func runs(in data: Data) -> [ActionRun]? {
        (try? JSONDecoder().decode([Line].self, from: data))?.compactMap(\.run)
    }

    func appending(_ run: ActionRun, to runs: [ActionRun], limit: Int, now: Date = Date()) -> [ActionRun] {
        let all = [run] + runs
        // Past the limit a line stays only while its branch can be put back, even if its drive isn't connected.
        return all.prefix(limit) + all.dropFirst(limit).filter { $0.hasSavedCommit(at: now) }
    }

    func save(_ runs: [ActionRun]) throws {
        try JSONEncoder().encode(runs).write(to: url, options: .atomic)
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
