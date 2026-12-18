import XCTest
@testable import RepoSync

final class PullStatesTests: XCTestCase {
    private func state(_ pull: WatchedPull) -> PullState { PullStates.state(of: pull, me: "you") }

    func testYourDraftIsDraftEvenWhenChecksFail() {
        XCTAssertEqual(state(PullSamples.pull(isDraft: true, checks: .failure)), .draft)
    }

    func testConflictBeatsFailedChecks() {
        XCTAssertEqual(state(PullSamples.pull(checks: .failure, mergeable: .conflicting)), .mergeConflict)
    }

    func testFailedChecksBeatChangesRequested() {
        XCTAssertEqual(state(PullSamples.pull(checks: .failure, decision: .changesRequested)), .checksFailed)
    }

    func testChangesRequestedFromDecision() {
        XCTAssertEqual(state(PullSamples.pull(decision: .changesRequested)), .changesRequested)
    }

    func testChangesRequestedWithoutRequiredReviews() {
        let pull = PullSamples.pull(decision: nil, opinions: ["dana": .changesRequested, "sam": .approved])
        XCTAssertEqual(state(pull), .changesRequested)
    }

    func testReadyWhenApprovedAndChecksPass() {
        XCTAssertEqual(state(PullSamples.pull(checks: .success, decision: .approved)), .readyToMerge)
    }

    func testReadyWithNoChecks() {
        XCTAssertEqual(state(PullSamples.pull(checks: .none, decision: .approved)), .readyToMerge)
    }

    func testReadyWithoutRequiredReviewsWhenSomeoneApproved() {
        XCTAssertEqual(state(PullSamples.pull(decision: nil, opinions: ["dana": .approved])), .readyToMerge)
    }

    func testUnknownMergeableDoesNotBlockReady() {
        XCTAssertEqual(state(PullSamples.pull(checks: .success, mergeable: .unknown, decision: .approved)), .readyToMerge)
    }

    func testApprovedWithChecksRunningIsWaiting() {
        XCTAssertEqual(state(PullSamples.pull(checks: .pending, decision: .approved)), .waiting)
    }

    func testNoReviewYetIsWaiting() {
        XCTAssertEqual(state(PullSamples.pull(decision: .reviewRequired)), .waiting)
    }

    func testAuthorMatchIgnoresCase() {
        XCTAssertEqual(state(PullSamples.pull(author: "You", isDraft: true)), .draft)
    }

    func testDirectRequestIsReviewRequested() {
        XCTAssertEqual(state(PullSamples.pull(author: "dana", requestedDirectly: true)), .reviewRequested)
    }

    func testTeamOnlyRequestIsTeamReview() {
        XCTAssertEqual(state(PullSamples.pull(author: "dana", requestedDirectly: false, askedOfYou: true)), .teamReview)
    }

    func testNewCommitsSinceYourReview() {
        XCTAssertEqual(state(PullSamples.pull(author: "dana", head: "bbb", yourReviewCommit: "aaa")), .newCommits)
    }

    func testReviewedWithNothingNewer() {
        XCTAssertEqual(state(PullSamples.pull(author: "dana", head: "aaa", yourReviewCommit: "aaa")), .reviewed)
    }

    func testGroups() {
        XCTAssertEqual(PullStates.group(of: .reviewRequested), .needsYou)
        XCTAssertEqual(PullStates.group(of: .readyToMerge), .readyToMerge)
        XCTAssertEqual(PullStates.group(of: .reviewed), .waiting)
        XCTAssertEqual(PullStates.group(of: .teamReview), .teamReview)
        XCTAssertEqual(PullStates.group(of: .draft), .drafts)
    }

    func testEveryStateHasAGroupAndNoneIsSetAside() {
        for state in PullState.allCases { XCTAssertNotEqual(PullStates.group(of: state), .setAside) }
        XCTAssertEqual(PullStates.group(of: .waiting), .waiting)
        for state in PullStates.needsYou { XCTAssertEqual(PullStates.group(of: state), .needsYou) }
    }
}
