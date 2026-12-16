import XCTest
@testable import RepoSync

final class CleanUpTicksTests: XCTestCase {
    private let merged = CleanUpItem.sample("fix/rate-limits", startsTicked: true)
    private let kept = CleanUpItem.sample("staging")
    private let unmerged = CleanUpItem.sample("spike/new-cache", reason: .onlyHere(2), unmerged: 2, onlyHere: 2)
    private let inUse = CleanUpItem.sample("feature/login-form", reason: .checkedOut)
    private let unchecked = CleanUpItem.sample("fix/nav-focus", folder: .sample(branch: "fix/nav-focus", inspected: false), reason: .folderNotChecked)

    private func branches(_ ticks: CleanUpTicks, in items: [CleanUpItem]) -> [String?] {
        ticks.ticked(in: items).map(\.branch)
    }

    // MARK: What a read changes

    func testStartingTicksComeOnlyFromTheFirstLoadedRead() {
        let early = CleanUpTicks().reading([merged], loaded: false)
        XCTAssertEqual(branches(early, in: [merged]), [])
        let first = early.reading([merged, kept], loaded: true)
        XCTAssertEqual(branches(first, in: [merged, kept]), ["fix/rate-limits"])

        let later = CleanUpItem.sample("chore/typos", startsTicked: true)
        let second = first.reading([merged, kept, later], loaded: true)
        XCTAssertEqual(branches(second, in: [merged, kept, later]), ["fix/rate-limits"], "a row that arrives later starts unticked")
    }

    // Merged as far as git can tell, with GitHub's answer still to come.
    private let early = CleanUpItem.sample("fix/rate-limits", isAnswered: false)
    private let earlyUnmerged = CleanUpItem.sample("spike/new-cache", reason: .notAskedYet, unmerged: 2, onlyHere: 2, isAnswered: false)

    func testTheStartingTicksWaitForGitHubsFirstAnswers() {
        let waiting = CleanUpTicks().reading([early, earlyUnmerged], loaded: true)
        XCTAssertEqual(branches(waiting, in: [early, earlyUnmerged]), [])
        XCTAssertTrue(waiting.startedEmpty, "the note above the list says why nothing is ticked")
        let still = waiting.reading([early, earlyUnmerged, inUse], loaded: true)
        XCTAssertEqual(still, waiting, "a branch in use is never asked about")

        let answered = still.reading([merged, earlyUnmerged], loaded: true)
        XCTAssertEqual(branches(answered, in: [merged, earlyUnmerged]), ["fix/rate-limits"])
        XCTAssertFalse(answered.startedEmpty)
        let later = CleanUpItem.sample("chore/typos", startsTicked: true)
        XCTAssertEqual(branches(answered.reading([merged, later], loaded: true), in: [merged, later]), ["fix/rate-limits"], "fixed from then on")
    }

    func testAnAnswerThatLeavesNothingToTickEndsTheWait() {
        let ticks = CleanUpTicks().reading([early], loaded: true).reading([kept], loaded: true).reading([merged], loaded: true)
        XCTAssertEqual(branches(ticks, in: [merged]), [])
        XCTAssertEqual(branches(CleanUpTicks().reading([inUse], loaded: true).reading([merged], loaded: true), in: [merged]), [], "nothing was waiting for an answer")
    }

    func testAnyTickOfThePersonsEndsTheWait() {
        let items = [early, earlyUnmerged], waiting = CleanUpTicks().reading(items, loaded: true), answered = [merged, earlyUnmerged]
        let ticked = waiting.toggling([earlyUnmerged.id], in: items)
        XCTAssertEqual(branches(ticked.reading(answered, loaded: true), in: answered), ["spike/new-cache"])
        let unticked = ticked.toggling([earlyUnmerged.id], in: items)
        XCTAssertEqual(branches(unticked.reading(answered, loaded: true), in: answered), [])
        XCTAssertEqual(branches(waiting.togglingGroup(items).togglingGroup(items).reading(answered, loaded: true), in: answered), [])
        XCTAssertEqual(branches(waiting.toggling([inUse.id], in: [early, inUse]).reading(answered, loaded: true), in: answered), ["fix/rate-limits"], "that ticked nothing")
    }

    func testARowThatLeavesAndComesBackIsUnticked() {
        let ticks = CleanUpTicks().reading([merged], loaded: true).reading([], loaded: true).reading([merged], loaded: true)
        XCTAssertEqual(branches(ticks, in: [merged]), [])
    }

    func testAMovedCommitOrAChangedGroupDropsTheTick() {
        let ticks = CleanUpTicks().reading([merged], loaded: true)
        let moved = CleanUpItem.sample("fix/rate-limits", tip: "def", startsTicked: true)
        let lookFirst = CleanUpItem.sample("fix/rate-limits", reason: .notMerged, unmerged: 1)
        let used = CleanUpItem.sample("fix/rate-limits", reason: .stashed)
        for fresh in [moved, lookFirst, used] { XCTAssertEqual(branches(ticks.reading([fresh], loaded: true), in: [fresh]), [], "\(fresh.reason)") }

        let sameGroup = CleanUpItem.sample("fix/rate-limits", reason: .mergedInPullRequest(98), startsTicked: true)
        XCTAssertEqual(branches(ticks.reading([sameGroup], loaded: true), in: [sameGroup]), ["fix/rate-limits"])
    }

    func testAnUnmergedRowThatBecomesReadyDropsItsTick() {
        let ticks = CleanUpTicks().reading([unmerged], loaded: true).toggling([unmerged.id], in: [unmerged])
        let ready = CleanUpItem.sample("spike/new-cache")
        XCTAssertEqual(branches(ticks.reading([ready], loaded: true), in: [ready]), [])
    }

    func testATickOnAnUncheckedFolderSurvivesItsMoveToReadyButNotToInUse() {
        let ticks = CleanUpTicks().reading([unchecked], loaded: true).toggling([unchecked.id], in: [unchecked])
        let folder = WorktreeDetails.sample(branch: "fix/nav-focus")
        let ready = CleanUpItem.sample("fix/nav-focus", folder: folder)
        let lookFirst = CleanUpItem.sample("fix/nav-focus", folder: folder, reason: .onlyHere(2), unmerged: 2, onlyHere: 2)
        let used = CleanUpItem.sample("fix/nav-focus", folder: folder, reason: .changedFiles(2))
        for fresh in [ready, lookFirst] {
            XCTAssertEqual(branches(ticks.reading([fresh], loaded: true), in: [fresh]), ["fix/nav-focus"], "\(fresh.reason)")
        }
        XCTAssertEqual(branches(ticks.reading([used], loaded: true), in: [used]), [])
    }

    // Reading it again needs the person to ask, and their tick already did once.
    func testATickIsDroppedWhenItsFoldersAnswerIsForgotten() {
        let checked = CleanUpItem.sample("fix/nav-focus", folder: .sample(branch: "fix/nav-focus"), reason: .notMerged, unmerged: 1)
        let ticks = CleanUpTicks().reading([checked], loaded: true).toggling([checked.id], in: [checked])
        XCTAssertEqual(branches(ticks.reading([unchecked], loaded: true), in: [unchecked]), [])
    }

    func testAFolderThatIsStillUncheckedAfterACheckLosesItsTick() {
        let ticks = CleanUpTicks().reading([unchecked, merged], loaded: true).toggling([unchecked.id], in: [unchecked, merged])
        let settled = ticks.settled(afterChecking: [unchecked.id], in: [unchecked, merged])
        XCTAssertEqual(branches(settled, in: [unchecked, merged]), ["fix/rate-limits"])
    }

    func testARowThatCantBeDeletedAnyMoreLosesItsTick() {
        let ticks = CleanUpTicks().reading([unmerged], loaded: true).toggling([unmerged.id], in: [unmerged])
        let unreadable = CleanUpItem.sample("spike/new-cache", reason: .notCompared("main"), unmerged: 1, onlyHere: 2)
        XCTAssertEqual(branches(ticks.reading([unreadable], loaded: true), in: [unreadable]), [])
    }

    func testARefusedDeleteUnticksTheRowEachTimeAndATickTriesAgain() {
        let ready = CleanUpItem.sample("fix/nav-focus", folder: .sample(branch: "fix/nav-focus"), startsTicked: true)
        let once = ready.refused(1), twice = once.refused(2)
        XCTAssertFalse(once.startsTicked)
        XCTAssertEqual(branches(CleanUpTicks().reading([once], loaded: true), in: [once]), [])
        var ticks = CleanUpTicks().reading([ready], loaded: true).reading([once], loaded: true)
        XCTAssertEqual(branches(ticks, in: [once]), [])
        ticks = ticks.toggling([once.id], in: [once]).reading([once], loaded: true)
        XCTAssertEqual(branches(ticks, in: [once]), ["fix/nav-focus"])
        XCTAssertEqual(branches(ticks.reading([twice], loaded: true), in: [twice]), [])
        XCTAssertEqual(branches(ticks.reading([ready], loaded: true), in: [ready]), [], "nor does the tick carry over to a row that's ready again")
    }

    func testUntickedRowsStayUntickedHoweverOftenThePageIsRead() {
        let ticks = CleanUpTicks().reading([merged, kept], loaded: true).toggling([merged.id], in: [merged, kept])
        XCTAssertEqual(branches(ticks.reading([merged, kept], loaded: true).reading([merged, kept], loaded: true), in: [merged, kept]), [])
    }

    func testTheNoteAboutPullRequestsFollowsHowTheTicksStarted() {
        XCTAssertTrue(CleanUpTicks().reading([kept], loaded: true).startedEmpty)
        XCTAssertTrue(CleanUpTicks().reading([kept], loaded: true).toggling([kept.id], in: [kept]).startedEmpty)
        XCTAssertFalse(CleanUpTicks().reading([merged], loaded: true).toggling([merged.id], in: [merged]).startedEmpty)
        XCTAssertFalse(CleanUpTicks().startedEmpty)
    }

    // MARK: What the person changes

    func testOneRowTurnsAroundAndInUseRowsNeverTick() {
        let items = [merged, unmerged, inUse]
        let start = CleanUpTicks().reading(items, loaded: true)
        XCTAssertEqual(branches(start.toggling([merged.id], in: items), in: items), [])
        XCTAssertEqual(branches(start.toggling([unmerged.id], in: items), in: items), ["fix/rate-limits", "spike/new-cache"])
        XCTAssertEqual(start.toggling([inUse.id], in: items), start)
    }

    func testSeveralRowsSkipTheOnesToLookAtFirst() {
        let items = [merged, kept, unmerged, inUse]
        let ids = Set(items.map(\.id))
        let all = CleanUpTicks().reading(items, loaded: true).toggling(ids, in: items)
        XCTAssertEqual(branches(all, in: items), ["fix/rate-limits", "staging"], "a partly ticked selection ticks the rest")
        XCTAssertEqual(branches(all.toggling(ids, in: items), in: items), [])

        let withUnmerged = all.toggling([unmerged.id], in: items)
        XCTAssertEqual(branches(withUnmerged.toggling(ids, in: items), in: items), ["spike/new-cache"], "and leaves their ticks alone")
    }

    func testTheGroupBoxGoesFromSomeToAllToNoneAndLeavesHiddenRowsAlone() {
        let hidden = CleanUpItem.sample("chore/typos", startsTicked: true)
        let items = [merged, kept, hidden], showing = [merged, kept]
        let some = CleanUpTicks().reading(items, loaded: true)
        XCTAssertEqual(some.mark(of: showing), .some)
        let all = some.togglingGroup(showing)
        XCTAssertEqual(all.mark(of: showing), .all)
        XCTAssertEqual(branches(all, in: items), ["fix/rate-limits", "staging", "chore/typos"])
        let none = all.togglingGroup(showing)
        XCTAssertEqual(none.mark(of: showing), CleanUpTicks.Mark.none)
        XCTAssertEqual(branches(none, in: items), ["chore/typos"])
        XCTAssertEqual(branches(none.togglingGroup(showing), in: items), ["fix/rate-limits", "staging", "chore/typos"])
    }

    func testTheGroupBoxTicksOnlyReadyRows() {
        let items = [merged, unmerged, inUse]
        XCTAssertEqual(branches(CleanUpTicks().reading([kept], loaded: true).togglingGroup(items), in: items), ["fix/rate-limits"])
    }

    func testTwoItemsWithTheSameRepoAndBranchNamesTickSeparately() {
        let other = CleanUpItem.sample("fix/rate-limits", path: "/work/api")
        let ticks = CleanUpTicks().reading([merged, other], loaded: true)
        XCTAssertEqual(ticks.ticked(in: [merged, other]).map(\.repoPath), ["/code/api"])
        XCTAssertEqual(ticks.toggling([other.id, merged.id], in: [merged, other]).ticked(in: [merged, other]).count, 2)
    }
}
