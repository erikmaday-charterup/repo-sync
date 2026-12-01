import XCTest
@testable import RepoSync

final class MenuLayoutTests: XCTestCase {
    // What needs the person comes first; what's parked comes after.
    func testProblemsComeBeforeStashes() {
        XCTAssertEqual(MenuSection.order, [.notPulled, .deleted, .stashed, .offMain])
    }

    // The room runs from the bottom of the menu bar button to the bottom of the usable screen, so a hidden menu bar or a Dock don't count.
    func testThePanelFitsBetweenTheButtonAndTheBottomOfTheScreen() {
        XCTAssertEqual(PanelHeight.limit(buttonBottom: 875, screenBottom: 70), 875 - 70 - PanelHeight.screenMargin)
    }

    // Stashed and Off main show five rows, then a link; problems are never capped.
    func testParkedSectionsShowFiveRowsThenALink() {
        XCTAssertEqual(SectionCap.shown(count: 3, expanded: false), 3)
        XCTAssertEqual(SectionCap.shown(count: 5, expanded: false), 5)
        XCTAssertEqual(SectionCap.shown(count: 12, expanded: false), 5)
        XCTAssertEqual(SectionCap.shown(count: 12, expanded: true), 12)
        XCTAssertNil(SectionCap.showAll(count: 5, expanded: false))
        XCTAssertEqual(SectionCap.showAll(count: 12, expanded: false), "Show all 12")
        XCTAssertNil(SectionCap.showAll(count: 12, expanded: true))
        XCTAssertEqual(SectionCap.capped, [.stashed, .offMain])
    }

    func testTheListsGetWhatTheHeaderAndFooterLeave() {
        XCTAssertNil(PanelHeight.listCap(limit: nil, fixed: 300))
        XCTAssertEqual(PanelHeight.listCap(limit: 835, fixed: 300), 535)
        XCTAssertEqual(PanelHeight.listCap(limit: 400, fixed: 380), PanelHeight.minimumList)
    }

    // Hover shows these as icons; the same actions are in the row's right-click menu and VoiceOver's actions.
    func testRowsOfferTheirHoverActionsByName() {
        func item(_ status: BackToMainStatus) -> BackToMainItem {
            BackToMainItem(name: "api", path: "/Users/jdoe/Code/api", branch: "feature/login", defaultBranch: "main", status: status)
        }
        XCTAssertEqual(MenuRowAction.notPulled.map(\.title), ["Open in Terminal", "Show in Finder"])
        XCTAssertEqual(MenuRowAction.offMain(item(.ready)).map(\.title), ["Back to main", "Open in Terminal", "Show in Finder"])
        XCTAssertEqual(MenuRowAction.offMain(item(.needsChoice(files: []))).map(\.title), ["Back to main", "Open in Terminal", "Show in Finder"])
        XCTAssertEqual(MenuRowAction.offMain(item(.blocked(reason: "Merging"))).map(\.title), ["Open in Terminal", "Show in Finder"])
        XCTAssertEqual(MenuRowAction.offMain(nil).map(\.title), ["Open in Terminal", "Show in Finder"])
        XCTAssertEqual(MenuRowAction.worktree(repoPath: "/code/acme-api").map(\.title), ["Open in Terminal", "Show in Finder", "Remove worktree…"])
    }
}
