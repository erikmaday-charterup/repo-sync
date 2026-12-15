import XCTest
@testable import RepoSync

final class ListTableTests: XCTestCase {
    private struct Row {
        let name: String
        let size: Int
    }

    private let byName = KeyPathComparator(\Row.name)
    private let bySize = KeyPathComparator(\Row.size)

    func testClickingTheSortedHeadTurnsItAroundAndAnotherHeadStartsAscending() {
        let first = ListTableRules.sort([byName], clicking: byName)
        XCTAssertEqual(first.first?.keyPath, \Row.name)
        XCTAssertEqual(first.first?.order, .reverse)
        XCTAssertEqual(ListTableRules.sort(first, clicking: byName).first?.order, .forward)

        let other = ListTableRules.sort(first, clicking: bySize)
        XCTAssertEqual(other.first?.keyPath, \Row.size)
        XCTAssertEqual(other.first?.order, .forward)
    }

    func testColumnsShareTheWidthOnWholePoints() {
        let widths = ListTableRules.widths(shares: [1, 1, 1], in: 100)
        XCTAssertEqual(widths, [33, 33, 33])
        XCTAssertLessThanOrEqual(ListTableRules.widths(shares: [1.2, 1.5, 1.6, 0.7], in: 583).reduce(0, +), 583)
        XCTAssertEqual(ListTableRules.widths(shares: [1, 3], in: -20), [0, 0])
        XCTAssertEqual(ListTableRules.widths(shares: [], in: 300), [])
    }
}
