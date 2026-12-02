import XCTest
@testable import RepoSync

final class MenuCopyTests: XCTestCase {
    private let home = FileManager.default.homeDirectoryForCurrentUser.path

    func testAnEmptyListSaysWhetherAnythingIsTickedAndWhere() {
        XCTAssertEqual(MenuListCopy.noRepos(folders: []), "Nothing is set to sync. Tick an organization in Settings.")
        XCTAssertEqual(MenuListCopy.noRepos(folders: [home + "/Code/"]), "No GitHub repos found in ~/Code")
        XCTAssertEqual(MenuListCopy.noRepos(folders: [home + "/Code", home + "/Work"]), "No GitHub repos found in your folders")
    }

    func testAllCurrentNamesTheDefaultBranchOnlyWhenEveryRepoSharesIt() {
        XCTAssertEqual(MenuListCopy.allCurrent(defaultBranches: ["main", "main"]), "Every repo is on main and up to date")
        XCTAssertEqual(MenuListCopy.allCurrent(defaultBranches: ["master"]), "Every repo is on master and up to date")
        XCTAssertEqual(MenuListCopy.allCurrent(defaultBranches: ["main", "master"]), "Every repo is on the default branch and up to date")
        XCTAssertEqual(BackToMainLabel.offTitle(defaultBranches: ["main"]), "Off main")
        XCTAssertEqual(BackToMainLabel.offTitle(defaultBranches: ["master", "master"]), "Off master")
        XCTAssertEqual(BackToMainLabel.offTitle(defaultBranches: ["main", "master"]), "Off the default branch")
    }

    func testARemovedRepoSaysWhichFolderItWasIn() {
        XCTAssertEqual(MenuListCopy.removed(from: home + "/Code/infra/docs"), "is gone from ~/Code/infra.")
    }

    func testEmptyHistorySaysWhatStartsTheFirstSync() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        XCTAssertEqual(
            HistoryCopy.empty(syncsSomething: false, next: nil, now: now, reachability: .reachable),
            "The first sync runs once an organization is ticked."
        )
        XCTAssertEqual(
            HistoryCopy.empty(syncsSomething: true, next: now.addingTimeInterval(12 * 60), now: now, reachability: .reachable),
            "Next sync: in 12 min."
        )
        XCTAssertEqual(
            HistoryCopy.empty(syncsSomething: true, next: now.addingTimeInterval(12 * 60), now: now, reachability: .offline),
            "Next sync: When online."
        )
    }

    func testRepoCountsAreSingularOrPlural() {
        XCTAssertEqual(RepoCount.text(0), "0 repos")
        XCTAssertEqual(RepoCount.text(1), "1 repo")
        XCTAssertEqual(RepoCount.text(2), "2 repos")
    }
}
