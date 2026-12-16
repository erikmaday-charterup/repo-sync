import XCTest
@testable import RepoSync

final class SyncHoldTests: XCTestCase {
    private let hour: TimeInterval = 60 * 60
    private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

    private func hold(_ conditions: SyncHold.Conditions, lastSync: Date?) -> SyncHold? {
        SyncHold.current(conditions, lastSync: lastSync, now: now)
    }

    func testOrderIsPauseHotspotLowDataLowPower() {
        let lastSync = now.addingTimeInterval(-hour)
        var conditions = SyncHold.Conditions(pause: .untilResumed, networkCost: .hotspot, isLowPower: true)
        XCTAssertEqual(hold(conditions, lastSync: lastSync), .paused(.untilResumed))

        conditions.pause = nil
        XCTAssertEqual(hold(conditions, lastSync: lastSync), .hotspot)

        conditions.networkCost = .lowData
        XCTAssertEqual(hold(conditions, lastSync: lastSync), .lowData)

        conditions.networkCost = .normal
        XCTAssertEqual(hold(conditions, lastSync: lastSync), .lowPower)

        conditions.isLowPower = false
        XCTAssertNil(hold(conditions, lastSync: lastSync))
    }

    func testAPauseThatEndedHoldsNothing() {
        XCTAssertNil(hold(SyncHold.Conditions(pause: .until(now)), lastSync: now))
        XCTAssertNotNil(hold(SyncHold.Conditions(pause: .until(now.addingTimeInterval(1))), lastSync: now))
        XCTAssertFalse(SyncPause.untilResumed.isOver(at: .distantFuture))
    }

    func testLowPowerHoldsForADayAfterTheLastSync() {
        let conditions = SyncHold.Conditions(isLowPower: true)
        let lastSync = now.addingTimeInterval(-23 * hour)

        XCTAssertEqual(hold(conditions, lastSync: lastSync), .lowPower)
        XCTAssertEqual(SyncHold.lowPower.earliest(lastSync: lastSync), lastSync.addingTimeInterval(24 * hour))
        XCTAssertNil(hold(conditions, lastSync: now.addingTimeInterval(-24 * hour)))
        XCTAssertNil(hold(conditions, lastSync: nil))
    }

    func testSwitchedOffConditionsHoldNothing() {
        for cost in [NetworkCost.hotspot, .lowData] {
            XCTAssertNil(hold(SyncHold.Conditions(networkCost: cost, waitsOnHotspots: false), lastSync: now))
        }
        XCTAssertNil(hold(SyncHold.Conditions(isLowPower: true, waitsInLowPower: false), lastSync: now))
    }

    func testOnlyATimedPauseAndLowPowerEndByThemselves() {
        let end = now.addingTimeInterval(hour)

        XCTAssertEqual(SyncHold.paused(.oneHour(from: now)).earliest(lastSync: now), end)
        for hold in [SyncHold.paused(.untilResumed), .hotspot, .lowData] {
            XCTAssertEqual(hold.earliest(lastSync: now), .distantFuture)
        }
    }

    func testAnExpensiveNetworkIsAHotspotEvenInLowDataMode() {
        XCTAssertEqual(NetworkCost.of(expensive: true, constrained: true), .hotspot)
        XCTAssertEqual(NetworkCost.of(expensive: true, constrained: false), .hotspot)
        XCTAssertEqual(NetworkCost.of(expensive: false, constrained: true), .lowData)
        XCTAssertEqual(NetworkCost.of(expensive: false, constrained: false), .normal)
    }

    func testTomorrowMorningIsEightOnTheNextDay() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Denver"))
        let date = { (month: Int, day: Int, hour: Int, minute: Int) throws -> Date in
            try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute)))
        }

        // The clocks go forward on March 8 and back on November 1.
        for (month, day) in [(12, 14), (3, 7), (10, 31)] {
            for (hour, minute) in [(23, 30), (1, 0)] {
                let start = try date(month, day, hour, minute)
                let nextDay = try XCTUnwrap(calendar.date(byAdding: .day, value: 1, to: start))
                guard case .until(let end) = SyncPause.tomorrowMorning(from: start, calendar: calendar) else { return XCTFail("Expected an end") }
                XCTAssertTrue(calendar.isDate(end, inSameDayAs: nextDay), "\(month)/\(day) \(hour):\(minute)")
                XCTAssertEqual(calendar.dateComponents([.hour, .minute, .second], from: end), DateComponents(hour: 8, minute: 0, second: 0))
            }
        }
    }

    func testAPauseReadsBackAsItWasSaved() throws {
        for pause in [SyncPause.until(now), .untilResumed] {
            XCTAssertEqual(try JSONDecoder().decode(SyncPause.self, from: JSONEncoder().encode(pause)), pause)
        }
    }

    func testASyncWithNoDateInSightCanBeShown() {
        XCTAssertNotEqual(RelativeTime.until(.distantFuture, now: now), RelativeTime.until(now, now: now))
        for reachability in [Reachability.reachable, .offline, .retrying, .failing] {
            XCTAssertFalse(NextSyncText.text(next: .distantFuture, now: now, reachability: reachability).isEmpty)
        }
    }
}
