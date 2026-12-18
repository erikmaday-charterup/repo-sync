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

    func testWakeBringsItForward() {
        let clock = PullClock(next: now.addingTimeInterval(170)).woke(at: now)
        XCTAssertFalse(clock.isDue(at: now.addingTimeInterval(SyncSchedule.wakeDelay - 1)))
        XCTAssertTrue(clock.isDue(at: now.addingTimeInterval(SyncSchedule.wakeDelay)))
    }

    func testWakeNeverPushesItBack() {
        let clock = PullClock(next: now.addingTimeInterval(5)).woke(at: now)
        XCTAssertTrue(clock.isDue(at: now.addingTimeInterval(5)))
        XCTAssertEqual(clock.next, now.addingTimeInterval(5))
    }
}
