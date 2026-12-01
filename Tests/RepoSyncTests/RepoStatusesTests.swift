import XCTest
@testable import RepoSync

final class RepoStatusesTests: XCTestCase {
    private let eng = "/Users/someone/Code/eng"
    private let revops = "/Users/someone/Code/revops"

    private func status(_ name: String, in folder: String, pulled: TimeInterval) -> RepoStatus {
        RepoStatus(name: name, path: "\(folder)/\(name)", outcome: .current, lastPulled: Date(timeIntervalSince1970: pulled))
    }

    private func repo(_ name: String, in folder: String, excluded: Bool = false) -> RepoRef {
        RepoRef(name: name, url: URL(fileURLWithPath: "\(folder)/\(name)"), owner: "org", folder: folder, excluded: excluded)
    }

    func testSameNamedReposInTwoFoldersKeepTheirOwnStatus() {
        let statuses = [status("docs", in: eng, pulled: 1), status("docs", in: revops, pulled: 2)]

        let byPath = RepoStatuses.byPath(statuses)

        XCTAssertEqual(byPath[RepoPaths.key("\(eng)/docs")]?.lastPulled, Date(timeIntervalSince1970: 1))
        XCTAssertEqual(byPath[RepoPaths.key("\(revops)/docs")]?.lastPulled, Date(timeIntervalSince1970: 2))
        XCTAssertEqual(byPath[RepoPaths.key("\(revops.uppercased())/DOCS")]?.lastPulled, Date(timeIntervalSince1970: 2))
    }

    func testStatusesSavedTwiceForOnePathDoNotTrap() {
        let statuses = [status("docs", in: eng, pulled: 1), status("docs", in: eng, pulled: 2)]

        XCTAssertEqual(RepoStatuses.byPath(statuses).count, 1)
    }

    func testPruningIsByPathSoASameNamedRepoElsewhereDoesNotKeepAGoneOne() {
        let statuses = [status("docs", in: eng, pulled: 1), status("docs", in: revops, pulled: 2)]

        let bothHere = RepoStatuses.pruned(statuses, keeping: [repo("docs", in: eng), repo("docs", in: revops)])
        let oneGone = RepoStatuses.pruned(statuses, keeping: [repo("docs", in: eng)])

        XCTAssertEqual(bothHere.map(\.path), ["\(eng)/docs", "\(revops)/docs"])
        XCTAssertEqual(oneGone.map(\.path), ["\(eng)/docs"])
    }

    func testSortingIsByNameThenPathAndIDsAreUnique() {
        let sorted = RepoStatuses.sorted([status("docs", in: revops, pulled: 2), status("api", in: revops, pulled: 3), status("docs", in: eng, pulled: 1)])

        XCTAssertEqual(sorted.map(\.path), ["\(revops)/api", "\(eng)/docs", "\(revops)/docs"])
        XCTAssertEqual(Set(sorted.map(\.id)).count, 3)
    }

    // A run where every repo failed to reach GitHub, like a lid closed mid-sync, is an attempt that didn't reach GitHub, not red news.
    func testARunIsUnreachableOnlyWhenEveryRepoCouldntReachGitHub() {
        let unreachable = RepoOutcome.failed(reason: SyncEngine.unreachableReason)
        XCTAssertTrue(RepoStatuses.allUnreachable([unreachable, unreachable]))
        XCTAssertFalse(RepoStatuses.allUnreachable([unreachable, .current]))
        XCTAssertFalse(RepoStatuses.allUnreachable([unreachable, .failed(reason: "GitHub refused access")]))
        XCTAssertFalse(RepoStatuses.allUnreachable([]))
    }
}
