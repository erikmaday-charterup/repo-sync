import XCTest
@testable import RepoSync

final class MenuLayoutTests: XCTestCase {
    // What needs the person comes first; what's parked comes after.
    func testProblemsComeBeforeStashes() {
        XCTAssertEqual(MenuSection.order, [.notPulled, .deleted, .stashed, .offMain])
    }

    func testThePanelLeavesRoomBelowTheMenuBar() {
        XCTAssertEqual(PanelHeight.limit(visibleScreenHeight: 875), 875 - PanelHeight.screenMargin)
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
        XCTAssertEqual(MenuRowAction.worktree.map(\.title), ["Open in Terminal", "Show in Finder", "Remove worktree…"])
    }
}
