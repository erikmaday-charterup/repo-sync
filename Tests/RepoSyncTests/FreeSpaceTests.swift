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

    private func spaces(_ entries: [String: VolumeSpace]) -> [String: VolumeSpace] {
        Dictionary(uniqueKeysWithValues: entries.map { (RepoPaths.key($0.key), $0.value) })
    }

    private let code = "/Users/jdoe/Code"
    private let mac = { (bytes: Int64) in VolumeSpace(volume: "/", availableBytes: bytes) }
    // 5.6 GB ticked, as GitHub counts kilobytes.
    private let bigKB = 5_468_750

    func testWarnsWhenTheTickedReposWithTheirCheckoutWontFit() {
        let orgs = [org("acme-web", folder: code, [choice("api", sizeKB: bigKB, folder: code)])]

        XCTAssertEqual(
            ChooseRepos.freeSpaceWarning(orgs, spaces: spaces([code: mac(3_200_000_000)])),
            "Only 3.2 GB free on this Mac. Checked out, these may need about 11.2 GB."
        )
        XCTAssertNil(ChooseRepos.freeSpaceWarning(orgs, spaces: spaces([code: mac(12_000_000_000)])))
    }

    // GitHub's size is the packed size; the checked-out files come on top, so more than the size alone can still not fit.
    func testWarnsWhenOnlyThePackedSizeWouldFit() {
        let orgs = [org("acme-web", folder: code, [choice("api", sizeKB: bigKB, folder: code)])]

        XCTAssertEqual(
            ChooseRepos.freeSpaceWarning(orgs, spaces: spaces([code: mac(6_000_000_000)])),
            "Only 6.0 GB free on this Mac. Checked out, these may need about 11.2 GB."
        )
    }

    func testNamesAVolumeThatIsntTheStartupDisk() {
        let folder = "/Volumes/Work/Code"
        let orgs = [org("acme-web", folder: folder, [choice("api", sizeKB: bigKB, folder: folder)])]
        let work = VolumeSpace(volume: "/Volumes/Work", availableBytes: 3_200_000_000, name: "Work")

        XCTAssertEqual(
            ChooseRepos.freeSpaceWarning(orgs, spaces: spaces([folder: work])),
            "Only 3.2 GB free on Work. Checked out, these may need about 11.2 GB."
        )
    }

    func testCountsOnlyTickedReposThatWouldClone() {
        let orgs = [org("acme-web", folder: code, [
            choice("api", sizeKB: bigKB, selected: false, folder: code),
            choice("here", sizeKB: bigKB, alreadyHere: true, folder: code),
            choice("web", sizeKB: 100, folder: code)
        ])]

        XCTAssertNil(ChooseRepos.freeSpaceWarning(orgs, spaces: spaces([code: mac(3_200_000_000)])))
    }

    func testFoldersOnOneVolumeShareItsSpace() {
        let data = "/Users/jdoe/Data"
        let orgs = [
            org("acme-web", folder: code, [choice("api", sizeKB: 2_000_000, folder: code)]),
            org("acme-data", folder: data, [choice("etl", sizeKB: 2_000_000, folder: data)])
        ]

        XCTAssertEqual(
            ChooseRepos.freeSpaceWarning(orgs, spaces: spaces([code: mac(5_000_000_000), data: mac(5_000_000_000)])),
            "Only 5.0 GB free on this Mac. Checked out, these may need about 8.2 GB."
        )
    }

    func testFoldersOnTwoVolumesAreCountedApart() {
        let data = "/Volumes/Work/Data"
        let orgs = [
            org("acme-web", folder: code, [choice("api", sizeKB: 2_000_000, folder: code)]),
            org("acme-data", folder: data, [choice("etl", sizeKB: 2_000_000, folder: data)])
        ]
        let work = VolumeSpace(volume: "/Volumes/Work", availableBytes: 5_000_000_000, name: "Work")

        XCTAssertNil(ChooseRepos.freeSpaceWarning(orgs, spaces: spaces([code: mac(5_000_000_000), data: work])))
    }

    func testSaysNothingWhenFreeSpaceHasntBeenRead() {
        let orgs = [org("acme-web", folder: code, [choice("api", sizeKB: bigKB, folder: code)])]

        XCTAssertNil(ChooseRepos.freeSpaceWarning(orgs, spaces: [:]))
    }

    func testIgnoresOrgsThatArentLoaded() {
        let orgs = [org("acme-web", folder: code, [choice("api", sizeKB: bigKB, folder: code)], state: .loading)]

        XCTAssertNil(ChooseRepos.freeSpaceWarning(orgs, spaces: spaces([code: mac(1)])))
    }

    func testReadsTheNearestFolderThatExists() {
        let existing: Set<String> = ["/", "/Users", "/Users/jdoe"]

        XCTAssertEqual(FreeSpace.nearestExisting("/Users/jdoe/Code/work", exists: existing.contains), "/Users/jdoe")
        XCTAssertEqual(FreeSpace.nearestExisting("/Users/jdoe", exists: existing.contains), "/Users/jdoe")
        XCTAssertNil(FreeSpace.nearestExisting("/Users/jdoe", exists: { _ in false }))
    }
}
