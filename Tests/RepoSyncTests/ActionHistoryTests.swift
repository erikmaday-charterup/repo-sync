import XCTest
@testable import RepoSync

final class ActionHistoryTests: XCTestCase {
    private func summary(
        moved: [String] = [], stashed: [String] = [], skipped: [String] = [],
        notPulled: [String] = [], failed: [String] = [], branch: String = "main"
    ) -> String {
        ActionSummary.backToMain(
            moved: moved, stashed: stashed, skipped: skipped,
            notPulled: notPulled, failed: failed, defaultBranch: branch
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
        XCTAssertEqual(summary(moved: ["api"], failed: ["infra"]), "Moved api back to main. infra failed.")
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
            "Moved 2 repos back to master. Stashed b, a. x, y failed."
        )
    }

    func testBackToMainNothingMovedWithFailures() {
        XCTAssertEqual(summary(failed: ["infra", "web"]), "infra, web failed.")
    }

    func testBackToMainNothingMovedFailuresThenSkipped() {
        XCTAssertEqual(summary(skipped: ["checkout"], failed: ["infra"]), "infra failed. Skipped checkout.")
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
    }

    func testWorktreeAndStashSummaries() {
        XCTAssertEqual(ActionSummary.removedWorktree(branch: "fix/a", repo: "api"), "Removed the fix/a worktree from api.")
        XCTAssertEqual(ActionSummary.clearedStale(count: 1), "Cleared 1 stale worktree entry.")
        XCTAssertEqual(ActionSummary.clearedStale(count: 4), "Cleared 4 stale worktree entries.")
        XCTAssertEqual(ActionSummary.deletedStash(branch: "fix/a", repo: "api"), "Deleted the stash from fix/a in api.")
        XCTAssertEqual(ActionSummary.worktreeChanged(folder: "api-fix"), "api-fix changed while this was open, so nothing was removed.")
    }

    func testRefusalSummaries() {
        XCTAssertEqual(ActionSummary.couldNotMoveBack(repo: "infra", reason: "Rebase in progress"), "Couldn't move infra back: Rebase in progress.")
        XCTAssertEqual(ActionSummary.nothingToMoveBack(repo: "api"), "Nothing to move back in api.")
    }

    func testStoreRoundTripAndMissingFile() throws {
        let store = ActionHistoryStore(url: try tempDir().appendingPathComponent("actions.json"))
        XCTAssertEqual(store.load(), [])
        let runs = [action(2), action(1)]
        store.save(runs)
        XCTAssertEqual(store.load(), runs)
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

        ActionHistoryStore(url: dir.appendingPathComponent("actions.json")).save([action(3)])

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
}
