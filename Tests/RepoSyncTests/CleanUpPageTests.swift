import SwiftUI
import XCTest
@testable import RepoSync

// The real page in a window that's never shown, with no git behind it.
@MainActor
final class CleanUpPageTests: XCTestCase {
    private final class Held: ObservableObject {
        @Published var session = CleanUpSession()
        @Published var query = ""
    }

    private struct Host: View {
        @ObservedObject var held: Held
        @EnvironmentObject private var model: AppModel

        var body: some View {
            CleanUpPage(query: $held.query, session: $held.session)
                .onReceive(model.$cleanUpItems) { held.session.ticks = held.session.ticks.reading($0, loaded: true) }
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

    private func show(_ items: [CleanUpItem], width: CGFloat = 620) throws {
        model.showPreviewOrganizations(
            RepoSources(orgs: [], other: OtherRepos(enabled: true, folderPath: "/code")), memberships: nil, problems: [:], repoCount: 4
        )
        model.showPreviewCleanUp(items)
        held.session.ticks = CleanUpTicks().reading(items, loaded: true)
        show(model, width: width)
        table = try XCTUnwrap(Self.table(in: window.contentView))
    }

    private func show(_ model: AppModel, width: CGFloat = 620) {
        OffScreenWindow.startAccessibility()
        let host = NSHostingView(rootView: Host(held: held).environmentObject(model))
        host.frame = NSRect(x: 0, y: 0, width: width, height: 460)
        window = OffScreenWindow(content: host)
        settle()
    }

    private func settle() {
        for _ in 0..<3 {
            window.contentView?.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        }
    }

    private static func table(in view: NSView?) -> NSTableView? {
        guard let view else { return nil }
        return view as? NSTableView ?? view.subviews.lazy.compactMap { Self.table(in: $0) }.first
    }

    private func click(_ row: Int, modifiers: NSEvent.ModifierFlags = []) throws {
        let frame = table.rect(ofRow: row)
        let point = table.convert(NSPoint(x: Self.cellX, y: frame.maxY - Self.rowHeight / 2), to: nil)
        let up = try XCTUnwrap(window.mouse(.leftMouseUp, at: point, modifiers: modifiers))
        let target = try XCTUnwrap(window.target(at: point))
        NSApplication.shared.postEvent(up, atStart: false)
        let down = try XCTUnwrap(window.mouse(.leftMouseDown, at: point, modifiers: modifiers))
        // Only whatever watches the app's events gets it, since the window isn't on screen.
        NSApp.sendEvent(down)
        target.mouseDown(with: down)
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
        return view as? TableKeys.Watcher ?? view.subviews.lazy.compactMap { Self.watcher(in: $0) }.first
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

    private func columnStarts() -> [CGFloat] {
        let heads = [CleanUpCopy.repoHead, CleanUpCopy.branchHead, CleanUpCopy.reasonHead]
        return heads.compactMap { head in window.elements.first { ($0.value ?? $0.label) == head }?.frame.minX }
    }

    func testTheColumnsStayWhileTypingAndWhileInUseOpens() throws {
        let long = CleanUpItem.sample("chore/typos", repo: "billing-service"), longest = CleanUpItem.sample("release/2.4", repo: "acme-web-storefront", reason: .checkedOut)
        try show([merged, long, longest], width: 500)
        let before = columnStarts()
        XCTAssertEqual(before.count, 3)
        for query in ["r", "rate", "billing", ""] {
            held.query = query
            settle()
            XCTAssertEqual(columnStarts(), before, "typed \(query)")
        }
        held.session.showsInUse = true
        settle()
        XCTAssertEqual(columnStarts(), before, "with In use open")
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
        held.session = held.session.asking(about: CleanUpQuestion(items: [unmerged], isAboutOneRow: true), by: .key, isBusy: false, now: Date()).session
        settle()
        XCTAssertTrue(try press(.space))
        XCTAssertEqual(ticked, ["fix/rate-limits"])
    }

    func testARefreshShrinksTheOpenQuestionAndThenClosesIt() throws {
        let first = CleanUpItem.sample("fix/a", folder: .sample(branch: "fix/a"), startsTicked: true)
        let second = CleanUpItem.sample("fix/b", folder: .sample(branch: "fix/b"), startsTicked: true)
        try show([first, second])
        held.session = held.session.asking(about: CleanUpQuestion(items: [first, second]), by: .key, isBusy: false, now: Date()).session
        settle()
        model.showPreviewCleanUp([second])
        settle()
        XCTAssertEqual(held.session.question?.items, [second])
        model.showPreviewCleanUp([staging])
        settle()
        XCTAssertNil(held.session.question)
    }

    func testTickingALongGroupTicksEveryReadyRow() throws {
        let many = (0..<500).map { index in
            CleanUpItem.sample("fix/\(index)", repo: "repo-\(index % 40)", reason: index % 3 == 0 ? .onlyHere(2) : .mergedInPullRequest(index), unmerged: 2)
        }
        try show(many)
        held.session.ticks = held.session.ticks.togglingGroup(many)
        settle()
        XCTAssertEqual(ticked.count, 333)
        XCTAssertTrue(hasButton("Delete 333 branches"))
    }

    // MARK: The bar

    private var buttons: [OffScreenWindow.Element] { window.elements.filter { $0.role == NSAccessibility.Role.button.rawValue } }

    private func button(_ label: String) throws -> OffScreenWindow.Element {
        try XCTUnwrap(buttons.first { $0.label == label }, "no button \(label)")
    }

    private func hasButton(_ label: String) -> Bool { buttons.contains { $0.label == label } }

    private var texts: [String] { window.elements.filter { $0.role == NSAccessibility.Role.staticText.rawValue }.compactMap { $0.value ?? $0.label } }

    private let withFolder = CleanUpItem.sample("fix/login-form", repo: "web-app", folder: .sample(repo: "web-app", branch: "fix/login-form"), startsTicked: true)

    // Whatever the mouse did last, which is still the app's current event then.
    private func leaveADoubleClickBehind() throws {
        let up = try XCTUnwrap(window.mouse(.leftMouseUp, at: .zero, clickCount: 2))
        NSApplication.shared.postEvent(up, atStart: false)
        _ = NSApp.nextEvent(matching: [.leftMouseUp], until: nil, inMode: .default, dequeue: true)
        XCTAssertEqual(NSApp.currentEvent?.clickCount, 2)
    }

    func testDeleteAsksAndCancelDeletesNothing() throws {
        try show([withFolder, merged])
        try button("Delete 2 branches and 1 folder").press()
        settle()
        XCTAssertEqual(held.session.question?.items, [withFolder, merged])
        try button("Cancel").press()
        settle()
        XCTAssertNil(held.session.question)
        XCTAssertFalse(model.isActing)
    }

    // A real branch and folder, so what the buttons do is seen on the disk.
    func testAVoiceOverPressDeletesEvenAfterADoubleClick() async throws {
        let world = try SandboxWorld()
        try world.makeOrigin("acme-web", "api")
        let api = try world.clone("acme-web", "api", into: "Code")
        let folder = api.deletingLastPathComponent().appendingPathComponent("api-rate-limits")
        try world.git(["worktree", "add", "-q", "-b", "fix/rate-limits", folder.path], in: api)
        try world.git(["commit", "-q", "--allow-empty", "-m", "Limit by key"], in: folder)
        try world.git(["merge", "-q", "--no-ff", "fix/rate-limits"], in: api)
        try world.git(["push", "-q", "origin", "main"], in: api)
        world.save(RepoSources(orgs: [OrgFolder(owner: "acme-web", folderPath: world.path("Code"), enabled: true, clones: true)], other: nil))
        let live = try await world.launch()
        let item = try XCTUnwrap(live.cleanUpItems.first)
        held.session.ticks = CleanUpTicks().toggling([item.id], in: [item])
        show(live)

        try leaveADoubleClickBehind()
        try button("Delete 1 branch and 1 folder").press()
        settle()
        XCTAssertEqual(held.session.question?.items, [item])
        try leaveADoubleClickBehind()
        try button("Delete 1 branch and 1 folder").press()
        XCTAssertNil(held.session.question)
        XCTAssertTrue(live.isActing)
        await waitUntil("the delete to finish") { !live.isActing }
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
        XCTAssertEqual(live.lastDeleted.map(\.branch), ["fix/rate-limits"])
        await world.cleanup()
    }

    func testTheOpenQuestionCountsTheRowsTheFilterHides() throws {
        try show([withFolder, merged])
        try button("Delete 2 branches and 1 folder").press()
        settle()
        XCTAssertFalse(texts.contains { $0.contains("hidden") })
        held.query = "web"
        settle()
        XCTAssertTrue(texts.contains("1 hidden by the filter"))
        held.query = "nothing like it"
        settle()
        XCTAssertTrue(texts.contains("2 hidden by the filter"))
    }

    func testEachQuestionSaysWhatItDeletes() throws {
        try show([withFolder, merged])
        held.session = held.session.asking(about: CleanUpQuestion(items: [withFolder], isAboutOneRow: true), by: .key, isBusy: false, now: Date()).session
        settle()
        XCTAssertTrue(hasButton("Delete fix/login-form and its folder from web-app"))
        XCTAssertFalse(hasButton("Delete 2 branches and 1 folder"))
    }

    func testCheckFoldersWaitsForEveryCheck() async throws {
        let unchecked = ["a", "b"].map { CleanUpItem.sample($0, repo: $0, folder: .sample(repo: $0, branch: $0, inspected: false), reason: .folderNotChecked) }
        model.showPreviewCleanUp(unchecked)
        var seen: [Int] = []
        let watching = model.$folderChecks.dropFirst().sink { seen.append($0) }
        async let first: Void = model.checkFolders([unchecked[0].id])
        async let second: Void = model.checkFolders([unchecked[1].id])
        _ = await (first, second)
        await model.checkFolders([])
        XCTAssertEqual(seen, [1, 2, 1, 0])
        watching.cancel()
    }

    func testOnlyTheResultShowsUntilSomethingIsTicked() throws {
        try show([staging])
        XCTAssertTrue(texts.contains("Tick branches to delete them"))
        model.showPreviewResult("Deleted 1 branch.")
        settle()
        XCTAssertFalse(texts.contains("Tick branches to delete them"))
        held.session.ticks = held.session.ticks.togglingGroup([staging])
        settle()
        XCTAssertTrue(hasButton("Delete 1 branch"))
    }

    func testTheNoteStopsSayingNothingIsTicked() throws {
        model.showPreviewUnreachable(lastSync: Date(), attempt: Date(), networkUp: false)
        try show([staging])
        XCTAssertTrue(texts.contains("Pull requests weren't checked, so nothing is ticked."))
        held.session.ticks = held.session.ticks.togglingGroup([staging])
        settle()
        XCTAssertTrue(texts.contains("Pull requests weren't checked."))
    }
}
