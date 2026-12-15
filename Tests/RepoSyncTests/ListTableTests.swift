import SwiftUI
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

// Off screen, and the table's own drag is never run: a real one would use the shared pasteboard and this Mac's pointer.
@MainActor
final class ListTableDragTests: XCTestCase {
    private struct Row: Identifiable {
        let name: String
        var id: String { name }
    }

    private final class Picked {
        var names = Set<String>()
    }

    private struct Host: View {
        let picked: Picked
        let dragURL: ((Row) -> URL?)?

        var body: some View {
            ListTable(
                ["api", "web-app"].map(Row.init), columns: [ListColumn("Repo", share: 1) { row, _ in Text(row.name) }],
                selection: Binding(get: { picked.names }, set: { picked.names = $0 }), dragURL: dragURL
            ) { _ in EmptyView() }
        }
    }

    private static let session = NSDraggingSession()

    private let picked = Picked()
    private var window: OffScreenWindow!

    private func makeTable(dragURL: ((Row) -> URL?)?) throws -> NSTableView {
        let host = NSHostingView(rootView: Host(picked: picked, dragURL: dragURL))
        host.frame = NSRect(x: 0, y: 0, width: 400, height: 200)
        window = OffScreenWindow(content: host)
        settle()
        return try XCTUnwrap(table(in: window.contentView))
    }

    private func settle() {
        for _ in 0..<3 {
            window.contentView?.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        }
    }

    private func table(in view: NSView?) -> NSTableView? {
        guard let view else { return nil }
        return view as? NSTableView ?? view.subviews.lazy.compactMap { self.table(in: $0) }.first
    }

    // What the table would put on the pasteboard for a row, read back from one of our own.
    private func dragged(_ row: Int, from table: NSTableView) throws -> URL? {
        let writer: NSPasteboardWriting?
        if let outline = table as? NSOutlineView {
            writer = outline.dataSource?.outlineView?(outline, pasteboardWriterForItem: try XCTUnwrap(outline.item(atRow: row)))
        } else {
            writer = table.dataSource?.tableView?(table, pasteboardWriterForRow: row)
        }
        guard let writer else { return nil }
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.writeObjects([writer])
        return (pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL])?.first
    }

    private func click(_ row: Int, in table: NSTableView) throws {
        let frame = table.rect(ofRow: row)
        let point = table.convert(NSPoint(x: frame.midX, y: frame.midY), to: nil)
        // The table waits for the release inside its own press, so it goes in the queue first.
        NSApplication.shared.postEvent(try XCTUnwrap(window.mouse(.leftMouseUp, at: point)), atStart: false)
        try XCTUnwrap(window.target(at: point)).mouseDown(with: try XCTUnwrap(window.mouse(.leftMouseDown, at: point)))
        settle()
    }

    func testOtherAppsAreOfferedACopyAndNothingElse() throws {
        for drags in [true, false] {
            let source: NSDraggingSource = try makeTable(dragURL: drags ? { _ in URL(fileURLWithPath: "/code/api") } : nil)
            XCTAssertEqual(source.draggingSession(Self.session, sourceOperationMaskFor: .outsideApplication), .copy)
            XCTAssertEqual(source.draggingSession(Self.session, sourceOperationMaskFor: .withinApplication), [])
        }
    }

    func testARowDragsTheFolderItHasWhenTheDragStarts() throws {
        var folders = ["api": URL(fileURLWithPath: "/code/api", isDirectory: true), "web-app": URL(fileURLWithPath: "/code/web-app", isDirectory: true)]
        let table = try makeTable { folders[$0.name] }
        XCTAssertEqual(try dragged(0, from: table), folders["api"])
        XCTAssertEqual(try dragged(1, from: table), folders["web-app"])

        folders["web-app"] = nil
        XCTAssertNil(try dragged(1, from: table))
    }

    func testRowsOfOtherTablesDoNotDrag() throws {
        XCTAssertNil(try dragged(0, from: try makeTable(dragURL: nil)))
    }

    func testClickingARowThatDragsStillSelectsIt() throws {
        let table = try makeTable { URL(fileURLWithPath: "/code/\($0.name)", isDirectory: true) }
        try click(1, in: table)
        XCTAssertEqual(picked.names, ["web-app"])
        try click(0, in: table)
        XCTAssertEqual(picked.names, ["api"])
    }
}
