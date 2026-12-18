import AppKit
import XCTest
@testable import RepoSync

final class SidebarTests: XCTestCase {
    private func counts(archived: Int, each: Int = 3, pullRequests: Int? = 3) -> ScopeCounts {
        ScopeCounts(all: each, notPulled: each, offMain: each, worktrees: each, cleanUp: each, localWork: each, archived: archived, pullRequests: pullRequests)
    }

    func testTheSidebarReadsInGroupsWithItsCounts() {
        let groups = SidebarCopy.groups(
            ScopeCounts(all: 86, notPulled: 2, offMain: 3, worktrees: 4, cleanUp: 5, localWork: 6, archived: 7, pullRequests: 8), defaultBranches: ["main"]
        )

        XCTAssertEqual(groups.map { $0.map(\.scope) }, [[.all, .notPulled, .offMain, .worktrees], [.localWork, .cleanUp, .archived, .pullRequests], [.history, .settings]])
        XCTAssertEqual(groups.flatMap { $0 }.map(\.title), [
            "All repos", "Not pulled", "Off main", "Worktrees", "Local work", "Clean up", "Archived", "Pull requests", "History", "Settings"
        ])
        XCTAssertEqual(groups.flatMap { $0 }.map(\.count), [86, 2, 3, 4, 6, 5, 7, 8, nil, nil])
    }

    func testEveryPageHasItsOwnPlaceInTheSidebar() {
        let scopes = SidebarCopy.groups(counts(archived: 1), defaultBranches: ["main"]).flatMap { $0 }.map(\.scope)
        XCTAssertEqual(Set(scopes), Set(RepoScope.allCases))
        XCTAssertEqual(scopes.count, RepoScope.allCases.count)
    }

    func testTheArchivedPageShowsOnlyWhileSomethingIsArchived() {
        XCTAssertFalse(SidebarCopy.groups(counts(archived: 0), defaultBranches: ["main"]).joined().contains { $0.scope == .archived })
        XCTAssertTrue(SidebarCopy.groups(counts(archived: 1), defaultBranches: ["main"]).joined().contains { $0.scope == .archived })
    }

    func testVoiceOverReadsTheTitleThenAnyCount() {
        XCTAssertEqual(SidebarCopy.accessibilityLabel(SidebarItem(scope: .localWork, title: "Local work", glyph: .localWork, count: 3)), "Local work, 3")
        XCTAssertEqual(SidebarCopy.accessibilityLabel(SidebarItem(scope: .settings, title: "Settings", glyph: .settings)), "Settings")
    }

    func testTheOffPageIsShortWhenDefaultBranchesDifferButSpeaksInFull() {
        let mixed = SidebarCopy.offMain(defaultBranches: ["main", "master"], count: 120)
        XCTAssertEqual(mixed.title, "Off default")
        XCTAssertEqual(SidebarCopy.accessibilityLabel(mixed), "Off the default branch, 120")

        let shared = SidebarCopy.offMain(defaultBranches: ["main", "main"], count: 3)
        XCTAssertEqual(shared.title, "Off main")
        XCTAssertEqual(SidebarCopy.accessibilityLabel(shared), "Off main, 3")
        XCTAssertEqual(BackToMainLabel.offTitle(defaultBranches: ["main", "master"]), "Off the default branch")
    }

    func testASharedDefaultBranchTooLongForTheSidebarIsShortenedButSpokenInFull() {
        let long = SidebarCopy.offMain(defaultBranches: ["development", "development"], count: 120)
        XCTAssertEqual(long.title, "Off default")
        XCTAssertEqual(SidebarCopy.accessibilityLabel(long), "Off development, 120")

        for name in ["main", "master", "trunk"] {
            XCTAssertEqual(SidebarCopy.offMain(defaultBranches: [name], count: 3).title, "Off \(name)")
        }
    }

    func testPullRequestsComesLastInTheSecondGroup() {
        let groups = SidebarCopy.groups(counts(archived: 2, pullRequests: 4), defaultBranches: ["main"])
        XCTAssertEqual(groups[1].map(\.scope), [.localWork, .cleanUp, .archived, .pullRequests])
        XCTAssertEqual(groups[1].last?.title, "Pull requests")
    }

    func testPullRequestsComesAfterCleanUpWithoutArchived() {
        let groups = SidebarCopy.groups(counts(archived: 0, pullRequests: 4), defaultBranches: ["main"])
        XCTAssertEqual(groups[1].map(\.scope), [.localWork, .cleanUp, .pullRequests])
    }

    func testNoPullRequestsItemWhenOff() {
        let scopes = SidebarCopy.groups(counts(archived: 2, pullRequests: nil), defaultBranches: ["main"]).joined().map(\.scope)
        XCTAssertFalse(scopes.contains(.pullRequests))
    }

    func testSidebarCountIsTheTabCount() {
        let board = PullSamples.board(needsYou: [PullSamples.row(id: "PR_1"), PullSamples.row(id: "PR_2")], readyToMerge: [PullSamples.row(id: "PR_3")], moreOpen: 5)
        let item = SidebarCopy.groups(counts(archived: 0, pullRequests: board.count), defaultBranches: ["main"]).joined().first { $0.scope == .pullRequests }
        XCTAssertEqual(item?.count, 3)
        XCTAssertEqual(item.map(SidebarCopy.accessibilityLabel), "Pull requests, 3")
    }
}
