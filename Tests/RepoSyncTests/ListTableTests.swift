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

// Takes the place of the method that starts a session, so a table can be dragged from without a real drag.
@MainActor
private enum RecordedDrags {
    static var folders: [[URL]] = []

    static func swap() throws {
        let start = try XCTUnwrap(class_getInstanceMethod(NSView.self, #selector(NSView.beginDraggingSession(with:event:source:))))
        let record = try XCTUnwrap(class_getInstanceMethod(NSView.self, #selector(NSView.recordDraggingSession(with:event:source:))))
        method_exchangeImplementations(start, record)
    }

    static func folder(_ writer: Any?) -> URL? {
        guard let writer = writer as? NSPasteboardWriting else { return nil }
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.writeObjects([writer])
        return (pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL])?.first
    }
}

private extension NSView {
    @objc func recordDraggingSession(with items: [NSDraggingItem], event: NSEvent, source: NSDraggingSource) -> NSDraggingSession {
        RecordedDrags.folders.append(items.compactMap { RecordedDrags.folder($0.item) })
        return ListTableDragTests.session
    }
}

// Off screen, and no real drag is run: one would use the shared pasteboard and this Mac's pointer.
@MainActor
final class ListTableDragTests: XCTestCase {
    private struct Row: Identifiable {
        let name: String
        var id: String { name }
    }

    private final class Picked {
        var names = Set<String>()
        var lit: [String: Bool] = [:]
    }

    private struct Host: View {
        let picked: Picked
        let dragURL: ((Row) -> URL?)?

        var body: some View {
            ListTable(
                ["api", "web-app", "docs-site"].map(Row.init), columns: [ListColumn("Repo", share: 1) { row, hovering in
                    let _ = picked.lit[row.name] = hovering
                    Text(row.name)
                }],
                selection: Binding(get: { picked.names }, set: { picked.names = $0 }), dragURL: dragURL
            ) { _ in EmptyView() }
        }
    }

    fileprivate static let session = NSDraggingSession()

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
        return RecordedDrags.folder(writer)
    }

    private func middle(of row: Int, in table: NSTableView) -> NSPoint {
        let frame = table.rect(ofRow: row)
        return table.convert(NSPoint(x: frame.midX, y: frame.midY), to: nil)
    }

    private func press(_ row: Int, draggingDown distances: [CGFloat] = [], in table: NSTableView) throws {
        let start = middle(of: row, in: table)
        func at(_ distance: CGFloat) -> NSPoint { NSPoint(x: start.x + distance, y: start.y - distance) }
        // The table waits for what follows inside its own press, so that goes in the queue first.
        for distance in distances { NSApplication.shared.postEvent(try XCTUnwrap(window.mouse(.leftMouseDragged, at: at(distance))), atStart: false) }
        NSApplication.shared.postEvent(try XCTUnwrap(window.mouse(.leftMouseUp, at: at(distances.last ?? 0))), atStart: false)
        try XCTUnwrap(window.target(at: start)).mouseDown(with: try XCTUnwrap(window.mouse(.leftMouseDown, at: start)))
        // A real session would take the rest of the drag.
        while NSApp.nextEvent(matching: [.leftMouseDragged, .leftMouseUp], until: nil, inMode: .default, dequeue: true) != nil {}
        settle()
    }

    private func drag(_ row: Int, in table: NSTableView) throws -> [[URL]] {
        RecordedDrags.folders = []
        try RecordedDrags.swap()
        defer { try? RecordedDrags.swap() }
        try press(row, draggingDown: [4, 8, 16, 24], in: table)
        return RecordedDrags.folders
    }

    private var lit: [String] { picked.lit.filter(\.value).keys.sorted() }

    // SwiftUI passes on a move only when the pointer is somewhere new.
    private func hover(_ row: Int, shiftedBy shift: CGFloat = 0, in table: NSTableView) {
        let middle = middle(of: row, in: table)
        window.hover(at: NSPoint(x: middle.x + shift, y: middle.y))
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
        try press(1, in: table)
        XCTAssertEqual(picked.names, ["web-app"])
        try press(0, in: table)
        XCTAssertEqual(picked.names, ["api"])
    }

    private func folder(_ name: String) -> URL { URL(fileURLWithPath: "/code/\(name)", isDirectory: true) }

    func testDraggingOneOfSeveralSelectedRowsCarriesThemAllButAGoneFolder() throws {
        picked.names = ["api", "web-app", "docs-site"]
        let table = try makeTable { $0.name == "web-app" ? nil : self.folder($0.name) }
        XCTAssertEqual(table.selectedRowIndexes, [0, 1, 2])
        XCTAssertEqual(try drag(2, in: table), [[folder("api"), folder("docs-site")]])
        let source: NSDraggingSource = table
        XCTAssertEqual(source.draggingSession(Self.session, sourceOperationMaskFor: .outsideApplication), .copy)
    }

    func testDraggingARowOutsideTheSelectionCarriesOnlyThatRow() throws {
        picked.names = ["api", "web-app"]
        let table = try makeTable { self.folder($0.name) }
        XCTAssertEqual(try drag(2, in: table), [[folder("docs-site")]])
    }

    func testARowEnteredWithoutLeavingTheLastOneIsTheOnlyOneLit() throws {
        let table = try makeTable(dragURL: nil)
        hover(0, in: table)
        XCTAssertEqual(lit, ["api"])
        hover(1, in: table)
        XCTAssertEqual(lit, ["web-app"])
        hover(1, shiftedBy: 10, in: table)
        XCTAssertEqual(lit, ["web-app"])

        window.leave(from: middle(of: 1, in: table))
        settle()
        XCTAssertEqual(lit, [])
    }

    func testARowGoesDarkWhenDraggedAndTheNextOnePointedAtLights() throws {
        let table = try makeTable { self.folder($0.name) }
        for next in [0, 1] {
            hover(0, in: table)
            XCTAssertEqual(lit, ["api"])
            XCTAssertEqual(try drag(0, in: table), [[folder("api")]])
            XCTAssertEqual(lit, [])
            hover(next, shiftedBy: 10, in: table)
            XCTAssertEqual(lit, [["api", "web-app"][next]])
        }
    }

    func testAClickLeavesTheRowLit() throws {
        let table = try makeTable { self.folder($0.name) }
        hover(1, in: table)
        for _ in 0..<2 {
            try press(1, in: table)
            XCTAssertEqual(lit, ["web-app"])
        }
    }
}
