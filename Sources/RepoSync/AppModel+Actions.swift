import AppKit
import SwiftUI

@MainActor
extension AppModel {
    func openBackToMainAll() {
        pane = .backToMainAll
    }

    // From the Repos window the answer shows in the menu panel, so revealingPanel brings it up once there is something to see.
    func backToMain(path: String, stash: Bool = false, revealingPanel: Bool = false) {
        guard !isActing else { return }
        guard !isSyncing else {
            endWithoutAction(ActionSummary.waitingForSync)
            if revealingPanel { revealPanel() }
            return
        }
        movingPaths = [path]
        Task {
            let plan = await inspectedPlan(paths: [path])
            if let item = plan.ready.first {
                startBackToMain([(item, false)], skipped: [])
            } else if let item = plan.needsChoice.first {
                if stash {
                    startBackToMain([(item, true)], skipped: [])
                } else {
                    movingPaths = []
                    backToMainPlan = (backToMainPlan ?? BackToMainPlan(ready: [], needsChoice: [], blocked: [])).replacing(item)
                    pane = .backToMainOne(path: path)
                }
            } else if let item = plan.blocked.first, case .blocked(let reason) = item.status {
                endWithoutAction(ActionSummary.couldNotMoveBack(repo: item.name, reason: reason))
            } else {
                let name = repos.first { $0.url.path == path }?.name ?? URL(fileURLWithPath: path).lastPathComponent
                endWithoutAction(ActionSummary.nothingToMoveBack(repo: name))
            }
            if revealingPanel { revealPanel() }
        }
    }

    func runBackToMain(shown: BackToMainPlan, stashing: Set<String>) {
        guard !isActing else { return }
        guard !isSyncing else { return endWithoutAction(ActionSummary.waitingForSync) }
        Task {
            let fresh = await inspectedPlan(paths: Set((shown.ready + shown.needsChoice).map(\.path)))
            let list = BackToMainPlanner.runList(shown: shown, fresh: fresh, stashing: stashing)
            startBackToMain(list.moves, skipped: list.skipped, blocked: list.blocked)
        }
    }

    // Only from the person's click, never during a sync. The folder keeps its name; the next scan clears the rename mark.
    @discardableResult
    func useNewAddress(path: String) -> Task<Void, Never>? {
        guard let repo = repos.first(where: { RepoPaths.key($0.url.path) == RepoPaths.key(path) }),
              let name = repo.renamedTo, repo.movedTo == nil else { return nil }
        return runAction { [self] in
            let failure = (ActionSummary.couldNotUseNewAddress(repo: repo.name, name: name), true)
            let remote = await Git.run(["config", "--get", "remote.origin.url"], in: repo.url, timeout: 10)
            guard remote.ok, let address = RemoteAddress.replacing(remote.trimmed, owner: repo.owner, name: name) else {
                log("Couldn't build a new address for \(repo.name) from \(remote.trimmed)")
                return failure
            }
            let set = await Git.run(["remote", "set-url", "origin", address], in: repo.url, timeout: 10)
            guard set.ok else {
                log("Couldn't set the address of \(repo.name): \(set.stderr)")
                return failure
            }
            await refreshRepos()
            return (ActionSummary.newAddress(repo: repo.name, name: name), false)
        }
    }

    func restore(hash: String, newBranch: String? = nil) {
        guard let stash = stashes.first(where: { $0.hash == hash }), let mode = restoreModes[hash] else { return }
        // A settle still showing goes as this one's check appears, so the index counts only the reloaded list.
        let index = stashes.firstIndex(of: stash) ?? 0
        runSettlingAction {
            let outcome = await RestorePlanner.restore(stash, mode: mode, newBranch: newBranch)
            let settling = StashSettling.settlesOnRow(outcome, mode: mode) ? SettlingStash(stash: stash, index: index) : nil
            switch outcome {
            case .restored(let files, let branch, let repo, let switchedBranch):
                let summary = switchedBranch && mode == .usual(branch: branch)
                    ? ActionSummary.restoredAfterSwitch(files: files, branch: branch, repo: repo)
                    : ActionSummary.restored(files: files, branch: branch, repo: repo)
                return (summary, false, settling)
            case .refused(let reason):
                return ("\(reason).", true, nil)
            case .failed(let reason):
                return ("Couldn't restore the stash in \(stash.repoName): \(reason)", true, nil)
            }
        }
    }

    func deleteStash(hash: String) {
        guard let stash = stashes.first(where: { $0.hash == hash }) else { return }
        let branch = stash.branch ?? "detached"
        runAction {
            await RestorePlanner.delete(stash)
                ? (ActionSummary.deletedStash(branch: branch, repo: stash.repoName), false)
                : ("Couldn't delete the stash from \(branch) in \(stash.repoName)", true)
        }
    }

    func removeWorktree(_ confirmed: WorktreeDetails) {
        let branch = confirmed.worktree.branch
        runAction { [self] in
            switch await WorktreeActions.remove(confirmed: confirmed) {
            case .removed:
                return (ActionSummary.removedWorktree(branch: branch, repo: confirmed.repoName), false)
            case .changed:
                return (ActionSummary.worktreeChanged(folder: confirmed.worktree.folderName), true)
            case .failed(let reason): return worktreeKept(confirmed, reason: reason)
            case .holdsRepo(let path): return worktreeKept(confirmed, reason: WorktreeRemoval.repoInside(at: path))
            case .refused(let gitSaid):
                log("git wouldn't remove the worktree at \(confirmed.worktree.path): \(gitSaid)")
                return (ActionSummary.worktreeRefused(branch: branch, repo: confirmed.repoName), true)
            case .filesLeft(let gitSaid):
                log("Some files are left of the worktree at \(confirmed.worktree.path): \(gitSaid)")
                return (ActionSummary.worktreeFilesLeft(branch: branch, repo: confirmed.repoName, path: confirmed.worktree.path), true)
            case .entryLeft(let gitSaid):
                log("git still lists the removed worktree at \(confirmed.worktree.path): \(gitSaid)")
                return (ActionSummary.worktreeStillListed(branch: branch, repo: confirmed.repoName), true)
            case .unfinished(let gitSaid):
                log("git didn't finish removing the worktree at \(confirmed.worktree.path): \(gitSaid)")
                return (ActionSummary.worktreeUnfinished(branch: branch, repo: confirmed.repoName, path: confirmed.worktree.path), true)
            }
        }
    }

    private func worktreeKept(_ confirmed: WorktreeDetails, reason: String) -> (summary: String, failed: Bool) {
        log("Couldn't remove the worktree at \(confirmed.worktree.path): \(reason)")
        return (ActionSummary.worktreeNotRemoved(branch: confirmed.worktree.branch, repo: confirmed.repoName, reason: reason), true)
    }

    func clearWorktreeEntry(_ confirmed: WorktreeDetails) {
        let branch = confirmed.worktree.branch
        runAction { [self] in
            switch await WorktreeActions.clearEntry(confirmed) {
            case .cleared:
                return (ActionSummary.clearedEntry(branch: branch, repo: confirmed.repoName), false)
            case .changed:
                return (ActionSummary.entryChanged(folder: confirmed.worktree.folderName), true)
            case .keptCommits:
                return (ActionSummary.keptEntry(repo: confirmed.repoName), true)
            case .failed(let reason):
                log("Couldn't clear the worktree entry for \(confirmed.worktree.path): \(reason)")
                return ("Couldn't clear the \(branch) worktree entry from \(confirmed.repoName)", true)
            }
        }
    }

    func cleanUpStaleWorktrees() {
        let all = worktreeDetails
        runAction { [self] in
            let result = await WorktreeActions.cleanUpStale(all)
            for failure in result.failures { log("Couldn't clear a worktree entry: \(failure)") }
            return ActionSummary.cleanedUp(result)
        }
    }

    // Opening a worktree outside the repos folder is the person asking, so its folder is read now, never in the background.
    func inspectWorktree(_ key: WorktreeKey) async {
        guard let current = WorktreeListing.entry(key, in: worktreeDetails), !current.inspected || checkedFolders[key] != nil else { return }
        await readFolders([current])
    }

    // The row's check stands in for the banner; the row leaves with a short ease once the list has reloaded and the check has had its second.
    func showSettled(_ settling: SettlingStash) {
        settlingStash = settling
        speak(ActionSummary.restored(
            files: settling.stash.files.count, branch: settling.stash.branch ?? "detached", repo: settling.stash.repoName
        ))
        stashSettler.begin(settling) { [weak self] in
            guard let self, settlingStash == settling else { return }
            if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                settlingStash = nil
            } else {
                withAnimation(.easeOut(duration: StashSettling.ease)) { self.settlingStash = nil }
            }
        }
    }

    func panelClosed() {
        stashSettler.panelClosed()
    }

    func dismissActionResult() {
        actionResult = nil
        lastDeleted = []
    }

    // The result line shows it until the second menu open after this.
    func showResult(_ summary: String, failed: Bool, offering deleted: [DeletedBranch] = []) {
        actionResult = summary
        actionResultFailed = failed
        lastDeleted = deleted
        menuOpensSinceResult = 0
        speak(summary)
    }

    // The result stays through the first menu open after it was set and clears on the second.
    func menuOpened() {
        refreshEditors()
        checkForUpdateIfDue()
        guard actionResult != nil else { return }
        menuOpensSinceResult += 1
        if menuOpensSinceResult >= Self.resultMenuOpens { dismissActionResult() }
    }

    private func startBackToMain(_ entries: [(item: BackToMainItem, stash: Bool)], skipped: [String], blocked: [BackToMainItem] = []) {
        let ownerByPath = Dictionary(repos.map { ($0.url.path, $0.owner) }, uniquingKeysWith: { first, _ in first })
        runAction(total: entries.count, moving: Set(entries.map(\.item.path))) { [self] in
            let outcomes = await BackToMainRunner.runAll(
                entries,
                owner: { ownerByPath[$0.path] ?? "" },
                limit: Self.actionConcurrency,
                progress: { done, total in
                    Task { @MainActor [weak self] in self?.advanceActionProgress(done: done, total: total) }
                }
            )
            return backToMainSummary(entries: entries, outcomes: outcomes, skipped: skipped, blocked: blocked)
        }
    }

    private func backToMainSummary(
        entries: [(item: BackToMainItem, stash: Bool)], outcomes: [String: BackToMainOutcome], skipped: [String], blocked: [BackToMainItem]
    ) -> (summary: String, failed: Bool) {
        var moved: [BackToMainItem] = []
        var stashed: [String] = []
        var notPulled: [String] = []
        var failed: [FailedRepo] = []
        for entry in entries {
            let name = entry.item.name
            switch outcomes[entry.item.path] {
            case .moved(let pulled):
                moved.append(entry.item)
                if !pulled { notPulled.append(name) }
            case .movedAndStashed(_, let pulled):
                moved.append(entry.item)
                stashed.append(name)
                if !pulled { notPulled.append(name) }
            case .failed(let reason):
                failed.append(FailedRepo(name: name, reason: reason))
                log("Back to main failed for \(name): \(reason)")
            case nil:
                failed.append(FailedRepo(name: name, reason: "didn't finish"))
            }
        }
        for item in blocked {
            if case .blocked(let reason) = item.status { failed.append(FailedRepo(name: item.name, reason: reason)) }
        }
        let summary = ActionSummary.backToMain(
            moved: moved.map(\.name), defaultBranches: moved.map(\.defaultBranch), stashed: stashed, skipped: skipped,
            notPulled: notPulled, failed: failed,
            leftUnpushed: moved.filter { $0.unpushedCommits > 0 }.map {
                UnpushedBranch(repo: $0.name, branch: $0.branchLabel, commits: $0.unpushedCommits)
            }
        )
        return (summary, !failed.isEmpty)
    }

    func recordAction(_ run: ActionRun) {
        actionHistory = actionHistoryStore.appending(run, to: actionHistory, limit: Self.historyLimit)
        saveActionHistory()
    }

    // Progress callbacks hop to the main actor out of order, so only a higher count is taken.
    func advanceActionProgress(done: Int, total: Int) {
        guard isActing, done > actionProgress.done else { return }
        actionProgress = (done, total)
    }

    // Shows why a confirmed action didn't run, so a click never ends with nothing visible.
    private func endWithoutAction(_ reason: String) {
        movingPaths = []
        showResult(reason, failed: true)
        pane = .main
        if !isSyncing { refreshLive() }
    }

    // An action that records its own History lines passes recordsSummary false, so its summary is only shown.
    @discardableResult
    func runAction(
        total: Int = 0, counting kind: CountedRun.Kind? = nil, moving: Set<String> = [], recordsSummary: Bool = true, _ work: @escaping () async -> (summary: String, failed: Bool)
    ) -> Task<Void, Never>? {
        runSettlingAction(total: total, counting: kind, moving: moving, recordsSummary: recordsSummary) {
            let (summary, failed) = await work()
            return (summary, failed, nil)
        }
    }

    // A settling result shows its check at once and holds it until the list below has reloaded.
    @discardableResult
    func runSettlingAction(
        total: Int = 0, counting kind: CountedRun.Kind? = nil, moving: Set<String> = [], recordsSummary: Bool = true, _ work: @escaping () async -> (summary: String, failed: Bool, settling: SettlingStash?)
    ) -> Task<Void, Never>? {
        guard !isActing else { return nil }
        guard actionGate.requestAction(isSyncing: isSyncing) else {
            endWithoutAction(ActionSummary.waitingForSync)
            return nil
        }
        isActing = true
        movingPaths = moving
        actionProgress = (0, total)
        let started = Date()
        countedRun = kind.map { CountedRun(kind: $0, started: started) }
        dismissActionResult()
        // The bulk pane shows the run's progress, so it returns to the menu only when the run ends.
        if pane != .backToMainAll { pane = .main }
        return Task {
            let (summary, failed, settling) = await work()
            if recordsSummary { recordAction(ActionRun(started: started, summary: summary, failed: failed)) }
            let settled = failed ? nil : settling
            countedRun = nil
            if let settled { showSettled(settled) } else { showResult(summary, failed: failed, offering: lastDeleted) }
            if pane == .backToMainAll { pane = .main }
            if actionGate.takeDeferredDiscovery() { await refreshRepos() } else { await loadLive() }
            if let settled { stashSettler.reloadFinished(settled) }
            movingPaths = []
            isActing = false
            let after = actionGate.afterAction()
            switch after.sync {
            case .schedule?: syncIfDue()
            case .manual?: syncNow()
            case nil: break
            }
            // A scheduled sync that no longer starts leaves its scan of the folders to do.
            if after.discover || (after.sync == .schedule && !isSyncing) {
                discoveryTask?.cancel()
                discoveryTask = Task { await refreshRepos() }
            }
        }
    }
}
