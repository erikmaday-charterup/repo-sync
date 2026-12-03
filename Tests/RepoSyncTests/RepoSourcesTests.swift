import XCTest
@testable import RepoSync

final class RepoSourcesTests: XCTestCase {
    private let sources = RepoSources(
        orgs: [
            OrgFolder(owner: "Eng", folderPath: "/a", enabled: true),
            OrgFolder(owner: "infra", folderPath: "/b", enabled: false),
            OrgFolder(owner: "data", folderPath: "/a", enabled: true),
            OrgFolder(owner: "jdoe", folderPath: "/a", enabled: true, clones: false)
        ],
        other: OtherRepos(enabled: true, folderPath: "/c")
    )

    func testEnabledOrgSyncsInAnyConfiguredFolder() {
        XCTAssertTrue(sources.syncs(owner: "eng", inFolder: "/a"))
        XCTAssertTrue(sources.syncs(owner: "eng", inFolder: "/c"))
    }

    func testDisabledOrgDoesNotSync() {
        XCTAssertFalse(sources.syncs(owner: "INFRA", inFolder: "/b"))
        XCTAssertFalse(sources.syncs(owner: "infra", inFolder: "/c"))
    }

    func testUnknownOwnerSyncsOnlyInEnabledOtherFolder() {
        XCTAssertTrue(sources.syncs(owner: "stranger", inFolder: "/c"))
        XCTAssertFalse(sources.syncs(owner: "stranger", inFolder: "/a"))
        let off = RepoSources(orgs: sources.orgs, other: OtherRepos(enabled: false, folderPath: "/c"))
        XCTAssertFalse(off.syncs(owner: "stranger", inFolder: "/c"))
        XCTAssertFalse(RepoSources(orgs: [], other: nil).syncs(owner: "stranger", inFolder: "/c"))
    }

    func testFoldersAreDistinctEnabledOrgFoldersThenOther() {
        XCTAssertEqual(sources.folders, ["/a", "/c"])
    }

    func testFoldersSpelledTwoWaysListOnceAsFirstSpelled() {
        let twice = RepoSources(
            orgs: [
                OrgFolder(owner: "eng", folderPath: "/Users/me/Code", enabled: true),
                OrgFolder(owner: "data", folderPath: "/Users/me/code/", enabled: true, leftIn: ["/Users/me/CODE"])
            ],
            other: OtherRepos(enabled: true, folderPath: "/Users/me/Code/")
        )

        XCTAssertEqual(twice.folders, ["/Users/me/Code"])
    }

    func testCloneTargetsAreEnabledOrgsThatClone() {
        XCTAssertEqual(sources.cloneTargets().map(\.owner), ["Eng", "data"])
    }

    func testAnOrgThatDoesNotCloneStillSyncs() {
        XCTAssertTrue(sources.syncs(owner: "jdoe", inFolder: "/a"))
    }

    func testRowsStoredWithoutTheCloneFlagStillLoadAndClone() throws {
        let stored = Data(#"{"orgs":[{"owner":"eng","folderPath":"/a","enabled":true}]}"#.utf8)

        let decoded = try JSONDecoder().decode(RepoSources.self, from: stored)

        XCTAssertEqual(decoded.orgs, [OrgFolder(owner: "eng", folderPath: "/a", enabled: true, clones: true)])
    }

    func testTheCloneFlagSurvivesARoundTrip() throws {
        let data = try JSONEncoder().encode(sources)

        XCTAssertEqual(try JSONDecoder().decode(RepoSources.self, from: data).orgs.map(\.clones), [true, true, true, false])
    }

    func testFoldersStayOutOfCodableKeys() throws {
        let data = try JSONEncoder().encode(sources)
        let keys = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any]).keys
        XCTAssertEqual(Set(keys), ["orgs", "other"])
        XCTAssertEqual(try JSONDecoder().decode(RepoSources.self, from: data), sources)
    }

    func testFoldersIncludeTheFoldersAnEnabledOrgLeftReposInAfterEverythingElse() {
        let left = RepoSources(
            orgs: [
                OrgFolder(owner: "eng", folderPath: "/b", enabled: true, leftIn: ["/old", "/a"]),
                OrgFolder(owner: "infra", folderPath: "/a", enabled: true),
                OrgFolder(owner: "data", folderPath: "/d", enabled: false, leftIn: ["/never"])
            ],
            other: OtherRepos(enabled: true, folderPath: "/c")
        )

        XCTAssertEqual(left.folders, ["/b", "/a", "/c", "/old"])
    }

    func testRowsStoredWithoutLeftFoldersLoadWithNone() throws {
        let stored = Data(#"{"orgs":[{"owner":"eng","folderPath":"/a","enabled":true,"clones":false}]}"#.utf8)

        let decoded = try JSONDecoder().decode(RepoSources.self, from: stored)

        XCTAssertEqual(decoded.orgs.map(\.leftIn), [[]])
    }

    func testLeftFoldersSurviveARoundTrip() throws {
        let original = RepoSources(orgs: [OrgFolder(owner: "eng", folderPath: "/b", enabled: true, leftIn: ["/old"])], other: nil)

        XCTAssertEqual(try JSONDecoder().decode(RepoSources.self, from: JSONEncoder().encode(original)), original)
    }

    func testOnlyAMissingFolderThatIsARowsOwnFolderCountsAsMissing() {
        let sources = RepoSources(
            orgs: [
                OrgFolder(owner: "acme-engineering", folderPath: "/a", enabled: true, leftIn: ["/old", "/gone"]),
                OrgFolder(owner: "acme-infrastructure", folderPath: "/b/", enabled: true),
                OrgFolder(owner: "acme-sales", folderPath: "/unticked", enabled: false)
            ],
            other: OtherRepos(enabled: true, folderPath: "/c")
        )
        let missing = Set(["/gone", "/B", "/c", "/unticked"].map(RepoPaths.key))

        XCTAssertEqual(sources.missingRowFolders(missing), ["/b/", "/c"])
        XCTAssertEqual(sources.missingRowFolders(Set(["/gone", "/old"].map(RepoPaths.key))), [])
    }

    func testAFolderTheOtherReposRowDoesntUseAnyMoreIsntMissing() {
        let sources = RepoSources(orgs: [], other: OtherRepos(enabled: false, folderPath: "/c"))

        XCTAssertEqual(sources.missingRowFolders([RepoPaths.key("/c")]), [])
    }
}
