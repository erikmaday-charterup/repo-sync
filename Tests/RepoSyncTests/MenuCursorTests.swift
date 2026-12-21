import Carbon.HIToolbox
import SwiftUI
import XCTest
@testable import RepoSync

final class MenuCursorTests: XCTestCase {
    private let api = "/code/api"
    private let webApp = "/code/web-app"

    private func lists(
        failed: [String] = [], notPulled: [String] = [], offMain: [(path: String, worktrees: [String])] = [], stashes: [String] = []
    ) -> MenuCursor.Lists {
        MenuCursor.Lists(failed: failed, notPulled: notPulled, offMain: offMain, stashes: stashes)
    }

    func testTheRowsFollowTheMenuWithWorktreesUnderTheirRepo() {
        let lists = lists(
            failed: ["/code/docs-site"], notPulled: [webApp],
            offMain: [(path: api, worktrees: ["/code/api-limits", "/code/api-login"]), (path: webApp, worktrees: [])], stashes: ["a1"]
        )
        XCTAssertEqual(MenuCursor.rows(lists, expanded: []), [
            .repo(.failed, path: "/code/docs-site"), .repo(.notPulled, path: webApp),
            .repo(.offMain, path: api), .worktree(path: "/code/api-limits"), .worktree(path: "/code/api-login"), .repo(.offMain, path: webApp),
            .stash(hash: "a1")
        ])
    }

    func testLongSectionsStopAtTheCapUntilExpanded() {
        let names = (1...SectionCap.rows + 2).map { "service-\($0)" }
        let lists = lists(failed: names, offMain: names.map { (path: $0, worktrees: []) }, stashes: names)
        let failed = names.map { MenuRowID.repo(.failed, path: $0) }
        let offMain = names.map { MenuRowID.repo(.offMain, path: $0) }
        let stashes = names.map { MenuRowID.stash(hash: $0) }
        let cappedStashes = stashes.prefix(SectionCap.rows) + [.showAll(.stashed)]

        XCTAssertEqual(MenuCursor.rows(lists, expanded: []), failed + offMain.prefix(SectionCap.rows) + [.showAll(.offMain)] + cappedStashes)
        XCTAssertEqual(MenuCursor.rows(lists, expanded: [.offMain]), failed + offMain + cappedStashes)
        XCTAssertEqual(MenuCursor.rows(lists, expanded: [.offMain, .stashed]), failed + offMain + stashes)
    }

    func testTheCursorStartsAtEitherEndAndStopsThere() {
        let rows = ["a1", "a2", "a3"].map { MenuRowID.stash(hash: $0) }
        XCTAssertEqual(MenuCursor.moved(nil, .down, in: rows), rows[0])
        XCTAssertEqual(MenuCursor.moved(nil, .up, in: rows), rows[2])
        XCTAssertEqual(MenuCursor.moved(rows[0], .down, in: rows), rows[1])
        XCTAssertEqual(MenuCursor.moved(rows[1], .up, in: rows), rows[0])
        XCTAssertEqual(MenuCursor.moved(rows[0], .up, in: rows), rows[0])
        XCTAssertEqual(MenuCursor.moved(rows[2], .down, in: rows), rows[2])
        XCTAssertEqual(MenuCursor.moved(rows[1], .open, in: rows), rows[1])
    }

    func testARowNoLongerListedStartsOver() {
        let rows = ["a1", "a2"].map { MenuRowID.stash(hash: $0) }
        let gone = MenuRowID.stash(hash: "gone")
        XCTAssertEqual(MenuCursor.moved(gone, .down, in: rows), rows[0])
        XCTAssertEqual(MenuCursor.moved(gone, .up, in: rows), rows[1])
        XCTAssertNil(MenuCursor.moved(gone, .open, in: rows))
        for key in [MenuKey.up, .down, .open] {
            XCTAssertNil(MenuCursor.moved(nil, key, in: []))
            XCTAssertNil(MenuCursor.moved(gone, key, in: []))
        }
    }

    func testARepoInTwoSectionsIsReachedTwice() {
        let rows = MenuCursor.rows(lists(notPulled: [api], offMain: [(path: api, worktrees: []), (path: webApp, worktrees: [])]), expanded: [])
        var visited: [MenuRowID] = []
        var row = MenuCursor.moved(nil, .down, in: rows)
        while let current = row, visited.last != current, visited.count <= rows.count {
            visited.append(current)
            row = MenuCursor.moved(current, .down, in: rows)
        }
        XCTAssertEqual(visited, [.repo(.notPulled, path: api), .repo(.offMain, path: api), .repo(.offMain, path: webApp)])
    }

    func testOnlyPlainKeysMoveTheCursor() {
        let keys: [(code: UInt16, key: MenuKey)] = [(126, .up), (125, .down), (36, .open), (76, .open)]
        for (code, key) in keys {
            XCTAssertEqual(MenuKey(keyCode: code, modifiers: []), key)
            XCTAssertEqual(MenuKey(keyCode: code, modifiers: [.numericPad, .function]), key)
            XCTAssertEqual(MenuKey(keyCode: code, modifiers: .capsLock), key)
            for modifier in [NSEvent.ModifierFlags.command, .option, .control, .shift] {
                XCTAssertNil(MenuKey(keyCode: code, modifiers: [modifier, .numericPad, .function]))
            }
        }
        XCTAssertNil(MenuKey(keyCode: UInt16(kVK_Space), modifiers: []))
    }

    func testCursorRowsFollowTheMenuOrder() {
        let board = PullSamples.board(
            needsYou: [PullSamples.row(id: "PR_1"), PullSamples.row(id: "PR_2")], readyToMerge: [PullSamples.row(id: "PR_3", state: .readyToMerge)], moreOpen: 15
        )
        XCTAssertEqual(MenuCursor.pullRows(board, expanded: []), [.pull(id: "PR_1"), .pull(id: "PR_2"), .pull(id: "PR_3"), .pullsShowAll])

        let nothingElse = PullSamples.board(needsYou: [PullSamples.row(id: "PR_1")], readyToMerge: [PullSamples.row(id: "PR_3", state: .readyToMerge)])
        XCTAssertEqual(MenuCursor.pullRows(nothingElse, expanded: []), [.pull(id: "PR_1"), .pull(id: "PR_3")])
        XCTAssertEqual(MenuCursor.pullRows(PullSamples.board(moreOpen: 2), expanded: []), [.pullsShowAll])
        XCTAssertEqual(MenuCursor.pullRows(.empty, expanded: []), [])
    }

    func testCursorRowsRespectTheCap() {
        let ids = (1...SectionCap.rows + 2).map { "PR_\($0)" }
        let board = PullSamples.board(needsYou: ids.map { PullSamples.row(id: $0) }, readyToMerge: [PullSamples.row(id: "PR_R", state: .readyToMerge)])
        let needsYou = ids.map { MenuRowID.pull(id: $0) }

        XCTAssertEqual(MenuCursor.pullRows(board, expanded: []), needsYou.prefix(SectionCap.rows) + [.pullGroupShowAll(.needsYou), .pull(id: "PR_R")])
        XCTAssertEqual(MenuCursor.pullRows(board, expanded: [.needsYou]), needsYou + [.pull(id: "PR_R")])
    }
}

// The keys against a real model and a panel that never comes on screen.
@MainActor
final class MenuHighlightTests: XCTestCase {
    private struct Opened: Equatable {
        let folder: String
        let app: String
    }

    private final class Pointer {
        var location = CGPoint(x: 10, y: 10)
    }

    private let editor = Editor.known[0]
    private var opened: [Opened] = []

    private func makeModel(installs: [Editor] = []) -> AppModel {
        let model = AppModel(
            mode: .preview,
            openFolder: { [weak self] folder, app in self?.opened.append(Opened(folder: folder.path, app: app.lastPathComponent)) },
            locateApp: { identifier in
                installs.first { $0.bundleIdentifier == identifier }.map { URL(fileURLWithPath: "/Applications/\($0.name).app") }
            }
        )
        model.showPreviewAppSettings(editors: installs, updateCheck: nil)
        return model
    }

    private func repo(_ name: String, worktrees: [String] = []) -> RepoLive {
        RepoLive(
            name: name, path: "/code/\(name)", branch: "fix/rate-limits", defaultBranch: "main",
            worktrees: worktrees.map { Worktree(path: "/code/\($0)", branch: "feature/login-form", head: "4e1a9c2") }
        )
    }

    private func stash(_ hash: String) -> RepoSyncStash {
        RepoSyncStash(repoName: "web-app", repoPath: "/code/web-app", hash: hash, base: "0\(hash)", branch: "fix/rate-limits", created: Date(), files: [])
    }

    private func show(_ model: AppModel, offMain: [RepoLive] = [], stashes: [RepoSyncStash] = []) {
        model.showPreviewActions(live: offMain, repoCount: 9, lastSync: nil, stashes: stashes, restoreModes: [:], worktrees: [], plan: nil, result: nil)
    }

    private func press(_ keys: [MenuKey], _ highlight: MenuHighlight, _ model: AppModel) {
        for key in keys { XCTAssertTrue(highlight.press(key, on: model)) }
    }

    func testOrganizationAndDeletedRowsAreSkipped() {
        let model = makeModel()
        let refused = RepoStatus(name: "core-api", path: "/code/core-api", outcome: .failed(reason: OrgAccess.refusedReason))
        let failed = RepoStatus(name: "docs-site", path: "/code/docs-site", outcome: .failed(reason: "Couldn't read main"))
        let waiting = RepoStatus(name: "api", path: "/code/api", outcome: .skipped(reason: "Uncommitted changes on main", behind: 1))
        model.showPreviewOrganizations(
            RepoSources(orgs: [OrgFolder(owner: "acme-web", folderPath: "/code", enabled: true)], other: nil),
            memberships: nil, problems: [:], repoCount: 3
        )
        model.showPreviewStatuses([refused, failed, waiting], pendingDeletionPaths: ["/code/old-api"], repos: [
            RepoRef(name: "core-api", url: URL(fileURLWithPath: "/code/core-api"), owner: "acme-web", folder: "/code"),
            RepoRef(name: "docs-site", url: URL(fileURLWithPath: "/code/docs-site"), owner: "jdoe", folder: "/code"),
            RepoRef(name: "api", url: URL(fileURLWithPath: "/code/api"), owner: "jdoe", folder: "/code")
        ])
        show(model, offMain: [repo("api")])

        XCTAssertTrue(model.menuLists.failed.contains { if case .org = $0 { return true } else { return false } }, "no organization row, so this checks nothing")
        XCTAssertEqual(MenuCursor.rows(model.menuLists.cursor, expanded: []), [
            .repo(.failed, path: "/code/docs-site"), .repo(.notPulled, path: "/code/api"), .repo(.offMain, path: "/code/api")
        ])
    }

    func testReturnOpensARepoOrWorktreeInTheEditor() {
        let model = makeModel(installs: [editor])
        show(model, offMain: [repo("api", worktrees: ["api-limits"])])
        let highlight = MenuHighlight()

        press([.down, .open, .down, .open], highlight, model)
        XCTAssertEqual(opened, ["/code/api", "/code/api-limits"].map { Opened(folder: $0, app: "\(editor.name).app") })
        XCTAssertEqual(model.pane, .main)
    }

    func testReturnOpensTerminalWithoutAnEditor() {
        let model = makeModel()
        show(model, offMain: [repo("api")])
        press([.down, .open], MenuHighlight(), model)
        XCTAssertEqual(opened, [Opened(folder: "/code/api", app: "Terminal.app")])

        // Uninstalled since the menu last looked.
        model.showPreviewAppSettings(editors: [editor], updateCheck: nil)
        model.openPreferred("/code/api")
        XCTAssertEqual(opened.last?.app, "Terminal.app")
    }

    func testARepoBeingMovedStillOpens() {
        let model = makeModel()
        show(model, offMain: [repo("api")])
        model.showPreviewSingleSync("/code/api")
        press([.down, .open], MenuHighlight(), model)
        XCTAssertEqual(opened.map(\.folder), ["/code/api"])
    }

    func testReturnOnAStashOpensRestoreOnlyWhenItsButtonWould() {
        let model = makeModel()
        show(model, stashes: [stash("a1")])
        let highlight = MenuHighlight()
        press([.down], highlight, model)

        model.showPreviewProgress(done: 1, total: 2)
        press([.open], highlight, model)
        XCTAssertEqual(model.pane, .main)
        model.showPreviewIdle()
        model.showPreviewActing(done: 0, total: 1)
        press([.open], highlight, model)
        XCTAssertEqual(model.pane, .main)
        model.showPreviewIdle()
        model.showPreviewSettling(SettlingStash(stash: stash("a1"), index: 0))
        press([.open], highlight, model)
        XCTAssertEqual(model.pane, .main)

        model.showPreviewSettling(nil)
        press([.open], highlight, model)
        XCTAssertEqual(model.pane, .restore(hash: "a1"))
        XCTAssertEqual(opened, [])
    }

    func testReturnOnShowAllRevealsTheRestAndMovesToTheFirstOfThem() {
        let model = makeModel()
        let repos = (1...SectionCap.rows + 2).map { repo("service-\($0)") }
        show(model, offMain: repos)
        let highlight = MenuHighlight()

        press([.up], highlight, model)
        XCTAssertEqual(highlight.row, .showAll(.offMain))
        press([.open], highlight, model)
        XCTAssertEqual(highlight.expanded, [.offMain])
        XCTAssertEqual(highlight.row, .repo(.offMain, path: repos[SectionCap.rows].path))
    }

    func testOtherPanesKeepTheirKeys() {
        let model = makeModel()
        show(model, offMain: [repo("api")], stashes: [stash("a1")])
        let highlight = MenuHighlight()
        press([.down], highlight, model)
        model.pane = .restore(hash: "a1")
        for key in [MenuKey.up, .down, .open] { XCTAssertFalse(highlight.press(key, on: model)) }
        XCTAssertEqual(opened, [])
        XCTAssertEqual(highlight.row, .repo(.offMain, path: "/code/api"))
    }

    func testReturnWithNothingHighlightedIsLeftAlone() {
        let model = makeModel()
        show(model, offMain: [repo("api")], stashes: [stash("a1")])
        let highlight = MenuHighlight()
        XCTAssertFalse(highlight.press(.open, on: model))

        press([.down], highlight, model)
        show(model, stashes: [stash("a1")])
        XCTAssertFalse(highlight.press(.open, on: model))
        XCTAssertEqual(opened, [])
    }

    func testOnlyAMovingPointerTakesTheHighlightBack() {
        let model = makeModel()
        show(model, offMain: [repo("api"), repo("web-app")])
        let pointer = Pointer()
        let highlight = MenuHighlight(pointer: { pointer.location })
        press([.down], highlight, model)

        highlight.pointed()
        XCTAssertEqual(highlight.row, .repo(.offMain, path: "/code/api"))
        XCTAssertFalse(highlight.showsHover)

        pointer.location.y += 3
        highlight.pointed()
        XCTAssertNil(highlight.row)
        XCTAssertTrue(highlight.showsHover)
    }

    func testARowStillShownKeepsTheHighlightAndOneGoneLosesIt() {
        let model = makeModel()
        show(model, offMain: (1...SectionCap.rows + 1).map { repo("service-\($0)") }, stashes: [stash("a1")])
        let highlight = MenuHighlight()
        let panel = makePanel(MenuPanel(highlight: highlight).environmentObject(model))
        press([.up], highlight, model)
        highlight.expand(.offMain)
        XCTAssertEqual(highlight.row, .stash(hash: "a1"))
        settle(panel)
        XCTAssertEqual(highlight.row, .stash(hash: "a1"))

        // Another pane shows no rows, which says nothing about the one highlighted.
        model.pane = .restore(hash: "a1")
        settle(panel)
        XCTAssertEqual(highlight.row, .stash(hash: "a1"))

        show(model, offMain: [repo("api")], stashes: [stash("a2")])
        XCTAssertEqual(highlight.row, .stash(hash: "a1"))
        model.pane = .main
        settle(panel)
        XCTAssertNil(highlight.row)
        XCTAssertTrue(highlight.showsHover)
        XCTAssertEqual(highlight.expanded, [.offMain])
    }

    // MARK: In the panel

    private func makePanel(_ view: some View) -> KeyPanel {
        let panel = KeyPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: view)
        panel.contentView = host
        settle(panel)
        panel.makeFirstResponder(host)
        return panel
    }

    // Heights arrive as preferences, which take a few turns of the run loop.
    private func settle(_ panel: NSPanel) {
        for _ in 0..<3 {
            panel.contentView.map { panel.setContentSize($0.fittingSize) }
            panel.contentView?.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        }
    }

    private func send(_ code: Int, to panel: NSPanel, isRepeat: Bool = false) throws {
        panel.sendEvent(try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [.numericPad, .function], timestamp: 0, windowNumber: panel.windowNumber, context: nil,
            characters: " ", charactersIgnoringModifiers: " ", isARepeat: isRepeat, keyCode: UInt16(code)
        )))
    }

    private func scrollView(in view: NSView?) -> NSScrollView? {
        guard let view else { return nil }
        return view as? NSScrollView ?? view.subviews.lazy.compactMap { self.scrollView(in: $0) }.first
    }

    func testKeysReachThePanelPastSwiftUI() throws {
        let model = makeModel()
        show(model, offMain: [repo("api")])
        let panel = makePanel(MenuPanel().environmentObject(model))
        var keys: [MenuKey] = []
        panel.onKey = { keys.append($0); return true }

        try send(kVK_DownArrow, to: panel)
        try send(kVK_UpArrow, to: panel)
        try send(kVK_Return, to: panel)
        try send(kVK_Space, to: panel)
        XCTAssertEqual(keys, [.down, .up, .open])
        XCTAssertFalse(panel.isVisible)
    }

    // Held down, Return would open Restore and then press its Restore button.
    func testAHeldReturnCountsOnce() throws {
        let model = makeModel()
        show(model, stashes: [stash("a1")])
        let panel = makePanel(MenuPanel().environmentObject(model))
        var keys: [MenuKey] = []
        panel.onKey = { keys.append($0); return true }

        try send(kVK_Return, to: panel)
        try send(kVK_Return, to: panel, isRepeat: true)
        try send(kVK_DownArrow, to: panel, isRepeat: true)
        XCTAssertEqual(keys, [.open, .down])
    }

    func testTheListScrollsToTheHighlightedRow() throws {
        let model = makeModel()
        let count = 30
        show(model, offMain: (1...count).map { repo("service-\($0)") })
        let highlight = MenuHighlight()
        let panel = makePanel(MenuPanel(highlight: highlight).environmentObject(model).environment(\.panelHeightLimit, 300))
        let scroll = try XCTUnwrap(scrollView(in: panel.contentView))
        XCTAssertEqual(scroll.documentVisibleRect.minY, 0)

        press([.up, .open] + Array(repeating: .down, count: count), highlight, model)
        settle(panel)
        XCTAssertEqual(highlight.row, .repo(.offMain, path: "/code/service-\(count)"))
        let bottom = try XCTUnwrap(scroll.documentView).frame.height
        XCTAssertGreaterThan(bottom, scroll.documentVisibleRect.height * 2)
        XCTAssertEqual(scroll.documentVisibleRect.maxY, bottom, accuracy: Metric.row)

        press(Array(repeating: .up, count: count), highlight, model)
        settle(panel)
        XCTAssertEqual(highlight.row, .repo(.offMain, path: "/code/service-1"))
        XCTAssertLessThan(scroll.documentVisibleRect.minY, Metric.row * 2)
    }

    func testClosingTheMenuClearsTheHighlightOnAnyPane() {
        let model = makeModel()
        show(model, offMain: (1...SectionCap.rows + 1).map { repo("service-\($0)") }, stashes: [stash("a1")])
        let screen = PanelScreen()
        let panel = makePanel(MenuPanelHost(screen: screen, model: model))
        for pane in [Pane.main, .restore(hash: "a1")] {
            model.pane = .main
            press(Array(repeating: .down, count: SectionCap.rows + 1) + [.open], screen.highlight, model)
            XCTAssertEqual(screen.highlight.expanded, [.offMain])
            model.pane = pane
            settle(panel)
            XCTAssertNotNil(screen.highlight.row)

            screen.closings += 1
            settle(panel)
            XCTAssertNil(screen.highlight.row)
            XCTAssertEqual(screen.highlight.expanded, [])
        }
    }
}
