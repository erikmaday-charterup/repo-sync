import SwiftUI
import XCTest
@testable import RepoSync

// Real mouse clicks on the page's buttons, in a window beyond every display.
@MainActor
final class DeleteClickTests: XCTestCase {
    private final class Held: ObservableObject {
        @Published var session = CleanUpSession()
    }

    private struct Host: View {
        @ObservedObject var held: Held

        var body: some View { CleanUpPage(query: .constant(""), session: $held.session) }
    }

    private let held = Held()
    private let model = AppModel(mode: .preview)
    private var window: OffScreenWindow!

    private let merged = CleanUpItem.sample("fix/rate-limits", startsTicked: true)
    private let also = CleanUpItem.sample("chore/typos", repo: "docs-site", startsTicked: true)
    private let withFolder = CleanUpItem.sample("fix/login-form", repo: "web-app", folder: .sample(repo: "web-app", branch: "fix/login-form"))
    private let unmerged = CleanUpItem.sample("spike/new-cache", repo: "core-api", reason: .onlyHere(2), unmerged: 2, onlyHere: 2)

    override func setUp() async throws {
        try await super.setUp()
        try OffScreenWindow.skipWithoutADisplay()
    }

    override func tearDown() async throws {
        window?.close()
        window = nil
        try await super.tearDown()
    }

    private func show(_ view: some View, _ model: AppModel, width: CGFloat = 620) throws {
        OffScreenWindow.startAccessibility()
        let host = NSHostingView(rootView: view.environmentObject(model))
        host.frame = NSRect(x: 0, y: 0, width: width, height: 460)
        window = OffScreenWindow(content: host)
        window.orderInOffScreen()
        settle()
    }

    private func start(_ items: [CleanUpItem]) {
        model.showPreviewOrganizations(
            RepoSources(orgs: [], other: OtherRepos(enabled: true, folderPath: "/code")), memberships: nil, problems: [:], repoCount: 4
        )
        model.showPreviewCleanUp(items)
        held.session = CleanUpSession()
        held.session.ticks = CleanUpTicks().reading(items, loaded: true)
    }

    private func showPage(_ items: [CleanUpItem], asking one: CleanUpItem? = nil) throws {
        start(items)
        if let one {
            held.session = held.session.asking(about: CleanUpQuestion(items: [one], isAboutOneRow: true), by: .key, isBusy: false, now: .distantPast).session
        }
        try show(Host(held: held), model)
    }

    private func settle() {
        for _ in 0..<4 {
            window.contentView?.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        }
    }

    private func frame(of label: String) throws -> NSRect {
        let button = window.elements.first { $0.role == NSAccessibility.Role.button.rawValue && $0.label == label }
        return window.convertFromScreen(try XCTUnwrap(button, "no button \(label)").frame)
    }

    private func middle(of label: String) throws -> NSPoint {
        let frame = try frame(of: label)
        return NSPoint(x: frame.midX, y: frame.midY)
    }

    private func click(_ point: NSPoint, count: Int = 1, isHeld: Bool = false) throws {
        try window.click(at: point, count: count, isHeld: isHeld)
        settle()
    }

    // MARK: A single click

    func testOneClickOnEachDeleteWorksHoweverLongItIsHeld() async throws {
        for isHeld in [false, true] {
            let world = try SandboxWorld()
            try world.makeOrigin("acme-web", "api")
            let api = try world.clone("acme-web", "api", into: "Code")
            let folder = try world.folder("Code").appendingPathComponent("api-rate-limits")
            for (branch, file) in [("fix/rate-limits", "one"), ("chore/typos", "two")] {
                try world.git(["switch", "-q", "--no-track", "-c", branch, "main"], in: api)
                try world.git(["commit", "-q", "--allow-empty", "-m", file], in: api)
                try world.git(["switch", "-q", "main"], in: api)
                try world.git(["merge", "-q", "--no-ff", "-m", "Merge \(branch)", branch], in: api)
            }
            try world.git(["push", "-q", "origin", "main"], in: api)
            try world.git(["worktree", "add", "-q", folder.path, "fix/rate-limits"], in: api)
            world.save(RepoSources(orgs: [OrgFolder(owner: "acme-web", folderPath: world.path("Code"), enabled: true, clones: true)], other: nil))
            let live = try await world.launch()
            let branchOnly = try XCTUnwrap(live.cleanUpItems.first { $0.folder == nil }), both = try XCTUnwrap(live.cleanUpItems.first { $0.folder != nil })
            held.session = CleanUpSession()
            held.session.ticks = CleanUpTicks().toggling([both.id], in: [both])
            try show(Host(held: held), live)

            try click(middle(of: "Delete 1 branch and 1 folder"), isHeld: isHeld)
            XCTAssertEqual(held.session.question?.items, [both])
            settle()
            try click(middle(of: "Delete 1 branch and 1 folder"), isHeld: isHeld)
            await waitUntil("the folder to go") { !FileManager.default.fileExists(atPath: folder.path) && !live.isActing }

            held.session.ticks = CleanUpTicks().toggling([branchOnly.id], in: [branchOnly])
            settle()
            try click(middle(of: "Delete 1 branch"), isHeld: isHeld)
            await waitUntil("the branch to go") { live.cleanUpItems.isEmpty && !live.isActing }
            window.close()
            await world.cleanup()
        }
    }

    // MARK: A second click

    // Nothing happening proves little unless the click arrived and the button works.
    private func assertASecondClickDeletesNothing(at point: NSPoint, isHeld: Bool, file: StaticString = #filePath, line: UInt = #line) throws {
        try click(point, count: 2, isHeld: isHeld)
        XCTAssertEqual(PressWatch.Watcher.down?.clicks, 2, "the second click never arrived", file: file, line: line)
        assertNothingWasDeleted("held: \(isHeld)", file: file, line: line)
        settle()
        settle()
        assertNothingWasDeleted("held: \(isHeld), and a moment later", file: file, line: line)
    }

    private func assertAClickDeletes(at point: NSPoint, file: StaticString = #filePath, line: UInt = #line) throws {
        try click(point)
        XCTAssertNotNil(model.actionResult, "a single click on the same button", file: file, line: line)
        model.dismissActionResult()
    }

    private func assertNothingWasDeleted(_ message: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(model.isActing, message, file: file, line: line)
        XCTAssertNil(model.actionResult, message, file: file, line: line)
    }

    func testADoubleClickOnCancelDeletesNothingHoweverLongItIsHeld() throws {
        for isHeld in [false, true] {
            try showPage([merged, also, withFolder], asking: withFolder)
            let cancel = try middle(of: "Cancel")
            try click(cancel)
            XCTAssertNil(held.session.question)
            XCTAssertTrue(try frame(of: "Delete 2 branches").contains(cancel), "the bar's Delete is under the pointer now")
            try assertASecondClickDeletesNothing(at: cancel, isHeld: isHeld)
            try assertAClickDeletes(at: cancel)
            window.close()
        }
    }

    func testADoubleClickOnTheResultsCloseButtonDeletesNothingHoweverLongItIsHeld() throws {
        for isHeld in [false, true] {
            start([merged, also])
            model.showPreviewResult("Synced 4 repos.")
            try show(ReposView(scope: .cleanUp, cleanUp: held.session), model, width: 820)
            let close = try middle(of: MenuListCopy.dismiss)
            try click(close)
            XCTAssertNil(model.actionResult)
            XCTAssertTrue(try frame(of: "Delete 2 branches").contains(close), "the bar's Delete is under the pointer now")
            try assertASecondClickDeletesNothing(at: close, isHeld: isHeld)
            try assertAClickDeletes(at: close)
            window.close()
        }
    }

    func testADoubleClickOnDeleteOnlyAsksHoweverLongItIsHeld() throws {
        for isHeld in [false, true] {
            let ticked = CleanUpItem.sample("fix/a", folder: .sample(branch: "fix/a"), startsTicked: true)
            try showPage([ticked])
            let delete = try frame(of: "Delete 1 branch and 1 folder")
            let point = NSPoint(x: delete.maxX - 20, y: delete.midY)
            try click(point)
            XCTAssertNotNil(held.session.question)
            // Past the reading time, so only the click itself can stop it.
            settle()
            XCTAssertTrue(try frame(of: "Delete 1 branch and 1 folder").contains(point), "the red Delete is under the pointer now")
            try assertASecondClickDeletesNothing(at: point, isHeld: isHeld)
            XCTAssertNotNil(held.session.question)
            try assertAClickDeletes(at: point)
            window.close()
        }
    }

    private func askAgain(now: Date) {
        held.session = held.session.asking(about: CleanUpQuestion(items: [withFolder], isAboutOneRow: true), by: .key, isBusy: false, now: now).session
    }

    func testAClickOnTheRedDeleteBeforeTheQuestionCouldBeReadDeletesNothing() throws {
        try showPage([withFolder], asking: withFolder)
        let delete = try middle(of: "Delete fix/login-form and its folder from web-app")
        // Far ahead, so a slow machine can't make the click late enough to count.
        askAgain(now: Date().addingTimeInterval(3_600))
        try click(delete)
        XCTAssertEqual(PressWatch.Watcher.down?.clicks, 1, "the click never arrived")
        assertNothingWasDeleted("a first click, but too soon")
        askAgain(now: .distantPast)
        settle()
        try assertAClickDeletes(at: delete)
    }

    func testAPressThatBeganOnTheOldQuestionNeverConfirmsTheNewOne() throws {
        try showPage([withFolder], asking: withFolder)
        let delete = try middle(of: "Delete fix/login-form and its folder from web-app")
        var changed: Date?
        try window.click(at: delete, for: CleanUpSession.readingTime + 0.3) {
            self.askAgain(now: Date())
            changed = Date()
        }
        XCTAssertGreaterThan(Date().timeIntervalSince(try XCTUnwrap(changed)), CleanUpSession.readingTime, "let go once the new one could be read")
        settle()
        assertNothingWasDeleted("it began on the old question")
        XCTAssertNotNil(held.session.question)
        settle()
        try assertAClickDeletes(at: delete)
    }

    func testAClickMeantForAQuestionThatClosedByItselfDeletesNothing() throws {
        try showPage([merged, also, withFolder], asking: withFolder)
        let delete = try middle(of: "Delete fix/login-form and its folder from web-app")
        // Far ahead, so a slow machine can't make the click late enough to count.
        held.session = held.session.following([merged, also], now: Date().addingTimeInterval(3_600))
        settle()
        XCTAssertNil(held.session.question)
        XCTAssertTrue(try frame(of: "Delete 2 branches").contains(delete), "the bar's Delete is under the pointer now")
        try click(delete)
        XCTAssertEqual(PressWatch.Watcher.down?.clicks, 1, "the click never arrived")
        assertNothingWasDeleted("it was meant for the question")
        askAgain(now: .distantPast)
        held.session = held.session.following([merged, also], now: .distantPast)
        settle()
        try assertAClickDeletes(at: delete)
    }

    // MARK: What watches the mouse

    private func watcher() throws -> PressWatch.Watcher {
        try XCTUnwrap(Self.view(PressWatch.Watcher.self, in: window.contentView))
    }

    func testNothingWatchesTheMouseOnceThePageOrItsWindowIsGone() throws {
        try showPage([merged])
        let onPage = try watcher()
        XCTAssertNotNil(onPage.monitor)
        window.contentView = NSView()
        XCTAssertNil(onPage.monitor, "the page is gone")

        try showPage([merged])
        let inWindow = try watcher()
        try click(NSPoint(x: 2, y: 2), count: 2)
        XCTAssertEqual(PressWatch.Watcher.down?.clicks, 2)
        window.close()
        XCTAssertNil(inWindow.monitor, "its window is closed, though it's kept for the next time")
        XCTAssertNil(PressWatch.Watcher.down)
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
        XCTAssertNotNil(inWindow.monitor, "its window is open again")
        window.close()
    }

    // MARK: The list

    func testAClickOnATickBoxTicksAndOpensTheRowOnce() throws {
        try showPage([merged, unmerged])
        let table = try table
        // Each group's heading comes before its rows.
        let row = table.convert(table.rect(ofRow: 3), to: nil)
        let box = NSPoint(x: row.minX + Metric.menuInset + 7, y: row.maxY - Metric.row / 2)
        try click(box)
        XCTAssertEqual(held.session.ticks.ticked(in: [merged, unmerged]), [merged, unmerged])
        XCTAssertEqual(held.session.opened, [unmerged.id])
    }

    func testAClickOnARowOpensItHoweverLongItIsHeld() throws {
        for isHeld in [false, true] {
            try showPage([merged, unmerged])
            let table = try table
            let row = table.convert(table.rect(ofRow: 3), to: nil)
            try click(NSPoint(x: row.minX + 80, y: row.midY), isHeld: isHeld)
            XCTAssertEqual(held.session.opened, [unmerged.id], "held: \(isHeld)")
            held.session.opened = []
            window.close()
        }
    }

    private var table: NSTableView { get throws { try XCTUnwrap(Self.view(NSTableView.self, in: window.contentView)) } }

    private static func view<Kind: NSView>(_ kind: Kind.Type, in view: NSView?) -> Kind? {
        guard let view else { return nil }
        return view as? Kind ?? view.subviews.lazy.compactMap { Self.view(kind, in: $0) }.first
    }
}
