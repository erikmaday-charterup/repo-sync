import XCTest
@testable import RepoSync

final class MenuRowPolishTests: XCTestCase {
    func testRedProblemMarksKeepFullStrength() {
        XCTAssertTrue(MarkTone.failure.isProblem)
        XCTAssertFalse(MarkTone.attention.isProblem)
        XCTAssertTrue(RepoTable.statusSymbol(for: .failed(reason: "timed out")).isProblem)
        XCTAssertFalse(RepoTable.statusSymbol(for: .skipped(reason: "local changes", behind: 0)).isProblem)
        XCTAssertFalse(RepoTable.statusSymbol(for: .current).isProblem)
        XCTAssertFalse(RepoTable.statusSymbol(for: nil).isProblem)
        let run = SyncRun(started: Date(timeIntervalSince1970: 0), duration: 5, trigger: .schedule, repoCount: 3)
        var failed = run
        failed.failed = [FailedRepo(name: "api", reason: "timed out")]
        XCTAssertTrue(HistoryRunMark.symbol(for: failed).isProblem)
        XCTAssertFalse(HistoryRunMark.symbol(for: run).isProblem)
        XCTAssertTrue(GitHubSettingsRows.Mark.broken.isProblem)
        XCTAssertFalse(GitHubSettingsRows.Mark.works.isProblem)
        XCTAssertFalse(GitHubSettingsRows.Mark.unknown.isProblem)
    }

    func testOnlyABrokenGitHubMarkPutsItsStatusInThePrimaryColor() {
        XCTAssertTrue(GitHubSettingsRows.emphasizesText(.broken))
        XCTAssertFalse(GitHubSettingsRows.emphasizesText(.works))
        XCTAssertFalse(GitHubSettingsRows.emphasizesText(.unknown))
        XCTAssertFalse(GitHubSettingsRows.emphasizesText(nil))
    }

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
            "Locked: kept for the release build. Unlock it with git worktree unlock followed by the folder above, then remove it."
        )
        XCTAssertEqual(ActionPaneCopy.lockedWorktree(reason: "").plain, "Locked. Unlock it with git worktree unlock followed by the folder above, then remove it.")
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

final class RestingLineTests: XCTestCase {
    private func clean(count: Int = 86) -> RestingLine.State {
        RestingLine.State(repoCount: count, outcomes: [.current, .pulled(commits: 2)])
    }

    func testCleanPanelSaysEveryRepoIsUpToDate() {
        XCTAssertEqual(RestingLine.text(clean()), "All 86 repos are up to date.")
    }

    func testOneRepoReadsInTheSingular() {
        XCTAssertEqual(RestingLine.text(clean(count: 1)), "Your repo is up to date.")
    }

    func testNothingSyncedOrNoReposShowsNothing() {
        XCTAssertNil(RestingLine.text(RestingLine.State(repoCount: 3, outcomes: [])))
        XCTAssertNil(RestingLine.text(RestingLine.State(repoCount: 0, outcomes: [.current])))
    }

    func testEachConditionHidesIt() {
        let changes: [(String, (inout RestingLine.State) -> Void)] = [
            ("problem", { $0.hasProblemNotices = true }), ("calm", { $0.hasCalmNotices = true }),
            ("access banner", { $0.hasAccessBanner = true }), ("result", { $0.hasResult = true }),
            ("offMain", { $0.hasOffMain = true }), ("stash", { $0.hasStashes = true }),
            ("worktree", { $0.hasWorktrees = true }), ("attention", { $0.hasAttention = true }),
            ("deleted", { $0.hasDeleted = true }), ("busy", { $0.isBusy = true }),
            ("unreachable", { $0.isReachable = false }),
            ("unsynced", { $0.unsyncedCount = 2 }), ("live not loaded", { $0.liveLoaded = false }),
            ("last run had problems", { $0.lastRunClean = false }),
            ("skipped", { $0.outcomes.append(.skipped(reason: "Uncommitted changes", behind: 1)) }),
            ("failed", { $0.outcomes.append(.failed(reason: "Timed out")) })
        ]
        for (name, change) in changes {
            var state = clean()
            change(&state)
            XCTAssertNil(RestingLine.text(state), name)
        }
    }
}

final class TextButtonTintTests: XCTestCase {
    func testQuietActionsRestSecondaryAndTakeTheAccentWhenActive() {
        XCTAssertEqual(TextButtonTint.resolve(quiet: true, enabled: true, active: false), .secondary)
        XCTAssertEqual(TextButtonTint.resolve(quiet: true, enabled: true, active: true), .accent)
    }

    func testOrdinaryButtonsStayAccentAndDisabledStaysTertiary() {
        XCTAssertEqual(TextButtonTint.resolve(quiet: false, enabled: true, active: false), .accent)
        XCTAssertEqual(TextButtonTint.resolve(quiet: true, enabled: false, active: true), .tertiary)
        XCTAssertEqual(TextButtonTint.resolve(quiet: false, enabled: false, active: false), .tertiary)
    }

    func testRowsReserveTheHoverActionHeight() {
        XCTAssertEqual(MenuRowMetrics.actionHeight, 18)
    }
}

final class StatusAnimationTests: XCTestCase {
    func testReduceMotionNeverAnimates() {
        XCTAssertFalse(StatusAnimation<Int>.animates(reduceMotion: true))
    }
}
