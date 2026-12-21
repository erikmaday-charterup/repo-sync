import XCTest
@testable import RepoSync

final class PullSetAsideTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private func later(_ seconds: TimeInterval) -> Date { now.addingTimeInterval(seconds) }

    private func round(after previous: PullSnapshot?, read: [WatchedPull], outcomes: [PullOutcome]? = nil, at time: TimeInterval = 180) -> PullRoundResult {
        PullChanges.round(previous: previous, read: read, searched: PullQuery.aliases, outcomes: outcomes, me: "you", owners: ["acme"], now: later(time))
    }

    private let requested = PullSamples.pull(decision: .changesRequested)
    private let theirs = PullSamples.pull(id: "PR_2", author: "dana", head: "bbb", headAuthor: "dana", yourReviewCommit: "aaa")

    private func review(_ id: String, by author: String, requestsChanges: Bool) -> WatchedPull.Review {
        WatchedPull.Review(id: id, author: author, isNewReview: !requestsChanges, requestsChanges: requestsChanges)
    }

    private var asideSnapshot: PullSnapshot {
        round(after: nil, read: [requested], at: 0).snapshot.settingAside(id: "PR_1")
    }

    func testSettingAsideRecordsStateAndHead() {
        let start = round(after: nil, read: [requested], at: 0).snapshot
        let aside = start.settingAside(id: "PR_1")
        XCTAssertEqual(aside.setAside, ["PR_1": SetAside(state: .changesRequested, head: "aaa")])
        XCTAssertEqual(aside.pulls, start.pulls)
        XCTAssertEqual(start.setAside, [:])
    }

    func testSettingAsideAnUnknownPRDoesNothing() {
        let start = round(after: nil, read: [requested], at: 0).snapshot
        XCTAssertEqual(start.settingAside(id: "PR_9"), start)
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
        let start = round(after: nil, read: [theirs], at: 0).snapshot.settingAside(id: "PR_2")
        let again = PullSamples.pull(id: "PR_2", author: "dana", head: "bbb", headAuthor: "dana", requestedDirectly: true, yourReviewCommit: "aaa")
        let result = round(after: start, read: [again])
        XCTAssertNil(result.snapshot.setAside["PR_2"])
        XCTAssertEqual(result.notices.map(\.kind), [.reviewRequested])
    }

    func testComesBackWithANewReview() {
        let commented = round(after: asideSnapshot, read: [PullSamples.pull(decision: .changesRequested, reviews: [review("R2", by: "sam", requestsChanges: false)])])
        XCTAssertEqual(commented.notices.map(\.kind), [.newReview(from: "sam")])
        XCTAssertNil(commented.snapshot.setAside["PR_1"])

        let changes = round(after: asideSnapshot, read: [PullSamples.pull(decision: .changesRequested, reviews: [review("R2", by: "lee", requestsChanges: true)])])
        XCTAssertEqual(changes.notices.map(\.kind), [.changesRequested(by: "lee")])
        XCTAssertNil(changes.snapshot.setAside["PR_1"])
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

        let theirsAside = round(after: nil, read: [theirs], at: 0).snapshot.settingAside(id: "PR_2")
        let missing = round(after: theirsAside, read: [])
        XCTAssertEqual(missing.snapshot.setAside["PR_2"], SetAside(state: .newCommits, head: "bbb"))
        let gone = round(after: missing.snapshot, read: [], at: 180 + PullChanges.missingGrace)
        XCTAssertEqual(gone.snapshot.setAside, [:])
        XCTAssertNil(gone.snapshot.pulls["PR_2"])
    }

    func testARequestedPRStaysSetAsideThroughAMissedRound() {
        let notified = round(after: round(after: nil, read: [], at: 0).snapshot, read: [theirs.requested()])
        XCTAssertEqual(notified.notices.map(\.kind), [.reviewRequested])
        let aside = notified.snapshot.settingAside(id: "PR_2")
        let missing = round(after: aside, read: [], at: 360)
        XCTAssertEqual(missing.snapshot.setAside["PR_2"], SetAside(state: .reviewRequested, head: "bbb"))
        XCTAssertEqual(missing.snapshot.pulls["PR_2"]?.updated, later(180))
        let back = round(after: missing.snapshot, read: [theirs.requested()], at: 540)
        XCTAssertEqual(back.notices, [])
        XCTAssertEqual(back.snapshot.setAside["PR_2"], SetAside(state: .reviewRequested, head: "bbb"))
        XCTAssertNil(back.snapshot.pulls["PR_2"]?.missingSince)
    }

    func testWaitingForTheOutcomeKeepsItSetAside() {
        let waiting = round(after: asideSnapshot, read: [])
        XCTAssertEqual(waiting.needsOutcomes, ["PR_1"])
        XCTAssertEqual(waiting.snapshot.setAside["PR_1"], SetAside(state: .changesRequested, head: "aaa"))
    }

    func testABaselineClearsSetAside() {
        let result = PullChanges.round(previous: asideSnapshot, read: [requested], searched: PullQuery.aliases, outcomes: nil, me: "other", owners: ["acme"], now: now)
        XCTAssertEqual(result.snapshot.setAside, [:])
    }
}

private extension WatchedPull {
    func requested() -> WatchedPull {
        PullSamples.pull(
            id: id, owner: owner, repo: repo, number: number, title: title, author: author, head: headSHA, headAuthor: headAuthor,
            requestedDirectly: true, yourReviewCommit: yourReviewCommit
        )
    }
}
