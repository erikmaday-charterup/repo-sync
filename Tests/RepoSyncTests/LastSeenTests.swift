import XCTest
@testable import RepoSync

final class LastSeenTests: XCTestCase {
    private let drive = "/Volumes/Drive/Code"

    func testReposThatSyncedFromAFolderThatIsMissingNowAreKept() {
        let kept = LastSeen.kept([], synced: ["/Users/me/Code/api", drive + "/tools"], missing: [RepoPaths.key(drive)])

        XCTAssertEqual(kept, [drive + "/tools"])
    }

    func testTheyStayWhileTheFolderIsMissingAndGoWhenItIsBack() {
        let first = LastSeen.kept([], synced: [drive + "/tools"], missing: [RepoPaths.key(drive)])
        let later = LastSeen.kept(first, synced: [], missing: [RepoPaths.key(drive.uppercased() + "/")])
        let back = LastSeen.kept(later, synced: [drive + "/tools"], missing: [])

        XCTAssertEqual(later, [drive + "/tools"])
        XCTAssertEqual(back, [])
    }
}
