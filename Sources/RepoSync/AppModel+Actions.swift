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

    func restore(hash: String, newBranch: String? = nil) {
        guard let stash = stashes.first(where: { $0.hash == hash }), let mode = restoreModes[hash] else { return }
        let settling = StashSettling.settlesOnRow(mode) ? SettlingStash(stash: stash, index: stashes.firstIndex(of: stash) ?? 0) : nil
        runAction(settling: settling) {
            switch await RestorePlanner.restore(stash, mode: mode, newBranch: newBranch) {
            case .restored(let files, let branch, let repo):
                return (ActionSummary.restored(files: files, branch: branch, repo: repo), false)
            case .refused(let reason):
                return ("\(reason).", true)
            case .failed(let reason):
                return ("Couldn't restore the stash in \(stash.repoName): \(reason)", true)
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
            case .failed(let reason):
                log("Couldn't remove the worktree at \(confirmed.worktree.path): \(reason)")
                return ("Couldn't remove the \(branch) worktree from \(confirmed.repoName)", true)
            }
        }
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
        guard let current = WorktreeListing.entry(key, in: worktreeDetails), !current.inspected else { return }
        let fresh = await WorktreeActions.details(
            repoName: current.repoName, repo: URL(fileURLWithPath: current.repoPath), worktree: current.worktree
        )
        worktreeDetails = worktreeDetails.map { $0.key == key ? fresh : $0 }
    }

    // The row shows a check, so a plain restore needs no banner; the row then leaves with a short ease.
    func settleOnRow(_ settling: SettlingStash) {
        settlingStash = settling
        let announcement: String = ActionSummary.restored(
            files: settling.stash.files.count, branch: settling.stash.branch ?? "detached", repo: settling.stash.repoName
        )
        NSAccessibility.post(
            element: NSApp as Any, notification: .announcementRequested,
            userInfo: [.announcement: announcement, .priority: NSAccessibilityPriorityLevel.high.rawValue]
        )
        stashSettler.begin(settling) { [weak self] in
            guard let self else { return }
            if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                settlingStash = nil
            } else {
                withAnimation(.easeOut(duration: StashSettling.ease)) { self.settlingStash = nil }
            }
        }
    }

    func dismissActionResult() {
        actionResult = nil
    }

    // The result line shows it until the second menu open after this.
    func showResult(_ summary: String, failed: Bool) {
        actionResult = summary
        actionResultFailed = failed
        menuOpensSinceResult = 0
    }

    // The result stays through the first menu open after it was set and clears on the second.
    func menuOpened() {
        guard actionResult != nil else { return }
        menuOpensSinceResult += 1
        if menuOpensSinceResult >= Self.resultMenuOpens { actionResult = nil }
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
            notPulled: notPulled, failed: failed
        )
        return (summary, !failed.isEmpty)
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

    @discardableResult
    func runAction(
        total: Int = 0, moving: Set<String> = [], settling: SettlingStash? = nil, _ work: @escaping () async -> (summary: String, failed: Bool)
    ) -> Task<Void, Never>? {
        guard !isActing else { return nil }
        guard actionGate.requestAction(isSyncing: isSyncing) else {
            endWithoutAction(ActionSummary.waitingForSync)
            return nil
        }
        isActing = true
        movingPaths = moving
        actionProgress = (0, total)
        actionResult = nil
        // The bulk pane shows the run's progress, so it returns to the menu only when the run ends.
        if pane != .backToMainAll { pane = .main }
        let started = Date()
        return Task {
            let (summary, failed) = await work()
            let run = ActionRun(started: started, summary: summary, failed: failed)
            actionHistory = actionHistoryStore.appending(run, to: actionHistory, limit: Self.historyLimit)
            actionHistoryStore.save(actionHistory)
            if let settling, !failed { settleOnRow(settling) } else { showResult(summary, failed: failed) }
            if pane == .backToMainAll { pane = .main }
            if actionGate.takeDeferredDiscovery() { await refreshRepos() } else { await loadLive() }
            movingPaths = []
            isActing = false
            let after = actionGate.afterAction()
            if let trigger = after.sync {
                syncNow(trigger: trigger)
            } else if after.discover {
                discoveryTask?.cancel()
                discoveryTask = Task { await refreshRepos() }
            }
        }
    }
}
