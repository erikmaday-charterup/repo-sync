import XCTest
@testable import RepoSync

final class StoppedCloningTests: XCTestCase {
    private let started = Date(timeIntervalSince1970: 1_000_000)

    func testCopySaysHowManyClonedAndThatTheRestCloneNextSync() {
        XCTAssertEqual(StoppedCloningCopy.result(cloned: 12), "Stopped. 12 repos cloned; the rest clone on the next sync.")
        XCTAssertEqual(StoppedCloningCopy.result(cloned: 1), "Stopped. 1 repo cloned; the rest clone on the next sync.")
        XCTAssertEqual(StoppedCloningCopy.result(cloned: 0), "Stopped. No repos cloned; they clone on the next sync.")
    }

    // History says what happened, in the past, alongside the rest of the run.
    func testAStoppedCloneRunSaysWhereItStoppedInHistoryAndIsAlwaysListed() {
        var run = SyncRun(
            started: started, duration: 3, trigger: .manual, repoCount: 4,
            pulled: [PulledRepo(name: "infra", count: 2, commits: [])], failed: [FailedRepo(name: "billing", reason: "no")],
            cloned: ["api", "web"]
        )
        run.clonesStopped = ClonesStopped(done: 21, total: 74)

        XCTAssertEqual(run.summary, "Cloning stopped after 21 of 74, 1 pulled, 1 failed")
        XCTAssertTrue(run.isNotable(after: run))
        XCTAssertNil(run.stopped)
    }

    func testStoppedCloningIsSavedAndOlderRunsReadAsNotStopped() throws {
        var run = SyncRun(started: started, duration: 3, trigger: .manual, repoCount: 4, cloned: ["api"], clonedPaths: ["/Code/api"])
        run.clonesStopped = ClonesStopped(done: 1, total: 6)

        let decoded = try JSONDecoder().decode(SyncRun.self, from: JSONEncoder().encode(run))
        XCTAssertEqual(decoded.clonesStopped, ClonesStopped(done: 1, total: 6))

        let plain = SyncRun(started: started, duration: 3, trigger: .manual, repoCount: 4, cloned: ["api"], clonedPaths: ["/Code/api"])
        let data = try JSONEncoder().encode(plain)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("clonesStopped"))
        XCTAssertFalse(try JSONDecoder().decode(SyncRun.self, from: data).stoppedCloning)
    }

    private func activity(stopped: Bool) -> CloneActivity {
        var activity = CloneActivity()
        activity.begin(total: 4)
        for path in ["/Code/a", "/Code/b", "/Code/c"] { activity.started(path) }
        activity.finished("/Code/a", outcome: .cloned)
        activity.finished("/Code/b", outcome: .cloned)
        if stopped { activity.stop() }
        return activity
    }

    // Setup keeps saying cloning carries on until the clones in flight have really ended.
    func testSetupSaysStoppingUntilTheClonesHaveEnded() {
        let copy = CloningStepCopy(isSyncing: true, isCloning: true, activity: activity(stopped: true), stopped: false)

        XCTAssertEqual(copy.status, "Stopping…")
        XCTAssertEqual(copy.body, CloningStepCopy.keepsGoing)
    }

    func testSetupSaysStoppedOnceTheStepReturnedWithReposLeft() {
        var stopped = activity(stopped: true)
        stopped.finished("/Code/c", outcome: .stopped)
        let copy = CloningStepCopy(isSyncing: false, isCloning: false, activity: stopped, stopped: true)

        XCTAssertEqual(copy.status, "Stopped")
        XCTAssertEqual(copy.body, "Stopped. 2 repos cloned; the rest clone on the next sync.")
    }

    // Stop pressed after the last clone finished leaves nothing for the next sync, so it's an ordinary finish.
    func testAStopThatLeftNothingIsAnOrdinaryFinish() {
        var finished = activity(stopped: true)
        finished.finished("/Code/c", outcome: .cloned)
        let copy = CloningStepCopy(isSyncing: false, isCloning: false, activity: finished, stopped: false)

        XCTAssertEqual(copy.status, "Cloned 3 repos")
        XCTAssertEqual(copy.body, CloningStepCopy.keepsGoing)
    }

    func testStoppingDropsTheReposThatWerentCloned() {
        var activity = CloneActivity()
        activity.begin(total: 4)
        for path in ["/Code/a", "/Code/b", "/Code/c"] { activity.started(path) }
        activity.finished("/Code/a", outcome: .cloned)
        activity.stop()
        activity.finished("/Code/b", outcome: .stopped)
        activity.finished("/Code/c", outcome: .failed("no"))

        XCTAssertTrue(activity.stopped)
        XCTAssertEqual(activity.items.map(\.name), ["a", "c"])
        XCTAssertEqual(activity.clonedCount, 1)
        XCTAssertNil(activity.current)
    }

    func testBeginningAgainClearsTheStop() {
        var activity = CloneActivity()
        activity.begin(total: 2)
        activity.stop()
        activity.begin(total: 2)

        XCTAssertFalse(activity.stopped)
    }
}
