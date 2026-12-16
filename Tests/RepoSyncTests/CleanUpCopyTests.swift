import XCTest
@testable import RepoSync

final class CleanUpCopyTests: XCTestCase {
    func testEveryReasonReadsAsAgreed() {
        let expected: [(CleanUpReason, String)] = [
            (.checkedOut, "Checked out in its main folder"),
            (.rebasing, "In the middle of a rebase"),
            (.rebaseUnknown, "Couldn't tell if it's in the middle of a rebase"),
            (.changedFiles(1), "1 changed file"),
            (.changedFiles(2), "2 changed files"),
            (.locked, "Worktree is locked"),
            (.driveNotConnected, "Drive not connected"),
            (.folderUnreadable, "Couldn't read its folder"),
            (.hasSubmodules, "Its folder has submodules"),
            (.keepsUnusedSubmodule, "Its folder keeps an unused submodule"),
            (.holdsRepo, "Another repo is inside its folder"), (.foundRepoInside, "Another repo is inside its folder"),
            (.inSeveralFolders(2), "Checked out in 2 folders"),
            (.stashed, "Has stashed changes"),
            (.openPullRequest(420), "#420 is open"),
            (.folderNotChecked, "Its folder hasn't been checked"),
            (.mergedInto("main"), "Merged into main"),
            (.mergedInPullRequest(1412), "Merged in #1412"),
            (.sameChanges("main"), "Same changes are on main"),
            (.notAskedYet, "Checks at the next sync"),
            (.onlyHere(1), "1 commit only on this Mac"),
            (.onlyHere(2), "2 commits only on this Mac"),
            (.couldNotAsk, "Couldn't check with GitHub"),
            (.mergedElsewhere(number: 71, base: "release/2.4", defaultBranch: "main"), "#71 merged into release/2.4, not main"),
            (.closedUnmerged(64), "#64 was closed, not merged"),
            (.notMerged, "Not merged"),
            (.notCompared("main"), "Couldn't compare it with main"),
            (.noBranch, "No branch"),
        ]
        for (reason, text) in expected { XCTAssertEqual(CleanUpCopy.reason(reason), text) }
    }

    func testARunSaysHowFarItIs() {
        XCTAssertEqual(CleanUpCopy.running(.deleting, done: 3, total: 40), "Deleting 3 of 40")
        XCTAssertEqual(CleanUpCopy.running(.puttingBack, done: 3, total: 40), "Putting back 3 of 40")
        XCTAssertEqual(CleanUpCopy.running(.deleting, done: 0, total: 1), "Deleting 0 of 1")
    }
}
