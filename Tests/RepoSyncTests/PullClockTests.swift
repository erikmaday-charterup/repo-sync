import XCTest
@testable import RepoSync

final class PullClockTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testDueAtFirst() {
        XCTAssertTrue(PullClock().isDue(at: now))
    }

    func testIntervalAfterACheck() {
        let clock = PullClock().checked(at: now)
        XCTAssertFalse(clock.isDue(at: now.addingTimeInterval(PullClock.interval - 1)))
        XCTAssertTrue(clock.isDue(at: now.addingTimeInterval(PullClock.interval)))
        XCTAssertEqual(PullClock.interval, 180)
    }

    func testRateLimitUsesRetryAfter() {
        let clock = PullClock().rateLimited(at: now, retryAfter: 60)
        XCTAssertFalse(clock.isDue(at: now.addingTimeInterval(59)))
        XCTAssertTrue(clock.isDue(at: now.addingTimeInterval(60)))
    }

    func testRateLimitWithoutRetryAfter() {
        let clock = PullClock().rateLimited(at: now, retryAfter: nil)
        XCTAssertFalse(clock.isDue(at: now.addingTimeInterval(PullClock.rateLimitWait - 1)))
        XCTAssertTrue(clock.isDue(at: now.addingTimeInterval(PullClock.rateLimitWait)))
        XCTAssertEqual(PullClock.rateLimitWait, 900)
    }

    func testOverdueWaitsTheWakeDelay() {
        let clock = PullClock(next: now.addingTimeInterval(-3600)).woke(at: now)
        XCTAssertEqual(clock.next, now.addingTimeInterval(SyncSchedule.wakeDelay))
        XCTAssertFalse(clock.isDue(at: now))
    }

    func testNeverCheckedWaitsTheWakeDelay() {
        XCTAssertEqual(PullClock().woke(at: now).next, now.addingTimeInterval(SyncSchedule.wakeDelay))
    }

    func testWakeNeverBringsItForward() {
        let clock = PullClock(next: now.addingTimeInterval(170)).woke(at: now)
        XCTAssertEqual(clock.next, now.addingTimeInterval(170))
    }

    func testRateLimitWaitOutlastsAWake() {
        let limited = PullClock().rateLimited(at: now, retryAfter: nil)
        let woke = limited.woke(at: now.addingTimeInterval(60))
        XCTAssertEqual(woke.next, now.addingTimeInterval(PullClock.rateLimitWait))
    }
}
