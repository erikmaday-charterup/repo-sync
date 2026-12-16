import XCTest
@testable import RepoSync

final class CleanUpRulesTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_797_000_000)
    private let hour: TimeInterval = 60 * 60

    private func pull(_ number: Int, _ state: PullRequestRef.State, into base: String = "main", containsTip: Bool = true) -> BranchCheck.Pull {
        BranchCheck.Pull(ref: PullRequestRef(number: number, headSHA: "abc", state: state, base: base), containsTip: containsTip)
    }

    private func folder(
        branch: String = "fix/rate-limits", changed: Int = 0, locked: String? = nil, prunable: Bool = false, driveConnected: Bool = true,
        readError: String? = nil, hasSubmodules: Bool = false, inspected: Bool = true, folderCheck: FolderCheck? = nil,
        worktreeInside: String? = nil, isRebasing: Bool = false, isRebaseUnknown: Bool = false, keepsUnusedSubmodule: Bool = false
    ) -> WorktreeDetails {
        WorktreeDetails(
            repoName: "api", repoPath: "/code/api", worktree: Worktree(path: "/code/api-fix", branch: branch, head: "abc", locked: locked, prunable: prunable),
            changes: (0..<changed).map { ChangedFile(status: "M", path: "\($0).txt") }, ignored: [],
            hasSubmodules: hasSubmodules, headIsKept: true, lastCommit: nil, driveConnected: driveConnected, readError: readError, inspected: inspected,
            folderCheck: folderCheck, worktreeInside: worktreeInside, isRebasing: isRebasing, isRebaseUnknown: isRebaseUnknown,
            keepsUnusedSubmodule: keepsUnusedSubmodule
        )
    }

    // A branch git and GitHub both looked at, with nothing found.
    private func facts(_ change: (inout CleanUpFacts) -> Void = { _ in }) -> CleanUpFacts {
        var facts = CleanUpFacts(branch: "fix/rate-limits", defaultBranch: "main", folder: nil)
        facts.pulls = []
        facts.isMergedIntoDefault = false
        facts.onlyHereCommits = 0
        change(&facts)
        return facts
    }

    private func reason(_ change: (inout CleanUpFacts) -> Void) -> CleanUpReason {
        CleanUpRules.reason(facts(change))
    }

    private func reason(_ folder: WorktreeDetails) -> CleanUpReason {
        reason { $0.folder = folder; $0.isMergedIntoDefault = true }
    }

    // MARK: One row of the table each

    func testCheckedOutInTheMainFolder() {
        XCTAssertEqual(reason { $0.isCheckedOut = true; $0.isMergedIntoDefault = true }, .checkedOut)
    }

    func testARebaseOfTheBranchOrInItsFolder() {
        XCTAssertEqual(reason { $0.isRebasing = true; $0.isMergedIntoDefault = true }, .rebasing)
        XCTAssertEqual(reason(folder(isRebasing: true)), .rebasing)
    }

    func testARebaseRecordThatCantBeRead() {
        XCTAssertEqual(reason { $0.isRebaseUnknown = true; $0.isMergedIntoDefault = true }, .rebaseUnknown)
        XCTAssertEqual(reason(folder(isRebaseUnknown: true)), .rebaseUnknown)
    }

    func testAFolderThatKeepsItsBranch() {
        XCTAssertEqual(reason(folder(changed: 2)), .changedFiles(2))
        XCTAssertEqual(reason(folder(locked: "")), .locked)
        XCTAssertEqual(reason(folder(locked: "on a stick")), .locked)
        XCTAssertEqual(reason(folder(hasSubmodules: true)), .hasSubmodules)
        XCTAssertEqual(reason(folder(worktreeInside: "trees/fix")), .holdsRepo)
        XCTAssertEqual(reason(folder(keepsUnusedSubmodule: true)), .keepsUnusedSubmodule)
        XCTAssertEqual(reason(folder(changed: 1, keepsUnusedSubmodule: true)), .changedFiles(1))
    }

    func testAFolderThatIsAwayOrCantBeRead() {
        XCTAssertEqual(reason(folder(driveConnected: false)), .driveNotConnected)
        XCTAssertEqual(reason(folder(prunable: true, driveConnected: false, folderCheck: .unsure)), .driveNotConnected)
        XCTAssertEqual(reason(folder(readError: "Timed out")), .folderUnreadable)
        XCTAssertEqual(reason(folder(prunable: true, folderCheck: .unsure)), .folderUnreadable)
        XCTAssertEqual(reason(folder(prunable: true)), .folderUnreadable)
    }

    func testCheckedOutInSeveralFolders() {
        XCTAssertEqual(reason { $0.folder = self.folder(); $0.folderCount = 2; $0.isMergedIntoDefault = true }, .inSeveralFolders(2))
        XCTAssertEqual(reason { $0.folder = self.folder(inspected: false); $0.folderCount = 2; $0.isMergedIntoDefault = true }, .inSeveralFolders(2))
        XCTAssertEqual(reason { $0.folder = self.folder(changed: 1); $0.folderCount = 2; $0.isMergedIntoDefault = true }, .changedFiles(1))
    }

    func testStashedChanges() {
        XCTAssertEqual(reason { $0.isStashed = true; $0.isMergedIntoDefault = true }, .stashed)
    }

    func testAnOpenPullRequestEvenWithoutTheTip() {
        XCTAssertEqual(
            reason { $0.pulls = [self.pull(420, .open, containsTip: false), self.pull(412, .merged)]; $0.isMergedIntoDefault = true }, .openPullRequest(420)
        )
        XCTAssertEqual(reason { $0.pulls = [self.pull(420, .open), self.pull(431, .open), self.pull(440, .closed)] }, .openPullRequest(431))
    }

    func testAFolderThatWasntInspectedHasNoKnownChanges() {
        XCTAssertEqual(reason(folder(inspected: false)), .folderNotChecked)
    }

    func testWhatGitListsDecidesBeforeAnUninspectedFolder() {
        XCTAssertEqual(reason(folder(locked: "", inspected: false)), .locked)
        XCTAssertEqual(reason(folder(driveConnected: false, inspected: false)), .driveNotConnected)
        XCTAssertEqual(reason(folder(inspected: false, worktreeInside: "trees/fix")), .holdsRepo)
        XCTAssertEqual(reason(folder(inspected: false, isRebasing: true)), .rebasing)
    }

    func testMergedByGitNamesThePullRequestWhenOneHasTheTip() {
        XCTAssertEqual(reason { $0.isMergedIntoDefault = true }, .mergedInto("main"))
        XCTAssertEqual(reason { $0.isMergedIntoDefault = true; $0.pulls = nil }, .mergedInto("main"))
        XCTAssertEqual(reason { $0.isMergedIntoDefault = true; $0.pulls = [self.pull(91, .merged), self.pull(412, .merged)] }, .mergedInPullRequest(412))
        let others = [pull(412, .merged, containsTip: false), pull(413, .merged, into: "release/2.4"), pull(414, .closed)]
        XCTAssertEqual(reason { $0.isMergedIntoDefault = true; $0.pulls = others }, .mergedInto("main"))
    }

    func testAPullRequestMergedIntoTheDefaultBranchWithTheTip() {
        XCTAssertEqual(reason { $0.pulls = [self.pull(98, .merged)] }, .mergedInPullRequest(98))
        XCTAssertEqual(reason { $0.pulls = [self.pull(98, .merged, containsTip: false)] }, .notMerged)
        XCTAssertEqual(reason { $0.pulls = [self.pull(98, .merged, containsTip: false), self.pull(57, .merged)] }, .mergedInPullRequest(57))
    }

    func testTheBaseIsComparedWithTheDefaultBranchExactly() {
        XCTAssertEqual(reason { $0.pulls = [self.pull(88, .merged, into: "Main")] }, .mergedElsewhere(number: 88, base: "Main", defaultBranch: "main"))
        var onDevelop = CleanUpFacts(branch: "fix/rate-limits", defaultBranch: "develop", folder: nil)
        onDevelop.isMergedIntoDefault = false
        onDevelop.pulls = [pull(88, .merged, into: "develop")]
        XCTAssertEqual(CleanUpRules.reason(onDevelop), .mergedInPullRequest(88))
    }

    func testTheSameChangesOnTheDefaultBranch() {
        XCTAssertEqual(reason { $0.hasSameChanges = true }, .sameChanges("main"))
    }

    func testNothingIsReadyWhenGitCouldntListTheMergedBranches() {
        for pulls in [nil, [], [pull(98, .merged)]] as [[BranchCheck.Pull]?] {
            let found = reason { $0.isMergedIntoDefault = nil; $0.hasSameChanges = true; $0.pulls = pulls }
            XCTAssertEqual(found, .notCompared("main"))
            XCTAssertEqual(found.group, .lookFirst)
        }
    }

    // Reading its folder wouldn't make it deletable, so it isn't offered.
    func testABranchThatCantBeComparedSaysSoBeforeItsUncheckedFolder() {
        let away = folder(inspected: false)
        XCTAssertEqual(reason { $0.isMergedIntoDefault = nil; $0.folder = away }, .notCompared("main"))
        XCTAssertEqual(reason { $0.isMergedIntoDefault = nil; $0.isStashed = true }, .stashed)
        XCTAssertEqual(CleanUpRules.reason(CleanUpFacts(branch: nil, defaultBranch: "main", folder: away)), .folderNotChecked)
    }

    func testOnlyARowThatCanGoCanBeTicked() {
        for reason in ready + lookFirst { XCTAssertTrue(CleanUpItem.sample(reason: reason).canBeTicked, "\(reason)") }
        for reason: CleanUpReason in [.checkedOut, .keepsUnusedSubmodule, .openPullRequest(1), .notCompared("main")] {
            XCTAssertFalse(CleanUpItem.sample(reason: reason).canBeTicked, "\(reason)")
        }
    }

    func testBeforeTheFirstAnswerNothingIsClaimedAboutTheCommits() {
        XCTAssertEqual(reason { $0.pulls = nil; $0.onlyHereCommits = 2 }, .notAskedYet)
    }

    func testCommitsOnNoRemoteBranch() {
        XCTAssertEqual(reason { $0.onlyHereCommits = 2 }, .onlyHere(2))
        XCTAssertEqual(reason { $0.onlyHereCommits = 2; $0.pulls = nil; $0.hasAskFailed = true }, .onlyHere(2))
    }

    func testGitHubCouldntBeAsked() {
        XCTAssertEqual(reason { $0.pulls = nil; $0.hasAskFailed = true }, .couldNotAsk)
    }

    func testAPullRequestMergedIntoAnotherBranch() {
        XCTAssertEqual(
            reason { $0.pulls = [self.pull(64, .closed), self.pull(70, .merged, into: "develop"), self.pull(71, .merged, into: "release/2.4")] },
            .mergedElsewhere(number: 71, base: "release/2.4", defaultBranch: "main")
        )
        XCTAssertEqual(reason { $0.pulls = [self.pull(71, .merged, into: "release/2.4", containsTip: false)] }, .notMerged)
    }

    func testEveryPullRequestClosedUnmerged() {
        XCTAssertEqual(reason { $0.pulls = [self.pull(60, .closed), self.pull(64, .closed, containsTip: false)] }, .closedUnmerged(64))
        XCTAssertEqual(reason { $0.pulls = [self.pull(64, .closed), self.pull(50, .merged, containsTip: false)] }, .notMerged)
    }

    func testAnythingElseIsNotMerged() {
        XCTAssertEqual(reason { _ in }, .notMerged)
        XCTAssertEqual(reason { $0.onlyHereCommits = nil }, .notMerged)
    }

    func testAFolderOnNoBranchFollowsTheFolderRules() {
        func reason(_ details: WorktreeDetails) -> CleanUpReason {
            CleanUpRules.reason(CleanUpFacts(branch: nil, defaultBranch: "main", folder: details))
        }
        XCTAssertEqual(reason(folder(branch: WorktreeActions.detached)), .noBranch)
        XCTAssertEqual(reason(folder(branch: WorktreeActions.detached, changed: 1)), .changedFiles(1))
        XCTAssertEqual(reason(folder(branch: WorktreeActions.detached, inspected: false)), .folderNotChecked)
    }

    // MARK: Order

    func testEachRuleWinsOverEveryRuleBelowIt() {
        var all = facts()
        all.isCheckedOut = true
        all.isRebasing = true
        all.isRebaseUnknown = true
        all.folderCount = 2
        all.isStashed = true
        all.isMergedIntoDefault = true
        all.hasSameChanges = true
        all.hasAskFailed = true
        all.onlyHereCommits = 2
        all.pulls = [pull(420, .open), pull(98, .merged), pull(71, .merged, into: "release/2.4"), pull(64, .closed)]
        func inFolder(
            changed: Int = 0, locked: String? = nil, driveConnected: Bool = true, readError: String? = "Timed out", hasSubmodules: Bool = true,
            worktreeInside: String? = "trees/fix"
        ) -> WorktreeDetails {
            folder(
                changed: changed, locked: locked, driveConnected: driveConnected, readError: readError, hasSubmodules: hasSubmodules, inspected: false,
                worktreeInside: worktreeInside
            )
        }
        all.folder = inFolder(changed: 2, locked: "", driveConnected: false)

        let steps: [(CleanUpReason, (inout CleanUpFacts) -> Void)] = [
            (.checkedOut, { $0.isCheckedOut = false }),
            (.rebasing, { $0.isRebasing = false }),
            (.rebaseUnknown, { $0.isRebaseUnknown = false }),
            (.changedFiles(2), { $0.folder = inFolder(locked: "", driveConnected: false) }),
            (.locked, { $0.folder = inFolder(driveConnected: false) }),
            (.driveNotConnected, { $0.folder = inFolder() }),
            (.folderUnreadable, { $0.folder = inFolder(readError: nil) }),
            (.hasSubmodules, { $0.folder = inFolder(readError: nil, hasSubmodules: false) }),
            (.holdsRepo, { $0.folder = inFolder(readError: nil, hasSubmodules: false, worktreeInside: nil) }),
            (.inSeveralFolders(2), { $0.folderCount = 1 }),
            (.stashed, { $0.isStashed = false }),
            (.openPullRequest(420), { $0.pulls?.removeFirst() }),
            (.folderNotChecked, { $0.folder = nil }),
            (.mergedInPullRequest(98), { $0.pulls?.removeFirst() }),
            (.mergedInto("main"), { $0.isMergedIntoDefault = false }),
            (.sameChanges("main"), { $0.hasSameChanges = false; $0.pulls = nil; $0.hasAskFailed = false }),
            (.notAskedYet, { $0.hasAskFailed = true }),
            (.onlyHere(2), { $0.onlyHereCommits = 0 }),
            (.couldNotAsk, { $0.pulls = [self.pull(71, .merged, into: "release/2.4"), self.pull(64, .closed)] }),
            (.mergedElsewhere(number: 71, base: "release/2.4", defaultBranch: "main"), { $0.pulls?.removeFirst() }),
            (.closedUnmerged(64), { $0.pulls = [] }),
            (.notMerged, { _ in }),
        ]
        for (expected, peel) in steps {
            XCTAssertEqual(CleanUpRules.reason(all), expected)
            peel(&all)
        }
    }

    func testARefusedRowKeepsWhatItSaidAboutItsCommits() {
        let folder = folder()
        func row(_ reason: CleanUpReason, unmerged: Int = 0, onlyHere: Int = 0, folder: WorktreeDetails?) -> CleanUpItem {
            .sample(folder: folder, reason: reason, startsTicked: true, unmerged: unmerged, onlyHere: onlyHere).refused(1)
        }
        let ready = row(.sameChanges("main"), onlyHere: 2, folder: folder), unmerged = row(.onlyHere(2), unmerged: 2, onlyHere: 2, folder: folder)
        XCTAssertEqual([ready.reason, unmerged.reason], [.foundRepoInside, .foundRepoInside])
        XCTAssertEqual([ready.isSettled, unmerged.isSettled], [true, false])
        XCTAssertEqual([ready.canOpen, unmerged.canOpen], [false, true])
        XCTAssertNil(CleanUpBarContent.make(ticked: [ready], hidden: 0).warning, "its changes are all on main")
        XCTAssertEqual(CleanUpBarContent.make(ticked: [unmerged], hidden: 0).warning, "2 commits exist only on this Mac")

        for reason: CleanUpReason in [.changedFiles(1), .holdsRepo, .notCompared("main")] { XCTAssertEqual(row(reason, folder: folder).reason, reason) }
        let unread = self.folder(inspected: false)
        XCTAssertEqual(row(.folderNotChecked, folder: unread).reason, .folderNotChecked)
    }

    // A row moved to Look first by a refusal has to pass the same test right before it goes as when it was ready.
    func testARefusedRowIsNoEasierToDelete() {
        let folder = folder()
        func row(_ reason: CleanUpReason, unmerged: Int = 0) -> CleanUpItem { .sample(folder: folder, reason: reason, unmerged: unmerged) }
        let all = ready + lookFirst + [.holdsRepo, .changedFiles(1), .openPullRequest(1)]
        for before in all {
            for now in all {
                let shown = row(before), fresh = row(now)
                XCTAssertEqual(CleanUpRules.isAsShown(fresh, shown.refused(1)), CleanUpRules.isAsShown(fresh, shown), "\(before) then \(now)")
                let isAllowed = fresh.reason.group != .inUse && (fresh.reason.group == shown.reason.group || (shown.reason.group == .lookFirst && fresh.reason.group == .ready))
                XCTAssertEqual(CleanUpRules.isAsShown(fresh, shown), isAllowed, "\(before) then \(now)")
            }
        }
        XCTAssertFalse(CleanUpRules.isAsShown(row(.mergedInto("main"), unmerged: 1), row(.mergedInto("main")).refused(1)))
    }

    func testEveryReasonIsInItsGroup() {
        let inUse: [CleanUpReason] = [
            .checkedOut, .rebasing, .rebaseUnknown, .changedFiles(1), .locked, .driveNotConnected, .folderUnreadable, .hasSubmodules, .holdsRepo,
            .keepsUnusedSubmodule, .inSeveralFolders(2), .stashed, .openPullRequest(1),
        ]
        XCTAssertEqual(Set(inUse.map(\.group)), [.inUse])
        XCTAssertEqual(Set(ready.map(\.group)), [.ready])
        XCTAssertEqual(Set(lookFirst.map(\.group)), [.lookFirst])
        XCTAssertEqual(CleanUpReason.notCompared("main").group, .lookFirst)
        XCTAssertEqual(CleanUpGroup.allCases, [.ready, .lookFirst, .inUse])
    }

    private let ready: [CleanUpReason] = [.mergedInto("main"), .mergedInPullRequest(98), .sameChanges("main")]
    private let lookFirst: [CleanUpReason] = [
        .folderNotChecked, .onlyHere(1), .notAskedYet, .couldNotAsk, .mergedElsewhere(number: 71, base: "release/2.4", defaultBranch: "main"),
        .closedUnmerged(64), .notMerged, .noBranch, .foundRepoInside,
    ]

    // MARK: What starts ticked

    // Finished, answered and quiet, so each test takes one of those away.
    private func finished(_ change: (inout CleanUpFacts) -> Void = { _ in }) -> CleanUpFacts {
        facts {
            $0.isMergedIntoDefault = true
            $0.pulls = [self.pull(98, .merged)]
            $0.isGoneFromGitHub = true
            $0.lastMoved = self.now.addingTimeInterval(-25 * self.hour)
            change(&$0)
        }
    }

    private func startsTicked(_ facts: CleanUpFacts, _ reason: CleanUpReason? = nil) -> Bool {
        CleanUpRules.startsTicked(facts, reason: reason ?? CleanUpRules.reason(facts), now: now)
    }

    func testAFinishedBranchStartsTicked() {
        XCTAssertTrue(startsTicked(finished()))
        XCTAssertTrue(startsTicked(finished { $0.folder = self.folder() }))
    }

    func testNothingStartsTickedUntilGitHubAnswers() {
        XCTAssertFalse(startsTicked(finished { $0.pulls = nil }))
        XCTAssertFalse(startsTicked(finished { $0.pulls = nil; $0.hasAskFailed = true }))
        XCTAssertFalse(startsTicked(finished { $0.pulls = [self.pull(99, .open), self.pull(98, .merged)] }, .mergedInPullRequest(98)))
    }

    func testOnlyAFinishedBranchStartsTicked() {
        let level = finished { $0.pulls = []; $0.isGoneFromGitHub = false }
        XCTAssertEqual(CleanUpRules.reason(level), .mergedInto("main"))
        XCTAssertFalse(startsTicked(level))
        XCTAssertTrue(startsTicked(finished { $0.pulls = [] }))
        XCTAssertTrue(startsTicked(finished { $0.pulls = []; $0.isGoneFromGitHub = false; $0.isNeverPushed = true }))
    }

    func testAMergedPullRequestAloneDoesNotTickABranchStillOnGitHub() {
        let promoted = finished { $0.isGoneFromGitHub = false }
        XCTAssertEqual(CleanUpRules.reason(promoted), .mergedInPullRequest(98))
        XCTAssertFalse(startsTicked(promoted))
        XCTAssertFalse(startsTicked(promoted, .sameChanges("main")))
    }

    func testSameChangesAloneDoesNotStartTicked() {
        let same = finished { $0.isMergedIntoDefault = false; $0.pulls = []; $0.hasSameChanges = true }
        XCTAssertEqual(CleanUpRules.reason(same), .sameChanges("main"))
        XCTAssertFalse(startsTicked(same))
        XCTAssertFalse(startsTicked(finished { $0.pulls = [self.pull(71, .merged, into: "release/2.4")] }, .sameChanges("main")))
        XCTAssertTrue(startsTicked(finished(), .sameChanges("main")))
    }

    func testABranchThatMovedInTheLastDayDoesNotStartTicked() {
        XCTAssertFalse(startsTicked(finished { $0.lastMoved = self.now.addingTimeInterval(-23 * self.hour) }))
        XCTAssertFalse(startsTicked(finished { $0.lastMoved = self.now.addingTimeInterval(-24 * self.hour) }))
        XCTAssertFalse(startsTicked(finished { $0.lastMoved = self.now.addingTimeInterval(self.hour) }))
        XCTAssertFalse(startsTicked(finished { $0.lastMoved = nil }))
    }

    func testNoReasonOutsideReadyStartsTicked() {
        for reason in lookFirst + [.checkedOut, .rebaseUnknown, .changedFiles(1), .stashed, .openPullRequest(98)] {
            XCTAssertFalse(startsTicked(finished(), reason), "\(reason)")
        }
    }

    // MARK: Still as it was shown

    private func item(
        branch: String? = "fix/rate-limits", tip: String = "abc", folder: WorktreeDetails? = nil, missing: WorktreeDetails? = nil,
        reason: CleanUpReason = .mergedInto("main"), unmerged: Int = 2, onlyHere: Int = 2
    ) -> CleanUpItem {
        CleanUpItem(
            repoName: "api", repoPath: "/code/api", branch: branch, tip: tip, tracking: nil, folder: folder, missingEntry: missing, reason: reason,
            startsTicked: true, unmergedCommits: unmerged, onlyHereCommits: onlyHere, lastMoved: nil
        )
    }

    func testWhatIsStillAsItWasShown() {
        let notMerged = CleanUpReason.onlyHere(2), gone = folder(prunable: true, folderCheck: .gone)
        let same: [(shown: CleanUpItem, now: CleanUpItem)] = [
            (item(), item()),
            (item(), item(reason: .mergedInPullRequest(98))),
            (item(reason: notMerged), item(unmerged: 0, onlyHere: 0)),
            (item(reason: notMerged), item(reason: notMerged, unmerged: 1, onlyHere: 1)),
            (item(folder: folder()), item(folder: folder())),
            (item(missing: gone), item(missing: gone)),
        ]
        for (shown, now) in same { XCTAssertTrue(CleanUpRules.isAsShown(now, shown), "\(shown) \(now)") }

        let different: [(shown: CleanUpItem, now: CleanUpItem)] = [
            (item(), item(tip: "def")),
            (item(), item(branch: "fix/other")),
            (item(), item(reason: notMerged)),
            (item(), item(reason: .stashed)),
            (item(reason: .stashed), item(reason: .stashed)),
            (item(reason: notMerged), item(reason: notMerged, unmerged: 3)),
            (item(reason: notMerged), item(reason: notMerged, onlyHere: 3)),
            (item(), item(folder: folder())),
            (item(folder: folder()), item()),
            (item(folder: folder()), item(folder: folder(changed: 1))),
            (item(folder: folder()), item(folder: folder(branch: "fix/other"))),
            (item(folder: folder(inspected: false)), item(folder: folder())),
            (item(folder: folder()), item(folder: folder(inspected: false))),
            (item(), item(missing: gone)),
            (item(missing: gone), item()),
        ]
        for (shown, now) in different { XCTAssertFalse(CleanUpRules.isAsShown(now, shown), "\(shown) \(now)") }
    }
}
