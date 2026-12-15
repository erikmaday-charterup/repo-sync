import AppKit
import XCTest
@testable import RepoSync

final class SidebarTests: XCTestCase {
    private func counts(archived: Int, each: Int = 3) -> ScopeCounts {
        ScopeCounts(all: each, notPulled: each, offMain: each, worktrees: each, branches: each, localWork: each, archived: archived)
    }

    func testTheSidebarReadsInGroupsWithItsCounts() {
        let groups = SidebarCopy.groups(
            ScopeCounts(all: 86, notPulled: 2, offMain: 3, worktrees: 4, branches: 5, localWork: 6, archived: 7), defaultBranches: ["main"]
        )

        XCTAssertEqual(groups.map { $0.map(\.scope) }, [[.all, .notPulled, .offMain, .worktrees], [.localWork, .branches, .archived], [.history, .settings]])
        XCTAssertEqual(groups.flatMap { $0 }.map(\.title), [
            "All repos", "Not pulled", "Off main", "Worktrees", "Local work", "Branches", "Archived", "History", "Settings"
        ])
        XCTAssertEqual(groups.flatMap { $0 }.map(\.count), [86, 2, 3, 4, 6, 5, 7, nil, nil])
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
}
