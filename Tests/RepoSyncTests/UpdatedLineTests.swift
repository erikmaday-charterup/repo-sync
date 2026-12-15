import XCTest
@testable import RepoSync

// The line a first launch after an update shows, and who never sees it.
@MainActor
final class UpdatedLineTests: XCTestCase {
    private var world: SandboxWorld!
    private var opened: [URL] = []

    override func setUp() async throws {
        try await super.setUp()
        world = try SandboxWorld()
        opened = []
    }

    override func tearDown() async throws {
        await world?.cleanup()
        world = nil
        try await super.tearDown()
    }

    private func version(_ text: String) throws -> Version {
        try XCTUnwrap(Version(text))
    }

    private func launch() async throws -> AppModel {
        try await world.launch(openURL: { [self] in opened.append($0) })
    }

    private func launched(_ text: String?, wasSetUp: Bool = true) async throws -> AppModel {
        let model = try await launch()
        model.noteLaunch(of: text.flatMap(Version.init), wasSetUp: wasSetUp)
        return model
    }

    private var storedVersion: String? { world.defaults.string(forKey: AppModel.Key.lastRunVersion) }

    func testSettingsSavedBeforeAnyVersionWasStoredShowTheLine() async throws {
        let model = try await launched("1.3.0")

        XCTAssertEqual(model.updatedTo, try version("1.3.0"))
        XCTAssertEqual(storedVersion, "1.3.0")
    }

    func testAFirstInstallShowsNothingAndStoresTheVersion() async throws {
        let model = try await launched("1.3.0", wasSetUp: false)

        XCTAssertNil(model.updatedTo)
        XCTAssertEqual(storedVersion, "1.3.0")
    }

    func testAnInstallThatQuitMidSetupIsTreatedAsNew() async throws {
        let first = try await launched("1.3.0", wasSetUp: false)
        XCTAssertNil(first.updatedTo)

        let second = try await launched("1.3.1")

        XCTAssertEqual(second.updatedTo, try version("1.3.1"))
    }

    func testANewerVersionShowsItself() async throws {
        _ = try await launched("1.3.0", wasSetUp: false)

        let model = try await launched("1.3.1")

        XCTAssertEqual(model.updatedTo, try version("1.3.1"))
        XCTAssertEqual(storedVersion, "1.3.1")
    }

    func testTheSameOlderOrNoVersionShowsNothing() async throws {
        _ = try await launched("1.3.1", wasSetUp: false)

        for text in ["1.3.1", "1.3.0"] {
            let model = try await launched(text)
            XCTAssertNil(model.updatedTo, text)
        }
        let unversioned = try await launched(nil)
        XCTAssertNil(unversioned.updatedTo)
        XCTAssertEqual(storedVersion, "1.3.0")
    }

    func testNoVersionStoresNothing() async throws {
        let model = try await launched(nil)

        XCTAssertNil(model.updatedTo)
        XCTAssertNil(storedVersion)
        XCTAssertNil(world.defaults.string(forKey: AppModel.Key.updatedTo))
    }

    func testTheLineSurvivesARelaunchUntilItIsClosed() async throws {
        _ = try await launched("1.3.0")

        let relaunched = try await launched("1.3.0")
        XCTAssertEqual(relaunched.updatedTo, try version("1.3.0"))

        relaunched.dismissWhatsNew()
        XCTAssertNil(relaunched.updatedTo)
        let again = try await launched("1.3.0")
        XCTAssertNil(again.updatedTo)
    }

    func testOpeningItEndsItAndOpensThatRelease() async throws {
        let model = try await launched("1.3.0")

        model.openWhatsNew()

        XCTAssertEqual(opened.map(\.absoluteString), ["https://github.com/erikmaday-charterup/repo-sync/releases/tag/v1.3.0"])
        XCTAssertNil(model.updatedTo)
        let again = try await launched("1.3.0")
        XCTAssertNil(again.updatedTo)
    }

    func testClosingItOpensNothing() async throws {
        let model = try await launched("1.3.0")

        model.dismissWhatsNew()

        XCTAssertEqual(opened, [])
    }

    func testInstallingTheOfferedUpdateLeavesOnlyTheNewestVersion() async throws {
        _ = try await launched("1.3.0")

        let model = try await launched("1.3.2")

        XCTAssertEqual(model.updatedTo, try version("1.3.2"))
    }

    func testARunOlderThanTheLineDoesNotShowIt() async throws {
        _ = try await launched("1.3.1")

        let model = try await launched("1.3.0")

        XCTAssertNil(model.updatedTo)
    }

    func testAnOfferComingAndGoingLeavesTheLineAlone() async throws {
        let model = try await launched("1.3.0")
        let release = Release(tag: "v1.3.1", htmlURL: try XCTUnwrap(Updater.releasePage(try version("1.3.1"))), zipAssetID: 1)

        model.showPreviewUpdate(AppModel.AvailableUpdate(version: try version("1.3.1"), release: release), failed: false)
        model.showPreviewUpdate(nil, failed: false)

        XCTAssertEqual(model.updatedTo, try version("1.3.0"))
    }

    func testPreviewNeverTouchesTheSettings() throws {
        let model = AppModel(mode: .preview, openURL: { [self] in opened.append($0) })
        let preview = try XCTUnwrap(UserDefaults(suiteName: RunMode.previewSettingsSuite))

        model.noteLaunch(of: try version("1.3.0"), wasSetUp: true)
        model.showPreviewUpdated(try version("1.3.0"))

        XCTAssertNil(preview.string(forKey: AppModel.Key.lastRunVersion))
        XCTAssertNil(preview.string(forKey: AppModel.Key.updatedTo))
        XCTAssertEqual(UpdateCopy.updated(try version("1.3.0")), "Updated to 1.3.0")
    }
}
