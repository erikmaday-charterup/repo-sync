import XCTest
@testable import RepoSync

final class HistoryDisplayTests: XCTestCase {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    private func date(_ year: Int, _ month: Int, _ day: Int, hour: Int = 12) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    private func title(_ date: Date, now: Date) -> String {
        DayLabel.title(for: date, now: now, calendar: calendar)
    }

    func testTodayAndYesterday() {
        let now = date(2026, 11, 9)
        XCTAssertEqual(title(date(2026, 11, 9, hour: 1), now: now), "Today")
        XCTAssertEqual(title(date(2026, 11, 8, hour: 23), now: now), "Yesterday")
    }

    func testOlderThisYearIsMonthAndDay() {
        XCTAssertEqual(title(date(2026, 11, 3), now: date(2026, 11, 9)), "November 3")
        XCTAssertEqual(title(date(2026, 1, 21), now: date(2026, 11, 9)), "January 21")
    }

    func testAnotherYearAddsTheYear() {
        XCTAssertEqual(title(date(2025, 12, 30), now: date(2026, 11, 9)), "December 30, 2025")
        XCTAssertEqual(title(date(2025, 12, 31), now: date(2026, 1, 1)), "Yesterday")
    }

    func testGroupingUsesTheTitles() {
        let now = date(2026, 11, 9)
        let runs = [
            SyncRun(started: date(2026, 11, 9, hour: 9), duration: 5, trigger: .schedule, repoCount: 3, pulled: [PulledRepo(name: "api", count: 1, commits: [])]),
            SyncRun(started: date(2026, 11, 8, hour: 9), duration: 5, trigger: .schedule, repoCount: 3, pulled: [PulledRepo(name: "web-app", count: 1, commits: [])]),
            SyncRun(started: date(2026, 11, 3, hour: 9), duration: 5, trigger: .schedule, repoCount: 3, pulled: [PulledRepo(name: "docs", count: 1, commits: [])]),
            SyncRun(started: date(2025, 6, 3, hour: 9), duration: 5, trigger: .schedule, repoCount: 3, pulled: [PulledRepo(name: "docs", count: 1, commits: [])])
        ]

        let days = HistoryDay.group(sync: runs, actions: []) { DayLabel.title(for: $0, now: now, calendar: self.calendar) }

        XCTAssertEqual(days.map(\.title), ["Today", "Yesterday", "November 3", "June 3, 2025"])
        XCTAssertEqual(HistoryDay.group(sync: [], actions: []) { _ in "Today" }, [])
    }

    private func run(stopped: String? = nil, skipped: [SkippedRepo] = [], failed: [FailedRepo] = []) -> SyncRun {
        SyncRun(started: Date(), duration: 5, trigger: .schedule, repoCount: 4, stopped: stopped, skipped: skipped, failed: failed)
    }

    func testRunMarksFollowTheWorstResult() {
        let skipped = [SkippedRepo(name: "web-app", reason: "Uncommitted changes", behind: 2)]
        let failed = [FailedRepo(name: "acme", reason: "Couldn't list repos")]

        XCTAssertEqual(HistoryRunMark.symbol(for: run()), StatusSymbol(name: "checkmark.circle", tone: .secondary))
        XCTAssertEqual(HistoryRunMark.symbol(for: run(skipped: skipped)), StatusSymbol(name: "exclamationmark.triangle.fill", tone: .orange))
        XCTAssertEqual(HistoryRunMark.symbol(for: run(skipped: skipped, failed: failed)), StatusSymbol(name: "xmark.circle.fill", tone: .red))
        XCTAssertEqual(HistoryRunMark.symbol(for: run(stopped: "Token expired")), StatusSymbol(name: "xmark.circle.fill", tone: .red))
        XCTAssertEqual(HistoryRunMark.symbol(for: run(stopped: AppModel.StopReason.unreachable)), StatusSymbol(name: "wifi.slash", tone: .secondary))
    }

    func testIssuesListFailuresBeforeSkipsWithTheirReasons() {
        let issues = HistoryRunMark.issues(in: run(
            skipped: [SkippedRepo(name: "web-app", reason: "Uncommitted changes", behind: 2), SkippedRepo(name: "api", reason: "Diverged", behind: 0)],
            failed: [FailedRepo(name: "acme", reason: "Couldn't list repos")]
        ))

        XCTAssertEqual(issues.map(\.name), ["acme", "web-app", "api"])
        XCTAssertEqual(issues.map(\.reason), ["Couldn't list repos", "Uncommitted changes, 2 behind", "Diverged"])
        XCTAssertEqual(issues.map(\.isFailure), [true, false, false])
        XCTAssertEqual(HistoryRunMark.issues(in: run()), [])
    }
}
