import AppKit
import SwiftUI
import XCTest
@testable import RepoSync

// The rules, then the tab against a real model and a panel that never comes on screen.
@MainActor
final class PullMenuTabTests: XCTestCase {
    private var opened: [URL] = []

    func testNoTabBarWhenWatchingIsOff() {
        XCTAssertFalse(PullMenuTab.showsTabs(watching: false))
        XCTAssertTrue(PullMenuTab.showsTabs(watching: true))
    }

    func testWithoutWatchingTheMenuShowsRepos() {
        XCTAssertEqual(PullMenuTab.shown(.pullRequests, watching: false), .repos)
        XCTAssertEqual(PullMenuTab.shown(.pullRequests, watching: true), .pullRequests)
        XCTAssertEqual(PullMenuTab.shown(.repos, watching: true), .repos)
    }

    func testOnlyNeedsYouRowsCanBeSetAside() {
        XCTAssertEqual(PullRowAction.actions(in: .needsYou), [.openOnGitHub, .setAside])
        XCTAssertEqual(PullRowAction.actions(in: .readyToMerge), [.openOnGitHub])
        XCTAssertEqual(PullRowAction.openOnGitHub.title, "Open on GitHub")
        XCTAssertEqual(PullRowAction.setAside.title, "Set aside")
    }

    private func makeModel() -> AppModel {
        let model = AppModel(mode: .preview, openURL: { [weak self] in self?.opened.append($0) })
        model.showPreviewActions(
            live: [RepoLive(name: "api", path: "/code/api", branch: "fix/rate-limits", defaultBranch: "main", worktrees: [])], repoCount: 4, lastSync: nil,
            stashes: [], restoreModes: [:], worktrees: [], plan: nil, result: nil
        )
        return model
    }

    func testTheSummaryNoticeShowsTheTabOnTheMainPane() {
        let model = makeModel()
        model.pane = .restore(hash: "abc")
        model.showPullRequestsFromSummary()
        XCTAssertEqual(model.pane, .main)
        XCTAssertEqual(model.menuTab, .pullRequests)
    }

    private let needsYou = [PullSamples.row(id: "PR_1", repo: "core-api", number: 68), PullSamples.row(id: "PR_2", repo: "api", number: 31, state: .checksFailed)]
    private let ready = [PullSamples.row(id: "PR_3", state: .readyToMerge)]

    private func press(_ keys: [MenuKey], _ highlight: MenuHighlight, _ model: AppModel) {
        for key in keys { XCTAssertTrue(highlight.press(key, on: model)) }
    }

    func testMenuOpensOnReposAfterClosing() {
        let model = makeModel()
        model.showPreviewPulls(PullSamples.board(needsYou: needsYou, readyToMerge: ready, moreOpen: 3), checked: Date())
        let screen = PanelScreen()
        let panel = makePanel(MenuPanelHost(screen: screen, model: model))
        model.showMenuTab(.pullRequests)
        settle(panel)
        XCTAssertEqual(model.menuTab, .pullRequests)

        screen.closings += 1
        settle(panel)
        XCTAssertEqual(model.menuTab, .repos)
    }

    func testMenuClosedGoesBackToRepos() {
        let model = makeModel()
        model.showMenuTab(.pullRequests)
        model.menuClosed()
        XCTAssertEqual(model.menuTab, .repos)
    }

    func testTheKeysWalkThePullRequestsAndReturnOpensOne() {
        let model = makeModel()
        model.showPreviewPulls(PullSamples.board(needsYou: needsYou, readyToMerge: ready, moreOpen: 3), checked: Date())
        let highlight = MenuHighlight()

        press([.down], highlight, model)
        XCTAssertEqual(highlight.row, .repo(.offMain, path: "/code/api"))

        model.showMenuTab(.pullRequests)
        highlight.keep(in: highlight.rows(on: model))
        XCTAssertNil(highlight.row)
        press([.down, .down, .down], highlight, model)
        XCTAssertEqual(highlight.row, .pull(id: "PR_3"))
        press([.down], highlight, model)
        XCTAssertEqual(highlight.row, .pullsShowAll)
        press([.up, .open], highlight, model)
        XCTAssertEqual(opened, [ready[0].url])
    }

    func testReturnOnASectionsShowAllRevealsTheRest() {
        let model = makeModel()
        let rows = (1...SectionCap.rows + 2).map { PullSamples.row(id: "PR_\($0)", number: $0) }
        model.showPreviewPulls(PullSamples.board(needsYou: rows), checked: nil)
        model.showMenuTab(.pullRequests)
        let highlight = MenuHighlight()

        press([.up], highlight, model)
        XCTAssertEqual(highlight.row, .pullGroupShowAll(.needsYou))
        press([.open], highlight, model)
        XCTAssertEqual(highlight.expandedPulls, [.needsYou])
        XCTAssertEqual(highlight.row, .pull(id: rows[SectionCap.rows].id))
        XCTAssertEqual(opened, [])
    }

    func testTurningWatchingOffShowsRepos() {
        let model = makeModel()
        model.showPreviewPulls(PullSamples.board(needsYou: needsYou), checked: nil)
        model.showMenuTab(.pullRequests)
        XCTAssertTrue(model.showsPullRequestsTab)
        model.setWatchesPullRequests(false)
        XCTAssertFalse(model.showsPullRequestsTab)
        model.showMenuTab(.pullRequests)
        XCTAssertEqual(model.menuTab, .repos)
        XCTAssertEqual(MenuHighlight().rows(on: model), [.repo(.offMain, path: "/code/api")])
    }

    func testThePullRequestsTabDrawsEmptyAndFull() {
        let model = makeModel()
        model.showMenuTab(.pullRequests)
        let panel = makePanel(MenuPanel().environmentObject(model))
        let empty = panel.contentView?.fittingSize.height ?? 0
        XCTAssertGreaterThan(empty, 0)

        model.showPreviewPulls(PullSamples.board(needsYou: needsYou, readyToMerge: ready, moreOpen: 3), checked: Date())
        settle(panel)
        XCTAssertGreaterThan(panel.contentView?.fittingSize.height ?? 0, empty)
    }

    func testCommandRSyncsWhileThePullRequestsTabIsUp() {
        var syncs = 0
        let panel = makePanel(SyncShortcut { syncs += 1 })
        let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: panel.windowNumber, context: nil,
            characters: "r", charactersIgnoringModifiers: "r", isARepeat: false, keyCode: 15
        )
        XCTAssertTrue(panel.performKeyEquivalent(with: event!))
        XCTAssertEqual(syncs, 1)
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

    private func settle(_ panel: NSPanel) {
        for _ in 0..<3 {
            panel.contentView.map { panel.setContentSize($0.fittingSize) }
            panel.contentView?.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        }
    }
}
