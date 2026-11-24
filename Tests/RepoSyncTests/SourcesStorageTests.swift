import XCTest
@testable import RepoSync

final class SourcesStorageTests: XCTestCase {
    private var suiteName = ""
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        suiteName = "SourcesStorageTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        super.tearDown()
    }

    private func setOldKeys(folder: String = "/Users/me/Code") {
        defaults.set(folder, forKey: "folderPath")
        defaults.set("organizations", forKey: "repoFilter")
        defaults.set("eng, infra", forKey: "organizations")
        defaults.set(["eng"], forKey: "cloneOrgs")
        defaults.set(["skipped"], forKey: "exclusions")
    }

    func testMigrationRunsOnceAndKeepsOldKeys() throws {
        setOldKeys()

        let migrated = try XCTUnwrap(SourcesStorage.load(defaults: defaults))

        XCTAssertNotNil(defaults.data(forKey: "repoSources"))
        XCTAssertEqual(migrated.orgs.map(\.owner), ["eng", "infra"])
        XCTAssertEqual(migrated.folders, ["/Users/me/Code"])
        XCTAssertEqual(defaults.string(forKey: "folderPath"), "/Users/me/Code")
        XCTAssertEqual(defaults.string(forKey: "repoFilter"), "organizations")
        XCTAssertEqual(defaults.string(forKey: "organizations"), "eng, infra")
        XCTAssertEqual(defaults.stringArray(forKey: "cloneOrgs"), ["eng"])
        XCTAssertEqual(defaults.stringArray(forKey: "exclusions"), ["skipped"])

        var edited = migrated
        edited.orgs[1].enabled = false
        SourcesStorage.save(edited, defaults: defaults)

        XCTAssertEqual(SourcesStorage.load(defaults: defaults), edited)
    }

    func testNothingToMigrateWithoutAFolder() {
        defaults.set(["eng"], forKey: "cloneOrgs")

        XCTAssertNil(SourcesStorage.load(defaults: defaults))
        XCTAssertNil(defaults.data(forKey: "repoSources"))
    }

    func testOneFolderSpelledTwoWaysIsListedOnce() throws {
        let stored = RepoSources(
            orgs: [OrgFolder(owner: "eng", folderPath: "/Users/me/Code/", enabled: true)],
            other: OtherRepos(enabled: true, folderPath: "/Users/me/./Code")
        )
        defaults.set(try JSONEncoder().encode(stored), forKey: "repoSources")

        XCTAssertEqual(SourcesStorage.load(defaults: defaults)?.folders, ["/Users/me/Code"])
    }

    func testNormalizingKeepsTheCloneFlag() {
        let sources = RepoSources(orgs: [OrgFolder(owner: "eng", folderPath: "/Users/me/Code/", enabled: true, clones: false)], other: nil)

        XCTAssertEqual(SourcesStorage.normalized(sources).orgs.map(\.clones), [false])
    }

    func testMigrationNormalizesTheOldFolder() {
        setOldKeys(folder: "/Users/me/Code/")

        XCTAssertEqual(SourcesStorage.load(defaults: defaults)?.orgs.map(\.folderPath), ["/Users/me/Code", "/Users/me/Code"])
    }

    func testOldExclusionNamesBecomePathsInTheFirstFolder() {
        defaults.set(["skipped", "Other"], forKey: "exclusions")

        let paths = SourcesStorage.loadExclusions(defaults: defaults, firstFolder: "/Users/me/Code")

        XCTAssertEqual(paths, ["/Users/me/Code/skipped", "/Users/me/Code/Other"])
    }

    func testSavedPathExclusionsWinOverOldNames() {
        defaults.set(["skipped"], forKey: "exclusions")
        defaults.set(["/Volumes/Work/api"], forKey: "pathExclusions")

        XCTAssertEqual(SourcesStorage.loadExclusions(defaults: defaults, firstFolder: "/Users/me/Code"), ["/Volumes/Work/api"])
    }

    func testSavingExclusionsWritesPathsAndNamesInTheFirstFolder() {
        SourcesStorage.saveExclusions(
            ["/Users/me/Code/web", "/Users/me/Code/api", "/Volumes/Work/docs"], firstFolder: "/Users/me/Code", defaults: defaults
        )

        XCTAssertEqual(defaults.stringArray(forKey: "pathExclusions"), ["/Users/me/Code/api", "/Users/me/Code/web", "/Volumes/Work/docs"])
        XCTAssertEqual(defaults.stringArray(forKey: "exclusions"), ["api", "web"])
    }

    func testSavingWhatOnboardingChoseStillWritesTheOldKeysForDowngrades() {
        setOldKeys(folder: "/Users/me/Old")
        let chosen = RepoSources(
            orgs: [
                OrgFolder(owner: "web", folderPath: "/Users/me/Code", enabled: true),
                OrgFolder(owner: "infra", folderPath: "/Users/me/Code/infra", enabled: true)
            ],
            other: nil
        )

        SourcesStorage.save(
            chosen, lastFolder: "/Users/me/Code", exclusions: ["/Users/me/Code/skip", "/Users/me/Code/infra/vpc"], defaults: defaults
        )

        XCTAssertEqual(SourcesStorage.load(defaults: defaults), chosen)
        XCTAssertEqual(defaults.string(forKey: "folderPath"), "/Users/me/Code")
        XCTAssertEqual(defaults.stringArray(forKey: "exclusions"), ["skip"])
        XCTAssertEqual(defaults.stringArray(forKey: "pathExclusions"), ["/Users/me/Code/infra/vpc", "/Users/me/Code/skip"])
        XCTAssertEqual(defaults.string(forKey: "repoFilter"), "organizations")
        XCTAssertEqual(defaults.string(forKey: "organizations"), "eng, infra")
        XCTAssertEqual(defaults.stringArray(forKey: "cloneOrgs"), ["eng"])
    }

    func testExclusionsAreLeftAloneWhenTheFirstFolderDidntChange() {
        defaults.set(["kept"], forKey: "exclusions")

        SourcesStorage.save(RepoSources(orgs: [], other: OtherRepos(enabled: true, folderPath: "/Users/me/Code")),
                            lastFolder: "/Users/me/Code", exclusions: nil, defaults: defaults)

        XCTAssertEqual(defaults.string(forKey: "folderPath"), "/Users/me/Code")
        XCTAssertEqual(defaults.stringArray(forKey: "exclusions"), ["kept"])
    }
}

final class RepoPathsTests: XCTestCase {
    func testANameMapsToItsPathInTheFolder() {
        XCTAssertEqual(RepoPaths.path(of: "api", in: "/Users/me/Code/"), "/Users/me/Code/api")
    }

    func testNamesAreOnlyThoseDirectlyInTheFolder() {
        let paths: Set<String> = ["/Users/me/Code/api", "/Users/me/code/Web", "/Users/me/Code/nested/docs", "/Volumes/Work/infra"]

        XCTAssertEqual(Set(RepoPaths.names(in: "/Users/me/Code", of: paths)), ["api", "Web"])
    }

    func testKeysIgnoreCaseAndSpelling() {
        XCTAssertEqual(RepoPaths.key("/Users/me/Code/API/"), RepoPaths.key("/Users/me/./Code/api"))
    }
}

final class RepoPathsPureTests: XCTestCase {
    func testPathsInAFolderThatDoesNotExistMapWithoutTheDisk() {
        let folder = "/nonexistent-\(UUID().uuidString)/Code"
        let path = RepoPaths.path(of: "api", in: folder)

        XCTAssertEqual(path, "\(folder)/api")
        XCTAssertEqual(RepoPaths.name(of: path, in: folder), "api")
    }
}
