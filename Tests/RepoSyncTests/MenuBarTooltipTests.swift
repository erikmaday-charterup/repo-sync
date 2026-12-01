import XCTest
@testable import RepoSync

final class MenuBarTooltipTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_000_000)

    private func text(
        cloning: Bool = false, progress: (done: Int, total: Int) = (0, 0), attention: Int = 0, needsFix: Bool = false, lastSync: Date?
    ) -> String {
        MenuBarTooltip.text(isCloning: cloning, progress: progress, attentionCount: attention, needsFix: needsFix, lastSync: lastSync, now: now)
    }

    func testSaysWhenTheLastSyncWas() {
        XCTAssertEqual(text(lastSync: now.addingTimeInterval(-240)), "Repo Sync: synced 4 min ago")
        XCTAssertEqual(text(lastSync: now.addingTimeInterval(-10)), "Repo Sync: synced just now")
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
        XCTAssertEqual(text(cloning: true, progress: (21, 74), attention: 2, lastSync: now), "Cloning 21 of 74")
        XCTAssertEqual(text(cloning: true, progress: (0, 0), lastSync: now.addingTimeInterval(-240)), "Repo Sync: synced 4 min ago")
    }
}
