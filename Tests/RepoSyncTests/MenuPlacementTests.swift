import XCTest
@testable import RepoSync

final class MenuPlacementTests: XCTestCase {
    private let visible = CGRect(x: 0, y: 70, width: 1440, height: 805)
    private let size = CGSize(width: 348, height: 500)

    private func button(x: CGFloat) -> CGRect { CGRect(x: x, y: 877, width: 24, height: 22) }

    func testTheMenuHangsCenteredUnderItsButton() {
        let frame = MenuPlacement.frame(size: size, button: button(x: 700), visible: visible)
        XCTAssertEqual(frame.midX, 712)
        XCTAssertEqual(frame.maxY, 877 - MenuPlacement.gap)
        XCTAssertEqual(frame.size, size)
    }

    func testTheMenuStaysOnScreenNearEitherEdge() {
        XCTAssertEqual(MenuPlacement.frame(size: size, button: button(x: 1410), visible: visible).maxX, 1440 - MenuPlacement.screenEdge)
        XCTAssertEqual(MenuPlacement.frame(size: size, button: button(x: 2), visible: visible).minX, MenuPlacement.screenEdge)
    }

    // A second display can sit left of the main one, at negative coordinates.
    func testTheMenuStaysOnTheScreenItsButtonIsOn() {
        let left = CGRect(x: -1920, y: 0, width: 1920, height: 1055)
        let frame = MenuPlacement.frame(size: size, button: CGRect(x: -30, y: 1057, width: 24, height: 22), visible: left)
        XCTAssertEqual(frame.maxX, -MenuPlacement.screenEdge)
    }

    func testAMenuThatGrowsKeepsItsTopEdge() {
        let short = MenuPlacement.frame(size: CGSize(width: 348, height: 270), button: button(x: 700), visible: visible)
        let tall = MenuPlacement.frame(size: size, button: button(x: 700), visible: visible)
        XCTAssertEqual(short.maxY, tall.maxY)
        XCTAssertEqual(short.minX, tall.minX)
    }
}
