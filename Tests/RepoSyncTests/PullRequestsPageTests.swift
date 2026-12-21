import AppKit
import SwiftUI
import XCTest
@testable import RepoSync

@MainActor
final class PullRequestsPageTests: XCTestCase {
    private func board() -> PullBoard {
        var board = PullBoard.empty
        board.groups[.needsYou] = [
            PullSamples.row(id: "PR_1", repo: "core-api", number: 68, title: "Fix recurrence stop times"),
            PullSamples.row(id: "PR_2", repo: "api", number: 31, title: "Remove the dummy route", state: .checksFailed)
        ]
        board.groups[.waiting] = [PullSamples.row(id: "PR_3", repo: "web-app", number: 7, title: "Rename the settings page", state: .waiting)]
        board.groups[.setAside] = [PullSamples.row(id: "PR_4", repo: "acme-web", number: 12, title: "Copy vehicle groups")]
        return board
    }

    private func ids(_ rows: [PullGroup: [PullRow]]) -> Set<String> {
        Set(rows.values.flatMap { $0 }.map(\.id))
    }

    func testTitleTakesTheWidthTheOtherColumnsLeave() throws {
        let columns = PullRequestsPage.columns
        let title = try XCTUnwrap(columns.firstIndex { $0.title == PullRequestsCopy.titleColumn })
        let widths = PullRequestsPage.widths(in: 900)
        XCTAssertEqual(widths.count, columns.count)
        XCTAssertEqual(widths.reduce(0, +), 900)
        for (index, column) in columns.enumerated() where index != title {
            XCTAssertEqual(widths[index], column.width)
        }
        XCTAssertGreaterThan(widths[title], 400)
        XCTAssertEqual(PullRequestsPage.widths(in: 100)[title], 0, "Never a negative width")
    }

    func testGroupOrder() {
        XCTAssertEqual(PullRequestsPageRules.groupOrder, [.needsYou, .readyToMerge, .waiting, .teamReview, .drafts, .setAside])
        XCTAssertEqual(Set(PullRequestsPageRules.groupOrder), Set(PullGroup.allCases))
    }

    func testOnlyNeedsYouAndReadyToMergeStartOpen() {
        XCTAssertEqual(PullRequestsPageRules.openAtFirst, [.needsYou, .readyToMerge])
    }

    func testAnEmptyFilterKeepsEveryRowAndEveryGroupKey() {
        let rows = PullRequestsPageRules.rows(board(), query: "  ")
        XCTAssertEqual(ids(rows), ["PR_1", "PR_2", "PR_3", "PR_4"])
        XCTAssertEqual(Set(rows.keys), Set(PullGroup.allCases))
    }

    func testFilterMatchesRepoNumberTitleAndAuthor() {
        XCTAssertEqual(ids(PullRequestsPageRules.rows(board(), query: "core")), ["PR_1"])
        XCTAssertEqual(ids(PullRequestsPageRules.rows(board(), query: "#31")), ["PR_2"])
        XCTAssertEqual(ids(PullRequestsPageRules.rows(board(), query: "31")), ["PR_2"])
        XCTAssertEqual(ids(PullRequestsPageRules.rows(board(), query: "DUMMY")), ["PR_2"])
        XCTAssertEqual(ids(PullRequestsPageRules.rows(board(), query: "dana")), ["PR_1", "PR_2", "PR_3", "PR_4"])
        XCTAssertEqual(ids(PullRequestsPageRules.rows(board(), query: "lee")), [])
    }

    func testFilterKeepsTheGroupsRowsStayIn() {
        let rows = PullRequestsPageRules.rows(board(), query: "settings")
        XCTAssertEqual(rows[.waiting]?.map(\.id), ["PR_3"])
        XCTAssertEqual(rows[.needsYou]?.count, 0)
    }

    func testTheTotalCountsEveryGroup() {
        XCTAssertEqual(PullRequestsPageRules.total(PullRequestsPageRules.rows(board(), query: "")), 4)
        XCTAssertEqual(PullRequestsPageRules.total(PullRequestsPageRules.rows(board(), query: "api")), 2)
    }

    func testOpenedGroupsSurviveASaveAndLoad() {
        let saved = PullRequestsPageRules.names(of: [.waiting, .setAside])
        XCTAssertEqual(PullRequestsPageRules.opened(from: saved), [.waiting, .setAside])
        XCTAssertEqual(PullRequestsPageRules.opened(from: ["nonsense"]), [])
        XCTAssertEqual(PullRequestsPageRules.names(of: [.needsYou, .waiting]), ["waiting"])
    }

    func testTheSavedKeyIsNamed() {
        XCTAssertEqual(AppModel.Key.pullGroupsOpened, "pullGroupsOpened")
    }

    func testEachGroupOffersItsOwnActions() {
        XCTAssertEqual(PullRowAction.actions(in: .needsYou), [.openOnGitHub, .setAside])
        XCTAssertEqual(PullRowAction.actions(in: .waiting), [.openOnGitHub])
        XCTAssertEqual(PullRowAction.actions(in: .setAside), [.openOnGitHub, .bringBack])
        XCTAssertEqual(PullRowAction.bringBack.title, "Bring back")
    }

    func testSettingsCopy() {
        XCTAssertEqual(PullSettingsCopy.title, "Pull requests")
        XCTAssertEqual(PullSettingsCopy.watch, "Watch my pull requests")
        XCTAssertEqual(PullSettingsCopy.watchNote, "Shows pull requests that need you in the menu and here, from the organizations Repo Sync syncs.")
        XCTAssertEqual(PullSettingsCopy.notify, "Notify me when they change")
        XCTAssertEqual(PullSettingsCopy.notifyNote, "Once when a pull request needs you or is ready to merge. Never reminders.")
    }

    func testTheWindowFallsBackToAllWhenWatchingIsOff() {
        XCTAssertEqual(PullRequestsPageRules.scope(.pullRequests, watching: false), .all)
        XCTAssertEqual(PullRequestsPageRules.scope(.pullRequests, watching: true), .pullRequests)
        XCTAssertEqual(PullRequestsPageRules.scope(.settings, watching: false), .settings)
    }

    func testEmptyPageSaysNothingOpenOrNoMatches() {
        XCTAssertEqual(RepoTable.emptyMessage(scope: .pullRequests, query: "", shown: 0)?.title, "Nothing open")
        XCTAssertEqual(RepoTable.emptyMessage(scope: .pullRequests, query: "", shown: 0)?.note, "Pull requests you open or are asked to review show up here.")
        XCTAssertEqual(RepoTable.emptyMessage(scope: .pullRequests, query: "zz", shown: 0)?.title, "No pull requests match \"zz\"")
        XCTAssertNil(RepoTable.emptyMessage(scope: .pullRequests, query: "", shown: 2))
    }

    func testShowAllOpensThePullRequestsPage() {
        XCTAssertEqual(PullMenuTab.showAllScope, .pullRequests)
    }

    func testThePageDrawsFullAndEmpty() {
        let model = AppModel(mode: .preview)
        let host = NSHostingView(rootView: PullRequestsPage(query: .constant("")).environmentObject(model).frame(width: 900, height: 500))
        host.frame = NSRect(x: 0, y: 0, width: 900, height: 500)
        host.layoutSubtreeIfNeeded()
        model.showPreviewPulls(board(), checked: Date())
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        host.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(host.fittingSize.width, 0)
    }
}
