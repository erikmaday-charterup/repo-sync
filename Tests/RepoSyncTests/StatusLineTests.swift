import XCTest
@testable import RepoSync

final class StatusLineTests: XCTestCase {
    private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

    private func idle(_ change: (inout StatusLine.State) -> Void = { _ in }) -> StatusLine.State {
        var state = StatusLine.State(lastSync: now.addingTimeInterval(-240), nextSync: now.addingTimeInterval(56 * 60))
        change(&state)
        return state
    }

    func testASyncSaysHowFarItHasGot() {
        let state = idle { $0.isSyncing = true; $0.done = 39; $0.total = 78 }
        XCTAssertEqual(StatusLine.headline(state, now: now), "Syncing")
        XCTAssertEqual(StatusLine.detail(state, now: now), "39 of 78 repos")
        XCTAssertEqual(StatusLine.tone(state), .active)
    }

    func testCloningSaysHowFarItHasGot() {
        let state = idle { $0.isSyncing = true; $0.isCloning = true; $0.done = 21; $0.total = 74 }
        XCTAssertEqual(StatusLine.headline(state, now: now), "Cloning")
        XCTAssertEqual(StatusLine.detail(state, now: now), "21 of 74 repos")
        XCTAssertEqual(StatusLine.tone(state), .active)
    }

    func testStoppingClonesSaysSo() {
        let state = idle { $0.isSyncing = true; $0.isCloning = true; $0.isStoppingClones = true; $0.done = 21; $0.total = 74 }
        XCTAssertEqual(StatusLine.detail(state, now: now), "Stopping…")
    }

    func testASyncWithNoTotalYetIsCheckingGitHub() {
        let state = idle { $0.isSyncing = true }
        XCTAssertEqual(StatusLine.headline(state, now: now), "Syncing")
        XCTAssertEqual(StatusLine.detail(state, now: now), "Checking GitHub")
    }

    func testEverythingUpToDateLeadsWithTheRestingLine() {
        let state = idle { $0.resting = RestingLine.text(RestingLine.State(repoCount: 86, outcomes: [.current])) }
        XCTAssertEqual(StatusLine.headline(state, now: now), "All 86 repos are up to date")
        XCTAssertEqual(StatusLine.detail(state, now: now), "Synced 4 min ago. Next sync in 56 min.")
        XCTAssertEqual(StatusLine.tone(state), .success)
    }

    func testWithThingsListedBelowItSaysWhenItSynced() {
        let state = idle()
        XCTAssertEqual(StatusLine.headline(state, now: now), "Synced 4 min ago")
        XCTAssertEqual(StatusLine.detail(state, now: now), "Next sync in 56 min")
        XCTAssertEqual(StatusLine.tone(state), .neutral)
    }

    func testARefusedLoginNamesGitHubsState() {
        let state = idle { $0.access = .refused(detail: "Permission denied (publickey)") }
        XCTAssertEqual(StatusLine.headline(state, now: now), "GitHub login refused")
        XCTAssertEqual(StatusLine.detail(state, now: now), "Synced 4 min ago. Next sync in 56 min.")
        XCTAssertEqual(StatusLine.tone(state), .failure)
    }

    func testARefusedRequestNamesGitHubsState() {
        let state = idle { $0.access = .refused(detail: "ERROR: Repository not found."); $0.overHTTPS = false }
        XCTAssertEqual(StatusLine.headline(state, now: now), "GitHub refused")
        XCTAssertEqual(StatusLine.tone(state), .failure)
    }

    func testOfflineWaitsForTheNetwork() {
        let state = idle { $0.access = .unreachable(detail: "Could not resolve host"); $0.reachability = .offline }
        XCTAssertEqual(StatusLine.headline(state, now: now), "GitHub offline")
        XCTAssertEqual(StatusLine.detail(state, now: now), "Synced 4 min ago. Next sync when online.")
        XCTAssertEqual(StatusLine.tone(state), .failure)
    }

    func testAnUnansweredGitHubSaysWhenItTriesAgain() {
        let retrying = idle {
            $0.access = .unreachable(detail: "Connection timed out"); $0.reachability = .retrying; $0.nextSync = self.now.addingTimeInterval(50)
        }
        XCTAssertEqual(StatusLine.headline(retrying, now: now), "GitHub not reachable")
        XCTAssertEqual(StatusLine.detail(retrying, now: now), "Synced 4 min ago. Next sync in 1 min.")
        let failing = idle { $0.access = .unreachable(detail: "Connection timed out"); $0.reachability = .failing; $0.nextSync = self.now.addingTimeInterval(-5) }
        XCTAssertEqual(StatusLine.detail(failing, now: now), "Synced 4 min ago. Next sync in 1 min.")
        XCTAssertEqual(StatusLine.tone(failing), .failure)
    }

    func testADueOrUnscheduledSyncStillReadsAsASentence() {
        XCTAssertEqual(StatusLine.detail(idle { $0.nextSync = self.now.addingTimeInterval(30) }, now: now), "Next sync due now")
        XCTAssertEqual(StatusLine.detail(idle { $0.nextSync = nil }, now: now), "Next sync not scheduled")
        XCTAssertEqual(StatusLine.detail(idle { $0.nextSync = self.now.addingTimeInterval(3 * 3600) }, now: now), "Next sync in 3 hr")
    }

    func testTheLastSyncReadsAsASentenceAtEveryAge() {
        XCTAssertEqual(StatusLine.headline(idle { $0.lastSync = self.now.addingTimeInterval(-10) }, now: now), "Synced just now")
        XCTAssertEqual(StatusLine.headline(idle { $0.lastSync = self.now.addingTimeInterval(-2 * 86_400) }, now: now), "Synced 2 days ago")
        XCTAssertEqual(StatusLine.headline(idle { $0.lastSync = nil }, now: now), "Not synced yet")
    }

    func testAGitHubCheckThatHasNotRunIsNotAProblem() {
        let state = idle { $0.access = .unknown }
        XCTAssertEqual(StatusLine.headline(state, now: now), "Synced 4 min ago")
        XCTAssertEqual(StatusLine.tone(state), .neutral)
    }

    func testTheDotShowsTheMostPressingStateFirst() {
        var state = idle {
            $0.isSyncing = true
            $0.access = .refused(detail: "Permission denied (publickey)")
            $0.hasProblem = true
            $0.resting = "All 86 repos are up to date."
        }
        XCTAssertEqual(StatusLine.tone(state), .active)
        state.isSyncing = false
        XCTAssertEqual(StatusLine.tone(state), .failure)
        state.access = .working
        XCTAssertEqual(StatusLine.tone(state), .attention)
        state.hasProblem = false
        XCTAssertEqual(StatusLine.tone(state), .success)
        state.resting = nil
        XCTAssertEqual(StatusLine.tone(state), .neutral)
    }

    func testAProblemBelowLeavesTheWordsAlone() {
        let state = idle { $0.hasProblem = true }
        XCTAssertEqual(StatusLine.headline(state, now: now), "Synced 4 min ago")
        XCTAssertEqual(StatusLine.detail(state, now: now), "Next sync in 56 min")
    }

    @MainActor
    func testOnlyWhatThePersonHasToFixCountsAsAProblem() {
        func shows(_ outcome: RepoOutcome, result: String? = nil, failed: Bool = false) -> Bool {
            let model = AppModel(mode: .preview)
            model.showPreviewAccess(.working)
            model.showPreviewActions(
                live: [RepoLive(name: "web-app", path: "/code/web-app", branch: "feature/login", defaultBranch: "main", worktrees: [])],
                repoCount: 1, lastSync: now, stashes: [], restoreModes: [:], worktrees: [], plan: nil, result: result, resultFailed: failed
            )
            model.showPreviewStatuses([RepoStatus(name: "api", path: "/code/api", outcome: outcome)])
            return model.showsProblem
        }
        XCTAssertFalse(shows(.current))
        XCTAssertFalse(shows(.skipped(reason: "local changes", behind: 2)))
        XCTAssertFalse(shows(.current, result: "Moved web-app back to main."))
        XCTAssertTrue(shows(.failed(reason: "timed out")))
        XCTAssertTrue(shows(.current, result: "Couldn't move web-app back.", failed: true))

        let notices = AppModel(mode: .preview)
        Headless.showOneProblem(notices)
        XCTAssertTrue(notices.showsProblem)
    }

    func testTheProgressBarFillsItsShareAndShowsASegmentWithoutATotal() {
        XCTAssertEqual(ProgressBar.width(fraction: 0.5, in: 200), 100)
        XCTAssertEqual(ProgressBar.width(fraction: nil, in: 200), 30)
        XCTAssertEqual(ProgressBar.width(fraction: 1.4, in: 200), 200)
        XCTAssertEqual(ProgressBar.width(fraction: 0, in: 200), 0)
    }
}
