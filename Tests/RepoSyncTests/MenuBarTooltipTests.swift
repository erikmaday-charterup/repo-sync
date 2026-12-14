import XCTest
@testable import RepoSync

final class MenuBarTooltipTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_000_000)

    private func text(
        syncing: Bool = false, cloning: Bool = false, progress: (done: Int, total: Int) = (0, 0), attention: Int = 0, needsFix: Bool = false, updateVersion: String? = nil,
        lastSync: Date?
    ) -> String {
        MenuBarTooltip.text(isSyncing: syncing, isCloning: cloning, progress: progress, attentionCount: attention, needsFix: needsFix, updateVersion: updateVersion, lastSync: lastSync, now: now)
    }

    func testSaysWhenTheLastSyncWas() {
        XCTAssertEqual(text(lastSync: now.addingTimeInterval(-240)), "Repo Sync: synced 4 min ago")
        XCTAssertEqual(text(lastSync: now.addingTimeInterval(-10)), "Repo Sync: synced just now")
    }

    func testAnUpdateWaitingIsNamedWhenNothingElseNeedsSaying() {
        XCTAssertEqual(text(updateVersion: "1.2.1", lastSync: now), "Repo Sync: 1.2.1 is available")
        XCTAssertEqual(text(attention: 2, needsFix: true, updateVersion: "1.2.1", lastSync: now), "Repo Sync: 2 repos need attention")
        XCTAssertEqual(text(needsFix: true, updateVersion: "1.2.1", lastSync: now), "Repo Sync: needs attention")
        XCTAssertEqual(text(syncing: true, updateVersion: "1.2.1", lastSync: now), "Repo Sync: syncing")
    }

    func testNeverSyncedIsJustTheName() {
        XCTAssertEqual(text(lastSync: nil), "Repo Sync")
    }

    func testCountsReposThatNeedAttention() {
        XCTAssertEqual(text(attention: 2, lastSync: now), "Repo Sync: 2 repos need attention")
        XCTAssertEqual(text(attention: 1, lastSync: now), "Repo Sync: 1 repo needs attention")
    }

    func testAProblemWithNoReposStillSaysSo() {
        XCTAssertEqual(text(needsFix: true, lastSync: now), "Repo Sync: needs attention")
    }

    func testCloningShowsProgressAndWinsOverTheRest() {
        XCTAssertEqual(text(cloning: true, progress: (21, 74), attention: 2, lastSync: now), "Repo Sync: cloning 21 of 74")
        XCTAssertEqual(text(cloning: true, progress: (0, 0), lastSync: now.addingTimeInterval(-240)), "Repo Sync: synced 4 min ago")
    }

    func testASyncInProgressSaysSoInsteadOfTheLastAge() {
        XCTAssertEqual(text(syncing: true, lastSync: now.addingTimeInterval(-240)), "Repo Sync: syncing")
        XCTAssertEqual(text(syncing: true, cloning: true, progress: (3, 10), lastSync: now), "Repo Sync: cloning 3 of 10")
    }

    func testAnUnchangedTooltipIsNotAssignedAgain() {
        XCTAssertNil(MenuBarTooltip.change(current: "Repo Sync: syncing", new: "Repo Sync: syncing"))
        XCTAssertEqual(MenuBarTooltip.change(current: "Repo Sync: syncing", new: "Repo Sync: synced just now"), "Repo Sync: synced just now")
        XCTAssertEqual(MenuBarTooltip.change(current: nil, new: "Repo Sync"), "Repo Sync")
    }

    func testTheAgeFollowsRelativeTimeWithoutItsWording() {
        for seconds in [5.0, 240, 7200, 200_000] {
            let date = now.addingTimeInterval(-seconds)
            XCTAssertEqual(text(lastSync: date), "Repo Sync: synced " + RelativeTime.ago(date, now: now).lowercased())
        }
    }
}
