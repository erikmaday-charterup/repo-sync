import XCTest
@testable import RepoSync

final class FreeSpaceTests: XCTestCase {
    private func choice(_ name: String, sizeKB: Int, selected: Bool = true, alreadyHere: Bool = false, folder: String) -> RepoChoice {
        RepoChoice(
            repo: GitHubRepo(name: name, cloneURL: URL(string: "https://github.com/acme-web/\(name).git")!, sizeKB: sizeKB, archived: false, owner: "acme-web"),
            selected: selected, alreadyHere: alreadyHere, path: "\(folder)/\(name)"
        )
    }

    private func org(_ owner: String, folder: String, _ choices: [RepoChoice], state: ReposLoadState = .loaded) -> OrgRepos {
        OrgRepos(org: owner, folder: folder, state: state, choices: choices, expanded: true)
    }

    // 5.6 GB ticked, as GitHub counts kilobytes.
    private let bigKB = 5_468_750

    func testWarnsWhenTheTickedTotalWontFit() {
        let orgs = [org("acme-web", folder: "/Users/jdoe/Code", [choice("api", sizeKB: bigKB, folder: "/Users/jdoe/Code")])]
        let space = VolumeSpace(volume: "/", availableBytes: 3_200_000_000)

        XCTAssertEqual(ChooseRepos.freeSpaceWarning(orgs, space: { _ in space }), "Only 3.2 GB free on this Mac.")
        XCTAssertNil(ChooseRepos.freeSpaceWarning(orgs, space: { _ in VolumeSpace(volume: "/", availableBytes: 6_000_000_000) }))
    }

    func testCountsOnlyTickedReposThatWouldClone() {
        let folder = "/Users/jdoe/Code"
        let orgs = [org("acme-web", folder: folder, [
            choice("api", sizeKB: bigKB, selected: false, folder: folder),
            choice("here", sizeKB: bigKB, alreadyHere: true, folder: folder),
            choice("web", sizeKB: 100, folder: folder)
        ])]

        XCTAssertNil(ChooseRepos.freeSpaceWarning(orgs, space: { _ in VolumeSpace(volume: "/", availableBytes: 3_200_000_000) }))
    }

    func testFoldersOnOneVolumeShareItsSpace() {
        let orgs = [
            org("acme-web", folder: "/Users/jdoe/Code", [choice("api", sizeKB: 2_000_000, folder: "/Users/jdoe/Code")]),
            org("acme-data", folder: "/Users/jdoe/Data", [choice("etl", sizeKB: 2_000_000, folder: "/Users/jdoe/Data")])
        ]
        let space = VolumeSpace(volume: "/", availableBytes: 3_200_000_000)

        XCTAssertEqual(ChooseRepos.freeSpaceWarning(orgs, space: { _ in space }), "Only 3.2 GB free on this Mac.")
    }

    func testFoldersOnTwoVolumesAreCountedApart() {
        let orgs = [
            org("acme-web", folder: "/Users/jdoe/Code", [choice("api", sizeKB: 2_000_000, folder: "/Users/jdoe/Code")]),
            org("acme-data", folder: "/Volumes/Work/Data", [choice("etl", sizeKB: 2_000_000, folder: "/Volumes/Work/Data")])
        ]
        let space = { (folder: String) -> VolumeSpace? in
            folder.hasPrefix("/Volumes/Work") ? VolumeSpace(volume: "/Volumes/Work", availableBytes: 3_200_000_000)
                : VolumeSpace(volume: "/", availableBytes: 3_000_000_000)
        }

        XCTAssertNil(ChooseRepos.freeSpaceWarning(orgs, space: space))
    }

    func testSaysNothingWhenFreeSpaceCantBeRead() {
        let orgs = [org("acme-web", folder: "/Users/jdoe/Code", [choice("api", sizeKB: bigKB, folder: "/Users/jdoe/Code")])]

        XCTAssertNil(ChooseRepos.freeSpaceWarning(orgs, space: { _ in nil }))
    }

    func testIgnoresOrgsThatArentLoaded() {
        let orgs = [org("acme-web", folder: "/Users/jdoe/Code", [choice("api", sizeKB: bigKB, folder: "/Users/jdoe/Code")], state: .loading)]

        XCTAssertNil(ChooseRepos.freeSpaceWarning(orgs, space: { _ in VolumeSpace(volume: "/", availableBytes: 1) }))
    }

    func testReadsTheNearestFolderThatExists() {
        let existing: Set<String> = ["/", "/Users", "/Users/jdoe"]

        XCTAssertEqual(FreeSpace.nearestExisting("/Users/jdoe/Code/work", exists: existing.contains), "/Users/jdoe")
        XCTAssertEqual(FreeSpace.nearestExisting("/Users/jdoe", exists: existing.contains), "/Users/jdoe")
        XCTAssertNil(FreeSpace.nearestExisting("/Users/jdoe", exists: { _ in false }))
    }
}
