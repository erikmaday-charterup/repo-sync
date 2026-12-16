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

    func testAnUnreadableStoredVersionShowsNothingAndStoresTheCurrentOne() async throws {
        world.defaults.set("not a version", forKey: AppModel.Key.lastRunVersion)

        let model = try await launched("1.3.0")

        XCTAssertNil(model.updatedTo)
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

    // MARK: Who was set up before this launch

    private var suites: [TestDefaults] = []

    private func makeSuite(_ label: String) -> TestDefaults {
        let suite = TestDefaults("reposync.tests.updated.\(label)")
        suites.append(suite)
        return suite
    }

    override func tearDown() async throws {
        suites.forEach { $0.remove() }
        suites = []
        await world?.cleanup()
        world = nil
        try await super.tearDown()
    }

    func testSavedSourcesMeanSetUp() throws {
        let suite = makeSuite("sources")
        suite.defaults.set(Data("{}".utf8), forKey: AppModel.Key.repoSources)

        XCTAssertTrue(AppModel.wasSetUp(in: suite.defaults, isPreview: false))
    }

    func testAOneFolderInstallMeansSetUp() throws {
        let suite = makeSuite("folder")
        suite.defaults.set("/Users/someone/Code", forKey: AppModel.Key.folderPath)

        XCTAssertTrue(AppModel.wasSetUp(in: suite.defaults, isPreview: false))
    }

    func testNothingSavedMeansAFirstInstallEvenIfSetupWasStartedAndQuit() throws {
        let suite = makeSuite("nothing")
        suite.defaults.set(true, forKey: AppModel.Key.onboardingDismissed)

        XCTAssertFalse(AppModel.wasSetUp(in: suite.defaults, isPreview: false))
    }

    func testPreviewIsNeverSetUp() throws {
        let suite = makeSuite("preview")
        suite.defaults.set("/Users/someone/Code", forKey: AppModel.Key.folderPath)

        XCTAssertFalse(AppModel.wasSetUp(in: suite.defaults, isPreview: true))
    }

    func testSettingsMigratedFromTheOldAppCountAsSetUp() throws {
        let old = makeSuite("old")
        let new = makeSuite("new")
        old.defaults.set("/Users/someone/Code", forKey: AppModel.Key.folderPath)

        SettingsMigration.run(defaults: new.defaults, domain: new.name, legacyDomain: old.name)

        XCTAssertTrue(AppModel.wasSetUp(in: new.defaults, isPreview: false))
    }
}
