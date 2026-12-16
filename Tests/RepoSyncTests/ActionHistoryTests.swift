import XCTest
@testable import RepoSync

extension ActionHistoryStore {
    func load() -> [ActionRun] {
        (try? Data(contentsOf: url)).flatMap(Self.runs) ?? []
    }
}

final class ActionHistoryTests: XCTestCase {
    private func summary(
        moved: [String] = [], stashed: [String] = [], skipped: [String] = [],
        notPulled: [String] = [], failed: [String] = [], branch: String = "main", branches: [String]? = nil
    ) -> String {
        ActionSummary.backToMain(
            moved: moved, defaultBranches: branches ?? moved.map { _ in branch }, stashed: stashed, skipped: skipped,
            notPulled: notPulled, failed: failed.map { FailedRepo(name: $0, reason: "boom") }
        )
    }

    private func tempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    private func action(_ seconds: TimeInterval, _ text: String = "x") -> ActionRun {
        ActionRun(started: Date(timeIntervalSince1970: seconds), summary: text)
    }

    func testBackToMainWithStashedAndSkipped() {
        XCTAssertEqual(
            summary(moved: ["api", "web", "quotes"], stashed: ["quotes"], skipped: ["checkout"]),
            "Moved 3 repos back to main. Stashed quotes, skipped checkout."
        )
    }

    func testBackToMainSingleRepo() {
        XCTAssertEqual(summary(moved: ["api"]), "Moved api back to main.")
    }

    func testBackToMainSingleRepoNotPulled() {
        XCTAssertEqual(summary(moved: ["api"], notPulled: ["api"]), "Moved api back to main, not pulled.")
    }

    func testBackToMainSeveralReposSomeNotPulled() {
        XCTAssertEqual(
            summary(moved: ["api", "web", "quotes"], notPulled: ["web"]),
            "Moved 3 repos back to main. web not pulled."
        )
    }

    func testBackToMainFailureAppends() {
        XCTAssertEqual(summary(moved: ["api"], failed: ["infra"]), "Moved api back to main. infra failed: boom.")
    }

    func testBackToMainOnlyStashedCapitalizes() {
        XCTAssertEqual(summary(moved: ["api", "web"], stashed: ["web"]), "Moved 2 repos back to main. Stashed web.")
    }

    func testBackToMainOnlySkippedCapitalizes() {
        XCTAssertEqual(summary(moved: ["api", "web"], skipped: ["checkout"]), "Moved 2 repos back to main. Skipped checkout.")
    }

    func testBackToMainJoinsNamesInOrderAndUsesBranch() {
        XCTAssertEqual(
            summary(moved: ["a", "b"], stashed: ["b", "a"], failed: ["x", "y"], branch: "master"),
            "Moved 2 repos back to master. Stashed b, a. x, y failed. x: boom."
        )
    }

    func testBackToMainNothingMovedWithFailures() {
        XCTAssertEqual(summary(failed: ["infra", "web"]), "infra, web failed. infra: boom.")
    }

    func testBackToMainNothingMovedFailuresThenSkipped() {
        XCTAssertEqual(summary(skipped: ["checkout"], failed: ["infra"]), "infra failed: boom. Skipped checkout.")
    }

    func testBackToMainMixedDefaultBranchesSaysTheDefaultBranch() {
        XCTAssertEqual(
            summary(moved: ["api", "legacy"], branches: ["main", "master"]),
            "Moved 2 repos back to the default branch."
        )
        XCTAssertEqual(summary(moved: ["legacy"], branches: ["master"]), "Moved legacy back to master.")
    }

    func testBackToMainFailureReasonDropsGitsTrailingPunctuation() {
        let failed = [FailedRepo(name: "infra", reason: "Your local changes to the following files would be overwritten by checkout:")]
        XCTAssertEqual(
            ActionSummary.backToMain(moved: [], defaultBranches: [], stashed: [], skipped: [], notPulled: [], failed: failed),
            "infra failed: Your local changes to the following files would be overwritten by checkout."
        )
    }

    func testRestored() {
        XCTAssertEqual(
            ActionSummary.restored(files: 3, branch: "feature/promo", repo: "checkout"),
            "Put 3 files back on feature/promo in checkout."
        )
        XCTAssertEqual(
            ActionSummary.restored(files: 1, branch: "feature/promo", repo: "checkout"),
            "Put 1 file back on feature/promo in checkout."
        )
        XCTAssertEqual(
            ActionSummary.restoredAfterSwitch(files: 3, branch: "feature/promo", repo: "checkout"),
            "Switched checkout to feature/promo and put 3 files back."
        )
        XCTAssertEqual(
            ActionSummary.restoredAfterSwitch(files: 1, branch: "feature/promo", repo: "checkout"),
            "Switched checkout to feature/promo and put 1 file back."
        )
    }

    func testWorktreeAndStashSummaries() {
        XCTAssertEqual(ActionSummary.removedWorktree(branch: "fix/a", repo: "api"), "Removed the fix/a worktree from api.")
        XCTAssertEqual(ActionSummary.clearedStale(count: 1), "Cleared 1 worktree entry whose folder was gone.")
        XCTAssertEqual(ActionSummary.clearedEntry(branch: "fix/a", repo: "api"), "Cleared the fix/a worktree entry from api. The branch stays.")
        XCTAssertEqual(ActionSummary.clearedEntry(branch: "detached", repo: "api"), "Cleared a detached worktree entry from api. Its commits stay in api.")
        XCTAssertEqual(ActionSummary.entryChanged(folder: "api-fix"), "api-fix changed while this was open, so nothing was cleared.")
        XCTAssertEqual(ActionSummary.keptEntry(repo: "api"), "Nothing was cleared: this worktree in api has commits that are on no branch.")
        XCTAssertEqual(ActionSummary.cleanedUp(WorktreeCleanUp(cleared: 2)).summary, "Cleared 2 worktree entries whose folders were gone.")
        XCTAssertFalse(ActionSummary.cleanedUp(WorktreeCleanUp(cleared: 2)).failed)
        XCTAssertEqual(
            ActionSummary.cleanedUp(WorktreeCleanUp(cleared: 1, kept: 1)).summary,
            "Cleared 1 worktree entry whose folder was gone. Kept 1 whose commits are on no branch."
        )
        let changed = ActionSummary.cleanedUp(WorktreeCleanUp(cleared: 0))
        XCTAssertEqual(changed.summary, "Nothing was cleared: the worktrees changed while this was open.")
        XCTAssertTrue(changed.failed)
        let failed = ActionSummary.cleanedUp(WorktreeCleanUp(cleared: 0, failures: ["/x/a: boom", "/x/b: boom"]))
        XCTAssertEqual(failed.summary, "Couldn't clear 2 worktree entries. Repo Sync's log says why.")
        XCTAssertTrue(failed.failed)
        let some = ActionSummary.cleanedUp(WorktreeCleanUp(cleared: 1, failures: ["/x/a: boom"]))
        XCTAssertEqual(some.summary, "Cleared 1 worktree entry whose folder was gone. Couldn't clear 1; Repo Sync's log says why.")
        XCTAssertTrue(some.failed)
        XCTAssertEqual(
            ActionSummary.cleanedUp(WorktreeCleanUp(cleared: 0, kept: 2)).summary,
            "Nothing was cleared: the worktrees changed while this was open. Kept 2 whose commits are on no branch."
        )
        XCTAssertEqual(ActionSummary.clearedStale(count: 4), "Cleared 4 worktree entries whose folders were gone.")
        XCTAssertEqual(ActionSummary.deletedStash(branch: "fix/a", repo: "api"), "Deleted the stash from fix/a in api.")
        XCTAssertEqual(ActionSummary.worktreeChanged(folder: "api-fix"), "api-fix changed while this was open, so nothing was removed.")
        XCTAssertEqual(
            ActionSummary.worktreeNotRemoved(branch: "fix/a", repo: "api", reason: WorktreeRemoval.repoInside(at: ".claude/worktrees/fix")),
            "Couldn't remove the fix/a worktree from api. Another repo is inside its folder, at .claude/worktrees/fix."
        )
        XCTAssertEqual(
            ActionSummary.worktreeNotRemoved(branch: "fix/a", repo: "api", reason: WorktreeRemoval.unusedSubmodule(named: "lib")),
            "Couldn't remove the fix/a worktree from api. A submodule it no longer uses has unpushed commits: lib."
        )
        XCTAssertEqual(
            ActionSummary.worktreeNotRemoved(branch: "fix/a", repo: "api", reason: WorktreeRemoval.submoduleNotChecked(named: "lib")),
            "Couldn't remove the fix/a worktree from api. Couldn't check a submodule it no longer uses: lib."
        )
        XCTAssertEqual(
            ActionSummary.worktreeNotRemoved(branch: "fix/a", repo: "api", reason: WorktreeRemoval.submoduleInTheWay(named: "lib")),
            "Couldn't remove the fix/a worktree from api. Git won't remove a folder that keeps a submodule it no longer uses: lib."
        )
        XCTAssertEqual(
            ActionSummary.worktreeNotRemoved(branch: "fix/a", repo: "api", reason: WorktreeRemoval.notSearched),
            "Couldn't remove the fix/a worktree from api. Couldn't check its folder for other repos."
        )
        XCTAssertEqual(
            ActionSummary.worktreeNotRemoved(branch: "fix/a", repo: "api", reason: "fatal: validation failed"),
            "Couldn't remove the fix/a worktree from api", "git's own words go to the log"
        )
    }

    func testWorktreeRemovalsThatWentPartWay() {
        let path = NSHomeDirectory() + "/Code/api-fix"
        XCTAssertEqual(
            ActionSummary.worktreeFilesLeft(branch: "fix/a", repo: "api", path: path),
            "Removed the fix/a worktree from api, but some files are left in ~/Code/api-fix."
        )
        XCTAssertEqual(
            ActionSummary.worktreeUnfinished(branch: "fix/a", repo: "api", path: path),
            "Couldn't remove the fix/a worktree from api: git didn't finish removing its folder, so some files in ~/Code/api-fix may already be gone."
        )
        XCTAssertEqual(
            ActionSummary.worktreeStillListed(branch: "fix/a", repo: "api"),
            "Removed the folder of the fix/a worktree in api, but git still lists the folder."
        )
        XCTAssertEqual(
            ActionSummary.worktreeRefused(branch: "fix/a", repo: "api"),
            "Couldn't remove the fix/a worktree from api: git wouldn't remove its folder. The log has the details."
        )
    }

    func testRefusalSummaries() {
        XCTAssertEqual(ActionSummary.couldNotMoveBack(repo: "infra", reason: "Rebase in progress"), "Couldn't move infra back: Rebase in progress.")
        XCTAssertEqual(ActionSummary.nothingToMoveBack(repo: "api"), "Nothing to move back in api.")
    }

    func testStoreRoundTripAndMissingFile() throws {
        let store = ActionHistoryStore(url: try tempDir().appendingPathComponent("actions.json"))
        XCTAssertEqual(store.load(), [])
        let runs = [action(2), action(1)]
        try store.save(runs)
        XCTAssertEqual(store.load(), runs)
    }

    func testFailedFlagRoundTrips() throws {
        let store = ActionHistoryStore(url: try tempDir().appendingPathComponent("actions.json"))
        let runs = [ActionRun(started: Date(timeIntervalSince1970: 1), summary: "x", failed: true), action(0)]
        try store.save(runs)
        XCTAssertEqual(store.load().map(\.failed), [true, false])
    }

    func testFileWrittenBeforeTheFailedFlagStillLoads() throws {
        let url = try tempDir().appendingPathComponent("actions.json")
        let written = """
        [{"id":"7D3C1F0A-2B4E-4C5D-8E9F-0A1B2C3D4E5F","started":700000000,"summary":"Moved api back to main."}]
        """
        try Data(written.utf8).write(to: url)

        let loaded = ActionHistoryStore(url: url).load()

        XCTAssertEqual(loaded.count, 1)
        XCTAssertEqual(loaded[0].summary, "Moved api back to main.")
        XCTAssertEqual(loaded[0].started, Date(timeIntervalSinceReferenceDate: 700_000_000))
        XCTAssertFalse(loaded[0].failed)
    }

    // What 1.2.0's own encoder writes.
    func testAFileFrom120StillLoads() throws {
        let url = try tempDir().appendingPathComponent("actions.json")
        let written = """
        [{"started":819072729.786965,"summary":"Deleted fix\\/rate-limits in api","id":"092862F2-AFA1-4F2D-914D-EDA157A10681","failed":false},\
        {"started":819072729.786969,"summary":"Plain","id":"E07475D8-0FB7-414E-98B0-03428CD0B243","failed":true}]
        """
        try Data(written.utf8).write(to: url)
        let loaded = ActionHistoryStore(url: url).load()
        XCTAssertEqual(loaded.map(\.summary), ["Deleted fix/rate-limits in api", "Plain"])
        XCTAssertEqual(loaded.map(\.failed), [false, true])
        XCTAssertEqual(loaded.map(\.deleted), [nil, nil])
    }

    private func deletedRun(_ deleted: Date, remote: String? = "origin") -> ActionRun {
        ActionRun(started: deleted, summary: "Deleted fix/rate-limits in api (was a1b2c3d)", deleted: DeletedBranch(
            repoPath: "/Users/me/Code/api", repoName: "api", branch: "fix/rate-limits", tip: String(repeating: "a", count: 40),
            ref: "refs/repo-sync/deleted/1797000000-abcd1234/fix/rate-limits", remote: remote, merge: remote.map { _ in "refs/heads/fix/rate-limits" },
            deleted: deleted
        ))
    }

    func testADeletedBranchRoundTrips() throws {
        let store = ActionHistoryStore(url: try tempDir().appendingPathComponent("actions.json"))
        let runs = [deletedRun(Date(timeIntervalSince1970: 1_797_000_000)), deletedRun(Date(timeIntervalSince1970: 1_796_000_000), remote: nil), action(0)]
        try store.save(runs)
        XCTAssertEqual(store.load(), runs)
    }

    // How 1.2.0 decodes a line of actions.json, copied from `git show v1.2.0:Sources/RepoSync/Actions/ActionHistory.swift`.
    private struct ActionRun120: Decodable {
        let id: UUID
        let started: Date
        let summary: String
        let failed: Bool

        private enum CodingKeys: String, CodingKey {
            case id, started, summary, failed
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            id = try container.decode(UUID.self, forKey: .id)
            started = try container.decode(Date.self, forKey: .started)
            summary = try container.decode(String.self, forKey: .summary)
            failed = try container.decodeIfPresent(Bool.self, forKey: .failed) ?? false
        }
    }

    func test120LoadsAFileWithADeletedBranchInIt() throws {
        let url = try tempDir().appendingPathComponent("actions.json")
        let runs = [deletedRun(Date(timeIntervalSince1970: 1_797_000_000)), action(0)]
        try ActionHistoryStore(url: url).save(runs)
        let read = try JSONDecoder().decode([ActionRun120].self, from: Data(contentsOf: url))
        XCTAssertEqual(read.map(\.id), runs.map(\.id))
        XCTAssertEqual(read.map(\.started), runs.map(\.started))
        XCTAssertEqual(read.map(\.summary), runs.map(\.summary))
    }

    func testABranchIsOfferedForThirtyDaysWhileItsRepoIsThere() {
        let deleted = Date(timeIntervalSince1970: 1_797_000_000), run = deletedRun(deleted)
        func isRepoFound(after seconds: TimeInterval, _ run: ActionRun, repos: [String] = ["/Users/me/Code/API", "/Users/me/Code/docs-site"]) -> Bool? {
            run.putBackOffer(now: deleted.addingTimeInterval(seconds), repoKeys: Set(repos.map(RepoPaths.key)))?.isRepoFound
        }
        XCTAssertEqual(isRepoFound(after: 0, run), true)
        XCTAssertEqual(isRepoFound(after: DeletedBranches.keptFor - 1, run), true)
        XCTAssertNil(isRepoFound(after: DeletedBranches.keptFor, run))
        XCTAssertEqual(isRepoFound(after: 0, run, repos: ["/Users/me/Work/api"]), false, "it's shown, but can't be used")
        XCTAssertNil(isRepoFound(after: 0, action(0)))
    }

    func testTheLimitNeverDropsALineWhoseBranchCanStillBePutBack() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let store = ActionHistoryStore(url: try tempDir().appendingPathComponent("actions.json"))
        let recent = deletedRun(now.addingTimeInterval(-29 * 86_400)), old = deletedRun(now.addingTimeInterval(-31 * 86_400))
        let added = action(3), shown = action(2)
        XCTAssertEqual(store.appending(added, to: [shown, action(1), recent, action(0), old], limit: 2, now: now), [added, shown, recent])
        var used = recent
        used.deleted = nil
        XCTAssertEqual(store.appending(added, to: [shown, used], limit: 2, now: now), [added, shown])
    }

    func testOneBadLineLosesOnlyItself() throws {
        let good = #"{"id":"092862F2-AFA1-4F2D-914D-EDA157A10681","started":819072729,"summary":"Plain","failed":false}"#
        let badBranch = #"{"id":"E07475D8-0FB7-414E-98B0-03428CD0B243","started":819072730,"summary":"Deleted fix","failed":true,"deleted":{"branch":7}}"#
        let loaded = try XCTUnwrap(ActionHistoryStore.runs(in: Data(#"[{"summary":"No id"},\#(good),7,null,\#(badBranch)]"#.utf8)))
        XCTAssertEqual(loaded.map(\.summary), ["Plain", "Deleted fix"])
        XCTAssertEqual(loaded.map(\.failed), [false, true])
        XCTAssertEqual(loaded.map(\.deleted), [nil, nil])
        XCTAssertNil(ActionHistoryStore.runs(in: Data("not json".utf8)))
        XCTAssertNil(ActionHistoryStore.runs(in: Data(good.utf8)))
    }

    func testThePutBackSummaries() {
        func summary(_ results: [(String, DeletedBranches.PutBack)]) -> [String] {
            let (text, failed) = ActionSummary.putBack(results.map { (branch: $0.0, repo: "api", result: $0.1) })
            return [text, failed ? "failed" : "fine"]
        }
        XCTAssertEqual(summary([("fix/nav-focus", .done)]), ["Put fix/nav-focus back in api.", "fine"])
        XCTAssertEqual(summary([("fix/nav-focus", .nameTaken)]), ["Couldn't put fix/nav-focus back in api: a branch with that name is already there.", "failed"])
        XCTAssertEqual(summary([("fix/nav-focus", .gone)]), ["Couldn't put fix/nav-focus back in api: its saved commit is gone.", "failed"])
        XCTAssertEqual(
            summary([("feature", .failed(ActionSummary.branchInTheWay("feature/x")))]),
            ["Couldn't put feature back in api: the branch feature/x is in the way.", "failed"]
        )
        XCTAssertEqual(summary([("a", .done), ("b", .done), ("c", .done)]), ["Put 3 branches back.", "fine"])
        XCTAssertEqual(
            summary([("a", .done), ("b", .gone), ("c", .done)]), ["Put 2 branches back. Couldn't put b back in api: its saved commit is gone.", "failed"]
        )
        XCTAssertEqual(summary([("a", .done), ("b", .gone), ("c", .nameTaken)]), ["Put 1 branch back. Couldn't put back 2; Repo Sync's log says why.", "failed"])
        XCTAssertEqual(summary([("fix/nav-focus", .untracked)]), ["Put fix/nav-focus back in api, but couldn't restore what it tracks on GitHub.", "failed"])
        XCTAssertEqual(
            summary([("a", .done), ("b", .untracked)]), ["Put 2 branches back, but couldn't restore what b tracks on GitHub.", "failed"]
        )
        XCTAssertEqual(
            summary([("a", .untracked), ("b", .untracked), ("c", .done), ("d", .gone)]),
            ["Put 3 branches back, but couldn't restore what 2 of them track on GitHub. Couldn't put d back in api: its saved commit is gone.", "failed"]
        )
        XCTAssertEqual(summary([("b", .gone), ("c", .nameTaken)]), ["Couldn't put back 2 branches; Repo Sync's log says why.", "failed"])
    }

    func testUnreadableFileLoadsEmpty() throws {
        let url = try tempDir().appendingPathComponent("actions.json")
        try Data("not json".utf8).write(to: url)
        XCTAssertEqual(ActionHistoryStore(url: url).load(), [])
    }

    func testAppendingPutsNewestFirstAndCaps() throws {
        let store = ActionHistoryStore(url: try tempDir().appendingPathComponent("actions.json"))
        let existing = [action(2), action(1)]
        let added = action(3)
        XCTAssertEqual(store.appending(added, to: existing, limit: 5), [added] + existing)
        XCTAssertEqual(store.appending(added, to: existing, limit: 2), [added, existing[0]])
        XCTAssertEqual(existing.count, 2)
    }

    func testHistoryJsonUntouched() throws {
        let dir = try tempDir()
        let historyURL = dir.appendingPathComponent("history.json")
        let syncRuns = [syncRun(1), syncRun(2)]
        try JSONEncoder().encode(syncRuns).write(to: historyURL)

        try ActionHistoryStore(url: dir.appendingPathComponent("actions.json")).save([action(3)])

        let decoded = try JSONDecoder().decode([SyncRun].self, from: Data(contentsOf: historyURL))
        XCTAssertEqual(decoded.count, 2)
    }

    func testMergedNewestFirst() {
        let sync = [syncRun(10), syncRun(30)]
        let actions = [action(20), action(40)]
        let merged = ActionHistoryStore.merged(sync: sync, actions: actions)
        XCTAssertEqual(merged.map { $0.started.timeIntervalSince1970 }, [40, 30, 20, 10])
        XCTAssertEqual(merged.map(\.id), [actions[1].id, sync[1].id, actions[0].id, sync[0].id])
    }

    func testGroupingKeepsActionsAndCountsOnlyQuietSyncRuns() {
        let pulled = [PulledRepo(name: "api", count: 1, commits: [])]
        let busy = SyncRun(started: Date(timeIntervalSince1970: 50), duration: 1, trigger: .schedule, repoCount: 1, pulled: pulled)
        let sync = [busy, syncRun(40), syncRun(30)]
        let actions = [action(45, "Removed a worktree."), action(5, "Older day.")]
        let days = HistoryDay.group(sync: sync, actions: actions) { $0.timeIntervalSince1970 >= 10 ? "Today" : "Earlier" }
        XCTAssertEqual(days.map(\.title), ["Today", "Earlier"])
        XCTAssertEqual(days[0].notable.map(\.id), [busy.id, actions[0].id])
        XCTAssertEqual(days[0].quiet, 2)
        XCTAssertEqual(days[1].notable.map(\.id), [actions[1].id])
        XCTAssertEqual(days[1].quiet, 0)
    }

    private func syncRun(_ seconds: TimeInterval) -> SyncRun {
        SyncRun(started: Date(timeIntervalSince1970: seconds), duration: 1, trigger: .schedule, repoCount: 1)
    }

    func testTheSummarySaysWhatStaysOnTheBranch() {
        let one = ActionSummary.backToMain(moved: ["api"], defaultBranches: ["main"], stashed: [], skipped: [], notPulled: [], failed: [],
                                           leftUnpushed: [UnpushedBranch(repo: "api", branch: "feature/login-form", commits: 3)])
        XCTAssertEqual(one, "Moved api back to main. feature/login-form in api keeps 3 commits that aren't on GitHub.")
    }

    func testTheSummarySaysOneCommitInTheSingular() {
        let one = ActionSummary.backToMain(moved: ["api"], defaultBranches: ["main"], stashed: [], skipped: [], notPulled: [], failed: [],
                                           leftUnpushed: [UnpushedBranch(repo: "api", branch: "feature/login-form", commits: 1)])
        XCTAssertEqual(one, "Moved api back to main. feature/login-form in api keeps 1 commit that isn't on GitHub.")
    }

    func testTheSummaryCountsSeveralBranchesLeftWithWork() {
        let left = [UnpushedBranch(repo: "api", branch: "feature/login-form", commits: 3),
                    UnpushedBranch(repo: "web-app", branch: "spike/new-cache", commits: 1),
                    UnpushedBranch(repo: "docs-site", branch: "chore/typos", commits: 2)]
        let several = ActionSummary.backToMain(moved: ["api", "web-app", "docs-site"], defaultBranches: ["main", "main", "main"],
                                               stashed: [], skipped: [], notPulled: [], failed: [], leftUnpushed: left)
        XCTAssertEqual(several, "Moved 3 repos back to main. 3 branches keep commits that aren't on GitHub.")
    }

    func testTheUnpushedSentenceComesAfterStashedAndBeforeAFailure() {
        let text = ActionSummary.backToMain(
            moved: ["api", "web-app"], defaultBranches: ["main", "main"], stashed: ["web-app"], skipped: ["core-api"], notPulled: [],
            failed: [FailedRepo(name: "docs-site", reason: "boom")],
            leftUnpushed: [UnpushedBranch(repo: "api", branch: "feature/login-form", commits: 2)]
        )
        XCTAssertEqual(
            text,
            "Moved 2 repos back to main. Stashed web-app, skipped core-api. feature/login-form in api keeps 2 commits that aren't on GitHub. docs-site failed: boom."
        )
    }

    // MARK: Cleaning up

    private func cleanUpItem(_ branch: String?, folder: String? = nil) -> CleanUpItem {
        let details = folder.map {
            WorktreeDetails(
                repoName: "api", repoPath: "/code/api", worktree: Worktree(path: $0, branch: branch ?? WorktreeActions.detached, head: "abc"), changes: [],
                ignored: [], hasSubmodules: false, headIsKept: true, lastCommit: nil, driveConnected: true, readError: nil
            )
        }
        return CleanUpItem(
            repoName: "api", repoPath: "/code/api", branch: branch, tip: "0123456789abcdef", tracking: nil, folder: details, missingEntry: nil,
            reason: .mergedInto("main"), startsTicked: false, unmergedCommits: 0, onlyHereCommits: 0, lastMoved: nil
        )
    }

    private func cleaned(_ outcomes: [(CleanUpItem, CleanUpOutcome)]) -> String {
        ActionSummary.cleanUp(outcomes.map { (item: $0.0, outcome: $0.1) }).summary
    }

    func testCleanUpLines() {
        let home = NSHomeDirectory() + "/Code/api-fix"
        let branch = cleanUpItem("fix/a"), both = cleanUpItem("fix/a", folder: home), folder = cleanUpItem(nil, folder: home)
        let lines: [(CleanUpItem, CleanUpOutcome, String)] = [
            (branch, .deleted(nil), "Deleted fix/a in api (was 0123456)"),
            (both, .deleted(nil), "Deleted fix/a in api (was 0123456) with its folder ~/Code/api-fix"),
            (folder, .deleted(nil), "Removed the folder ~/Code/api-fix from api"),
            (both, .changed, "Kept fix/a in api: it changed since it was checked"),
            (folder, .changed, "Kept the folder ~/Code/api-fix in api: it changed since it was checked"),
            (both, .folderOnly("it's checked out"), "Removed the folder ~/Code/api-fix from api, but couldn't delete its branch fix/a: it's checked out"),
            (both, .filesLeft, "Removed the folder ~/Code/api-fix from api, but some files are left in it, so its branch fix/a was kept"),
            (folder, .filesLeft, "Removed the folder ~/Code/api-fix from api, but some files are left in it"),
            (both, .unfinished, "Couldn't delete fix/a in api: git didn't finish removing its folder, so some files in ~/Code/api-fix may already be gone"),
            (folder, .unfinished, "Couldn't remove the folder ~/Code/api-fix from api: git didn't finish, so some of its files may already be gone"),
            (both, .failed("Locked: on a usb stick"), "Couldn't delete fix/a in api: locked: on a usb stick"),
            (folder, .failed(ActionSummary.gitRefused), "Couldn't remove the folder ~/Code/api-fix from api: git refused. The log has the details"),
        ]
        for (item, outcome, line) in lines {
            XCTAssertEqual(ActionSummary.cleanUpLine(item, outcome: outcome), line)
            let one = ActionSummary.cleanUp([(item: item, outcome: outcome)])
            XCTAssertEqual(one.summary, line + ".")
            if case .deleted = outcome { XCTAssertFalse(one.failed) } else { XCTAssertTrue(one.failed) }
        }
    }

    func testCleanUpSummaries() {
        let branch = cleanUpItem("fix/a"), both = cleanUpItem("fix/b", folder: "/code/api-b"), folder = cleanUpItem(nil, folder: "/code/api-c")
        let gone = CleanUpOutcome.deleted(nil)
        XCTAssertEqual(cleaned(Array(repeating: (branch, gone), count: 4) + [(both, gone), (both, gone)]), "Deleted 6 branches and 2 folders.")
        XCTAssertEqual(cleaned([(folder, gone), (folder, gone)]), "Deleted 2 folders.")
        XCTAssertEqual(cleaned([(branch, .changed), (branch, .changed)]), "Kept 2 that changed.")
        XCTAssertEqual(
            cleaned([(both, gone), (branch, .changed), (branch, .failed("no"))]),
            "Deleted 1 branch and 1 folder. Kept 1 that changed. Couldn't delete 1. See History."
        )
        XCTAssertEqual(
            cleaned([(both, .folderOnly("no")), (cleanUpItem("fix/d", folder: "/code/api-d"), .folderOnly("no"))]),
            "Removed the folders of fix/b and fix/d, but couldn't delete the branches. See History."
        )
        XCTAssertEqual(
            cleaned([(branch, gone), (both, .filesLeft)]),
            "Deleted 1 branch. Removed the folder /code/api-b, but some files are left in it. Kept fix/b. See History."
        )
        XCTAssertEqual(
            cleaned([(folder, .filesLeft), (both, .filesLeft)]),
            "Removed the folders /code/api-c and /code/api-b, but some files are left in them. Kept fix/b. See History."
        )
        XCTAssertEqual(
            cleaned([(branch, gone), (both, .unfinished), (branch, .failed("no"))]),
            "Deleted 1 branch. Couldn't delete 2. Some files in /code/api-b may already be gone. See History."
        )
        XCTAssertEqual(cleaned([]), "Nothing was deleted.", "Quit came before the first")
    }
}
