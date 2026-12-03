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
        func empty(
            _ syncs: Bool = true, syncing: Bool = false, in seconds: TimeInterval? = 12 * 60, network reachability: Reachability = .reachable
        ) -> String {
            HistoryCopy.empty(
                syncsSomething: syncs, isSyncing: syncing, next: seconds.map { now.addingTimeInterval($0) }, now: now, reachability: reachability
            )
        }
        XCTAssertEqual(empty(false, in: nil), "The first sync runs once an organization is ticked.")
        XCTAssertEqual(empty(syncing: true), "The first sync is running now.")
        XCTAssertEqual(empty(network: .offline), "The next sync runs when you're back online.")
        XCTAssertEqual(empty(in: nil), "No sync is scheduled yet.")
        XCTAssertEqual(empty(in: 30), "The next sync runs in a moment.")
        XCTAssertEqual(empty(in: 56 * 60), "The next sync runs in 56 min.")
        XCTAssertEqual(empty(in: 2 * 3600), "The next sync runs in 2 hr.")
    }

    func testRepoCountsAreSingularOrPlural() {
        XCTAssertEqual(RepoCount.text(0), "0 repos")
        XCTAssertEqual(RepoCount.text(1), "1 repo")
        XCTAssertEqual(RepoCount.text(2), "2 repos")
    }
}
