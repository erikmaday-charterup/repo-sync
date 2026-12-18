import XCTest
@testable import RepoSync

final class PullChangesTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private func later(_ seconds: TimeInterval) -> Date { now.addingTimeInterval(seconds) }

    private func baseline(_ read: [WatchedPull]) -> PullSnapshot {
        PullChanges.round(previous: nil, read: read, outcomes: [], me: "you", now: now).snapshot
    }

    private var waitingSnapshot: PullSnapshot { baseline([PullSamples.pull()]) }
    private var readySnapshot: PullSnapshot { baseline([PullSamples.pull(decision: .approved)]) }

    private func round(
        after previous: PullSnapshot?, read: [WatchedPull], outcomes: [PullOutcome] = [], at time: TimeInterval = 180
    ) -> PullRoundResult {
        PullChanges.round(previous: previous, read: read, outcomes: outcomes, me: "you", now: later(time))
    }

    private func theirs(
        id: String = "PR_2", head: String = "aaa", requestedDirectly: Bool = false, askedOfYou: Bool = false, yourReviewCommit: String? = nil
    ) -> WatchedPull {
        PullSamples.pull(
            id: id, repo: "api", number: 12, title: "Retry webhooks", author: "dana", head: head, headAuthor: "dana",
            requestedDirectly: requestedDirectly, askedOfYou: askedOfYou, yourReviewCommit: yourReviewCommit
        )
    }

    // MARK: Baseline

    func testNoPreviousSnapshotIsSilent() {
        let result = PullChanges.round(previous: nil, read: [PullSamples.pull(decision: .approved)], outcomes: [], me: "you", now: now)
        XCTAssertEqual(result.notices, [])
        XCTAssertNil(result.snapshot.pulls["PR_1"]?.updated)
        XCTAssertEqual(result.snapshot.pulls["PR_1"]?.notified, [.readyToMerge])
    }

    func testBaselineRecordsTheRoundAndOwesNoPushNotice() {
        let review = WatchedPull.Review(id: "R_1", author: "dana", isNewReview: true, requestsChanges: false)
        let result = PullChanges.round(previous: nil, read: [PullSamples.pull(reviews: [review])], outcomes: [], me: "you", now: now)
        let memory = result.snapshot.pulls["PR_1"]
        XCTAssertEqual(result.snapshot.version, PullSnapshot.version)
        XCTAssertEqual(result.snapshot.login, "you")
        XCTAssertEqual(memory?.headSeen, now)
        XCTAssertEqual(memory?.commitsNotified, true)
        XCTAssertEqual(memory?.seenReviews, ["R_1"])
        XCTAssertEqual(result.needsOutcomes, [])
    }

    func testOldSnapshotVersionIsSilent() {
        var old = waitingSnapshot
        old.version = 0
        let result = round(after: old, read: [PullSamples.pull(decision: .approved), theirs(requestedDirectly: true)])
        XCTAssertEqual(result.notices, [])
        XCTAssertEqual(result.snapshot.version, PullSnapshot.version)
        XCTAssertEqual(result.snapshot.pulls["PR_1"]?.notified, [.readyToMerge])
        XCTAssertNil(result.snapshot.pulls["PR_1"]?.updated)
    }

    // MARK: Once per state per head

    func testYourPRBecomingReadyNotifiesOnce() {
        let first = round(after: waitingSnapshot, read: [PullSamples.pull(decision: .approved)])
        XCTAssertEqual(first.notices.map(\.kind), [.readyToMerge])
        XCTAssertEqual(first.notices.first?.title, "Ready to merge")
        XCTAssertEqual(first.notices.first?.body, "acme-web #38: Keep emails out of log lines")
        XCTAssertEqual(first.notices.first?.url, URL(string: "https://github.com/acme/acme-web/pull/38"))
        XCTAssertEqual(first.notices.first?.pullID, "PR_1")
        XCTAssertEqual(first.snapshot.pulls["PR_1"]?.updated, later(180))
        let again = round(after: first.snapshot, read: [PullSamples.pull(decision: .approved)], at: 360)
        XCTAssertEqual(again.notices, [])
        XCTAssertEqual(again.snapshot.pulls["PR_1"]?.updated, later(180))
    }

    func testReadyAgainOnTheSameHeadDoesNotNotify() {
        let ready = round(after: waitingSnapshot, read: [PullSamples.pull(decision: .approved)])
        let dismissed = round(after: ready.snapshot, read: [PullSamples.pull()], at: 360)
        XCTAssertEqual(dismissed.notices, [])
        let approvedAgain = round(after: dismissed.snapshot, read: [PullSamples.pull(decision: .approved)], at: 540)
        XCTAssertEqual(approvedAgain.notices, [])
    }

    func testApprovedWithChecksRunningWaitsThenNotifiesOnceWhenReady() {
        let firstRun = baseline([PullSamples.pull(checks: .pending)])
        let running = round(after: firstRun, read: [PullSamples.pull(checks: .pending, decision: .approved)])
        XCTAssertEqual(running.notices, [])
        XCTAssertEqual(running.snapshot.pulls["PR_1"]?.state, .waiting)
        let ready = round(after: running.snapshot, read: [PullSamples.pull(checks: .success, decision: .approved)], at: 360)
        XCTAssertEqual(ready.notices.map(\.kind), [.readyToMerge])
        let again = round(after: ready.snapshot, read: [PullSamples.pull(checks: .success, decision: .approved)], at: 540)
        XCTAssertEqual(again.notices, [])
    }

    func testChecksStartingOnANewHeadAfterReadyWaitsForTheResult() {
        let running = round(after: readySnapshot, read: [PullSamples.pull(head: "bbb", checks: .pending, decision: .approved)])
        XCTAssertEqual(running.notices, [])
        XCTAssertEqual(running.snapshot.pulls["PR_1"]?.state, .waiting)
    }

    func testChangesRequestedNamesTheReviewer() {
        let pull = PullSamples.pull(decision: nil, opinions: ["dana": .changesRequested])
        let result = round(after: waitingSnapshot, read: [pull])
        XCTAssertEqual(result.notices.map(\.kind), [.changesRequested(by: "dana")])
        XCTAssertEqual(result.notices.first?.title, "Changes requested by dana")
    }

    func testChangesRequestedNamesTheFirstReviewerAlphabetically() {
        let pull = PullSamples.pull(decision: nil, opinions: ["sam": .changesRequested, "lee": .approved, "dana": .changesRequested])
        let result = round(after: waitingSnapshot, read: [pull])
        XCTAssertEqual(result.notices.map(\.kind), [.changesRequested(by: "dana")])
    }

    func testChangesRequestedFromTheDecisionAloneHasNoName() {
        let result = round(after: waitingSnapshot, read: [PullSamples.pull(decision: .changesRequested)])
        XCTAssertEqual(result.notices.map(\.kind), [.changesRequested(by: nil)])
        XCTAssertEqual(result.notices.first?.title, "Changes requested")
    }

    func testChecksFailedOnceThenAgainOnNewHead() {
        let failed = round(after: waitingSnapshot, read: [PullSamples.pull(checks: .failure)])
        XCTAssertEqual(failed.notices.map(\.kind), [.checksFailed])
        XCTAssertEqual(failed.notices.first?.title, "Checks failed")

        let rerun = round(after: failed.snapshot, read: [PullSamples.pull(checks: .pending)], at: 360)
        XCTAssertEqual(rerun.notices, [])
        XCTAssertEqual(rerun.snapshot.pulls["PR_1"]?.state, .checksFailed)
        XCTAssertEqual(rerun.snapshot.pulls["PR_1"]?.checks, .failure)

        let failedAgain = round(after: rerun.snapshot, read: [PullSamples.pull(checks: .failure)], at: 540)
        XCTAssertEqual(failedAgain.notices, [])

        let pushed = round(after: failedAgain.snapshot, read: [PullSamples.pull(head: "bbb", checks: .pending)], at: 720)
        XCTAssertEqual(pushed.notices, [])
        XCTAssertEqual(pushed.snapshot.pulls["PR_1"]?.state, .waiting)

        let newHeadFails = round(after: pushed.snapshot, read: [PullSamples.pull(head: "bbb", checks: .failure)], at: 900)
        XCTAssertEqual(newHeadFails.notices.map(\.kind), [.checksFailed])
    }

    func testChecksFailingOnANewHeadSeenAlreadyFailedNotifies() {
        let failed = round(after: waitingSnapshot, read: [PullSamples.pull(checks: .failure)])
        let pushedAndFailed = round(after: failed.snapshot, read: [PullSamples.pull(head: "bbb", checks: .failure)], at: 360)
        XCTAssertEqual(pushedAndFailed.notices.map(\.kind), [.checksFailed])
        let again = round(after: pushedAndFailed.snapshot, read: [PullSamples.pull(head: "bbb", checks: .failure)], at: 540)
        XCTAssertEqual(again.notices, [])
    }

    func testChangesRequestedStayingAcrossAPushDoesNotNotifyAgain() {
        let requested = round(after: waitingSnapshot, read: [PullSamples.pull(decision: .changesRequested)])
        XCTAssertEqual(requested.notices.map(\.kind), [.changesRequested(by: nil)])
        let pushed = round(after: requested.snapshot, read: [PullSamples.pull(head: "bbb", decision: .changesRequested)], at: 360)
        XCTAssertEqual(pushed.notices, [])
        XCTAssertEqual(pushed.snapshot.pulls["PR_1"]?.notified, [.changesRequested])
    }

    func testConflictRecomputeDoesNotNotifyTwice() {
        let conflict = round(after: waitingSnapshot, read: [PullSamples.pull(mergeable: .conflicting)])
        XCTAssertEqual(conflict.notices.map(\.kind), [.mergeConflict])
        XCTAssertEqual(conflict.notices.first?.title, "Merge conflict")

        let recomputing = round(after: conflict.snapshot, read: [PullSamples.pull(mergeable: .unknown)], at: 360)
        XCTAssertEqual(recomputing.notices, [])
        XCTAssertEqual(recomputing.snapshot.pulls["PR_1"]?.state, .mergeConflict)
        XCTAssertEqual(recomputing.snapshot.pulls["PR_1"]?.mergeable, .conflicting)

        let stillConflicting = round(after: recomputing.snapshot, read: [PullSamples.pull(mergeable: .conflicting)], at: 540)
        XCTAssertEqual(stillConflicting.notices, [])
    }

    private func changes(_ id: String, by author: String) -> WatchedPull.Review {
        WatchedPull.Review(id: id, author: author, isNewReview: false, requestsChanges: true)
    }

    func testChangesRequestedAgainAfterAPushNotifies() {
        let first = [changes("R1", by: "dana")]
        let requested = round(after: waitingSnapshot, read: [PullSamples.pull(decision: .changesRequested, opinions: ["dana": .changesRequested], reviews: first)])
        XCTAssertEqual(requested.notices.map(\.kind), [.changesRequested(by: "dana")])

        let pushed = round(
            after: requested.snapshot, read: [PullSamples.pull(head: "bbb", decision: .changesRequested, opinions: ["dana": .changesRequested], reviews: first)], at: 360
        )
        XCTAssertEqual(pushed.notices, [])

        let again = [PullSamples.pull(
            head: "bbb", decision: .changesRequested, opinions: ["dana": .changesRequested, "lee": .changesRequested],
            reviews: first + [changes("R2", by: "lee")]
        )]
        let requestedAgain = round(after: pushed.snapshot, read: again, at: 540)
        XCTAssertEqual(requestedAgain.notices.map(\.kind), [.changesRequested(by: "lee")])
        XCTAssertEqual(requestedAgain.notices.first?.title, "Changes requested by lee")
        XCTAssertEqual(requestedAgain.snapshot.pulls["PR_1"]?.updated, later(540))

        let same = round(after: requestedAgain.snapshot, read: again, at: 720)
        XCTAssertEqual(same.notices, [])
    }

    func testASecondReviewerRequestingChangesOnTheSameHeadNotifiesOnce() {
        let first = [changes("R1", by: "dana")]
        let requested = round(after: waitingSnapshot, read: [PullSamples.pull(decision: .changesRequested, opinions: ["dana": .changesRequested], reviews: first)])
        XCTAssertEqual(requested.notices.map(\.kind), [.changesRequested(by: "dana")])

        let second = [PullSamples.pull(
            decision: .changesRequested, opinions: ["dana": .changesRequested, "sam": .changesRequested], reviews: first + [changes("R2", by: "sam")]
        )]
        let secondResult = round(after: requested.snapshot, read: second, at: 360)
        XCTAssertEqual(secondResult.notices.map(\.kind), [.changesRequested(by: "sam")])
        XCTAssertEqual(round(after: secondResult.snapshot, read: second, at: 540).notices, [])
    }

    func testChangesRequestedReviewsAlreadyThereAtTheBaselineStaySilent() {
        let pull = PullSamples.pull(decision: .changesRequested, opinions: ["dana": .changesRequested], reviews: [changes("R1", by: "dana")])
        let start = baseline([pull])
        XCTAssertEqual(round(after: start, read: [pull]).notices, [])
    }

    func testYourNewPRWithChangesRequestedStaysSilent() {
        let pull = PullSamples.pull(decision: .changesRequested, opinions: ["dana": .changesRequested], reviews: [changes("R1", by: "dana")])
        XCTAssertEqual(round(after: baseline([]), read: [pull]).notices, [])
    }

    func testANewChangesRequestNamesItsReviewerWhenTheStateChangesToo() {
        let pull = PullSamples.pull(decision: .changesRequested, opinions: ["dana": .changesRequested, "sam": .changesRequested], reviews: [changes("R2", by: "sam")])
        XCTAssertEqual(round(after: waitingSnapshot, read: [pull]).notices.map(\.kind), [.changesRequested(by: "sam")])
    }

    // MARK: Settling after a push

    func testNoChecksRightAfterAPushWaitsARound() {
        let pushed = round(after: readySnapshot, read: [PullSamples.pull(head: "bbb", checks: .none, decision: .approved)])
        XCTAssertEqual(pushed.notices, [])
        XCTAssertEqual(pushed.snapshot.pulls["PR_1"]?.state, .waiting)
        let next = round(after: pushed.snapshot, read: [PullSamples.pull(head: "bbb", checks: .none, decision: .approved)], at: 360)
        XCTAssertEqual(next.notices.map(\.kind), [.readyToMerge])
    }

    func testMergeabilityIsNotCarriedToANewHead() {
        let conflict = round(after: waitingSnapshot, read: [PullSamples.pull(mergeable: .conflicting)])
        let pushed = round(after: conflict.snapshot, read: [PullSamples.pull(head: "bbb", mergeable: .unknown)], at: 360)
        XCTAssertEqual(pushed.snapshot.pulls["PR_1"]?.mergeable, .unknown)
        XCTAssertEqual(pushed.snapshot.pulls["PR_1"]?.state, .waiting)
    }

    func testUnknownMergeableAfterAPushThenConflictNotifiesOnlyTheConflict() {
        let pushed = round(after: readySnapshot, read: [PullSamples.pull(head: "bbb", checks: .success, mergeable: .unknown, decision: .approved)])
        XCTAssertEqual(pushed.notices, [])
        XCTAssertEqual(pushed.snapshot.pulls["PR_1"]?.mergeable, .unknown)
        let conflict = round(after: pushed.snapshot, read: [PullSamples.pull(head: "bbb", checks: .success, mergeable: .conflicting, decision: .approved)], at: 360)
        XCTAssertEqual(conflict.notices.map(\.kind), [.mergeConflict])
    }

    // MARK: Head bookkeeping

    func testHeadSeenMovesOnlyWithTheHead() {
        let same = round(after: waitingSnapshot, read: [PullSamples.pull()])
        XCTAssertEqual(same.snapshot.pulls["PR_1"]?.headSeen, now)
        let moved = round(after: same.snapshot, read: [PullSamples.pull(head: "bbb")], at: 360)
        XCTAssertEqual(moved.snapshot.pulls["PR_1"]?.head, "bbb")
        XCTAssertEqual(moved.snapshot.pulls["PR_1"]?.headSeen, later(360))
    }

    func testSeenReviewsFollowTheRead() {
        let review = WatchedPull.Review(id: "R_9", author: "dana", isNewReview: false, requestsChanges: false)
        let result = round(after: waitingSnapshot, read: [PullSamples.pull(reviews: [review])])
        XCTAssertEqual(result.snapshot.pulls["PR_1"]?.seenReviews, ["R_9"])
    }

    // MARK: Review requests

    func testNewDirectRequestNotifies() {
        let result = round(after: waitingSnapshot, read: [PullSamples.pull(), theirs(requestedDirectly: true)])
        XCTAssertEqual(result.notices.map(\.kind), [.reviewRequested])
        XCTAssertEqual(result.notices.first?.title, "Review requested")
        XCTAssertEqual(result.notices.first?.body, "api #12: Retry webhooks")
        XCTAssertEqual(result.snapshot.pulls["PR_2"]?.notified, [.reviewRequested])
        XCTAssertEqual(result.snapshot.pulls["PR_2"]?.updated, later(180))
    }

    func testRequestedAgainAfterReviewNotifies() {
        let requested = baseline([theirs(requestedDirectly: true)])
        let reviewed = round(after: requested, read: [theirs(yourReviewCommit: "aaa")])
        XCTAssertEqual(reviewed.notices, [])
        let again = round(after: reviewed.snapshot, read: [theirs(requestedDirectly: true, yourReviewCommit: "aaa")], at: 360)
        XCTAssertEqual(again.notices.map(\.kind), [.reviewRequested])
        let stillRequested = round(after: again.snapshot, read: [theirs(requestedDirectly: true, yourReviewCommit: "aaa")], at: 540)
        XCTAssertEqual(stillRequested.notices, [])
    }

    func testTeamOnlyRequestNeverNotifies() {
        let result = round(after: waitingSnapshot, read: [PullSamples.pull(), theirs(askedOfYou: true)])
        XCTAssertEqual(result.notices, [])
        XCTAssertEqual(result.snapshot.pulls["PR_2"]?.state, .teamReview)
    }

    func testTeamRequestBecomingDirectNotifies() {
        let team = baseline([theirs(askedOfYou: true)])
        let direct = round(after: team, read: [theirs(requestedDirectly: true, askedOfYou: true)])
        XCTAssertEqual(direct.notices.map(\.kind), [.reviewRequested])
    }

    // MARK: New PRs

    func testYourNewPRDoesNotNotify() {
        let result = round(after: baseline([]), read: [PullSamples.pull(checks: .failure)])
        XCTAssertEqual(result.notices, [])
        XCTAssertEqual(result.snapshot.pulls["PR_1"]?.notified, [.checksFailed])
        XCTAssertEqual(result.snapshot.pulls["PR_1"]?.commitsNotified, true)
        XCTAssertEqual(result.snapshot.pulls["PR_1"]?.headSeen, later(180))
        XCTAssertNil(result.snapshot.pulls["PR_1"]?.updated)
    }

    func testNewlyReviewedPRDoesNotNotify() {
        let result = round(after: baseline([]), read: [theirs(yourReviewCommit: "aaa")])
        XCTAssertEqual(result.notices, [])
        XCTAssertEqual(result.snapshot.pulls["PR_2"]?.state, .reviewed)
    }

    func testNoticesComeInPullOrder() {
        let previous = baseline([PullSamples.pull(id: "PR_3"), PullSamples.pull(id: "PR_1")])
        let read = [PullSamples.pull(id: "PR_3", checks: .failure), theirs(id: "PR_2", requestedDirectly: true), PullSamples.pull(id: "PR_1", decision: .approved)]
        let result = round(after: previous, read: read)
        XCTAssertEqual(result.notices.map(\.pullID), ["PR_1", "PR_2", "PR_3"])
        XCTAssertEqual(result.notices.map(\.kind), [.readyToMerge, .reviewRequested, .checksFailed])
    }

    // MARK: Dropped PRs

    func testYourPRDroppingOutAsksForOutcome() {
        let result = round(after: readySnapshot, read: [])
        XCTAssertEqual(result.needsOutcomes, ["PR_1"])
        XCTAssertEqual(result.snapshot.pulls["PR_1"], readySnapshot.pulls["PR_1"])
        XCTAssertEqual(result.notices, [])
    }

    func testMergedBySomeoneElseNotifies() {
        let result = round(after: readySnapshot, read: [], outcomes: [PullOutcome(id: "PR_1", state: .merged(by: "dana"), byBot: false)])
        XCTAssertEqual(result.notices.map(\.kind), [.merged(by: "dana")])
        XCTAssertEqual(result.notices.first?.title, "Merged by dana")
        XCTAssertEqual(result.notices.first?.body, "acme-web #38: Keep emails out of log lines")
        XCTAssertNil(result.snapshot.pulls["PR_1"])
        XCTAssertEqual(result.needsOutcomes, [])
    }

    func testClosedBySomeoneElseNotifies() {
        let result = round(after: readySnapshot, read: [], outcomes: [PullOutcome(id: "PR_1", state: .closed(by: "lee"), byBot: false)])
        XCTAssertEqual(result.notices.map(\.kind), [.closed(by: "lee")])
        XCTAssertEqual(result.notices.first?.title, "Closed by lee")
        XCTAssertNil(result.snapshot.pulls["PR_1"])
    }

    func testYourOwnMergeIsSilent() {
        let result = round(after: readySnapshot, read: [], outcomes: [PullOutcome(id: "PR_1", state: .merged(by: "You"), byBot: false)])
        XCTAssertEqual(result.notices, [])
        XCTAssertNil(result.snapshot.pulls["PR_1"])
    }

    func testBotMergeIsSilent() {
        let result = round(after: readySnapshot, read: [], outcomes: [PullOutcome(id: "PR_1", state: .merged(by: "merge-queue"), byBot: true)])
        XCTAssertEqual(result.notices, [])
        XCTAssertNil(result.snapshot.pulls["PR_1"])
    }

    func testMergeWithNoKnownActorIsSilent() {
        let result = round(after: readySnapshot, read: [], outcomes: [PullOutcome(id: "PR_1", state: .merged(by: ""), byBot: false)])
        XCTAssertEqual(result.notices, [])
        XCTAssertNil(result.snapshot.pulls["PR_1"])
    }

    func testStillOpenKeepsMemory() {
        let result = round(after: readySnapshot, read: [], outcomes: [PullOutcome(id: "PR_1", state: .open, byBot: false)])
        XCTAssertEqual(result.notices, [])
        XCTAssertEqual(result.snapshot.pulls["PR_1"], readySnapshot.pulls["PR_1"])
        XCTAssertEqual(result.needsOutcomes, [])
    }

    func testMissingOutcomeKeepsMemory() {
        let previous = baseline([PullSamples.pull(id: "PR_1"), PullSamples.pull(id: "PR_3")])
        let result = round(after: previous, read: [], outcomes: [PullOutcome(id: "PR_3", state: .merged(by: "you"), byBot: false)])
        XCTAssertEqual(result.snapshot.pulls["PR_1"], previous.pulls["PR_1"])
        XCTAssertNil(result.snapshot.pulls["PR_3"])
        XCTAssertEqual(result.needsOutcomes, [])
    }

    func testOthersPRDroppingOutIsRemovedSilently() {
        let previous = baseline([theirs(requestedDirectly: true)])
        let result = round(after: previous, read: [])
        XCTAssertNil(result.snapshot.pulls["PR_2"])
        XCTAssertEqual(result.needsOutcomes, [])
        XCTAssertEqual(result.notices, [])
    }

    func testSetAsideCarriesOver() {
        var previous = waitingSnapshot
        previous.setAside = ["PR_1": SetAside(state: .waiting, head: "aaa")]
        let result = round(after: previous, read: [PullSamples.pull()])
        XCTAssertEqual(result.snapshot.setAside, previous.setAside)
    }

    // MARK: Copy

    func testNoticeTitles() {
        XCTAssertEqual(PullNoticeCopy.title(.newReview(from: "dana")), "New review from dana")
        XCTAssertEqual(PullNoticeCopy.title(.commitsSinceYourReview), "New commits since your review")
        XCTAssertEqual(PullNoticeCopy.title(.commitsFrom("dana")), "New commits from dana")
    }
}
