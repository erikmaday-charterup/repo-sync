import SwiftUI
import XCTest
@testable import RepoSync

@MainActor
final class FolderDragTests: XCTestCase {
    // Swallows the menu a right-click would open, which would otherwise show and wait for an answer.
    private final class MenuHost: NSHostingView<AnyView> {
        var titles: [String] = []

        override func menu(for event: NSEvent) -> NSMenu? {
            titles = super.menu(for: event)?.items.map(\.title) ?? []
            return nil
        }
    }

    private struct Started {
        let item: NSDraggingItem
        let event: NSEvent

        var folder: String? { (item.item as? URL)?.path }
    }

    // Stands in for a real session, which would put the drag on the shared pasteboard and follow this Mac's pointer.
    private static let session = NSDraggingSession()

    private var root: URL!
    private var started: [Started] = []

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("repo-sync-tests-\(UUID().uuidString)")
        for name in ["api", "web-app", "acme-web", "api-limits"] {
            try FileManager.default.createDirectory(atPath: path(name), withIntermediateDirectories: true)
        }
    }

    override func tearDownWithError() throws {
        started = []
        try FileManager.default.removeItem(at: root)
    }

    private func path(_ name: String) -> String { root.appendingPathComponent(name).path }

    // MARK: Rules

    func testOtherAppsAreOfferedACopyAndNothingElse() {
        XCTAssertEqual(FolderDrag.operations(.outsideApplication), .copy)
        XCTAssertEqual(FolderDrag.operations(.withinApplication), [])
    }

    func testOnlyAFolderThatIsStillThereDrags() throws {
        XCTAssertEqual(FolderDrag.url(for: path("api")), URL(fileURLWithPath: path("api"), isDirectory: true))
        XCTAssertNil(FolderDrag.url(for: path("gone")))

        let file = path("notes.txt")
        try Data().write(to: URL(fileURLWithPath: file))
        XCTAssertNil(FolderDrag.url(for: file))
    }

    func testAFolderThatCannotBeReadStillDrags() throws {
        let closed = path("api")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: closed)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: closed) }
        XCTAssertNil(try? FileManager.default.contentsOfDirectory(atPath: closed), "readable anyway, so this checks nothing")
        XCTAssertNotNil(FolderDrag.url(for: closed))
    }

    // MARK: In the menu

    private struct Menu {
        let model: AppModel
        let screen: PanelScreen
        let window: OffScreenWindow

        @MainActor var highlight: MenuHighlight { screen.highlight }
    }

    private func repo(_ name: String, worktrees: [Worktree] = []) -> RepoLive {
        RepoLive(name: name, path: path(name), branch: "fix/rate-limits", defaultBranch: "main", worktrees: worktrees)
    }

    private func show(_ model: AppModel, offMain: [RepoLive], stashes: [RepoSyncStash] = [], plan: BackToMainPlan? = nil) {
        model.showPreviewActions(live: offMain, repoCount: 9, lastSync: nil, stashes: stashes, restoreModes: [:], worktrees: [], plan: plan, result: nil)
    }

    private func makeMenu(limit: CGFloat? = nil, _ fill: (AppModel) -> Void) -> Menu {
        let model = AppModel(mode: .preview)
        fill(model)
        // This Mac's own pointer may move while the tests run.
        let screen = PanelScreen(highlight: MenuHighlight(pointer: { .zero }))
        screen.heightLimit = limit
        let menu = Menu(model: model, screen: screen, window: OffScreenWindow(content: MenuHost(rootView: AnyView(MenuPanelHost(screen: screen, model: model)))))
        settle(menu)
        return menu
    }

    // Heights arrive as preferences, which take a few turns of the run loop.
    private func settle(_ menu: Menu) {
        for _ in 0..<3 {
            menu.window.contentView.map { menu.window.setContentSize($0.fittingSize) }
            menu.window.contentView?.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        }
    }

    private func views<Found: NSView>(_ type: Found.Type, in view: NSView?) -> [Found] {
        guard let view else { return [] }
        return (view as? Found).map { [$0] } ?? view.subviews.flatMap { views(type, in: $0) }
    }

    // The menu's rows that drag, with their session starts recorded instead of run.
    private func sources(in menu: Menu) -> [FolderDragSource.Source] {
        let found = views(FolderDragSource.Source.self, in: menu.window.contentView)
        for source in found { source.start = { [weak self] item, event, _ in self?.started.append(Started(item: item, event: event)) } }
        return found
    }

    private func source(_ name: String, in menu: Menu) throws -> FolderDragSource.Source {
        try XCTUnwrap(sources(in: menu).first { $0.path == path(name) })
    }

    private func drag(from start: NSPoint, by distances: [CGFloat], in menu: Menu) throws {
        let target = try XCTUnwrap(menu.window.target(at: start))
        func at(_ distance: CGFloat) -> NSPoint { NSPoint(x: start.x + distance, y: start.y) }
        target.mouseDown(with: try XCTUnwrap(menu.window.mouse(.leftMouseDown, at: start)))
        for distance in distances { target.mouseDragged(with: try XCTUnwrap(menu.window.mouse(.leftMouseDragged, at: at(distance)))) }
        target.mouseUp(with: try XCTUnwrap(menu.window.mouse(.leftMouseUp, at: at(distances.last ?? 0))))
    }

    private func hover(_ part: CGFloat, of name: String, in menu: Menu) throws {
        menu.window.hover(at: point(part, across: try source(name, in: menu)))
        settle(menu)
    }

    // Parts of a row, as how far across it they are.
    private let nameStart: CGFloat = 0.04
    private let emptyPart: CGFloat = 0.5
    private let buttonPart: CGFloat = 0.95

    private func point(_ fraction: CGFloat, across view: NSView) -> NSPoint {
        view.convert(NSPoint(x: view.bounds.width * fraction, y: view.bounds.midY), to: nil)
    }

    func testPressingARowAndMovingDragsItsFolderFromItsNameOrItsEmptyPart() throws {
        let menu = makeMenu { show($0, offMain: [repo("api"), repo("web-app")]) }
        for row in ["api", "web-app"] {
            // Pointing at a row lights it, and the light is drawn over part of what's behind it.
            XCTAssertTrue(menu.highlight.press(.down, on: menu.model))
            settle(menu)
            for name in ["api", "web-app"] {
                for part in [nameStart, emptyPart] {
                    started = []
                    try drag(from: point(part, across: try source(name, in: menu)), by: [FolderDrag.threshold], in: menu)
                    XCTAssertEqual(started.map(\.folder), [path(name)], "\(name) at \(part) with \(row) lit")
                }
            }
        }
    }

    func testASmallSlipOfThePointerIsNotADrag() throws {
        let menu = makeMenu { show($0, offMain: [repo("api")]) }
        let start = point(emptyPart, across: try source("api", in: menu))
        try drag(from: start, by: [FolderDrag.threshold - 1], in: menu)
        XCTAssertEqual(started.count, 0)

        // One press starts one drag, however far it goes on.
        try drag(from: start, by: [FolderDrag.threshold - 1, FolderDrag.threshold, 40, 80], in: menu)
        XCTAssertEqual(started.count, 1)
        XCTAssertEqual(started.first?.event.locationInWindow, start)
    }

    func testAFolderDeletedSinceTheMenuShowedItDoesNotDrag() throws {
        let menu = makeMenu { show($0, offMain: [repo("api")]) }
        let start = point(emptyPart, across: try source("api", in: menu))
        try FileManager.default.removeItem(atPath: path("api"))
        try drag(from: start, by: [40], in: menu)
        XCTAssertEqual(started.count, 0)
    }

    func testOnlyRepoRowsDrag() throws {
        let menu = makeMenu { model in
            model.showPreviewOrganizations(
                RepoSources(orgs: [OrgFolder(owner: "acme-web", folderPath: root.path, enabled: true)], other: nil),
                memberships: nil, problems: [:], repoCount: 3
            )
            model.showPreviewStatuses([
                RepoStatus(name: "core-api", path: path("core-api"), outcome: .failed(reason: OrgAccess.refusedReason)),
                RepoStatus(name: "web-app", path: path("web-app"), outcome: .skipped(reason: "Uncommitted changes on main", behind: 1))
            ], pendingDeletionPaths: [path("docs-site")], repos: [
                RepoRef(name: "core-api", url: URL(fileURLWithPath: path("core-api")), owner: "acme-web", folder: root.path),
                RepoRef(name: "web-app", url: URL(fileURLWithPath: path("web-app")), owner: "jdoe", folder: root.path)
            ])
            let stash = RepoSyncStash(repoName: "web-app", repoPath: path("web-app"), hash: "a1", base: "0a1", branch: "fix/rate-limits", created: Date(), files: [])
            show(model, offMain: [repo("api", worktrees: [Worktree(path: path("api-limits"), branch: "feature/login-form", head: "4e1a9c2")])], stashes: [stash])
        }
        let lists = menu.model.menuLists
        XCTAssertTrue(lists.failed.contains { if case .org = $0 { return true } else { return false } }, "no organization row, so this checks less")
        XCTAssertEqual(sources(in: menu).map(\.path), [path("web-app"), path("api")])
    }

    // SwiftUI runs no button off screen, so this shows its clicks still go to SwiftUI and not to the drag.
    func testARowsTextButtonStillGetsItsClicks() throws {
        let item = BackToMainItem(name: "api", path: path("api"), branch: "fix/rate-limits", defaultBranch: "main", status: .ready)
        let menu = makeMenu { show($0, offMain: [repo("api")], plan: BackToMainPlan(ready: [item], needsChoice: [], blocked: [])) }
        // The button shows while the row is lit.
        XCTAssertTrue(menu.highlight.press(.down, on: menu.model))
        settle(menu)

        let source = try source("api", in: menu)
        XCTAssertTrue(menu.window.target(at: point(emptyPart, across: source)) === source)
        let button = point(buttonPart, across: source)
        XCTAssertFalse(try XCTUnwrap(menu.window.target(at: button)) === source)
        try drag(from: button, by: [40], in: menu)
        XCTAssertEqual(started.count, 0)
    }

    func testABlockedReposReasonDragsTheRowAndKeepsItsTooltip() throws {
        let reason = "Merging"
        let item = BackToMainItem(name: "api", path: path("api"), branch: "fix/rate-limits", defaultBranch: "main", status: .blocked(reason: reason))
        let menu = makeMenu { show($0, offMain: [repo("api")], plan: BackToMainPlan(ready: [], needsChoice: [], blocked: [item])) }
        XCTAssertTrue(menu.highlight.press(.down, on: menu.model))
        settle(menu)

        let text = try XCTUnwrap(sources(in: menu).first { $0.toolTip == reason })
        let middle = point(emptyPart, across: text)
        XCTAssertTrue(menu.window.target(at: middle) === text)
        try drag(from: middle, by: [40], in: menu)
        XCTAssertEqual(started.map(\.folder), [path("api")])
    }

    func testARowsMenuStillOpensOnARightClickOrAControlClick() throws {
        let menu = makeMenu { show($0, offMain: [repo("api")]) }
        let host = try XCTUnwrap(menu.window.contentView as? MenuHost)
        let middle = point(emptyPart, across: try source("api", in: menu))
        let target = try XCTUnwrap(menu.window.target(at: middle))
        target.rightMouseDown(with: try XCTUnwrap(menu.window.mouse(.rightMouseDown, at: middle)))
        XCTAssertEqual(host.titles.first, SingleSyncCopy.title)

        host.titles = []
        target.mouseDown(with: try XCTUnwrap(menu.window.mouse(.leftMouseDown, at: middle, modifiers: .control)))
        XCTAssertEqual(host.titles.first, SingleSyncCopy.title)
    }

    func testTheListStillScrollsUnderThePointer() throws {
        try XCTSkipIf(CGDisplayIsAsleep(CGMainDisplayID()) != 0, "The display is asleep, and AppKit only scrolls while the screen refreshes")
        let menu = makeMenu(limit: 300) { show($0, offMain: (1...12).map { repo("service-\($0)") }) }
        menu.highlight.expand(.offMain)
        settle(menu)
        let scroll = try XCTUnwrap(views(NSScrollView.self, in: menu.window.contentView).first)
        XCTAssertEqual(scroll.documentVisibleRect.minY, 0)
        let wheel = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -40, wheel2: 0, wheel3: 0))
        try XCTUnwrap(sources(in: menu).first).scrollWheel(with: try XCTUnwrap(NSEvent(cgEvent: wheel)))
        settle(menu)
        XCTAssertGreaterThan(scroll.documentVisibleRect.minY, 0)
    }

    // MARK: During and after a drag

    func testHoldingAModifierKeyNeverChangesWhatIsOffered() throws {
        let menu = makeMenu { show($0, offMain: [repo("api")]) }
        let source = try source("api", in: menu)
        XCTAssertTrue(source.ignoreModifierKeys(for: Self.session))
        XCTAssertEqual(source.draggingSession(Self.session, sourceOperationMaskFor: .outsideApplication), .copy)
        XCTAssertEqual(source.draggingSession(Self.session, sourceOperationMaskFor: .withinApplication), [])
    }

    func testARowThatLeavesTheMenuMidDragStillAnswersForIt() throws {
        // The pools let go of the row as a running app would, so only the drag can still be holding it.
        let menu = autoreleasepool { makeMenu { show($0, offMain: [repo("api")]) } }
        weak var dragged: FolderDragSource.Source?
        try autoreleasepool {
            let source = try self.source("api", in: menu)
            dragged = source
            try drag(from: point(emptyPart, across: source), by: [40], in: menu)
        }
        XCTAssertEqual(started.count, 1)

        autoreleasepool {
            show(menu.model, offMain: [])
            settle(menu)
            XCTAssertEqual(sources(in: menu).count, 0)
        }
        let source = try XCTUnwrap(dragged)
        XCTAssertNil(source.window)
        XCTAssertEqual(source.draggingSession(Self.session, sourceOperationMaskFor: .outsideApplication), .copy)
    }

    private func makeHoverMenu() -> Menu {
        makeMenu { model in
            model.showPreviewStatuses(["api", "web-app"].map {
                RepoStatus(name: $0, path: path($0), outcome: .skipped(reason: "Uncommitted changes on main", behind: 1))
            })
            show(model, offMain: [])
        }
    }

    // A row's buttons are there to take a click only while it's lit.
    private func lit(in menu: Menu) -> [String] {
        sources(in: menu).filter { menu.window.target(at: point(buttonPart, across: $0)) !== $0 }.map { URL(fileURLWithPath: $0.path).lastPathComponent }
    }

    func testARowEnteredWithoutLeavingTheLastOneIsTheOnlyOneLit() throws {
        let menu = makeHoverMenu()
        XCTAssertEqual(lit(in: menu), [])
        try hover(emptyPart, of: "api", in: menu)
        XCTAssertEqual(lit(in: menu), ["api"])
        for part in [nameStart, emptyPart] {
            try hover(part, of: "web-app", in: menu)
            XCTAssertEqual(lit(in: menu), ["web-app"])
        }

        menu.window.leave(from: point(emptyPart, across: try source("web-app", in: menu)))
        settle(menu)
        XCTAssertEqual(lit(in: menu), [])
    }

    func testARowPointedAtWhenTheMenuClosesIsDarkAtTheNextOpening() throws {
        let menu = makeHoverMenu()
        try hover(emptyPart, of: "api", in: menu)
        XCTAssertEqual(lit(in: menu), ["api"])

        menu.screen.closings += 1
        settle(menu)
        XCTAssertEqual(lit(in: menu), [])
        try hover(nameStart, of: "api", in: menu)
        XCTAssertEqual(lit(in: menu), ["api"])
    }

    // The keys keep a hover off, so a row they were on that's gone would keep it off for good.
    func testHoverWorksAgainOnceTheHighlightedRowIsGone() throws {
        let menu = makeHoverMenu()
        let statuses = menu.model.statuses
        XCTAssertTrue(menu.highlight.press(.down, on: menu.model))
        settle(menu)
        try hover(emptyPart, of: "web-app", in: menu)
        XCTAssertEqual(lit(in: menu), ["api"])

        menu.model.showPreviewStatuses(statuses.filter { $0.name == "web-app" })
        settle(menu)
        XCTAssertEqual(lit(in: menu), ["web-app"])
    }

    // The pointer is often over another app when a drag ends, and the row it left isn't told.
    func testARowGoesDarkWhenItsDragEndsAndTheNextOnePointedAtLights() throws {
        for next in ["api", "web-app"] {
            let menu = makeHoverMenu()
            let source = try source("api", in: menu)
            try hover(emptyPart, of: "api", in: menu)
            try drag(from: point(emptyPart, across: source), by: [40], in: menu)
            settle(menu)
            XCTAssertEqual(lit(in: menu), ["api"])

            source.draggingSession(Self.session, endedAt: .zero, operation: .copy)
            settle(menu)
            XCTAssertEqual(lit(in: menu), [])
            for part in [nameStart, emptyPart] {
                try hover(part, of: next, in: menu)
                XCTAssertEqual(lit(in: menu), [next])
            }
        }
    }
}
