import AppKit
import SwiftUI
import XCTest
@testable import RepoSync

final class ScopeTabsTests: XCTestCase {
    private func counts(archived: Int, each: Int = 3) -> ScopeCounts {
        ScopeCounts(all: each, notPulled: each, offMain: each, worktrees: each, branches: each, localWork: each, archived: archived)
    }

    func testTheTabsReadInOrderWithTheirOwnCounts() {
        let tabs = ScopeTabCopy.tabs(
            ScopeCounts(all: 86, notPulled: 2, offMain: 3, worktrees: 4, branches: 5, localWork: 6, archived: 7), defaultBranches: ["main"]
        )

        XCTAssertEqual(tabs.map(\.scope), [.all, .notPulled, .offMain, .worktrees, .branches, .localWork, .archived])
        XCTAssertEqual(tabs.map(\.title), ["All", "Not pulled", "Off main", "Worktrees", "Branches", "Local work", "Archived"])
        XCTAssertEqual(tabs.map(\.count), [86, 2, 3, 4, 5, 6, 7])
    }

    func testTheArchivedTabShowsOnlyWhileSomethingIsArchived() {
        XCTAssertFalse(ScopeTabCopy.tabs(counts(archived: 0), defaultBranches: ["main"]).contains { $0.scope == .archived })
        XCTAssertTrue(ScopeTabCopy.tabs(counts(archived: 1), defaultBranches: ["main"]).contains { $0.scope == .archived })
    }

    func testVoiceOverReadsTheTitleThenTheCount() {
        XCTAssertEqual(ScopeTabCopy.accessibilityLabel(ScopeTabItem(scope: .localWork, title: "Local work", count: 3)), "Local work, 3")
        XCTAssertEqual(ScopeTabCopy.accessibilityLabel(ScopeTabItem(scope: .all, title: "All", count: 0)), "All, 0")
    }

    func testTheOffTabIsShortWhenDefaultBranchesDifferButSpeaksInFull() {
        let mixed = ScopeTabCopy.offTab(defaultBranches: ["main", "master"], count: 120)
        XCTAssertEqual(mixed.title, "Off default")
        XCTAssertEqual(ScopeTabCopy.accessibilityLabel(mixed), "Off the default branch, 120")

        let shared = ScopeTabCopy.offTab(defaultBranches: ["main", "main"], count: 3)
        XCTAssertEqual(shared.title, "Off main")
        XCTAssertEqual(ScopeTabCopy.accessibilityLabel(shared), "Off main, 3")
        XCTAssertEqual(BackToMainLabel.offTitle(defaultBranches: ["main", "master"]), "Off the default branch")
    }

    func testASharedDefaultBranchTooLongForTheTabIsShortenedButSpokenInFull() {
        let long = ScopeTabCopy.offTab(defaultBranches: ["development", "development"], count: 120)
        XCTAssertEqual(long.title, "Off default")
        XCTAssertEqual(ScopeTabCopy.accessibilityLabel(long), "Off development, 120")

        for name in ["main", "master", "trunk"] {
            XCTAssertEqual(ScopeTabCopy.offTab(defaultBranches: [name], count: 3).title, "Off \(name)")
        }
    }

    @MainActor
    func testTheMinimumWidthFitsSevenTabsWithThreeDigitCountsAndTheSmallestFilter() {
        let tabs = ScopeTabCopy.tabs(counts(archived: 888, each: 888), defaultBranches: ["main", "master"])
        XCTAssertEqual(tabs.count, RepoScope.allCases.count)

        let tabsWidth = NSHostingView(rootView: ScopeTabs(selection: .constant(.all), tabs: tabs)).fittingSize.width
        let needed = tabsWidth + Toolbar.spacing * 2 + Toolbar.filterMinWidth + Toolbar.horizontalInset * 2
        let floor: CGFloat = 760
        let step: CGFloat = 10

        XCTAssertEqual(ReposView.minimumWidth, max(floor, (needed / step).rounded(.up) * step))
    }
}
