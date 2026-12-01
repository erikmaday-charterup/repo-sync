import XCTest
@testable import RepoSync

final class SyncScheduleTests: XCTestCase {
    private let hour: TimeInterval = 60 * 60
    private let start = Date(timeIntervalSinceReferenceDate: 800_000_000)

    func testNothingRunYetIsDueNow() {
        XCTAssertEqual(SyncSchedule().next(lastSync: nil, interval: hour, now: start), start)
    }

    func testASyncIsDueAnIntervalAfterTheLastOne() {
        let schedule = SyncSchedule().attempted(at: start, outcome: .reached)

        XCTAssertEqual(schedule.next(lastSync: start, interval: hour, now: start), start.addingTimeInterval(hour))
        XCTAssertFalse(schedule.isRetrying)
    }

    // A refused login or a missing folder doesn't move the last sync, and still waits a full interval.
    func testAStoppedRunWaitsAnIntervalFromTheAttempt() {
        let lastSync = start.addingTimeInterval(-3 * hour)
        let schedule = SyncSchedule().attempted(at: start, outcome: .stopped)

        XCTAssertEqual(schedule.next(lastSync: lastSync, interval: hour, now: start), start.addingTimeInterval(hour))
    }

    func testOfflineRetriesAfterOneMinuteThenFiveThenTheInterval() {
        let lastSync = start.addingTimeInterval(-2 * hour)
        let first = SyncSchedule().attempted(at: start, outcome: .offline)
        XCTAssertTrue(first.isRetrying)
        XCTAssertEqual(first.next(lastSync: lastSync, interval: hour, now: start), start.addingTimeInterval(60))

        let secondTry = start.addingTimeInterval(60)
        let second = first.attempted(at: secondTry, outcome: .offline)
        XCTAssertEqual(second.next(lastSync: lastSync, interval: hour, now: secondTry), secondTry.addingTimeInterval(5 * 60))

        let thirdTry = secondTry.addingTimeInterval(5 * 60)
        let third = second.attempted(at: thirdTry, outcome: .offline)
        XCTAssertEqual(third.next(lastSync: lastSync, interval: hour, now: thirdTry), thirdTry.addingTimeInterval(hour))
        XCTAssertFalse(third.reachFailing)
    }

    // Online but GitHub doesn't answer: the same quiet retries, then a failure once they've been used up.
    func testGitHubNotAnsweringWhileOnlineFailsAfterTheRetries() {
        let first = SyncSchedule().attempted(at: start, outcome: .unreachable)
        XCTAssertEqual(first.next(lastSync: nil, interval: hour, now: start), start.addingTimeInterval(60))
        XCTAssertFalse(first.reachFailing)
        let second = first.attempted(at: start.addingTimeInterval(60), outcome: .unreachable)
        XCTAssertFalse(second.reachFailing)
        let third = second.attempted(at: start.addingTimeInterval(360), outcome: .unreachable)
        XCTAssertTrue(third.reachFailing)
        XCTAssertFalse(third.attempted(at: start.addingTimeInterval(hour), outcome: .reached).reachFailing)
    }

    // Port 22 blocked, and a slow-Wi-Fi offline try lands between online ones: the online tries keep their own 1 and 5 minute
    // retries and their count, so it still fails on the third online try.
    func testAnOfflineTryNeitherResetsNorUsesUpTheOnlineRetries() {
        let first = SyncSchedule().attempted(at: start, outcome: .unreachable)
        let offlineAt = start.addingTimeInterval(60)
        let offline = first.attempted(at: offlineAt, outcome: .offline)
        XCTAssertEqual(offline.next(lastSync: nil, interval: hour, now: offlineAt), offlineAt.addingTimeInterval(60))
        XCTAssertFalse(offline.reachFailing)

        let secondAt = offlineAt.addingTimeInterval(60)
        let second = offline.attempted(at: secondAt, outcome: .unreachable)
        XCTAssertEqual(second.next(lastSync: nil, interval: hour, now: secondAt), secondAt.addingTimeInterval(5 * 60))
        XCTAssertTrue(second.quickRetryPending)
        XCTAssertFalse(second.reachFailing)

        let thirdAt = secondAt.addingTimeInterval(5 * 60)
        let third = second.attempted(at: thirdAt, outcome: .unreachable)
        XCTAssertTrue(third.reachFailing)
        XCTAssertFalse(third.quickRetryPending)
        XCTAssertEqual(third.next(lastSync: nil, interval: hour, now: thirdAt), thirdAt.addingTimeInterval(hour))
    }

    func testAQuickRetryIsPendingOnlyWhileTheLadderLasts() {
        XCTAssertFalse(SyncSchedule().quickRetryPending)
        XCTAssertFalse(SyncSchedule().attempted(at: start, outcome: .stopped).quickRetryPending)
        let offline = (0..<3).reduce(SyncSchedule()) { schedule, _ in schedule.attempted(at: start, outcome: .offline) }
        XCTAssertFalse(offline.quickRetryPending)
        XCTAssertTrue(offline.networkCameBack(at: start).quickRetryPending)
    }

    // A sync that ends while the Mac is going to sleep doesn't lift the hold.
    func testARunDoesntLiftTheSleepHold() {
        let schedule = SyncSchedule().asleep().attempted(at: start, outcome: .reached)

        XCTAssertEqual(schedule.next(lastSync: start, interval: hour, now: start.addingTimeInterval(3 * hour)), .distantFuture)
        XCTAssertEqual(
            schedule.woke(at: start.addingTimeInterval(3 * hour)).next(lastSync: start, interval: hour, now: start.addingTimeInterval(3 * hour)),
            start.addingTimeInterval(3 * hour + SyncSchedule.wakeDelay)
        )
    }

    func testARunThatReachesGitHubEndsTheRetries() {
        let back = start.addingTimeInterval(60)
        let schedule = SyncSchedule().attempted(at: start, outcome: .offline).attempted(at: back, outcome: .reached)

        XCTAssertFalse(schedule.isRetrying)
        XCTAssertEqual(schedule.next(lastSync: back, interval: hour, now: back), back.addingTimeInterval(hour))
    }

    func testTheNetworkComingBackRetriesWithinSeconds() {
        let returned = start.addingTimeInterval(20)
        let schedule = SyncSchedule().attempted(at: start, outcome: .offline).networkCameBack(at: returned)

        XCTAssertEqual(
            schedule.next(lastSync: nil, interval: hour, now: returned), returned.addingTimeInterval(SyncSchedule.networkSettleDelay)
        )
    }

    func testTheNetworkComingBackChangesNothingWhenNotRetrying() {
        let schedule = SyncSchedule().attempted(at: start, outcome: .reached)

        XCTAssertEqual(schedule.networkCameBack(at: start.addingTimeInterval(20)), schedule)
    }

    // The hold starts when the Mac goes to sleep, so a timer tick that beats the wake notification can't sync early.
    func testSleepingHoldsSyncsUntilWakeIsHandled() {
        let schedule = SyncSchedule().attempted(at: start, outcome: .reached).asleep()

        XCTAssertEqual(schedule.next(lastSync: start, interval: hour, now: start.addingTimeInterval(3 * hour)), .distantFuture)
    }

    func testWakingHoldsADueSyncForAFewSeconds() {
        let woke = start.addingTimeInterval(3 * hour)
        let schedule = SyncSchedule().attempted(at: start, outcome: .reached).asleep().woke(at: woke)

        XCTAssertEqual(schedule.next(lastSync: start, interval: hour, now: woke), woke.addingTimeInterval(SyncSchedule.wakeDelay))
    }

    func testWakingNeverMakesASyncDueSooner() {
        let woke = start.addingTimeInterval(10 * 60)
        let schedule = SyncSchedule().attempted(at: start, outcome: .reached).woke(at: woke)

        XCTAssertEqual(schedule.next(lastSync: start, interval: hour, now: woke), start.addingTimeInterval(hour))
    }

    func testARunEndsTheWakeHold() {
        let woke = start.addingTimeInterval(3 * hour)
        let ran = woke.addingTimeInterval(SyncSchedule.wakeDelay)
        let schedule = SyncSchedule().woke(at: woke).attempted(at: ran, outcome: .offline)

        XCTAssertEqual(schedule.next(lastSync: start, interval: hour, now: ran), ran.addingTimeInterval(60))
    }

    func testRetriesNeverWaitLongerThanTheInterval() {
        let quarter: TimeInterval = 4 * 60
        let schedule = SyncSchedule().attempted(at: start, outcome: .offline).attempted(at: start, outcome: .offline)

        XCTAssertEqual(schedule.next(lastSync: nil, interval: quarter, now: start), start.addingTimeInterval(quarter))
    }
}
