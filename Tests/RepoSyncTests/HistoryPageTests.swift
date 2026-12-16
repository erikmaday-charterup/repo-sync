import SwiftUI
import XCTest
@testable import RepoSync

// The real page's right-click menu, in a window that's never shown.
@MainActor
final class HistoryPageTests: XCTestCase {
    private final class MenuReader: NSHostingView<AnyView> {
        var items: [(title: String, isEnabled: Bool)] = []

        override func menu(for event: NSEvent) -> NSMenu? {
            let menu = super.menu(for: event)
            menu?.update()
            items = menu?.items.map { ($0.title, $0.isEnabled) } ?? []
            return nil
        }
    }

    private let model = AppModel(mode: .preview)

    private func menu(repos: [String], scanned: [String] = ["/code"], daysAgo: Double = 1) throws -> [(title: String, isEnabled: Bool)] {
        let deleted = Date().addingTimeInterval(-daysAgo * 86_400)
        let branch = DeletedBranch(
            repoPath: "/code/api", repoName: "api", branch: "fix/rate-limits", tip: String(repeating: "a", count: 40),
            ref: "refs/repo-sync/deleted/1797000000-abcd1234/fix/rate-limits", remote: nil, merge: nil, deleted: deleted
        )
        model.loadPreviewHistory([], actions: [ActionRun(started: deleted, summary: "Deleted fix/rate-limits in api (was aaaaaaa)", deleted: branch)])
        model.showPreviewStatuses(repos.map { RepoStatus(name: $0, path: "/code/\($0)", outcome: .current) })
        model.showPreviewScan(scanned)
        let host = MenuReader(rootView: AnyView(HistoryPage().environmentObject(model)))
        host.frame = NSRect(x: 0, y: 0, width: 620, height: 300)
        let window = OffScreenWindow(content: host)
        for _ in 0..<3 {
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        // Down the page until the click lands on the line.
        for y in stride(from: 290, through: 100, by: -10) {
            host.rightMouseDown(with: try XCTUnwrap(window.mouse(.rightMouseDown, at: NSPoint(x: 200, y: y))))
            if !host.items.isEmpty { break }
        }
        window.close()
        return host.items
    }

    func testABranchWhoseRepoIsHereCanBePutBack() throws {
        let items = try menu(repos: ["api", "web-app"])
        XCTAssertEqual(items.map(\.title), ["Put branch back"])
        XCTAssertEqual(items.map(\.isEnabled), [true])
    }

    func testABranchWhoseRepoIsGoneShowsTheItemDimmedWithWhy() throws {
        let items = try menu(repos: ["web-app"])
        XCTAssertEqual(items.map(\.title), ["Put branch back", "Its repo isn't at this path any more"])
        XCTAssertEqual(items.map(\.isEnabled), [false, false])
    }

    func testBeforeTheFoldersHaveBeenScannedNothingIsSaidAboutTheRepo() throws {
        let items = try menu(repos: [], scanned: [])
        XCTAssertEqual(items.map(\.title), ["Put branch back"])
        XCTAssertEqual(items.map(\.isEnabled), [false])
    }

    func testOnceTheSavedCommitIsDueToGoThereIsNoMenu() throws {
        XCTAssertEqual(try menu(repos: ["api"], daysAgo: 31).map(\.title), [])
        XCTAssertEqual(try menu(repos: [], daysAgo: 31).map(\.title), [])
    }
}
