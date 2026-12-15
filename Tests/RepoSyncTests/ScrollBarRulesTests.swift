import AppKit
import XCTest
@testable import RepoSync

final class ScrollBarRulesTests: XCTestCase {
    func testScrollBarsFloatUnlessSomeoneAskedToAlwaysSeeThem() {
        XCTAssertEqual(ScrollBarRules.style(preference: nil), .overlay)
        XCTAssertEqual(ScrollBarRules.style(preference: "Automatic"), .overlay)
        XCTAssertEqual(ScrollBarRules.style(preference: "WhenScrolling"), .overlay)
        XCTAssertEqual(ScrollBarRules.style(preference: "Always"), .legacy)
    }
}
