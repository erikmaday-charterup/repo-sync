import XCTest
@testable import RepoSync

final class PullBoardTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func memory(_ pull: WatchedPull, state: PullState, updated: Date? = nil, missingSince: Date? = nil) -> PullMemory {
        PullMemory(
            pull: pull, state: state, checks: pull.checks, mergeable: pull.mergeable, notified: [], head: pull.headSHA,
            headSeen: now, commitsNotified: true, seenReviews: [], updated: updated, missingSince: missingSince
        )
    }

    private func snapshot(_ entries: [(WatchedPull, PullState)], setAside: [String: SetAside] = [:], updated: Date? = nil, missing: Set<String> = []) -> PullSnapshot {
        var pulls: [String: PullMemory] = [:]
        for (pull, state) in entries {
            pulls[pull.id] = memory(pull, state: state, updated: updated, missingSince: missing.contains(pull.id) ? now : nil)
        }
        return PullSnapshot(version: PullSnapshot.version, login: "you", owners: ["acme"], pulls: pulls, setAside: setAside)
    }

    private func pull(_ id: String, number: Int = 1, updatedAt: TimeInterval = 0) -> WatchedPull {
        PullSamples.pull(id: id, number: number, updatedAt: now.addingTimeInterval(updatedAt))
    }

    private var mixed: [(WatchedPull, PullState)] {
        [(pull("a"), .reviewRequested), (pull("b"), .checksFailed), (pull("c"), .readyToMerge),
         (pull("d"), .waiting), (pull("e"), .teamReview), (pull("f"), .draft)]
    }

    func testGroupsAndCounts() {
        let board = PullBoard.make(snapshot(mixed), me: "you", now: now)
        XCTAssertEqual(board.groups[.needsYou]?.count, 2)
        XCTAssertEqual(board.groups[.readyToMerge]?.count, 1)
        XCTAssertEqual(board.groups[.waiting]?.count, 1)
        XCTAssertEqual(board.groups[.teamReview]?.count, 1)
        XCTAssertEqual(board.groups[.drafts]?.count, 1)
        XCTAssertEqual(board.groups[.setAside], [])
        XCTAssertEqual(board.count, 3)
        XCTAssertEqual(board.moreOpen, 3)
    }

    func testSetAsideLeavesNeedsYou() {
        let aside = ["a": SetAside(state: .reviewRequested, head: "aaa")]
        let board = PullBoard.make(snapshot(mixed, setAside: aside), me: "you", now: now)
        XCTAssertEqual(board.groups[.needsYou]?.map(\.id), ["b"])
        XCTAssertEqual(board.groups[.setAside]?.map(\.id), ["a"])
        XCTAssertEqual(board.count, 2)
        XCTAssertEqual(board.moreOpen, 4)
    }

    func testMissingPullIsHidden() {
        let board = PullBoard.make(snapshot(mixed, missing: ["a", "d"]), me: "you", now: now)
        XCTAssertEqual(board.groups[.needsYou]?.map(\.id), ["b"])
        XCTAssertEqual(board.groups[.waiting], [])
        XCTAssertEqual(board.count, 2)
        XCTAssertEqual(board.moreOpen, 2)
    }

    func testNewestActivityFirstTiesById() {
        let entries: [(WatchedPull, PullState)] = [
            (pull("a", updatedAt: -100), .checksFailed), (pull("c", updatedAt: -10), .checksFailed),
            (pull("b", updatedAt: -10), .checksFailed), (pull("d", updatedAt: 0), .checksFailed),
        ]
        let board = PullBoard.make(snapshot(entries), me: "you", now: now)
        XCTAssertEqual(board.groups[.needsYou]?.map(\.id), ["d", "b", "c", "a"])
    }

    func testUpdatedMarkOnlyFor24Hours() {
        let fresh = PullBoard.make(snapshot(mixed, updated: now.addingTimeInterval(-86_399)), me: "you", now: now)
        XCTAssertEqual(fresh.groups[.needsYou]?.first?.updated, now.addingTimeInterval(-86_399))
        let stale = PullBoard.make(snapshot(mixed, updated: now.addingTimeInterval(-86_400)), me: "you", now: now)
        XCTAssertNil(stale.groups[.needsYou]?.first?.updated)
    }

    func testRowFields() {
        let source = PullSamples.pull(id: "x", author: "dana", updatedAt: now.addingTimeInterval(-5))
        let row = PullBoard.make(snapshot([(source, .reviewRequested)]), me: "you", now: now).groups[.needsYou]?.first
        XCTAssertEqual(row?.repo, "acme-web")
        XCTAssertEqual(row?.author, "dana")
        XCTAssertEqual(row?.state, .reviewRequested)
        XCTAssertEqual(row?.lastActivity, now.addingTimeInterval(-5))
        XCTAssertEqual(row?.url, source.url)
    }

    func testEmpty() {
        XCTAssertEqual(PullBoard.empty.count, 0)
        XCTAssertEqual(PullBoard.empty.moreOpen, 0)
        XCTAssertEqual(Set(PullBoard.empty.groups.keys), Set(PullGroup.allCases))
        XCTAssertTrue(PullBoard.empty.groups.values.allSatisfy(\.isEmpty))
    }
}
