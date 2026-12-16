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

    private func run(
        stopped: String? = nil, pulled: [PulledRepo] = [], skipped: [SkippedRepo] = [], failed: [FailedRepo] = [], cloned: [String] = [],
        notes: [String] = [], trigger: SyncTrigger = .schedule
    ) -> SyncRun {
        SyncRun(started: Date(), duration: 5, trigger: trigger, repoCount: 4, stopped: stopped, pulled: pulled, skipped: skipped, failed: failed, cloned: cloned, notes: notes)
    }

    private let skipped = [SkippedRepo(name: "web-app", reason: "Uncommitted changes", behind: 2)]
    private let failed = [FailedRepo(name: "acme", reason: "Couldn't list repos")]
    private let pulled = [PulledRepo(name: "api", count: 1, commits: []), PulledRepo(name: "docs", count: 3, commits: [])]

    func testRunMarksFollowTheWorstResult() {
        XCTAssertNil(HistoryMark.mark(for: run(pulled: pulled)))
        XCTAssertEqual(HistoryMark.mark(for: run(skipped: skipped)), .attention)
        XCTAssertEqual(HistoryMark.mark(for: run(skipped: skipped, failed: failed)), .failure)
        XCTAssertEqual(HistoryMark.mark(for: run(stopped: "Token expired")), .failure)
        XCTAssertNil(HistoryMark.mark(for: run(stopped: AppModel.StopReason.unreachable)))
    }

    func testARunIsNamedForTheMostPressingThingThatHappened() {
        XCTAssertEqual(HistoryCopy.title(run(stopped: "Token expired", failed: failed)), "Didn't sync")
        XCTAssertEqual(HistoryCopy.title(run(pulled: pulled, failed: failed, cloned: ["web"])), "1 repo failed")
        XCTAssertEqual(HistoryCopy.title(run(pulled: pulled, cloned: ["web"])), "Cloned 1 repo")
        XCTAssertEqual(HistoryCopy.title(run(pulled: pulled, skipped: skipped)), "Pulled 2 repos")
        XCTAssertEqual(HistoryCopy.title(run(skipped: skipped)), "Skipped 1 repo")
        XCTAssertEqual(HistoryCopy.title(run()), "Nothing new")
    }

    func testTheDetailNamesWhatTheTitleCountsThenCountsTheRest() {
        XCTAssertEqual(HistoryCopy.detail(run(stopped: "Token expired", failed: failed)), "Token expired")
        XCTAssertEqual(HistoryCopy.detail(run(pulled: pulled)), "api 1 commit, docs 3 commits")
        XCTAssertEqual(HistoryCopy.detail(run(pulled: pulled, skipped: skipped)), "api 1 commit, docs 3 commits, 1 skipped")
        XCTAssertEqual(HistoryCopy.detail(run(pulled: pulled, skipped: skipped, failed: failed)), "acme: Couldn't list repos, 2 pulled, 1 skipped")
        XCTAssertEqual(HistoryCopy.detail(run(cloned: ["a", "b", "c", "d"])), "a, b and 2 more")
        XCTAssertEqual(HistoryCopy.detail(run()), "")
        XCTAssertEqual(HistoryCopy.detail(run(notes: ["web-app is archived on GitHub."])), "web-app is archived on GitHub.")
        XCTAssertEqual(HistoryCopy.detail(run(pulled: pulled, notes: ["web-app is archived on GitHub."])), "api 1 commit, docs 3 commits, 1 change on GitHub")
    }

    func testARunSaysWhatItCheckedAndHowItStarted() {
        XCTAssertEqual(HistoryCopy.checked(run()), "Checked 4 repos. Ran on schedule.")
        XCTAssertEqual(HistoryCopy.checked(run(trigger: .manual)), "Checked 4 repos. Started with Sync.")
        XCTAssertEqual(HistoryCopy.checked(run(stopped: "Token expired")), "Token expired. Ran on schedule.")
        XCTAssertEqual(HistoryCopy.checked(run(stopped: "Couldn't read /code.")), "Couldn't read /code. Ran on schedule.")
    }

    func testDurationsAndQuietRunsReadNaturally() {
        XCTAssertEqual([0.4, 8, 59.4, 60, 150].map(HistoryCopy.duration), ["0 sec", "8 sec", "59 sec", "1 min", "2 min"])
        XCTAssertEqual(HistoryCopy.quiet(1), "1 run with nothing new")
        XCTAssertEqual(HistoryCopy.quiet(4), "4 runs with nothing new")
    }
}
