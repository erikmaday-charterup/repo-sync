import XCTest
@testable import RepoSync

final class SourcesMigrationTests: XCTestCase {
    private let folder = "/Users/me/Code"

    private func legacy(filter: RepoFilter, organizations: String = "", cloneOrgs: [String] = [], folderPath: String? = "/Users/me/Code") -> LegacySettings {
        LegacySettings(folderPath: folderPath, filter: filter, organizations: organizations, cloneOrgs: cloneOrgs)
    }

    func testAllGitHubWithCloneOrg() {
        let sources = SourcesMigration.migrate(legacy(filter: .allGitHub, cloneOrgs: ["eng"]))
        XCTAssertEqual(sources?.orgs, [OrgFolder(owner: "eng", folderPath: folder, enabled: true)])
        XCTAssertEqual(sources?.other, OtherRepos(enabled: true, folderPath: folder))
    }

    func testAllGitHubNoOrgs() {
        let sources = SourcesMigration.migrate(legacy(filter: .allGitHub))
        XCTAssertEqual(sources?.orgs, [])
        XCTAssertEqual(sources?.other, OtherRepos(enabled: true, folderPath: folder))
    }

    func testSomeOrgsMergesFieldAndCloneOrgs() {
        let sources = SourcesMigration.migrate(legacy(filter: .organizations, organizations: "eng, erikmaday", cloneOrgs: ["Eng", "infra"]))
        XCTAssertEqual(sources?.orgs.map(\.owner), ["Eng", "infra", "erikmaday"])
        XCTAssertTrue(sources?.orgs.allSatisfy { $0.enabled && $0.folderPath == folder } ?? false)
        XCTAssertNil(sources?.other)
    }

    func testOnlyOrgsThatClonedBeforeKeepCloning() {
        let sources = SourcesMigration.migrate(legacy(filter: .organizations, organizations: "eng, erikmaday", cloneOrgs: ["Eng", "infra"]))
        XCTAssertEqual(sources?.orgs.map(\.clones), [true, true, false])
    }

    func testAnOrgOnlyInTheOrganizationsFieldSyncsButNeverClones() {
        let sources = SourcesMigration.migrate(legacy(filter: .organizations, organizations: "eng"))
        XCTAssertEqual(sources?.orgs, [OrgFolder(owner: "eng", folderPath: folder, enabled: true, clones: false)])
        XCTAssertEqual(sources?.cloneTargets(), [])
        XCTAssertTrue(sources?.syncs(owner: "eng", inFolder: folder) ?? false)
    }

    func testSomeOrgsEmptyField() {
        let sources = SourcesMigration.migrate(legacy(filter: .organizations))
        XCTAssertEqual(sources?.orgs, [])
        XCTAssertNil(sources?.other)
    }

    func testNoFolderMeansNoMigration() {
        XCTAssertNil(SourcesMigration.migrate(legacy(filter: .allGitHub, cloneOrgs: ["eng"], folderPath: nil)))
    }
}
