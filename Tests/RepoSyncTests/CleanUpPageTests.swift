import SwiftUI
import XCTest
@testable import RepoSync

// The real page in a window that's never shown, with no git behind it.
@MainActor
final class CleanUpPageTests: XCTestCase {
    private final class Held: ObservableObject {
        @Published var session = CleanUpSession()
    }

    private struct Host: View {
        @ObservedObject var held: Held
        @EnvironmentObject private var model: AppModel

        var body: some View {
            CleanUpPage(query: .constant(""), session: $held.session)
                .onChange(of: model.cleanUpItems) { held.session.ticks = held.session.ticks.reading($0, loaded: true) }
        }
    }

    private static let rowHeight: CGFloat = 28
    private static let cellX: CGFloat = 80

    private let held = Held()
    private let model = AppModel(mode: .preview)
    private var window: OffScreenWindow!
    private var table: NSTableView!

    private let merged = CleanUpItem.sample("fix/rate-limits", startsTicked: true)
    private let staging = CleanUpItem.sample("staging", repo: "infra")
    private let unmerged = CleanUpItem.sample("spike/new-cache", repo: "core-api", reason: .onlyHere(2), unmerged: 2, onlyHere: 2)
    private let inUse = CleanUpItem.sample("release/2.4", repo: "mobile-app", reason: .checkedOut)
    private var all: [CleanUpItem] { [merged, staging, unmerged, inUse] }

    // Rows of the table: each group's heading comes before its items, and In use is closed.
    private let readyHeading = 0, mergedRow = 1, stagingRow = 2, unmergedRow = 4

    private func show(_ items: [CleanUpItem]) throws {
        model.showPreviewOrganizations(
            RepoSources(orgs: [], other: OtherRepos(enabled: true, folderPath: "/code")), memberships: nil, problems: [:], repoCount: 4
        )
        model.showPreviewCleanUp(items)
        held.session.ticks = CleanUpTicks().reading(items, loaded: true)
        let host = NSHostingView(rootView: Host(held: held).environmentObject(model))
        host.frame = NSRect(x: 0, y: 0, width: 620, height: 460)
        window = OffScreenWindow(content: host)
        settle()
        table = try XCTUnwrap(Self.table(in: window.contentView))
    }

    private func settle() {
        for _ in 0..<3 {
            window.contentView?.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        }
    }

    private static func table(in view: NSView?) -> NSTableView? {
        guard let view else { return nil }
        return view as? NSTableView ?? view.subviews.lazy.compactMap { table(in: $0) }.first
    }

    private func click(_ row: Int, modifiers: NSEvent.ModifierFlags = []) throws {
        let frame = table.rect(ofRow: row)
        let point = table.convert(NSPoint(x: Self.cellX, y: frame.maxY - Self.rowHeight / 2), to: nil)
        let up = try XCTUnwrap(window.mouse(.leftMouseUp, at: point, modifiers: modifiers))
        let target = try XCTUnwrap(window.target(at: point))
        NSApplication.shared.postEvent(up, atStart: false)
        target.mouseDown(with: try XCTUnwrap(window.mouse(.leftMouseDown, at: point, modifiers: modifiers)))
        while let left = NSApp.nextEvent(matching: [.leftMouseUp], until: nil, inMode: .default, dequeue: true) { target.mouseUp(with: left) }
        settle()
    }

    private func press(_ key: TableKeys.Key, modifiers: NSEvent.ModifierFlags = []) throws -> Bool {
        window.makeFirstResponder(table)
        let event = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, characters: " ", charactersIgnoringModifiers: " ", isARepeat: false, keyCode: key.rawValue
        ))
        let used = try XCTUnwrap(Self.watcher(in: window.contentView)).uses(event)
        settle()
        return used
    }

    private static func watcher(in view: NSView?) -> TableKeys.Watcher? {
        guard let view else { return nil }
        return view as? TableKeys.Watcher ?? view.subviews.lazy.compactMap { watcher(in: $0) }.first
    }

    private var ticked: [String?] { held.session.ticks.ticked(in: model.cleanUpItems).map(\.branch) }

    func testARowClickSelectsAndTicksNothing() throws {
        try show(all)
        XCTAssertEqual(table.numberOfRows, 6)
        try click(stagingRow)
        XCTAssertEqual(table.selectedRowIndexes, [stagingRow])
        XCTAssertEqual(ticked, ["fix/rate-limits"])
        XCTAssertEqual(held.session.opened, [])
        try click(readyHeading)
        XCTAssertFalse(table.selectedRowIndexes.contains(readyHeading), "a heading is never selected")
    }

    func testClickingALookFirstRowOpensAndClosesIt() throws {
        try show(all)
        try click(unmergedRow)
        XCTAssertEqual(held.session.opened, [unmerged.id])
        XCTAssertEqual(table.selectedRowIndexes, [unmergedRow])
        try click(unmergedRow)
        XCTAssertEqual(held.session.opened, [])
        XCTAssertEqual(table.selectedRowIndexes, [unmergedRow])
        XCTAssertEqual(ticked, ["fix/rate-limits"])
    }

    func testChoosingSeveralRowsOpensNone() throws {
        try show(all)
        try click(mergedRow)
        try click(unmergedRow, modifiers: .command)
        XCTAssertEqual(table.selectedRowIndexes, [mergedRow, unmergedRow])
        try click(mergedRow)
        try click(unmergedRow, modifiers: .shift)
        XCTAssertEqual(table.selectedRowIndexes, [mergedRow, stagingRow, unmergedRow])
        XCTAssertEqual(held.session.opened, [])
    }

    func testTickingALookFirstRowWithSpaceOpensIt() throws {
        try show(all)
        try click(unmergedRow)
        try click(unmergedRow)
        XCTAssertEqual(held.session.opened, [])
        XCTAssertTrue(try press(.space))
        XCTAssertEqual(held.session.opened, [unmerged.id])
        XCTAssertEqual(ticked, ["fix/rate-limits", "spike/new-cache"])
    }

    func testTheInUseRowsShowOnceTheyAreOpened() throws {
        try show(all)
        held.session.showsInUse = true
        settle()
        XCTAssertEqual(table.numberOfRows, 7)
    }

    func testSpaceTicksTheSelectionAndReturnDoesNothing() throws {
        try show(all)
        try click(mergedRow)
        XCTAssertTrue(try press(.space))
        XCTAssertEqual(ticked, [])
        XCTAssertTrue(try press(.enter))
        XCTAssertEqual(ticked, [])
        XCTAssertNil(held.session.question)
        XCTAssertFalse(try press(.space, modifiers: .command))
        XCTAssertEqual(ticked, [])
    }

    func testSpaceLeavesTheTicksAloneWhileTheQuestionIsOpen() throws {
        try show(all)
        try click(mergedRow)
        held.session.question = CleanUpQuestion(items: [unmerged], isAboutOneRow: true)
        settle()
        XCTAssertTrue(try press(.space))
        XCTAssertEqual(ticked, ["fix/rate-limits"])
    }

    func testARefreshShrinksTheOpenQuestionAndThenClosesIt() throws {
        let first = CleanUpItem.sample("fix/a", folder: .sample(branch: "fix/a"), startsTicked: true)
        let second = CleanUpItem.sample("fix/b", folder: .sample(branch: "fix/b"), startsTicked: true)
        try show([first, second])
        held.session.question = CleanUpQuestion(items: [first, second])
        settle()
        model.showPreviewCleanUp([second])
        settle()
        XCTAssertEqual(held.session.question?.items, [second])
        model.showPreviewCleanUp([staging])
        settle()
        XCTAssertNil(held.session.question)
    }

    func testALongListIsDrawnQuickly() throws {
        let many = (0..<500).map { index in
            CleanUpItem.sample("fix/\(index)", repo: "repo-\(index % 40)", reason: index % 3 == 0 ? .onlyHere(2) : .mergedInPullRequest(index), startsTicked: true, unmerged: 2)
        }
        try show(many)
        let start = Date()
        held.session.ticks = held.session.ticks.togglingGroup(many)
        window.contentView?.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        window.contentView?.layoutSubtreeIfNeeded()
        let took = Date().timeIntervalSince(start)
        print("500 rows: ticking the group took \(took) s")
        XCTAssertLessThan(took, 1)
    }
}
