import XCTest
@testable import RepoSync

func sample(kind: LocalWorkKind, lastTouched: Date?, repoName: String = "api", branch: String? = "feature/login-form") -> LocalWorkItem {
    LocalWorkItem(
        repoName: repoName, repoPath: "/code/\(repoName)", folder: "/code/\(repoName)", branch: branch,
        worktreeName: nil, kind: kind, lastTouched: lastTouched
    )
}

final class LocalWorkRulesTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_797_000_000)
    private let day: TimeInterval = 86_400

    func testItemsAreOrderedOldestFirstWithUndatedOnesLast() {
        let threeWeeks = sample(kind: .commits(1), lastTouched: now.addingTimeInterval(-21 * day), repoName: "core-api")
        let sameDayApi = sample(kind: .commits(1), lastTouched: now.addingTimeInterval(-10 * day), repoName: "api")
        let sameDayWeb = sample(kind: .commits(1), lastTouched: now.addingTimeInterval(-10 * day), repoName: "web-app")
        let twoDays = sample(kind: .commits(1), lastTouched: now.addingTimeInterval(-2 * day), repoName: "docs-site")
        let undated = sample(kind: .stashes(1), lastTouched: nil, repoName: "acme-web", branch: nil)
        let shuffled = [undated, sameDayWeb, twoDays, threeWeeks, sameDayApi]
        XCTAssertEqual(LocalWorkRules.ordered(shuffled).map(\.id), [threeWeeks, sameDayApi, sameDayWeb, twoDays, undated].map(\.id))
    }

    func testTiesBreakByBranchWhenTheRepoIsTheSame() {
        let date = now.addingTimeInterval(-day)
        let b = sample(kind: .commits(1), lastTouched: date, branch: "spike/new-cache")
        let a = sample(kind: .commits(1), lastTouched: date, branch: "fix/rate-limits")
        XCTAssertEqual(LocalWorkRules.ordered([b, a]).map(\.id), [a, b].map(\.id))
    }

    func testTheFilterMatchesRepoAndBranch() {
        let login = sample(kind: .commits(1), lastTouched: nil, repoName: "api", branch: "feature/login-form")
        let web = sample(kind: .commits(1), lastTouched: nil, repoName: "web-app", branch: "chore/typos")
        XCTAssertTrue(LocalWorkRules.matches(login, query: "login"))
        XCTAssertFalse(LocalWorkRules.matches(web, query: "login"))
        XCTAssertTrue(LocalWorkRules.matches(web, query: "WEB"))
        XCTAssertFalse(LocalWorkRules.matches(login, query: "zzz"))
        XCTAssertTrue(LocalWorkRules.matches(login, query: "  "))
        let failure = LocalWorkFailure(name: "web-app", path: "/code/web-app", part: .stashes, reason: "Timed out")
        XCTAssertTrue(LocalWorkRules.matches(failure, query: "web"))
        XCTAssertFalse(LocalWorkRules.matches(failure, query: "login"))
    }

    func testOneFailureIsEnoughToWithholdTheAllClear() {
        XCTAssertTrue(LocalWork().isAllClear)
        XCTAssertFalse(LocalWork(items: [], failures: [LocalWorkFailure(name: "api", path: "/code/api", part: .stashes, reason: "Timed out")]).isAllClear)
        XCTAssertFalse(LocalWork(items: [sample(kind: .stashes(1), lastTouched: nil)], failures: []).isAllClear)
    }

    func testOnlyCommitKindsOlderThanAWeekCount() {
        let now = Date(timeIntervalSince1970: 1_797_000_000), day: TimeInterval = 86_400
        let item = { (kind: LocalWorkKind, days: Double?) in sample(kind: kind, lastTouched: days.map { now.addingTimeInterval(-$0 * day) }) }
        let items = [
            item(.commits(1), 8), item(.neverPushed(2), 30), item(.goneOnGitHub(1), 7.01), item(.detached(1), 9),
            item(.commits(1), 6.99), item(.commits(1), 7), item(.commits(1), nil), item(.commits(1), -2),
            item(.uncommitted(4), 90), item(.stashes(2), 400)
        ]
        XCTAssertEqual(LocalWorkRules.staleBranchCount(items, now: now), 4)
    }

    func testFailuresComeFirstSortedByNameThenItemsOldestFirst() {
        let old = sample(kind: .commits(1), lastTouched: now.addingTimeInterval(-9 * day), repoName: "api")
        let new = sample(kind: .uncommitted(2), lastTouched: now.addingTimeInterval(-day), repoName: "acme-web", branch: "main")
        let failures = [
            LocalWorkFailure(name: "reports", path: "/code/reports", part: .stashes, reason: "Timed out"),
            LocalWorkFailure(name: "archive", path: "/code/archive", part: .folder, reason: LocalWorkCopy.folderMissing)
        ]
        let rows = LocalWorkRules.rows(LocalWork(items: [new, old], failures: failures), query: "")
        XCTAssertEqual(rows.map(\.repo), ["archive", "reports", "api", "acme-web"])
        XCTAssertEqual(rows.map(\.isFailure), [true, true, false, false])
        XCTAssertEqual(rows[1].what, "Couldn't check stashes: Timed out")
        XCTAssertEqual(rows[2].place, "feature/login-form")
        let filtered = LocalWorkRules.rows(LocalWork(items: [new, old], failures: failures), query: "rep")
        XCTAssertEqual(filtered.map(\.repo), ["reports"])
    }

    func testTheFooterCountsEachRepoOnceAndFoldersApart() {
        let items = [
            sample(kind: .commits(1), lastTouched: nil, repoName: "api"),
            sample(kind: .stashes(1), lastTouched: nil, repoName: "api", branch: nil),
            sample(kind: .uncommitted(1), lastTouched: nil, repoName: "web-app")
        ]
        let failures = [
            LocalWorkFailure(name: "reports", path: "/code/reports", part: .stashes, reason: "Timed out"),
            LocalWorkFailure(name: "reports", path: "/code/reports", part: .branches, reason: "Timed out"),
            LocalWorkFailure(name: "archive", path: "/code/archive", part: .folder, reason: LocalWorkCopy.folderMissing)
        ]
        XCTAssertEqual(LocalWorkRules.counts(LocalWork(items: items, failures: failures)), LocalWorkCounts(repos: 2, failedRepos: 1, failedFolders: 1))
    }
}
