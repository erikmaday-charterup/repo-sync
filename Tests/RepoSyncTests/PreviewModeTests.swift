import XCTest
@testable import RepoSync

@MainActor
final class PreviewModeTests: XCTestCase {
    func testPreviewKeepsItsOwnSettingsAndStartsThemEmpty() throws {
        let previewSettings = try XCTUnwrap(UserDefaults(suiteName: RunMode.previewSettingsSuite))
        previewSettings.set(15, forKey: AppModel.Key.intervalMinutes)
        previewSettings.set(["/Users/someone/Code/docs"], forKey: AppModel.Key.pathExclusions)

        let model = AppModel(mode: .preview)

        XCTAssertFalse(model.defaults === UserDefaults.standard)
        XCTAssertEqual(model.intervalMinutes, 60)
        XCTAssertEqual(model.exclusions, [])
    }

    func testAnUpdateWaitingRanksBelowFailureAndAttention() {
        let model = AppModel(mode: .preview)
        let release = Release(tag: "v1.2.1", htmlURL: URL(string: "https://example.com/release")!, zipAssetID: 1)
        model.showPreviewUpdate(AppModel.AvailableUpdate(version: Version("1.2.1")!, release: release), failed: false)
        XCTAssertEqual(model.menuBadge, .update)
        model.showPreviewStatuses([RepoStatus(name: "api", path: "/code/api", outcome: .skipped(reason: "Uncommitted changes on main", behind: 1))])
        XCTAssertEqual(model.menuBadge, .attention)
        model.showPreviewStatuses([RepoStatus(name: "api", path: "/code/api", outcome: .failed(reason: "x"))])
        XCTAssertEqual(model.menuBadge, .failure)
        model.showPreviewStatuses([])
        model.showPreviewUpdate(nil, failed: false)
        XCTAssertNil(model.menuBadge)
    }

    func testPreviewOnlyLooksInsideItsOwnFolder() {
        let model = AppModel(mode: .preview)
        let previewFolder = RepoPaths.key(model.onboardingHome.path)

        XCTAssertFalse(model.sources.folders.isEmpty)
        XCTAssertTrue(model.sources.folders.allSatisfy { RepoPaths.key($0).hasPrefix(previewFolder) })
    }

    func testPreviewPullsFillTheBoardAndNeverCheckGitHub() async {
        let model = AppModel(mode: .preview)
        model.showPreviewSetup(SetupReport(gitVersion: "2.54", gitInstalled: true, ghInstalled: true, ghSignedIn: true), login: "you")
        let board = PullSamples.board(needsYou: [PullSamples.row(id: "PR_1")], readyToMerge: [PullSamples.row(id: "PR_2", state: .readyToMerge)], moreOpen: 3)
        let checked = Date()

        model.showPreviewPulls(board, checked: checked)
        model.showPreviewMenuTab(.pullRequests)
        model.pullsIfDue(now: checked.addingTimeInterval(3600))
        await model.checkPullsNow(now: checked.addingTimeInterval(3600))

        XCTAssertEqual(model.pullBoard, board)
        XCTAssertEqual(model.pullsChecked, checked)
        XCTAssertEqual(model.menuTab, .pullRequests)
        XCTAssertNil(model.pullRound, "Preview mode never starts a round, so it never asks for /graphql")
        XCTAssertFalse(model.isCheckingPulls)
    }
}
