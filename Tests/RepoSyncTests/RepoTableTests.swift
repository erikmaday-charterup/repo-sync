import XCTest
@testable import RepoSync

final class RepoTableTests: XCTestCase {
    private let eng = "/Users/someone/Code"
    private let revops = "/Users/someone/Code/revops"

    private func live(_ name: String, in folder: String, branch: String = "main") -> RepoLive {
        RepoLive(name: name, path: "\(folder)/\(name)", branch: branch, defaultBranch: "main", worktrees: [])
    }

    private var sameNamed: [RepoLive] {
        [live("docs", in: eng), live("docs", in: revops, branch: "fix/typos"), live("api", in: eng)]
    }

    func testSameNamedReposKeepTheirOwnRowsStatusesAndFolders() {
        let statuses = [
            RepoStatus(name: "docs", path: "\(eng)/docs", outcome: .current),
            RepoStatus(name: "docs", path: "\(revops)/docs", outcome: .failed(reason: "Timed out"))
        ]

        let rows = RepoTable.rows(live: sameNamed, statuses: statuses, exclusions: [])

        XCTAssertEqual(rows.map(\.id), ["\(eng)/docs", "\(revops)/docs", "\(eng)/api"])
        XCTAssertEqual(rows.map(\.status), ["Up to date", "Timed out", "Not synced yet"])
    }

    func testOnlyWhatWasNotPulledIsMarkedAndOnlyNewsStandsOut() {
        let names = ["api", "web-app", "docs-site", "infra", "storefront"]
        let outcomes: [RepoOutcome] = [.current, .pulled(commits: 3), .skipped(reason: "Dirty", behind: 1), .failed(reason: "Timed out")]
        let statuses = zip(names, outcomes).map { RepoStatus(name: $0, path: "\(eng)/\($0)", outcome: $1) }

        let rows = RepoTable.rows(live: names.map { live($0, in: eng) }, statuses: statuses, exclusions: [])
        XCTAssertEqual(rows.map(\.mark), [nil, nil, .attention, .failure, nil])
        XCTAssertEqual(rows.map(\.isNews), [false, true, false, false, false])
        XCTAssertEqual(rows.map(\.status), ["Up to date", "Pulled 3 commits", "Dirty, 1 behind", "Timed out", "Not synced yet"])

        let excluded = RepoTable.rows(live: names.map { live($0, in: eng) }, statuses: statuses, exclusions: Set(names.map { "\(eng)/\($0)" }))
        XCTAssertEqual(excluded.map(\.mark), [nil, nil, nil, nil, nil])
        XCTAssertFalse(excluded.contains(where: \.isNews))
    }

    func testOnlyTheRepoBeingSyncedSaysSoAndItStaysOnItsPage() {
        let statuses = [
            RepoStatus(name: "docs", path: "\(eng)/docs", outcome: .failed(reason: "Timed out")),
            RepoStatus(name: "docs", path: "\(revops)/docs", outcome: .failed(reason: "Timed out"))
        ]

        let rows = RepoTable.rows(live: sameNamed, statuses: statuses, exclusions: [], syncing: "\(eng)/docs")

        XCTAssertEqual(rows.map(\.status), ["Syncing…", "Timed out", "Not synced yet"])
        XCTAssertEqual(rows.map(\.mark), [nil, .failure, nil])
        XCTAssertEqual(RepoTable.shown(rows, scope: .notPulled, query: "").map(\.path), ["\(eng)/docs", "\(revops)/docs"])
    }

    func testOnlyAnIncludedRepoOffersASync() {
        let rows = RepoTable.rows(live: sameNamed, statuses: [], exclusions: ["\(revops)/docs"])

        XCTAssertEqual(rows.map(RepoTable.offersSync), [true, false, true])
    }

    func testARowCarriesTheDateOfItsLastCommitForSorting() {
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        var dated = live("api", in: eng)
        dated.lastCommit = date
        let rows = RepoTable.rows(live: [dated, live("docs", in: eng)], statuses: [], exclusions: [])
        XCTAssertEqual(rows.map(\.lastCommit), [date, nil])
        XCTAssertEqual(rows.map(\.lastCommitSort), [date, .distantPast])
    }

    func testEachPageShowsItsOwnRows() {
        let rows = RepoTable.rows(
            live: [live("api", in: eng), live("web-app", in: eng, branch: "feature/login"), live("docs", in: eng)],
            statuses: [RepoStatus(name: "docs", path: "\(eng)/docs", outcome: .failed(reason: "Timed out"))], exclusions: [],
            changes: [RepoPaths.key("\(eng)/api"): GitHubChange(archived: true)]
        )
        func names(_ scope: RepoScope, _ query: String = "") -> [String] { RepoTable.shown(rows, scope: scope, query: query).map(\.name) }
        XCTAssertEqual(names(.all), ["api", "web-app", "docs"])
        XCTAssertEqual(names(.notPulled), ["docs"])
        XCTAssertEqual(names(.offMain), ["web-app"])
        XCTAssertEqual(names(.archived), ["api"])
        XCTAssertEqual(names(.all, "login"), ["web-app"])
        XCTAssertEqual(names(.notPulled, "login"), [])
    }

    func testOnlyTheDefaultBranchReadsAsQuiet() {
        let rows = RepoTable.rows(live: sameNamed, statuses: [], exclusions: [])

        XCTAssertEqual(rows.map(RepoTable.showsAsDefaultBranch), [true, false, true])
    }

    func testOnlyTheExcludedPathReadsExcluded() {
        let rows = RepoTable.rows(live: sameNamed, statuses: [], exclusions: ["\(revops.uppercased())/DOCS"])

        XCTAssertEqual(rows.map(\.status), ["Not synced yet", "Excluded", "Not synced yet"])
        XCTAssertEqual(rows.map(\.isExcluded), [false, true, false])
    }

    func testActionsTargetTheSelectedPathNotTheFirstSameNamedRepo() {
        let rows = RepoTable.rows(live: sameNamed, statuses: [], exclusions: [])

        XCTAssertEqual(RepoTable.target(of: ["\(revops)/docs"], in: rows)?.path, "\(revops)/docs")
        XCTAssertEqual(RepoTable.target(of: ["\(eng)/docs"], in: rows)?.path, "\(eng)/docs")
        XCTAssertNil(RepoTable.target(of: ["\(eng)/docs", "\(revops)/docs"], in: rows))
        XCTAssertNil(RepoTable.target(of: ["\(eng)/gone"], in: rows))
        XCTAssertNil(RepoTable.target(of: [], in: rows))
    }

    func testLiveReposAreIdentifiedByPath() {
        XCTAssertNotEqual(sameNamed[0].id, sameNamed[1].id)
    }

    func testTheFilterMatchesOnlyTheFolderTextYouCanSeeAndOnlyWithSeveralFolders() {
        let several = RepoTable.rows(live: sameNamed, statuses: [], exclusions: [])
        let one = RepoTable.rows(live: [live("api", in: eng), live("docs", in: eng)], statuses: [], exclusions: [])

        XCTAssertEqual(several.filter { RepoTable.matches($0, query: "someone") }.map(\.id), [])
        XCTAssertEqual(several.filter { RepoTable.matches($0, query: "revops") }.map(\.id), ["\(revops)/docs"])
        XCTAssertEqual(one.filter { RepoTable.matches($0, query: "co") }.map(\.id), [])
        XCTAssertEqual(one.filter { RepoTable.matches($0, query: "do") }.map(\.id), ["\(eng)/docs"])
        XCTAssertEqual(RepoTable.filterPlaceholder, "Filter")
        XCTAssertEqual(RepoTable.filterPrompt(showsFolders: true), "Filter repos, branches or folders")
        XCTAssertEqual(RepoTable.filterPrompt(showsFolders: false), "Filter repos or branches")
    }

    func testTheFilterMatchesNamesBranchesWorktreesAndFolders() {
        let rows = RepoTable.rows(live: sameNamed, statuses: [], exclusions: [])

        XCTAssertEqual(rows.filter { RepoTable.matches($0, query: "REVOPS") }.map(\.id), ["\(revops)/docs"])
        XCTAssertEqual(rows.filter { RepoTable.matches($0, query: "typos") }.map(\.id), ["\(revops)/docs"])
        XCTAssertEqual(rows.filter { RepoTable.matches($0, query: "api") }.map(\.id), ["\(eng)/api"])
        XCTAssertEqual(rows.filter { RepoTable.matches($0, query: "  ") }.count, 3)
    }

    private func emptyTitle(_ scope: RepoScope, _ query: String = "", loaded: Bool = true, hasSynced: Bool = true) -> String? {
        RepoTable.emptyMessage(scope: scope, query: query, shown: 0, loaded: loaded, hasSynced: hasSynced)?.title
    }

    func testAnEmptyPageSaysWhy() {
        XCTAssertNil(RepoTable.emptyMessage(scope: .all, query: "", shown: 3))
        XCTAssertNil(RepoTable.emptyMessage(scope: .notPulled, query: "api", shown: 1))
        XCTAssertEqual(emptyTitle(.notPulled), "Everything was pulled")
        XCTAssertEqual(emptyTitle(.offMain, "  "), "Every repo is on its default branch")
        XCTAssertEqual(emptyTitle(.worktrees), "No worktrees")
        XCTAssertEqual(emptyTitle(.all), "No repos yet")
        XCTAssertEqual(emptyTitle(.localWork), LocalWorkCopy.emptyTitle)
        XCTAssertEqual(RepoTable.emptyMessage(scope: .cleanUp, query: "", shown: 0)?.title, "Nothing to clean up")
        XCTAssertEqual(RepoTable.emptyMessage(scope: .cleanUp, query: "", shown: 0)?.note, "Branches show up here as you make them.")
        XCTAssertEqual(RepoTable.emptyMessage(scope: .cleanUp, query: "xyz", shown: 0)?.title, "No branches match \"xyz\"")
        XCTAssertNil(RepoTable.emptyMessage(scope: .cleanUp, query: "", shown: 0, loaded: false))
    }

    func testAFilterWithNoMatchNamesTheQueryOnEveryPage() {
        XCTAssertEqual(emptyTitle(.all, " acme "), "No repos match \"acme\"")
        XCTAssertEqual(emptyTitle(.offMain, "zzz"), "No repos match \"zzz\"")
        XCTAssertEqual(emptyTitle(.worktrees, "zzz"), "No worktrees match \"zzz\"")
        XCTAssertEqual(emptyTitle(.localWork, "zzz"), "No items match \"zzz\"")
    }

    func testBackToMainShowsOnlyForIncludedRowsOffTheirDefaultBranch() {
        let rows = RepoTable.rows(
            live: [live("acme-web", in: eng), live("acme-api", in: eng, branch: "feature/x"), live("acme-docs", in: eng, branch: "feature/y")],
            statuses: [], exclusions: ["\(eng)/acme-docs"]
        )

        XCTAssertEqual(rows.map { RepoTable.offersBackToMain($0) }, [false, true, false])
    }

    func testNoEmptyLineWhileLoadingAndNoPulledClaimBeforeTheFirstSync() {
        XCTAssertNil(emptyTitle(.all, loaded: false))
        XCTAssertNil(emptyTitle(.worktrees, "x", loaded: false))
        XCTAssertEqual(emptyTitle(.notPulled, hasSynced: false), "Nothing to show yet")
    }

    func testSeveralSelectedRowsAreAllTargets() {
        let rows = RepoTable.rows(live: sameNamed, statuses: [], exclusions: [])

        XCTAssertEqual(RepoTable.targets(of: ["\(eng)/docs", "\(eng)/api"], in: rows).map(\.path), ["\(eng)/docs", "\(eng)/api"])
        XCTAssertEqual(RepoTable.targets(of: [], in: rows).count, 0)
    }

    func testTheWindowIsNamedAfterTheApp() {
        XCTAssertEqual(ReposWindow.title, "Repo Sync")
    }

    func testAMenuNamesOnlyTheVisibleRowWhenAFilterHidesAnotherSelectedOne() {
        let rows = RepoTable.rows(live: sameNamed, statuses: [], exclusions: [])
        let selection: Set<String> = ["\(eng)/docs", "\(eng)/api"]
        let shown = rows.filter { RepoTable.matches($0, query: "api") }

        XCTAssertEqual(RepoTable.target(of: selection, in: shown)?.path, "\(eng)/api")
        XCTAssertEqual(RepoTable.targets(of: selection, in: shown).map(\.path), ["\(eng)/api"])
    }

    func testASelectionIsPrunedToTheRowsOfThePageShown() {
        let rows = RepoTable.rows(
            live: [live("acme-web", in: eng), live("acme-api", in: eng, branch: "feature/x")],
            statuses: [], exclusions: []
        )
        let offMain = rows.filter(\.isOffDefault)
        let selection: Set<String> = ["\(eng)/acme-web", "\(eng)/acme-api"]

        XCTAssertEqual(RepoTable.pruned(selection, to: offMain), ["\(eng)/acme-api"])
        XCTAssertEqual(RepoTable.target(of: selection, in: offMain)?.path, "\(eng)/acme-api")
        XCTAssertEqual(RepoTable.pruned(selection, to: []), [])
    }

    func testAGitHubChangeShowsOnlyWhenTheSyncIsOtherwiseFineAndNeverRaisesTheRank() {
        let api = "\(eng)/api"
        let webApp = "\(eng)/web-app"
        let changes = [RepoPaths.key(api): GitHubChange(archived: true), RepoPaths.key(webApp): GitHubChange(archived: true)]
        let statuses = [
            RepoStatus(name: "api", path: api, outcome: .current),
            RepoStatus(name: "web-app", path: webApp, outcome: .failed(reason: "Couldn't reach GitHub"))
        ]
        let repos = [live("api", in: eng), live("web-app", in: eng)]
        let plain = RepoTable.rows(live: repos, statuses: statuses, exclusions: [])
        let rows = RepoTable.rows(live: repos, statuses: statuses, exclusions: [], changes: changes)
        XCTAssertEqual(rows[0].status, "Archived on GitHub")
        XCTAssertEqual(rows[1].status, plain[1].status)
        XCTAssertEqual(rows.map(\.statusRank), plain.map(\.statusRank))
        XCTAssertEqual(rows.map { $0.change?.archived }, [true, true])
    }

    func testTheArchivedScopeHoldsOnlyArchivedReposThatStillSync() {
        let api = "\(eng)/api"
        let webApp = "\(eng)/web-app"
        let changes = [RepoPaths.key(api): GitHubChange(archived: true), RepoPaths.key(webApp): GitHubChange(archived: true)]
        let rows = RepoTable.rows(live: [live("api", in: eng), live("web-app", in: eng), live("docs-site", in: eng)], statuses: [], exclusions: [webApp], changes: changes)
        XCTAssertEqual(RepoTable.archived(rows).map(\.name), ["api"])
        XCTAssertEqual(rows.first { $0.name == "web-app" }?.status, "Excluded")
    }

    func testTheMostUsefulChangeIsTheOneShown() {
        XCTAssertEqual(GitHubChange(archived: true, renamedTo: "core-api").status, "Renamed to core-api on GitHub")
        XCTAssertEqual(GitHubChange(archived: true, renamedTo: "core-api", movedTo: "other-org").status, "Moved to other-org on GitHub")
    }
}
