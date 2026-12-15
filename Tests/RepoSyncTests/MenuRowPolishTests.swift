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
        XCTAssertEqual(UpdateCopy.title(version: version, installing: false, failed: true), "Couldn't update. The download page opened in your browser.")
        XCTAssertEqual(UpdateCopy.button(failed: false), "Update")
        XCTAssertEqual(UpdateCopy.button(failed: true), "Try again")
    }

    func testFailedReposSayWhatToDoNext() {
        XCTAssertEqual(Cloner.timedOutReason, "Clone timed out. It tries again on the next sync.")
        XCTAssertEqual(
            SyncEngine.repoNotFoundReason,
            "GitHub says this repo doesn't exist or you can't see it. Right-click to exclude it if you no longer need it."
        )
    }

    func testTheFooterRowsKeepTheirShortcuts() {
        XCTAssertEqual(MenuListCopy.allReposShortcut.label, "⌘O")
        XCTAssertEqual(MenuListCopy.historyShortcut.label, "⌘L")
        XCTAssertEqual(MenuListCopy.settingsShortcut.label, "⌘,")
        XCTAssertEqual(MenuListCopy.quitShortcut.label, "⌘Q")
    }

    func testDisabledActionsSayWhenTheyComeBack() {
        XCTAssertEqual(MenuListCopy.disabledHelp(syncing: true, acting: false), "Available when the sync finishes")
        XCTAssertEqual(MenuListCopy.disabledHelp(syncing: false, acting: true), "Available when the current action finishes")
        XCTAssertEqual(MenuListCopy.disabledHelp(syncing: false, acting: false), "")
        XCTAssertEqual(MenuListCopy.help("Remove worktree", syncing: false, acting: false), "Remove worktree")
        XCTAssertEqual(MenuListCopy.help("Remove worktree", syncing: false, acting: true), "Available when the current action finishes")
    }

    func testOnlySyncResultsFadeWhenAccessIsRefused() {
        XCTAssertEqual(MenuSection.order.filter(\.dimsWhenAccessRefused), [.failed, .notPulled, .offMain])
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
            "Locked: kept for the release build. Unlock it with git worktree unlock followed by the folder above, then remove it."
        )
        XCTAssertEqual(ActionPaneCopy.lockedWorktree(reason: "").plain, "Locked. Unlock it with git worktree unlock followed by the folder above, then remove it.")
    }

    func testTheRemovalWarningNamesSubmodulesBesideWhateverElseWouldGo() {
        func warning(changes: Int = 0, hasSubmodules: Bool = false, readError: String? = nil) -> String {
            ActionPaneCopy.removalWarning(WorktreeDetails(
                repoName: "api", repoPath: "/repo", worktree: Worktree(path: "/repo-fix", branch: "fix/rate-limits"),
                changes: (0..<changes).map { ChangedFile(status: "M", path: "\($0).txt") }, ignoredCount: 0, firstIgnored: nil,
                hasSubmodules: hasSubmodules, headIsKept: true, lastCommit: nil, driveConnected: true, readError: readError
            ))
        }
        let both = "It also has submodules, which are deleted along with any changes or unpushed commits in them."
        XCTAssertEqual(warning(changes: 2), "This folder has 2 uncommitted files. Removing it deletes them for good.")
        XCTAssertEqual(warning(changes: 2, hasSubmodules: true), "This folder has 2 uncommitted files. Removing it deletes them for good. \(both)")
        XCTAssertEqual(warning(readError: "boom"), ActionPaneCopy.unreadableWarning)
        XCTAssertEqual(warning(hasSubmodules: true, readError: "boom"), "\(ActionPaneCopy.unreadableWarning) \(both)")
        XCTAssertEqual(warning(hasSubmodules: true), "This folder has submodules. Removing it deletes them and any changes or unpushed commits in them for good.")
    }

    func testAWorktreeThatIsKeptSaysWhatToDoFirst() {
        XCTAssertEqual(
            ActionPaneCopy.blockedWorktree(reason: WorktreeRemoval.holdsRepo, worktreeInside: ".claude/worktrees/fix").plain,
            "Another repo is inside its folder, at .claude/worktrees/fix. Removing this folder would delete that one too, so move it out or remove it first."
        )
        XCTAssertEqual(
            ActionPaneCopy.blockedWorktree(reason: WorktreeRemoval.rebasing, worktreeInside: nil).plain,
            "In the middle of a rebase. Finish or stop it, then remove this folder."
        )
        XCTAssertEqual(ActionPaneCopy.blockedWorktree(reason: WorktreeRemoval.checking, worktreeInside: nil).plain, WorktreeRemoval.checking)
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

    func testAFailedRowOffersExcludeAndASkippedOneDoesNot() {
        XCTAssertTrue(MenuRowAction.attention(.failed(reason: "x")).contains(.exclude))
        XCTAssertFalse(MenuRowAction.attention(.skipped(reason: "x", behind: 1)).contains(.exclude))
        XCTAssertEqual(MenuRowAction.exclude.title, "Exclude")
        XCTAssertFalse(MenuRowAction.exclude.waitsForIdle)
    }

    func testSyncThisRepoComesFirstAndWaitsItsTurn() {
        XCTAssertEqual(MenuRowAction.notPulled.first, .syncRepo)
        XCTAssertEqual(MenuRowAction.attention(.failed(reason: "x")).first, .syncRepo)
        XCTAssertEqual(MenuRowAction.offMain(nil).first, .syncRepo)
        XCTAssertFalse(MenuRowAction.worktree(repoPath: "/code/api").contains(.syncRepo))
        XCTAssertTrue(MenuRowAction.syncRepo.waitsForIdle)
    }

    @MainActor func testExcludeActionExcludesExactlyThatRepo() {
        let model = AppModel(mode: .preview)
        MenuRowAction.exclude.perform(on: "/work/acme/docs", model: model)
        XCTAssertEqual(model.exclusions.map(RepoPaths.key), [RepoPaths.key("/work/acme/docs")])
    }

    func testRepoNotFoundPointsAtTheRightClickMenu() {
        XCTAssertTrue(SyncEngine.repoNotFoundReason.hasSuffix("Right-click to exclude it if you no longer need it."))
    }

    func testAnUnreachablePullSaysItTriesAgain() {
        XCTAssertEqual(MenuListCopy.attentionReason(SyncEngine.unreachableReason), "Couldn't reach GitHub. It tries again on the next sync.")
        XCTAssertEqual(MenuListCopy.attentionReason("Uncommitted changes on main"), "Uncommitted changes on main")
    }

    @MainActor func testUpdateWithNoGhLoginOpensTheReleasePage() throws {
        let page = try XCTUnwrap(URL(string: "https://example.com/acme/releases/tag/v9.9.9"))
        let opened = expectation(description: "release page opened")
        var urls: [URL] = []
        let model = AppModel(mode: .preview, openURL: { urls.append($0); opened.fulfill() })
        model.showPreviewUpdate(
            AppModel.AvailableUpdate(version: try XCTUnwrap(Version("9.9.9")), release: Release(tag: "v9.9.9", htmlURL: page, zipAssetID: nil)),
            failed: false
        )
        model.installUpdate()
        wait(for: [opened], timeout: 5)
        XCTAssertEqual(urls, [page])
        XCTAssertTrue(model.updateFailed)
        XCTAssertFalse(model.isInstallingUpdate)
    }

    @MainActor func testWhatsNewLinkOpensTheReleasePageAndChangesNothing() throws {
        let page = try XCTUnwrap(URL(string: "https://example.com/acme/releases/tag/v9.9.9"))
        var urls: [URL] = []
        let model = AppModel(mode: .preview, openURL: { urls.append($0) })
        model.openReleaseNotes()
        XCTAssertEqual(urls, [])
        model.showPreviewUpdate(
            AppModel.AvailableUpdate(version: try XCTUnwrap(Version("9.9.9")), release: Release(tag: "v9.9.9", htmlURL: page, zipAssetID: nil)),
            failed: false
        )
        model.openReleaseNotes()
        XCTAssertEqual(urls, [page])
        XCTAssertFalse(model.updateFailed)
        XCTAssertFalse(model.isInstallingUpdate)
        XCTAssertNotNil(model.availableUpdate)
    }
}
