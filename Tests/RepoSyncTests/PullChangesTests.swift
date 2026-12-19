import XCTest
@testable import RepoSync

final class PullChangesTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private func later(_ seconds: TimeInterval) -> Date { now.addingTimeInterval(seconds) }

    private func baseline(_ read: [WatchedPull]) -> PullSnapshot {
        PullChanges.round(previous: nil, read: read, searched: PullQuery.aliases, outcomes: nil, me: "you", owners: ["acme"], now: now).snapshot
    }

    private var waitingSnapshot: PullSnapshot { baseline([PullSamples.pull()]) }
    private var readySnapshot: PullSnapshot { baseline([PullSamples.pull(decision: .approved)]) }

    private func round(
        after previous: PullSnapshot?, read: [WatchedPull], outcomes: [PullOutcome]? = nil, at time: TimeInterval = 180
    ) -> PullRoundResult {
        PullChanges.round(previous: previous, read: read, searched: PullQuery.aliases, outcomes: outcomes, me: "you", owners: ["acme"], now: later(time))
    }

    private func theirs(
        id: String = "PR_2", head: String = "aaa", headAuthor: String? = "dana", reviews: [WatchedPull.Review] = [],
        requestedDirectly: Bool = false, askedOfYou: Bool = false, yourReviewCommit: String? = nil
    ) -> WatchedPull {
        PullSamples.pull(
            id: id, repo: "api", number: 12, title: "Retry webhooks", author: "dana", head: head, headAuthor: headAuthor,
            reviews: reviews, requestedDirectly: requestedDirectly, askedOfYou: askedOfYou, yourReviewCommit: yourReviewCommit
        )
    }

    // MARK: Baseline

    func testNoPreviousSnapshotIsSilent() {
        let result = PullChanges.round(previous: nil, read: [PullSamples.pull(decision: .approved)], searched: PullQuery.aliases, outcomes: nil, me: "you", owners: ["acme"], now: now)
        XCTAssertEqual(result.notices, [])
        XCTAssertNil(result.snapshot.pulls["PR_1"]?.updated)
        XCTAssertEqual(result.snapshot.pulls["PR_1"]?.notified, [.readyToMerge])
    }

    func testBaselineRecordsTheRoundAndOwesNoPushNotice() {
        let review = WatchedPull.Review(id: "R_1", author: "dana", isNewReview: true, requestsChanges: false)
        let result = PullChanges.round(previous: nil, read: [PullSamples.pull(reviews: [review])], searched: PullQuery.aliases, outcomes: nil, me: "you", owners: ["acme"], now: now)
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

    func testBaselineRecordsTheWatchedOwnersLowercased() {
        let result = PullChanges.round(previous: nil, read: [], searched: PullQuery.aliases, outcomes: nil, me: "you", owners: ["Acme", "initech"], now: now)
        XCTAssertEqual(result.snapshot.owners, ["acme", "initech"])
    }

    func testRequestsFromANewlyWatchedOwnerAreTakenInSilently() {
        let previous = baseline([])
        let fromNewOwner = PullSamples.pull(
            id: "PR_7", owner: "Initech", repo: "core-api", number: 7, author: "dana", headAuthor: "dana", requestedDirectly: true
        )
        let result = PullChanges.round(
            previous: previous, read: [fromNewOwner, theirs(requestedDirectly: true)], searched: PullQuery.aliases, outcomes: nil, me: "you", owners: ["acme", "initech"], now: later(180)
        )
        XCTAssertEqual(result.notices.map(\.pullID), ["PR_2"], "A new request in an owner already watched still notifies")
        XCTAssertEqual(result.snapshot.pulls["PR_7"]?.state, .reviewRequested)
        XCTAssertNil(result.snapshot.pulls["PR_7"]?.updated)
        XCTAssertEqual(result.snapshot.owners, ["acme", "initech"])

        let next = PullChanges.round(
            previous: result.snapshot, read: [fromNewOwner, theirs(requestedDirectly: true)], searched: PullQuery.aliases, outcomes: nil, me: "you", owners: ["acme", "initech"], now: later(360)
        )
        XCTAssertEqual(next.notices, [])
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

    func testAReviewSlidingBackIntoTheWindowStaysSeen() {
        let window = (1...5).map { comment("R\($0)", by: "dana") }
        let start = baseline([PullSamples.pull(reviews: window)])
        let slid = Array(window.dropFirst()) + [comment("R6", by: "sam")]
        let sixth = round(after: start, read: [PullSamples.pull(reviews: slid)])
        XCTAssertEqual(sixth.notices.map(\.kind), [.newReview(from: "sam")])
        let deleted = round(after: sixth.snapshot, read: [PullSamples.pull(reviews: window)], at: 360)
        XCTAssertEqual(deleted.notices, [])
        XCTAssertEqual(deleted.snapshot.pulls["PR_1"]?.seenReviews, ["R1", "R2", "R3", "R4", "R5", "R6"])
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

    func testStillOpenIsHiddenWithoutAskingAgainThenForgotten() {
        let open = round(after: readySnapshot, read: [], outcomes: [PullOutcome(id: "PR_1", state: .open, byBot: false)])
        XCTAssertEqual(open.notices, [])
        XCTAssertEqual(open.snapshot.pulls["PR_1"]?.missingSince, later(180))
        XCTAssertEqual(open.needsOutcomes, [])

        let next = round(after: open.snapshot, read: [], at: 360)
        XCTAssertEqual(next.needsOutcomes, [], "A pull request already missing isn't looked up again")
        XCTAssertEqual(next.snapshot.pulls["PR_1"]?.missingSince, later(180))
        let gone = round(after: next.snapshot, read: [], at: 180 + PullChanges.missingGrace)
        XCTAssertNil(gone.snapshot.pulls["PR_1"])
        XCTAssertEqual(gone.notices, [])
    }

    func testNoOutcomeIsHiddenLikeStillOpen() {
        let previous = baseline([PullSamples.pull(id: "PR_1"), PullSamples.pull(id: "PR_3")])
        let result = round(after: previous, read: [], outcomes: [PullOutcome(id: "PR_3", state: .merged(by: "you"), byBot: false)])
        XCTAssertEqual(result.snapshot.pulls["PR_1"]?.missingSince, later(180))
        XCTAssertNil(result.snapshot.pulls["PR_3"])
        XCTAssertEqual(result.needsOutcomes, [])
        XCTAssertEqual(round(after: previous, read: [], outcomes: []).snapshot.pulls["PR_1"]?.missingSince, later(180))
    }

    func testStillOpenInAnOwnerNoLongerWatchedIsDroppedAtOnce() {
        let result = PullChanges.round(
            previous: readySnapshot, read: [], searched: PullQuery.aliases, outcomes: [PullOutcome(id: "PR_1", state: .open, byBot: false)], me: "you", owners: ["initech"], now: later(180)
        )
        XCTAssertNil(result.snapshot.pulls["PR_1"])
        XCTAssertEqual(result.notices, [])
    }

    func testYourMissingPRBackInTheSearchIsShownAgain() {
        let open = round(after: readySnapshot, read: [], outcomes: [PullOutcome(id: "PR_1", state: .open, byBot: false)])
        let back = round(after: open.snapshot, read: [PullSamples.pull(decision: .approved)], at: 360)
        XCTAssertNil(back.snapshot.pulls["PR_1"]?.missingSince)
        XCTAssertEqual(back.notices, [])
    }

    func testOthersPRMissingIsKeptThenForgottenSilently() {
        let previous = baseline([theirs(requestedDirectly: true)])
        let missing = round(after: previous, read: [])
        XCTAssertEqual(missing.snapshot.pulls["PR_2"]?.missingSince, later(180))
        XCTAssertEqual(missing.needsOutcomes, [])
        XCTAssertEqual(missing.notices, [])
        let stillMissing = round(after: missing.snapshot, read: [], at: 180 + 1799)
        XCTAssertEqual(stillMissing.snapshot.pulls["PR_2"]?.missingSince, later(180))
        let gone = round(after: stillMissing.snapshot, read: [], at: 180 + PullChanges.missingGrace)
        XCTAssertNil(gone.snapshot.pulls["PR_2"])
        XCTAssertEqual(gone.notices, [])
    }

    func testOthersPRBackAfterAMissedRoundIsComparedAsBefore() {
        let requested = round(after: baseline([]), read: [theirs(requestedDirectly: true)])
        XCTAssertEqual(requested.notices.map(\.kind), [.reviewRequested])
        let missing = round(after: requested.snapshot, read: [], at: 360)
        XCTAssertEqual(missing.snapshot.pulls["PR_2"]?.updated, later(180))
        let back = round(after: missing.snapshot, read: [theirs(requestedDirectly: true)], at: 540)
        XCTAssertEqual(back.notices, [])
        XCTAssertNil(back.snapshot.pulls["PR_2"]?.missingSince)
        XCTAssertEqual(back.snapshot.pulls["PR_2"]?.updated, later(180))
    }

    func testOthersPRBackAfterTheGraceIsFirstSight() {
        let requested = round(after: baseline([]), read: [theirs(requestedDirectly: true)])
        let missing = round(after: requested.snapshot, read: [], at: 360)
        let gone = round(after: missing.snapshot, read: [], at: 360 + PullChanges.missingGrace)
        XCTAssertNil(gone.snapshot.pulls["PR_2"])
        let back = round(after: gone.snapshot, read: [theirs(requestedDirectly: true)], at: 360 + PullChanges.missingGrace + 180)
        XCTAssertEqual(back.notices.map(\.kind), [.reviewRequested])
    }

    func testAnUnansweredSearchKeepsWhatItFoundBefore() {
        let asked = PullSamples.pull(id: "PR_2", author: "dana", headAuthor: "dana", requestedDirectly: true, askedOfYou: true, foundIn: [PullQuery.askedAlias])
        let mine = PullSamples.pull(foundIn: [PullQuery.yoursAlias])
        let previous = baseline([asked, mine])
        let onlyReviewed: Set<String> = [PullQuery.reviewedAlias]
        let partial = PullChanges.round(previous: previous, read: [], searched: onlyReviewed, outcomes: nil, me: "you", owners: ["acme"], now: later(180))
        XCTAssertEqual(partial.snapshot.pulls, previous.pulls)
        XCTAssertEqual(partial.needsOutcomes, [], "Yours isn't looked up while its search went unanswered")
        let long = PullChanges.round(
            previous: partial.snapshot, read: [], searched: onlyReviewed, outcomes: nil, me: "you", owners: ["acme"], now: later(180 + PullChanges.missingGrace * 2)
        )
        XCTAssertEqual(long.snapshot.pulls, previous.pulls)

        let back = round(after: long.snapshot, read: [asked, mine], at: 180 + PullChanges.missingGrace * 3)
        XCTAssertEqual(back.notices, [])
    }

    func testAPullFoundInTwoSearchesIsMissingOnlyWhenAnAnsweredOneLacksIt() {
        let both = PullSamples.pull(id: "PR_2", author: "dana", headAuthor: "dana", foundIn: [PullQuery.askedAlias, PullQuery.reviewedAlias])
        let previous = baseline([both])
        let result = PullChanges.round(
            previous: previous, read: [], searched: [PullQuery.yoursAlias, PullQuery.reviewedAlias], outcomes: nil, me: "you", owners: ["acme"], now: later(180)
        )
        XCTAssertEqual(result.snapshot.pulls["PR_2"]?.missingSince, later(180))
    }

    func testMissingGrace() {
        XCTAssertEqual(PullChanges.missingGrace, 1800)
    }

    func testSetAsideCarriesOver() {
        var previous = waitingSnapshot
        previous.setAside = ["PR_1": SetAside(state: .waiting, head: "aaa")]
        let result = round(after: previous, read: [PullSamples.pull()])
        XCTAssertEqual(result.snapshot.setAside, previous.setAside)
    }

    func testLoginChangeIsSilentBaseline() {
        let previous = baseline([PullSamples.pull(), theirs()])
        let read = [PullSamples.pull(author: "other", decision: .approved), theirs(requestedDirectly: true)]
        let result = PullChanges.round(previous: previous, read: read, searched: PullQuery.aliases, outcomes: nil, me: "other", owners: ["acme"], now: later(180))
        XCTAssertEqual(result.notices, [])
        XCTAssertEqual(result.snapshot.login, "other")
        XCTAssertNil(result.snapshot.pulls["PR_1"]?.updated)
        XCTAssertNil(result.snapshot.pulls["PR_2"]?.updated)
    }

    // MARK: Pushes

    private func pushedTheirs(_ head: String = "bbb", requestedDirectly: Bool = false) -> WatchedPull {
        theirs(head: head, requestedDirectly: requestedDirectly, yourReviewCommit: "aaa")
    }

    func testNewCommitsSinceYourReviewWaitForPushesToSettle() {
        let reviewed = baseline([theirs(yourReviewCommit: "aaa")])
        let moved = round(after: reviewed, read: [pushedTheirs()], at: 180)
        XCTAssertEqual(moved.notices, [])
        XCTAssertEqual(moved.snapshot.pulls["PR_2"]?.updated, later(180))
        XCTAssertEqual(moved.snapshot.pulls["PR_2"]?.commitsNotified, false)
        let early = round(after: moved.snapshot, read: [pushedTheirs()], at: 779)
        XCTAssertEqual(early.notices, [])
        let settled = round(after: early.snapshot, read: [pushedTheirs()], at: 780)
        XCTAssertEqual(settled.notices.map(\.kind), [.commitsSinceYourReview])
        XCTAssertEqual(settled.notices.first?.title, "New commits since your review")
        XCTAssertEqual(settled.snapshot.pulls["PR_2"]?.updated, later(780))
        XCTAssertEqual(settled.snapshot.pulls["PR_2"]?.commitsNotified, true)
        XCTAssertEqual(round(after: settled.snapshot, read: [pushedTheirs()], at: 1080).notices, [])
    }

    func testAnotherPushRestartsTheSettleClock() {
        let reviewed = baseline([theirs(yourReviewCommit: "aaa")])
        let first = round(after: reviewed, read: [pushedTheirs("bbb")], at: 180)
        let second = round(after: first.snapshot, read: [pushedTheirs("ccc")], at: 480)
        XCTAssertEqual(second.notices, [])
        XCTAssertEqual(second.snapshot.pulls["PR_2"]?.headSeen, later(480))
        let tooSoon = round(after: second.snapshot, read: [pushedTheirs("ccc")], at: 780)
        XCTAssertEqual(tooSoon.notices, [])
        let settled = round(after: tooSoon.snapshot, read: [pushedTheirs("ccc")], at: 1080)
        XCTAssertEqual(settled.notices.map(\.kind), [.commitsSinceYourReview])
    }

    func testCommitsFromSomeoneElseOnYourPR() {
        let pushed = round(after: waitingSnapshot, read: [PullSamples.pull(head: "bbb", headAuthor: "dana")], at: 180)
        XCTAssertEqual(pushed.notices, [])
        XCTAssertEqual(pushed.snapshot.pulls["PR_1"]?.updated, later(180))
        let settled = round(after: pushed.snapshot, read: [PullSamples.pull(head: "bbb", headAuthor: "dana")], at: 780)
        XCTAssertEqual(settled.notices.map(\.kind), [.commitsFrom("dana")])
        XCTAssertEqual(settled.notices.first?.title, "New commits from dana")
    }

    func testYourOwnPushIsNothing() {
        let pushed = round(after: waitingSnapshot, read: [PullSamples.pull(head: "bbb", headAuthor: "You", checks: .pending)], at: 180)
        XCTAssertEqual(pushed.notices, [])
        XCTAssertNil(pushed.snapshot.pulls["PR_1"]?.updated)
        XCTAssertEqual(pushed.snapshot.pulls["PR_1"]?.commitsNotified, true)
        let afterSettle = round(after: pushed.snapshot, read: [PullSamples.pull(head: "bbb", headAuthor: "You", checks: .pending)], at: 780)
        XCTAssertEqual(afterSettle.notices, [])
        XCTAssertNil(afterSettle.snapshot.pulls["PR_1"]?.updated)
    }

    func testYourPushToSomeoneElsesPRIsNothing() {
        let reviewed = baseline([theirs(yourReviewCommit: "aaa")])
        let read = [theirs(head: "bbb", headAuthor: "you", yourReviewCommit: "aaa")]
        let pushed = round(after: reviewed, read: read, at: 180)
        XCTAssertNil(pushed.snapshot.pulls["PR_2"]?.updated)
        XCTAssertEqual(round(after: pushed.snapshot, read: read, at: 780).notices, [])
    }

    func testBotPushOnlyMarksUpdated() {
        let pushed = round(after: waitingSnapshot, read: [PullSamples.pull(head: "bbb", headAuthor: nil)], at: 180)
        XCTAssertEqual(pushed.notices, [])
        XCTAssertEqual(pushed.snapshot.pulls["PR_1"]?.updated, later(180))
        let settled = round(after: pushed.snapshot, read: [PullSamples.pull(head: "bbb", headAuthor: nil)], at: 780)
        XCTAssertEqual(settled.notices, [])
        XCTAssertEqual(round(after: settled.snapshot, read: [PullSamples.pull(head: "bbb", headAuthor: nil)], at: 1080).notices, [])
    }

    func testCommitsBeforeYouReviewedOnlyMark() {
        let asked = baseline([theirs(requestedDirectly: true, askedOfYou: true)])
        let read = [theirs(head: "bbb", requestedDirectly: true, askedOfYou: true)]
        let pushed = round(after: asked, read: read, at: 180)
        XCTAssertEqual(pushed.notices, [])
        XCTAssertEqual(pushed.snapshot.pulls["PR_2"]?.updated, later(180))
        XCTAssertEqual(round(after: pushed.snapshot, read: read, at: 780).notices, [])
    }

    func testHeadFirstSeenAfterAGapStillSettles() {
        let woke = round(after: waitingSnapshot, read: [PullSamples.pull(head: "bbb", headAuthor: "dana")], at: 36_000)
        XCTAssertEqual(woke.notices, [])
        XCTAssertEqual(woke.snapshot.pulls["PR_1"]?.headSeen, later(36_000))
        let early = round(after: woke.snapshot, read: [PullSamples.pull(head: "bbb", headAuthor: "dana")], at: 36_599)
        XCTAssertEqual(early.notices, [])
        let settled = round(after: early.snapshot, read: [PullSamples.pull(head: "bbb", headAuthor: "dana")], at: 36_600)
        XCTAssertEqual(settled.notices.map(\.kind), [.commitsFrom("dana")])
    }

    func testReadyOnANewHeadWaitsWhileMergeabilityIsUnknown() {
        let conflict = baseline([PullSamples.pull(mergeable: .conflicting, decision: .approved)])
        XCTAssertEqual(conflict.pulls["PR_1"]?.state, .mergeConflict)
        let pushed = round(after: conflict, read: [PullSamples.pull(head: "bbb", checks: .success, mergeable: .unknown, decision: .approved)])
        XCTAssertEqual(pushed.notices, [])
        XCTAssertEqual(pushed.snapshot.pulls["PR_1"]?.state, .waiting)
        let stillConflicting = round(
            after: pushed.snapshot, read: [PullSamples.pull(head: "bbb", checks: .success, mergeable: .conflicting, decision: .approved)], at: 360
        )
        XCTAssertEqual(stillConflicting.notices.map(\.kind), [.mergeConflict])
    }

    func testReadyOnANewHeadNotifiesOnceMergeabilityIsKnown() {
        let conflict = baseline([PullSamples.pull(mergeable: .conflicting, decision: .approved)])
        let pushed = round(after: conflict, read: [PullSamples.pull(head: "bbb", checks: .success, mergeable: .unknown, decision: .approved)])
        let clean = round(after: pushed.snapshot, read: [PullSamples.pull(head: "bbb", checks: .success, mergeable: .mergeable, decision: .approved)], at: 360)
        XCTAssertEqual(clean.notices.map(\.kind), [.readyToMerge])
    }

    // MARK: New reviews

    private func comment(_ id: String, by author: String, isNewReview: Bool = true) -> WatchedPull.Review {
        WatchedPull.Review(id: id, author: author, isNewReview: isNewReview, requestsChanges: false)
    }

    func testNewReviewWithBodyNotifies() {
        let start = baseline([PullSamples.pull(reviews: [comment("R1", by: "sam")])])
        let read = [PullSamples.pull(reviews: [comment("R1", by: "sam"), comment("R2", by: "dana")])]
        let reviewed = round(after: start, read: read)
        XCTAssertEqual(reviewed.notices.map(\.kind), [.newReview(from: "dana")])
        XCTAssertEqual(reviewed.notices.first?.title, "New review from dana")
        XCTAssertEqual(reviewed.snapshot.pulls["PR_1"]?.updated, later(180))
        XCTAssertEqual(round(after: reviewed.snapshot, read: read, at: 360).notices, [])
    }

    func testThreadReplyReviewIsNothing() {
        let result = round(after: waitingSnapshot, read: [PullSamples.pull(reviews: [comment("R2", by: "dana", isNewReview: false)])])
        XCTAssertEqual(result.notices, [])
        XCTAssertNil(result.snapshot.pulls["PR_1"]?.updated)
    }

    func testYourOwnReviewIsNothing() {
        let result = round(after: waitingSnapshot, read: [PullSamples.pull(reviews: [comment("R2", by: "You")])])
        XCTAssertEqual(result.notices, [])
        XCTAssertNil(result.snapshot.pulls["PR_1"]?.updated)
    }

    func testReviewsOnSomeoneElsesPRAreNothing() {
        let start = baseline([theirs(yourReviewCommit: "aaa")])
        let read = [theirs(reviews: [comment("R2", by: "sam")], yourReviewCommit: "aaa")]
        XCTAssertEqual(round(after: start, read: read).notices, [])
    }

    func testNewReviewOnYourNewPRIsNothing() {
        XCTAssertEqual(round(after: baseline([]), read: [PullSamples.pull(reviews: [comment("R2", by: "dana")])]).notices, [])
    }

    // MARK: Updated marks

    func testMarkOnlyChanges() {
        let checksStart = round(after: waitingSnapshot, read: [PullSamples.pull(checks: .pending)])
        let othersRequested = round(after: waitingSnapshot, read: [PullSamples.pull(requestedOthers: ["sam"])])
        let running = baseline([PullSamples.pull(checks: .pending)])
        let approvedWhileRunning = round(after: running, read: [PullSamples.pull(checks: .pending, decision: .approved)])
        let renamed = round(after: waitingSnapshot, read: [PullSamples.pull(title: "Keep tokens out of log lines")])
        for result in [checksStart, othersRequested, approvedWhileRunning, renamed] {
            XCTAssertEqual(result.notices, [])
            XCTAssertEqual(result.snapshot.pulls["PR_1"]?.updated, later(180))
        }
    }

    func testChecksStartingAfterYourOwnPushAreNoMark() {
        let pushed = round(after: readySnapshot, read: [PullSamples.pull(head: "bbb", checks: .none, decision: .approved)])
        XCTAssertNil(pushed.snapshot.pulls["PR_1"]?.updated)
        let started = round(after: pushed.snapshot, read: [PullSamples.pull(head: "bbb", checks: .pending, decision: .approved)], at: 360)
        XCTAssertNil(started.snapshot.pulls["PR_1"]?.updated)
    }

    func testARerunOnTheSameHeadMarksOnce() {
        let rerun = round(after: readySnapshot, read: [PullSamples.pull(checks: .pending, decision: .approved)])
        XCTAssertEqual(rerun.snapshot.pulls["PR_1"]?.updated, later(180))
        let stillRunning = round(after: rerun.snapshot, read: [PullSamples.pull(checks: .pending, decision: .approved)], at: 360)
        XCTAssertEqual(stillRunning.snapshot.pulls["PR_1"]?.updated, later(180))
    }

    func testRequestFromSomeoneElseDroppingIsNothing() {
        let start = baseline([PullSamples.pull(requestedOthers: ["lee", "sam"])])
        XCTAssertNil(round(after: start, read: [PullSamples.pull(requestedOthers: ["sam"])]).snapshot.pulls["PR_1"]?.updated)
    }

    func testUpdatedMarkIsKeptUntilTheNextChange() {
        let marked = round(after: waitingSnapshot, read: [PullSamples.pull(title: "Keep tokens out of log lines")])
        let quiet = round(after: marked.snapshot, read: [PullSamples.pull(title: "Keep tokens out of log lines")], at: 360)
        XCTAssertEqual(quiet.snapshot.pulls["PR_1"]?.updated, later(180))
        let next = round(after: quiet.snapshot, read: [PullSamples.pull(title: "Keep tokens out of log lines", requestedOthers: ["sam"])], at: 540)
        XCTAssertEqual(next.snapshot.pulls["PR_1"]?.updated, later(540))
    }

    // MARK: Catching up and priority

    func testCatchUpGivesOneNoticePerPRNamingItsNewestState() {
        let read = [PullSamples.pull(head: "bbb", headAuthor: "dana", mergeable: .conflicting, reviews: [comment("R2", by: "dana")])]
        let woke = round(after: waitingSnapshot, read: read, at: 36_000)
        XCTAssertEqual(woke.notices.map(\.kind), [.mergeConflict])
        XCTAssertEqual(woke.snapshot.pulls["PR_1"]?.updated, later(36_000))
        XCTAssertEqual(round(after: woke.snapshot, read: read, at: 36_600).notices, [])
    }

    func testPriority() {
        let pushed = round(after: waitingSnapshot, read: [PullSamples.pull(head: "bbb", headAuthor: "dana")]).snapshot
        let read = [PullSamples.pull(
            head: "bbb", headAuthor: "dana", checks: .failure, decision: .changesRequested,
            reviews: [changes("R2", by: "lee"), comment("R3", by: "sam")]
        )]
        let settled = round(after: pushed, read: read, at: 780)
        XCTAssertEqual(settled.notices.map(\.kind), [.checksFailed])
        XCTAssertEqual(settled.snapshot.pulls["PR_1"]?.commitsNotified, true)
        XCTAssertEqual(round(after: settled.snapshot, read: read, at: 1080).notices, [])
    }

    func testRequestedAgainOutranksSettledCommits() {
        let reviewed = baseline([theirs(yourReviewCommit: "aaa")])
        let pushed = round(after: reviewed, read: [pushedTheirs()], at: 180)
        let requested = round(after: pushed.snapshot, read: [pushedTheirs(requestedDirectly: true)], at: 780)
        XCTAssertEqual(requested.notices.map(\.kind), [.reviewRequested])
        XCTAssertEqual(round(after: requested.snapshot, read: [pushedTheirs(requestedDirectly: true)], at: 1080).notices, [])
    }

    func testChangesRequestedReviewOutranksANewReview() {
        let read = [PullSamples.pull(decision: .changesRequested, reviews: [changes("R2", by: "lee"), comment("R3", by: "sam")])]
        XCTAssertEqual(round(after: waitingSnapshot, read: read).notices.map(\.kind), [.changesRequested(by: "lee")])
    }

    func testNewReviewOutranksSettledCommits() {
        let pushed = round(after: waitingSnapshot, read: [PullSamples.pull(head: "bbb", headAuthor: "dana")]).snapshot
        let read = [PullSamples.pull(head: "bbb", headAuthor: "dana", reviews: [comment("R2", by: "sam")])]
        let settled = round(after: pushed, read: read, at: 780)
        XCTAssertEqual(settled.notices.map(\.kind), [.newReview(from: "sam")])
        XCTAssertEqual(round(after: settled.snapshot, read: read, at: 1080).notices, [])
    }

    func testANoticeWhileAPushSettlesStandsInForTheCommits() {
        let pushed = round(after: waitingSnapshot, read: [PullSamples.pull(head: "bbb", headAuthor: "dana")]).snapshot
        let failing = [PullSamples.pull(head: "bbb", headAuthor: "dana", checks: .failure)]
        let failed = round(after: pushed, read: failing, at: 360)
        XCTAssertEqual(failed.notices.map(\.kind), [.checksFailed])
        XCTAssertEqual(round(after: failed.snapshot, read: failing, at: 780).notices, [])
    }

    // MARK: Delivery

    private func notices(_ count: Int) -> [PullNotice] {
        (1...count).map { PullNotice(kind: .checksFailed, pull: PullSamples.pull(id: "PR_\($0)")) }
    }

    func testFourNoticesBecomeASummary() {
        XCTAssertEqual(PullChanges.summaryAfter, 3)
        XCTAssertEqual(PullChanges.delivery(notices(4)), .summary(count: 4))
        XCTAssertEqual(PullNoticeCopy.summaryTitle(count: 4), "4 pull requests changed")
        XCTAssertEqual(PullNoticeCopy.summaryBody, "Open the menu to see them.")
    }

    func testThreeNoticesGoOutEach() {
        XCTAssertEqual(PullChanges.delivery(notices(3)), .each(notices(3)))
        XCTAssertEqual(PullChanges.delivery([]), .each([]))
    }

    // MARK: Copy

    func testNoticeTitles() {
        XCTAssertEqual(PullNoticeCopy.title(.newReview(from: "dana")), "New review from dana")
        XCTAssertEqual(PullNoticeCopy.title(.commitsSinceYourReview), "New commits since your review")
        XCTAssertEqual(PullNoticeCopy.title(.commitsFrom("dana")), "New commits from dana")
    }
}
