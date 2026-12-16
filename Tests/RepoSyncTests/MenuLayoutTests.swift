import SwiftUI
import XCTest
@testable import RepoSync

final class MenuLayoutTests: XCTestCase {
    // What needs the person comes first; what's parked comes after.
    func testProblemsComeBeforeWhatIsParked() {
        XCTAssertEqual(MenuSection.order, [.failed, .notPulled, .deleted, .offMain, .stashed])
    }

    // The room runs from the bottom of the menu bar button to the bottom of the usable screen, so a hidden menu bar or a Dock don't count.
    func testThePanelFitsBetweenTheButtonAndTheBottomOfTheScreen() {
        XCTAssertEqual(PanelHeight.limit(buttonBottom: 875, screenBottom: 70), 875 - 70 - PanelHeight.screenMargin)
    }

    // Stashed and Off main show five rows, then a link; problems are never capped.
    func testParkedSectionsShowFiveRowsThenALink() {
        XCTAssertEqual(SectionCap.shown(count: 3, expanded: false), 3)
        XCTAssertEqual(SectionCap.shown(count: 5, expanded: false), 5)
        XCTAssertEqual(SectionCap.shown(count: 12, expanded: false), 5)
        XCTAssertEqual(SectionCap.shown(count: 12, expanded: true), 12)
        XCTAssertNil(SectionCap.showAll(count: 5, expanded: false))
        XCTAssertEqual(SectionCap.showAll(count: 12, expanded: false), "Show all 12")
        XCTAssertNil(SectionCap.showAll(count: 12, expanded: true))
        XCTAssertEqual(SectionCap.capped, [.stashed, .offMain])
    }

    // With every box showing on a short screen, the panel still fits, so Settings and Quit stay on screen.
    @MainActor
    func testTheFooterStaysOnAShortScreenWithEveryBannerShowing() {
        let model = AppModel(mode: .preview)
        Headless.showEveryBanner(model)
        let limit = Headless.shortScreenLimit
        XCTAssertNotNil(model.accessGuidance)
        XCTAssertEqual(model.menuNoticeItems.count, 3)
        XCTAssertNotNil(AccessGuidance.goneNotice(model.goneOrganizations))
        XCTAssertTrue(model.showsCloneHoldNote)
        XCTAssertNotNil(model.actionResult)

        let unlimited = panelHeight(model, limit: nil)
        let limited = panelHeight(model, limit: limit)

        XCTAssertGreaterThan(unlimited, limit, "the boxes alone should be taller than the screen allows, or this checks nothing")
        XCTAssertLessThanOrEqual(limited, limit + 1)
    }

    // Copy diagnostics is in this menu too, and its line is the only sign that it worked.
    @MainActor
    func testTheFinishSetupMenuShowsAResultAndStillFits() throws {
        let model = AppModel(mode: .preview)
        func height(_ view: some View) -> CGFloat {
            NSHostingView(rootView: view.environmentObject(model).frame(width: Metric.menuWidth)).fittingSize.height
        }
        let quiet = height(FinishSetupPane())

        model.showResult(Diagnostics.copied, failed: false)
        let line = height(ResultLine())
        XCTAssertGreaterThan(line, Metric.row)
        XCTAssertEqual(height(FinishSetupPane()), quiet + line, accuracy: 1)

        // The tallest it gets, with an update waiting too.
        let release = Release(tag: "v9.9.9", htmlURL: try XCTUnwrap(URL(string: "https://example.com/acme-web")), zipAssetID: nil)
        model.showPreviewUpdate(AppModel.AvailableUpdate(version: try XCTUnwrap(Version("9.9.9")), release: release), failed: false)
        XCTAssertGreaterThan(height(FinishSetupPane()), quiet + line)
        XCTAssertLessThan(height(FinishSetupPane()), Headless.shortScreenLimit)
    }

    @MainActor
    private func panelHeight(_ model: AppModel, limit: CGFloat?) -> CGFloat {
        let host = NSHostingView(rootView: MenuPanel().environmentObject(model).environment(\.panelHeightLimit, limit))
        host.frame = NSRect(origin: .zero, size: host.fittingSize)
        // Header and footer heights arrive as preferences, which take a turn of the run loop to resize the lists.
        for _ in 0..<3 {
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
            host.frame = NSRect(origin: .zero, size: host.fittingSize)
        }
        return host.fittingSize.height
    }

    func testTheListsGetWhatTheHeaderAndFooterLeave() {
        XCTAssertNil(PanelHeight.listCap(limit: nil, fixed: 300))
        XCTAssertEqual(PanelHeight.listCap(limit: 835, fixed: 300), 535)
        XCTAssertEqual(PanelHeight.listCap(limit: 400, fixed: 380), PanelHeight.minimumList)
    }

    // Hover shows these as icons; the same actions are in the row's right-click menu and VoiceOver's actions.
    func testRowsOfferTheirHoverActionsByName() {
        func item(_ status: BackToMainStatus) -> BackToMainItem {
            BackToMainItem(name: "api", path: "/Users/jdoe/Code/api", branch: "feature/login", defaultBranch: "main", status: status)
        }
        XCTAssertEqual(MenuRowAction.notPulled.map(\.title), ["Sync this repo", "Open in Terminal", "Show in Finder"])
        XCTAssertEqual(MenuRowAction.offMain(item(.ready)).map(\.title), ["Sync this repo", "Back to main", "Open in Terminal", "Show in Finder"])
        XCTAssertEqual(
            MenuRowAction.offMain(item(.needsChoice(files: []))).map(\.title), ["Sync this repo", "Back to main", "Open in Terminal", "Show in Finder"]
        )
        XCTAssertEqual(MenuRowAction.offMain(item(.blocked(reason: "Merging"))).map(\.title), ["Sync this repo", "Open in Terminal", "Show in Finder"])
        XCTAssertEqual(MenuRowAction.offMain(nil).map(\.title), ["Sync this repo", "Open in Terminal", "Show in Finder"])
        XCTAssertEqual(MenuRowAction.offMain(nil, isExcluded: true).map(\.title), ["Open in Terminal", "Show in Finder"])
        XCTAssertEqual(MenuRowAction.worktree(repoPath: "/code/acme-api").map(\.title), ["Open in Terminal", "Show in Finder", "Remove worktree…"])
    }
}

// The status line shares its row with the Sync button, and the sidebar is narrow, so a hold line must fit the space left at normal text size.
@MainActor
final class StatusLineFitTests: XCTestCase {
    private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

    private var available: CGFloat {
        let sync = NSHostingView(rootView: SyncButton().environmentObject(AppModel(mode: .preview))).fittingSize.width
        return Metric.menuWidth - 2 * Metric.menuInset - Metric.statusSpacing - sync
    }

    private func width(_ text: String, _ size: TextSize = .small) -> CGFloat {
        let font = NSFont.monospacedDigitSystemFont(ofSize: size.rawValue, weight: .regular)
        return ceil((text as NSString).size(withAttributes: [.font: font]).width)
    }

    private func state(_ hold: SyncHold, ago: TimeInterval) -> StatusLine.State {
        StatusLine.State(tally: RepoTally(current: 86), lastSync: now.addingTimeInterval(-ago), hold: hold)
    }

    func testEveryHoldLineFitsBesideTheSyncButtonAtItsLongest() {
        let ages: [TimeInterval] = [59 * 60, 23 * 3600, 10 * 86_400]
        for hold in [SyncHold.hotspot, .lowData, .lowPower] {
            for age in ages {
                let text = StatusLine.detail(state(hold, ago: age), now: now)
                XCTAssertLessThanOrEqual(width(text), available, "\(text): \(width(text)) of \(available)")
            }
        }
    }

    func testEveryHoldLineFitsInTheSidebar() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let noon = Date(timeIntervalSince1970: 1_699_963_200)
        let pauses = [SyncPause.untilResumed, .oneHour(from: noon), .until(noon.addingTimeInterval(12.5 * 3600)), .tomorrowMorning(from: noon, calendar: calendar)]
        for hold in pauses.map(SyncHold.paused) + [.hotspot, .lowData, .lowPower] {
            for lastSync in [nil, noon.addingTimeInterval(-59 * 60), noon.addingTimeInterval(-23 * 3600), noon.addingTimeInterval(-10 * 86_400)] {
                for clock in ["en_US", "en_GB"] {
                    let state = StatusLine.State(lastSync: lastSync, hold: hold)
                    let text = StatusLine.shortDetail(state, now: noon, calendar: calendar, locale: Locale(identifier: clock))
                    XCTAssertLessThanOrEqual(width(text, .tiny), Sidebar.statusWidth, text)
                }
            }
        }
    }

    func testThePauseLineFitsBesideResumeAndSyncAtItsLongest() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let noon = Date(timeIntervalSince1970: 1_699_963_200)
        let end = noon.addingTimeInterval(12.5 * 3600)
        let text = SyncHoldCopy.paused(.until(end), now: noon, calendar: calendar, locale: Locale(identifier: "en_US"))
        XCTAssertEqual(text, "Paused until 12:30 AM tomorrow")
        let resume = width(SyncHoldCopy.resume)
        XCTAssertLessThanOrEqual(width(text) + Metric.resumeSpacing + resume, available, "\(width(text) + Metric.resumeSpacing + resume) of \(available)")
    }
}
