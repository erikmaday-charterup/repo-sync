import XCTest
@testable import RepoSync

final class MenuRowPolishTests: XCTestCase {
    func testTheRestoreRowAndPaneSayWhatIsWaiting() {
        XCTAssertEqual(ActionPaneCopy.waitingRow(folder: "admin-portal"), "Can't restore yet: admin-portal has uncommitted changes")
        XCTAssertEqual(ActionPaneCopy.inThisStash, "In this stash")
    }

    func testTheUpdateRowSaysWhyAndOffersAnotherTry() throws {
        let version = try XCTUnwrap(Version("1.2.0"))
        XCTAssertEqual(UpdateCopy.title(version: version, installing: false, failed: false), "Update available: 1.2.0")
        XCTAssertEqual(UpdateCopy.title(version: version, installing: true, failed: true), "Updating…")
        XCTAssertEqual(UpdateCopy.title(version: version, installing: false, failed: true), "Couldn't update. The download page is open in your browser.")
        XCTAssertEqual(UpdateCopy.button(failed: false), "Update")
        XCTAssertEqual(UpdateCopy.button(failed: true), "Try again")
    }

    func testFailedReposSayWhatToDoNext() {
        XCTAssertEqual(Cloner.timedOutReason, "Clone timed out. It tries again on the next sync.")
        XCTAssertEqual(
            SyncEngine.repoNotFoundReason,
            "GitHub says this repo doesn't exist or you can't see it. Exclude it if you no longer need it."
        )
    }

    func testTheAllReposRowKeepsItsShortcut() {
        XCTAssertEqual(MenuListCopy.allReposShortcut(count: 86), "86 · ⌘O")
    }

    func testDisabledActionsSayWhenTheyComeBack() {
        XCTAssertEqual(MenuListCopy.disabledHelp(true), "Available when the sync finishes")
        XCTAssertEqual(MenuListCopy.disabledHelp(false), "")
    }

    func testOnlyOffMainAndNotPulledFadeWhenAccessIsRefused() {
        XCTAssertEqual(MenuSection.order.filter(\.dimsWhenAccessRefused), [.notPulled, .offMain])
    }

    func testMoveNoteNamesNoSingleTool() {
        XCTAssertEqual(
            MovePaneCopy.note,
            "Close editors, terminals and coding agents open in these repos first. They'll lose track of the folder."
        )
    }

    func testALockedWorktreeSaysHowToUnlockIt() {
        XCTAssertEqual(
            ActionPaneCopy.lockedWorktree(reason: "kept for the release build").plain,
            "Locked: kept for the release build. Unlock it with git worktree unlock to remove it."
        )
        XCTAssertEqual(ActionPaneCopy.lockedWorktree(reason: "").plain, "Locked. Unlock it with git worktree unlock to remove it.")
    }

    func testTheListingRowExplainsWhyItHasNotBeenChecked() {
        func note(_ problem: SetupItem?, checked: Bool = true, checking: Bool = false) -> String? {
            GitHubSettingsRows.listingNote(setupChecked: checked, isChecking: checking, problem: problem, login: nil)
        }
        XCTAssertEqual(note(.git), "Checked once git is installed.")
        XCTAssertNil(note(nil))
        XCTAssertNil(note(.ghLogin))
        XCTAssertNil(note(.git, checking: true))
    }
}
