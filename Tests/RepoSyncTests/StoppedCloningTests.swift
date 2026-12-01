import XCTest
@testable import RepoSync

final class StoppedCloningTests: XCTestCase {
    private let started = Date(timeIntervalSince1970: 1_000_000)

    func testCopySaysHowManyClonedAndThatTheRestCloneNextSync() {
        XCTAssertEqual(StoppedCloningCopy.result(cloned: 12), "Stopped. 12 repos cloned; the rest clone on the next sync.")
        XCTAssertEqual(StoppedCloningCopy.result(cloned: 1), "Stopped. 1 repo cloned; the rest clone on the next sync.")
        XCTAssertEqual(StoppedCloningCopy.result(cloned: 0), "Stopped. No repos cloned; they clone on the next sync.")
    }

    func testAStoppedCloneRunSaysSoInHistoryAndIsAlwaysListed() {
        var run = SyncRun(started: started, duration: 3, trigger: .manual, repoCount: 4, cloned: ["api", "web"])
        run.stoppedCloning = true

        XCTAssertEqual(run.summary, "Stopped. 2 repos cloned; the rest clone on the next sync.")
        XCTAssertTrue(run.isNotable(after: run))
        XCTAssertNil(run.stopped)
    }

    func testStoppedCloningIsSavedAndOlderRunsReadAsNotStopped() throws {
        var run = SyncRun(started: started, duration: 3, trigger: .manual, repoCount: 4, cloned: ["api"], clonedPaths: ["/Code/api"])
        run.stoppedCloning = true

        let decoded = try JSONDecoder().decode(SyncRun.self, from: JSONEncoder().encode(run))
        XCTAssertTrue(decoded.stoppedCloning)

        let plain = SyncRun(started: started, duration: 3, trigger: .manual, repoCount: 4, cloned: ["api"], clonedPaths: ["/Code/api"])
        let data = try JSONEncoder().encode(plain)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("stoppedCloning"))
        XCTAssertFalse(try JSONDecoder().decode(SyncRun.self, from: data).stoppedCloning)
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
