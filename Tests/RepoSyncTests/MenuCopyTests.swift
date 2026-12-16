import XCTest
@testable import RepoSync

final class MenuCopyTests: XCTestCase {
    private let home = FileManager.default.homeDirectoryForCurrentUser.path

    func testAnEmptyListSaysWhetherAnythingIsTurnedOnAndWhere() {
        XCTAssertEqual(MenuListCopy.noRepos(folders: []), "Nothing is set to sync. Turn on an organization in Settings.")
        XCTAssertEqual(MenuListCopy.noRepos(folders: [home + "/Code/"]), "No GitHub repos found in ~/Code")
        XCTAssertEqual(MenuListCopy.noRepos(folders: [home + "/Code", home + "/Work"]), "No GitHub repos found in your folders")
    }

    func testOffMainNamesTheDefaultBranchOnlyWhenEveryRepoSharesIt() {
        XCTAssertEqual(BackToMainLabel.offTitle(defaultBranches: ["main"]), "Off main")
        XCTAssertEqual(BackToMainLabel.offTitle(defaultBranches: ["master", "master"]), "Off master")
        XCTAssertEqual(BackToMainLabel.offTitle(defaultBranches: ["main", "master"]), "Off the default branch")
    }

    func testARemovedRepoSaysWhichFolderItWasIn() {
        XCTAssertEqual(MenuListCopy.removed(from: home + "/Code/infra/docs"), "Gone from ~/Code/infra")
    }

    func testEmptyHistorySaysWhatStartsTheFirstSync() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        func empty(
            _ syncs: Bool = true, syncing: Bool = false, in seconds: TimeInterval? = 12 * 60, network reachability: Reachability = .reachable,
            hold: SyncHold? = nil
        ) -> String {
            HistoryCopy.empty(
                syncsSomething: syncs, isSyncing: syncing, next: seconds.map { now.addingTimeInterval($0) }, now: now, reachability: reachability, hold: hold
            )
        }
        XCTAssertEqual(empty(false, in: nil), "The first sync runs once an organization is turned on.")
        XCTAssertEqual(empty(syncing: true), "The first sync is running now.")
        XCTAssertEqual(empty(network: .offline), "The next sync runs when you're back online.")
        XCTAssertEqual(empty(in: nil), "No sync is scheduled yet.")
        XCTAssertEqual(empty(in: 30), "The next sync runs in a moment.")
        XCTAssertEqual(empty(in: 56 * 60), "The next sync runs in 56 min.")
        XCTAssertEqual(empty(in: 2 * 3600), "The next sync runs in 2 hr.")
        XCTAssertEqual(empty(in: .infinity, hold: .paused(.untilResumed)), "Scheduled syncs are paused.")
        XCTAssertEqual(empty(hold: .lowPower), "Scheduled syncs are paused.")
        XCTAssertEqual(empty(network: .offline, hold: .hotspot), "The next sync runs when you're back online.")
        XCTAssertEqual(empty(network: .offline, hold: .paused(.untilResumed)), "Scheduled syncs are paused.")
        XCTAssertEqual(empty(syncing: true, hold: .paused(.untilResumed)), "The first sync is running now.")
    }

    func testRepoCountsAreSingularOrPlural() {
        XCTAssertEqual(RepoCount.text(0), "0 repos")
        XCTAssertEqual(RepoCount.text(1), "1 repo")
        XCTAssertEqual(RepoCount.text(2), "2 repos")
    }
}
