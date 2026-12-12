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
}
