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

    func testPreviewOnlyLooksInsideItsOwnFolder() {
        let model = AppModel(mode: .preview)
        let previewFolder = RepoPaths.key(model.onboardingHome.path)

        XCTAssertFalse(model.sources.folders.isEmpty)
        XCTAssertTrue(model.sources.folders.allSatisfy { RepoPaths.key($0).hasPrefix(previewFolder) })
    }
}
