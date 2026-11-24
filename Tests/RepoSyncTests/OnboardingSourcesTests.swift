import XCTest
@testable import RepoSync

final class OnboardingSourcesTests: XCTestCase {
    private let code = "/Users/someone/Code"
    private let other = "/Users/someone/Other"

    func testANewInstallsFolderSyncsEveryGitHubRepoInItAsBefore() {
        let chosen = OnboardingSources.choosingFolder(code, from: nil, in: RepoSources(orgs: [], other: nil))

        XCTAssertEqual(chosen, RepoSources(orgs: [], other: OtherRepos(enabled: true, folderPath: code)))
    }

    func testChoosingAnotherFolderTakesWhatUsedTheOldOneAlong() {
        let sources = RepoSources(
            orgs: [OrgFolder(owner: "eng", folderPath: code, enabled: true), OrgFolder(owner: "data", folderPath: "/elsewhere", enabled: true)],
            other: OtherRepos(enabled: false, folderPath: code + "/")
        )

        let chosen = OnboardingSources.choosingFolder(other, from: code, in: sources)

        XCTAssertEqual(chosen.orgs.map(\.folderPath), [other, "/elsewhere"])
        XCTAssertEqual(chosen.other, OtherRepos(enabled: false, folderPath: other))
    }

    func testCloningAnOrgTicksItInTheFirstFolderAndOnlyListedOrgsClone() {
        let sources = RepoSources(
            orgs: [OrgFolder(owner: "eng", folderPath: code, enabled: true), OrgFolder(owner: "data", folderPath: code, enabled: false, clones: false)],
            other: OtherRepos(enabled: true, folderPath: code)
        )

        let cloning = OnboardingSources.cloning(["Data", "web"], folder: code, in: sources)

        XCTAssertEqual(cloning.orgs, [
            OrgFolder(owner: "eng", folderPath: code, enabled: true, clones: false),
            OrgFolder(owner: "data", folderPath: code, enabled: true, clones: true),
            OrgFolder(owner: "web", folderPath: code, enabled: true, clones: true)
        ])
        XCTAssertEqual(cloning.other, sources.other)
    }

    func testSyncingOnlySomeOrgsUnticksTheRestAndAddsMissingOnesWithoutCloning() {
        let sources = RepoSources(
            orgs: [OrgFolder(owner: "eng", folderPath: code, enabled: true), OrgFolder(owner: "data", folderPath: code, enabled: true)],
            other: nil
        )

        let syncing = OnboardingSources.syncing(["ENG", "web"], folder: code, in: sources)

        XCTAssertEqual(syncing.orgs, [
            OrgFolder(owner: "eng", folderPath: code, enabled: true),
            OrgFolder(owner: "data", folderPath: code, enabled: false),
            OrgFolder(owner: "web", folderPath: code, enabled: true, clones: false)
        ])
    }

    func testOtherReposFollowTheAllGitHubReposChoice() {
        let sources = RepoSources(orgs: [], other: OtherRepos(enabled: true, folderPath: code))

        XCTAssertEqual(OnboardingSources.syncingOtherRepos(false, folder: code, in: sources).other, OtherRepos(enabled: false, folderPath: code))
        XCTAssertEqual(
            OnboardingSources.syncingOtherRepos(true, folder: other, in: RepoSources(orgs: [], other: nil)).other,
            OtherRepos(enabled: true, folderPath: other)
        )
    }
}
