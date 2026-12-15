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
        XCTAssertEqual(rows.map(\.status), ["Current", "Timed out", "Not synced yet"])
        XCTAssertTrue(RepoTable.showsFolderColumn(rows))
        XCTAssertEqual(rows.map(\.folder), [eng, revops, eng])
    }

    func testEachOutcomeGetsItsOwnSymbol() {
        XCTAssertEqual(RepoTable.statusSymbol(for: .current), StatusSymbol(name: "checkmark.circle", tone: .secondary))
        XCTAssertEqual(RepoTable.statusSymbol(for: .pulled(commits: 3)), StatusSymbol(name: "checkmark.circle", tone: .secondary))
        XCTAssertEqual(RepoTable.statusSymbol(for: .skipped(reason: "Dirty", behind: 1)), StatusSymbol(name: "exclamationmark.triangle.fill", tone: .orange))
        XCTAssertEqual(RepoTable.statusSymbol(for: .failed(reason: "Timed out")), StatusSymbol(name: "xmark.circle.fill", tone: .red))
        XCTAssertEqual(RepoTable.statusSymbol(for: nil), StatusSymbol(name: "circle.dashed", tone: .tertiary))
    }

    func testAnExcludedRowHasNoSymbolAndOthersDo() {
        let rows = RepoTable.rows(live: sameNamed, statuses: [], exclusions: ["\(revops)/docs"])

        XCTAssertEqual(rows.map { $0.symbol?.name }, ["circle.dashed", nil, "circle.dashed"])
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

    func testTheFolderColumnShowsOnlyWhenReposSpanFolders() {
        let oneFolder = RepoTable.rows(live: [live("docs", in: eng), live("api", in: eng + "/")], statuses: [], exclusions: [])
        let twoFolders = RepoTable.rows(live: sameNamed, statuses: [], exclusions: [])

        XCTAssertFalse(RepoTable.showsFolderColumn(oneFolder))
        XCTAssertTrue(RepoTable.showsFolderColumn(twoFolders))
        XCTAssertFalse(RepoTable.showsFolderColumn([]))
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

    func testTheFooterCountsReposInTheSingularAndPlural() {
        XCTAssertEqual(RepoTable.footer(shown: 1, total: 1), "1 repo")
        XCTAssertEqual(RepoTable.footer(shown: 12, total: 12), "12 repos")
        XCTAssertEqual(RepoTable.footer(shown: 0, total: 1), "Showing 0 of 1 repo")
        XCTAssertEqual(RepoTable.footer(shown: 2, total: 12), "Showing 2 of 12 repos")
    }

    func testAnEmptyTableSaysWhyPerTabAndFilter() {
        XCTAssertNil(RepoTable.emptyMessage(scope: .all, query: "", shown: 3))
        XCTAssertNil(RepoTable.emptyMessage(scope: .notPulled, query: "api", shown: 1))
        XCTAssertEqual(RepoTable.emptyMessage(scope: .notPulled, query: "", shown: 0), "Everything was pulled on the last sync.")
        XCTAssertEqual(RepoTable.emptyMessage(scope: .offMain, query: "  ", shown: 0), "Every repo is on its default branch.")
        XCTAssertEqual(RepoTable.emptyMessage(scope: .worktrees, query: "", shown: 0), "No worktrees.")
        XCTAssertEqual(RepoTable.emptyMessage(scope: .all, query: "", shown: 0), "No repos yet.")
    }

    func testAFilterWithNoMatchNamesTheQueryOnEveryTab() {
        XCTAssertEqual(RepoTable.emptyMessage(scope: .all, query: " acme ", shown: 0), "No repos match \"acme\".")
        XCTAssertEqual(RepoTable.emptyMessage(scope: .offMain, query: "zzz", shown: 0), "No repos match \"zzz\".")
        XCTAssertEqual(RepoTable.emptyMessage(scope: .worktrees, query: "zzz", shown: 0), "No worktrees match \"zzz\".")
    }

    func testTheLocalWorkTabSaysWhyItIsEmpty() {
        XCTAssertEqual(RepoTable.emptyMessage(scope: .localWork, query: "zzz", shown: 0), "No items match \"zzz\".")
        XCTAssertEqual(RepoTable.emptyMessage(scope: .localWork, query: "", shown: 0), LocalWorkCopy.emptyTitle)
    }

    func testBackToMainShowsOnlyForIncludedRowsOffTheirDefaultBranch() {
        let rows = RepoTable.rows(
            live: [live("acme-web", in: eng), live("acme-api", in: eng, branch: "feature/x"), live("acme-docs", in: eng, branch: "feature/y")],
            statuses: [], exclusions: ["\(eng)/acme-docs"]
        )

        XCTAssertEqual(rows.map { RepoTable.offersBackToMain($0) }, [false, true, false])
    }

    func testEveryColumnLayoutFitsTheDefaultAndMinimumWindowAndStatusTakesTheRest() {
        // Each column adds about 16 pt of cell padding to its width (measured in the render).
        let padding: CGFloat = 16
        for widths in [ColumnWidths.usual, .withFolder] {
            for span in widths.spans {
                XCTAssertGreaterThanOrEqual(span.ideal, span.min)
                if let max = span.max { XCTAssertGreaterThanOrEqual(max, span.ideal) }
            }
            XCTAssertLessThanOrEqual(widths.totalIdeal + padding * CGFloat(widths.spans.count), ReposView.minimumWidth)
            XCTAssertLessThanOrEqual(widths.totalMin + padding * CGFloat(widths.spans.count), ReposView.minimumWidth)
        }
        let withFolder = ColumnWidths.withFolder
        XCTAssertGreaterThanOrEqual(withFolder.status.ideal, 240)
        XCTAssertNil(withFolder.status.max)
        XCTAssertGreaterThan(withFolder.branch.max ?? .infinity, withFolder.branch.ideal)
        XCTAssertGreaterThan(withFolder.repo.max ?? .infinity, withFolder.repo.ideal)
        for fixed in [withFolder.lastPulled, withFolder.worktrees] {
            XCTAssertEqual(fixed.max, fixed.ideal)
        }
    }

    func testNoEmptyLineWhileLoadingAndNoPulledClaimBeforeTheFirstSync() {
        XCTAssertNil(RepoTable.emptyMessage(scope: .all, query: "", shown: 0, loaded: false))
        XCTAssertNil(RepoTable.emptyMessage(scope: .worktrees, query: "x", shown: 0, loaded: false))
        XCTAssertEqual(RepoTable.emptyMessage(scope: .notPulled, query: "", shown: 0, hasSynced: false), "Nothing to show until the first sync.")
    }

    func testSeveralSelectedRowsAreAllTargets() {
        let rows = RepoTable.rows(live: sameNamed, statuses: [], exclusions: [])

        XCTAssertEqual(RepoTable.targets(of: ["\(eng)/docs", "\(eng)/api"], in: rows).map(\.path), ["\(eng)/docs", "\(eng)/api"])
        XCTAssertEqual(RepoTable.targets(of: [], in: rows).count, 0)
    }

    func testTheWindowIsTitledLikeTheMenuRow() {
        XCTAssertEqual(ReposWindow.title, "All repos")
    }

    func testAMenuNamesOnlyTheVisibleRowWhenAFilterHidesAnotherSelectedOne() {
        let rows = RepoTable.rows(live: sameNamed, statuses: [], exclusions: [])
        let selection: Set<String> = ["\(eng)/docs", "\(eng)/api"]
        let shown = rows.filter { RepoTable.matches($0, query: "api") }

        XCTAssertEqual(RepoTable.target(of: selection, in: shown)?.path, "\(eng)/api")
        XCTAssertEqual(RepoTable.targets(of: selection, in: shown).map(\.path), ["\(eng)/api"])
    }

    func testASelectionIsPrunedToTheRowsOfTheTabShown() {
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

    func testOnlyTheBranchCleanupRowMovesAnOpenWindowToAnotherTab() {
        XCTAssertNil(ReposWindow.scopeToRequest(alreadyOpen: true, asked: nil))
        XCTAssertEqual(ReposWindow.scopeToRequest(alreadyOpen: true, asked: .branches), .branches)
        XCTAssertNil(ReposWindow.scopeToRequest(alreadyOpen: false, asked: .branches))
    }

    func testTheMostUsefulChangeIsTheOneShown() {
        XCTAssertEqual(GitHubChange(archived: true, renamedTo: "core-api").status, "Renamed to core-api on GitHub")
        XCTAssertEqual(GitHubChange(archived: true, renamedTo: "core-api", movedTo: "other-org").status, "Moved to other-org on GitHub")
        XCTAssertEqual(GitHubChangeCopy.archivedScope(3), "Archived 3")
    }
}
