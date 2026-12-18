import XCTest
@testable import RepoSync

final class PullSetAsideTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func round(after previous: PullSnapshot, read: [WatchedPull], outcomes: [PullOutcome] = []) -> PullRoundResult {
        PullChanges.round(previous: previous, read: read, outcomes: outcomes, me: "you", now: now.addingTimeInterval(180))
    }

    private let requested = PullSamples.pull(decision: .changesRequested)

    private var asideSnapshot: PullSnapshot {
        PullChanges.round(previous: nil, read: [requested], outcomes: [], me: "you", now: now).snapshot
            .settingAside(requested, state: .changesRequested)
    }

    func testSettingAsideRecordsStateAndHead() {
        let start = PullChanges.round(previous: nil, read: [requested], outcomes: [], me: "you", now: now).snapshot
        let aside = start.settingAside(requested, state: .changesRequested)
        XCTAssertEqual(aside.setAside, ["PR_1": SetAside(state: .changesRequested, head: "aaa")])
        XCTAssertEqual(aside.pulls, start.pulls)
        XCTAssertEqual(start.setAside, [:])
    }

    func testSetAsideStaysWhileNothingChanges() {
        let result = round(after: asideSnapshot, read: [requested])
        XCTAssertEqual(result.snapshot.setAside["PR_1"], SetAside(state: .changesRequested, head: "aaa"))
    }

    func testComesBackWhenStateChanges() {
        let result = round(after: asideSnapshot, read: [PullSamples.pull(checks: .failure, decision: .changesRequested)])
        XCTAssertNil(result.snapshot.setAside["PR_1"])
        XCTAssertEqual(result.notices.map(\.kind), [.checksFailed])
    }

    func testComesBackWhenHeadMoves() {
        let result = round(after: asideSnapshot, read: [PullSamples.pull(head: "bbb", decision: .changesRequested)])
        XCTAssertNil(result.snapshot.setAside["PR_1"])
        XCTAssertEqual(result.notices, [])
    }

    func testComesBackWhenRequestedAgain() {
        let theirs = PullSamples.pull(id: "PR_2", author: "dana", head: "bbb", headAuthor: "dana", yourReviewCommit: "aaa")
        let start = PullChanges.round(previous: nil, read: [theirs], outcomes: [], me: "you", now: now).snapshot
            .settingAside(theirs, state: .newCommits)
        let again = PullSamples.pull(id: "PR_2", author: "dana", head: "bbb", headAuthor: "dana", requestedDirectly: true, yourReviewCommit: "aaa")
        let result = round(after: start, read: [again])
        XCTAssertNil(result.snapshot.setAside["PR_2"])
        XCTAssertEqual(result.notices.map(\.kind), [.reviewRequested])
    }

    func testBringBackRemovesIt() {
        let aside = asideSnapshot
        XCTAssertEqual(aside.bringingBack("PR_1").setAside, [:])
        XCTAssertEqual(aside.bringingBack("PR_1").pulls, aside.pulls)
        XCTAssertEqual(aside.setAside.count, 1)
    }

    func testDroppedOutPRLeavesSetAside() {
        let merged = round(after: asideSnapshot, read: [], outcomes: [PullOutcome(id: "PR_1", state: .merged(by: "you"), byBot: false)])
        XCTAssertEqual(merged.snapshot.setAside, [:])

        let theirs = PullSamples.pull(id: "PR_2", author: "dana", head: "bbb", headAuthor: "dana", yourReviewCommit: "aaa")
        let theirsAside = PullChanges.round(previous: nil, read: [theirs], outcomes: [], me: "you", now: now).snapshot
            .settingAside(theirs, state: .newCommits)
        XCTAssertEqual(round(after: theirsAside, read: []).snapshot.setAside, [:])
    }

    func testWaitingForTheOutcomeKeepsItSetAside() {
        let waiting = round(after: asideSnapshot, read: [])
        XCTAssertEqual(waiting.needsOutcomes, ["PR_1"])
        XCTAssertEqual(waiting.snapshot.setAside["PR_1"], SetAside(state: .changesRequested, head: "aaa"))
    }

    func testABaselineClearsSetAside() {
        let result = PullChanges.round(previous: asideSnapshot, read: [requested], outcomes: [], me: "other", now: now)
        XCTAssertEqual(result.snapshot.setAside, [:])
    }
}
