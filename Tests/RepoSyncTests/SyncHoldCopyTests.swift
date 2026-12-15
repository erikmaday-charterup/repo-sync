import XCTest
@testable import RepoSync

final class SyncHoldCopyTests: XCTestCase {
    private let noon = Date(timeIntervalSince1970: 1_699_963_200)
    private let hour: TimeInterval = 3600
    private let american = Locale(identifier: "en_US")

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    private func paused(_ pause: SyncPause, locale: Locale? = nil) -> String {
        SyncHoldCopy.paused(pause, now: noon, calendar: calendar, locale: locale ?? american)
    }

    func testAPauseSaysWhenItEnds() {
        XCTAssertEqual(paused(.until(noon.addingTimeInterval(3 * hour))), "Paused until 3:00 PM")
        XCTAssertEqual(paused(.until(noon.addingTimeInterval(20 * hour))), "Paused until 8:00 AM tomorrow")
        XCTAssertEqual(paused(.untilResumed), "Paused until you resume")
    }

    func testTheClockFollowsTheLocale() {
        XCTAssertEqual(paused(.until(noon.addingTimeInterval(3 * hour)), locale: Locale(identifier: "en_GB")), "Paused until 15:00")
    }

    func testAPauseThatCrossesMidnightIsTomorrow() {
        let late = noon.addingTimeInterval(11.5 * hour)
        let pause = SyncPause.oneHour(from: late)
        XCTAssertEqual(SyncHoldCopy.paused(pause, now: late, calendar: calendar, locale: american), "Paused until 12:30 AM tomorrow")
    }

    func testOtherHoldsGiveTheirReasonAndAPauseGivesNone() {
        XCTAssertEqual(SyncHoldCopy.reason(.hotspot), "paused on a hotspot")
        XCTAssertEqual(SyncHoldCopy.reason(.lowData), "paused by Low Data Mode")
        XCTAssertEqual(SyncHoldCopy.reason(.lowPower), "paused by Low Power Mode")
        XCTAssertNil(SyncHoldCopy.reason(.paused(.untilResumed)))
    }

    func testTheMenuAndSettingsWording() {
        XCTAssertEqual(
            [SyncHoldCopy.pauseMenu, SyncHoldCopy.oneHour, SyncHoldCopy.tomorrow, SyncHoldCopy.untilResumed, SyncHoldCopy.resume, SyncHoldCopy.resumeMenu],
            ["Pause syncing", "For 1 hour", "Until 8 AM tomorrow", "Until I resume", "Resume", "Resume syncing"]
        )
        XCTAssertEqual(
            [SyncHoldCopy.lowPowerSwitch, SyncHoldCopy.lowPowerNote, SyncHoldCopy.hotspotSwitch, SyncHoldCopy.hotspotNote],
            ["Wait in Low Power Mode", "Still syncs once a day.", "Wait on hotspots", "Also on networks in Low Data Mode."]
        )
    }
}
