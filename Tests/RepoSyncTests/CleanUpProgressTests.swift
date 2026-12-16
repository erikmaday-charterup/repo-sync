import SwiftUI
import XCTest
@testable import RepoSync

// The window's Clean up page while a delete runs, in a window that's never shown, with no git behind it.
@MainActor
final class CleanUpProgressTests: XCTestCase {
    private let model = AppModel(mode: .preview)
    private var window: OffScreenWindow!
    private let items = (1...6).map { CleanUpItem.sample("fix/cache-\($0)", startsTicked: true) }

    override func tearDown() async throws {
        window?.close()
        window = nil
        try await super.tearDown()
    }

    private func show(_ items: [CleanUpItem], width: CGFloat, cleanUp: CleanUpSession = CleanUpSession()) {
        model.showPreviewOrganizations(
            RepoSources(orgs: [], other: OtherRepos(enabled: true, folderPath: "/code")), memberships: nil, problems: [:], repoCount: 4
        )
        model.showPreviewCleanUp(items)
        OffScreenWindow.startAccessibility()
        let host = NSHostingView(rootView: ReposView(scope: .cleanUp, cleanUp: cleanUp).environmentObject(model))
        host.frame = NSRect(x: 0, y: 0, width: width, height: 460)
        window = OffScreenWindow(content: host)
        settle()
    }

    private func settle(for seconds: TimeInterval = 0.2) {
        window.contentView?.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
        window.contentView?.layoutSubtreeIfNeeded()
    }

    private var said: [String] { window.elements.compactMap { $0.value ?? $0.label } }

    private var listHeight: CGFloat? {
        func list(in view: NSView?) -> NSTableView? { view as? NSTableView ?? view?.subviews.lazy.compactMap { list(in: $0) }.first }
        return list(in: window.contentView)?.enclosingScrollView?.frame.height
    }

    func testARunThatIsOverInAMomentShowsNoCount() {
        show(items, width: 820)
        model.showPreviewActing(done: 0, total: 1, counting: CountedRun(kind: .deleting, started: Date().addingTimeInterval(3_600)))
        settle(for: 0.7)
        XCTAssertFalse(said.contains { $0.hasPrefix("Deleting") }, "\(said)")
        XCTAssertFalse(said.contains { $0.hasPrefix("Delete ") }, "nor the button it came from")
    }

    func testALongerRunShowsItsCountAndOneAlreadyUnderWayShowsItAtOnce() {
        show(items, width: 820)
        model.showPreviewActing(done: 3, total: 40, counting: CountedRun(kind: .deleting, started: Date()))
        settle(for: 1)
        XCTAssertTrue(said.contains("Deleting 3 of 40"), "\(said)")
        model.showPreviewActing(done: 4, total: 40, counting: CountedRun(kind: .puttingBack, started: .distantPast))
        settle()
        XCTAssertTrue(said.contains("Putting back 4 of 40"), "\(said)")
    }

    func testTheListKeepsItsPlaceFromTheButtonToTheCountToTheResult() throws {
        for width in [820, Metric.narrowWindow.width] {
            show(items, width: width)
            let before = try XCTUnwrap(listHeight)
            XCTAssertTrue(said.contains("Delete 6 branches"))
            model.showPreviewActing(done: 3, total: 6, counting: CountedRun(kind: .deleting, started: .distantPast))
            model.showPreviewCleanUp(Array(items.dropFirst(3)))
            settle()
            XCTAssertTrue(said.contains("Deleting 3 of 6"))
            XCTAssertEqual(listHeight, before)
            model.showPreviewIdle()
            model.showPreviewCleanUp([.sample("staging")])
            for deleted in [[], [DeletedBranch(repoPath: "/code/api", repoName: "api", branch: "fix/a", tip: "abc", ref: "r", remote: nil, merge: nil, deleted: Date())]] {
                model.showPreviewResult("Deleted 6 branches.", offering: deleted)
                settle()
                XCTAssertEqual(listHeight, before, "\(width) wide, with \(deleted.count) to put back")
            }
            model.showPreviewResult(nil)
            window.close()
        }
    }

    func testAnOpenQuestionClosesWhenSomethingElseStartsARun() {
        let asked = CleanUpItem.sample("fix/login-form", folder: .sample(branch: "fix/login-form"))
        let session = CleanUpSession().asking(about: CleanUpQuestion(items: [asked], isAboutOneRow: true), by: .key, isBusy: false, now: .distantPast).session
        show([asked], width: 820, cleanUp: session)
        XCTAssertTrue(said.contains(CleanUpCopy.cancel))
        model.showPreviewActing(done: 1, total: 4, counting: CountedRun(kind: .puttingBack, started: .distantPast))
        settle()
        model.showPreviewIdle()
        settle()
        XCTAssertFalse(said.contains(CleanUpCopy.cancel), "\(said)")
    }
}
