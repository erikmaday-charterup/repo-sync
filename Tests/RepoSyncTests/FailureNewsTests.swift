import XCTest
@testable import RepoSync

final class FailureNewsTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_797_000_000)

    private func status(_ name: String, _ outcome: RepoOutcome, since: Date? = nil) -> RepoStatus {
        RepoStatus(name: name, path: "/code/\(name)", outcome: outcome, lastPulled: nil, failingSince: since)
    }

    private var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    func testAFailureStartsCountingWhenItBegins() {
        XCTAssertEqual(FailingSince.date(for: .failed(reason: "x"), before: nil, now: now), now)
        XCTAssertEqual(FailingSince.date(for: .failed(reason: "x"), before: status("api", .current), now: now), now)
    }

    func testAFailureThatGoesOnKeepsItsStartEvenWhenItsWordingChanges() {
        let began = now.addingTimeInterval(-3 * 24 * 3600)
        let before = status("api", .failed(reason: "x"), since: began)

        XCTAssertEqual(FailingSince.date(for: .failed(reason: "y"), before: before, now: now), began)
    }

    func testARepoThatIsNotFailingHasNoStart() {
        let before = status("api", .failed(reason: "x"), since: now)

        XCTAssertNil(FailingSince.date(for: .current, before: before, now: now))
        XCTAssertNil(FailingSince.date(for: .skipped(reason: "Uncommitted changes on main", behind: 2), before: before, now: now))
    }

    func testTheRowSaysSinceWhenAfterADay() {
        let december1 = Date(timeIntervalSince1970: 1_796_083_200)
        let failing = status("api", .failed(reason: "x"), since: december1)

        XCTAssertNil(FailingSince.text(failing, now: december1.addingTimeInterval(23 * 3600), calendar: utc))
        XCTAssertEqual(FailingSince.text(failing, now: december1.addingTimeInterval(24 * 3600), calendar: utc), "Failing since December 1")
        XCTAssertEqual(
            FailingSince.text(failing, now: december1.addingTimeInterval(40 * 24 * 3600), calendar: utc), "Failing since December 1, 2026"
        )
        XCTAssertNil(FailingSince.text(status("api", .current, since: december1), now: now, calendar: utc))
    }

    func testAMovedRepoKeepsTheDayItsFailureBegan() {
        let failing = status("api", .failed(reason: "x"), since: now)
        let repo = RepoRef(name: "api", url: URL(fileURLWithPath: failing.path), owner: "acme-web", folder: "/code")
        let moved = MoveBookkeeping.applying(
            [MoveResult(item: MoveItem(repo: repo, worktreesInside: 0), outcome: .moved(newPath: "/work/api"))],
            to: MovePathState(statuses: [failing], knownPaths: nil, pendingDeletionPaths: [], exclusions: [], resolvedOwners: [:], githubNames: [:], archivedPaths: [])
        )

        XCTAssertEqual(moved.statuses.map(\.path), ["/work/api"])
        XCTAssertEqual(moved.statuses.first?.failingSince, now)
    }

    func testOnlyAFailureThatBeganIsNews() {
        let before = [status("api", .current), status("web", .failed(reason: "x")), status("docs", .failed(reason: SyncEngine.unreachableReason))]
        let after = [
            status("api", .failed(reason: "Couldn't compare main with GitHub")), status("web", .failed(reason: "x")),
            status("docs", .failed(reason: SyncEngine.unreachableReason)), status("new", .skipped(reason: "Uncommitted changes on main", behind: 1))
        ]

        XCTAssertEqual(FailureNews.make(before: before, after: after)?.body, "api stopped syncing: Couldn't compare main with GitHub")
        XCTAssertNil(FailureNews.make(before: after, after: after))
    }

    func testNotReachingGitHubIsNeverNews() {
        let after = [status("api", .failed(reason: SyncEngine.unreachableReason))]

        XCTAssertNil(FailureNews.make(before: [status("api", .current)], after: after))
    }

    func testAFailureAfterNotReachingGitHubIsNews() {
        let before = [status("api", .failed(reason: SyncEngine.unreachableReason))]

        XCTAssertNotNil(FailureNews.make(before: before, after: [status("api", .failed(reason: "x"))]))
    }

    func testSeveralFailuresAreOneNotice() {
        let same = ["api", "docs", "web"].map { status($0, .failed(reason: OrgAccess.refusedReason)) }
        XCTAssertEqual(FailureNews.make(before: [], after: same)?.body, "3 repos stopped syncing: GitHub refused access")

        let mixed = ["api", "docs", "web", "infra", "tools"].enumerated().map { status($0.element, .failed(reason: "reason \($0.offset)")) }
        XCTAssertEqual(FailureNews.make(before: [], after: mixed)?.body, "5 repos stopped syncing: api, docs, infra and 2 more")
    }

    func testTheLogKeepsItsNewestWholeLines() {
        let data = Data("first line\nsecond line\nthird line\n".utf8)

        XCTAssertEqual(String(decoding: LogFile.tail(of: data, keeping: 15), as: UTF8.self), "third line\n")
        XCTAssertEqual(LogFile.tail(of: data, keeping: 1_000), data)
    }

    func testAnErrorIsOneReadableLineInTheLog() {
        XCTAssertEqual(AppModel.describe(GitHubError.http(500)), "http(500)")
        XCTAssertFalse(AppModel.describe(URLError(.notConnectedToInternet)).contains("NSErrorFailingURLKey"))
    }
}
