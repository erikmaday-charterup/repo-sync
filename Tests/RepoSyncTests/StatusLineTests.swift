import XCTest
@testable import RepoSync

final class StatusLineTests: XCTestCase {
    private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

    private func idle(_ change: (inout StatusLine.State) -> Void = { _ in }) -> StatusLine.State {
        var state = StatusLine.State(
            tally: RepoTally(current: 86), lastSync: now.addingTimeInterval(-240), nextSync: now.addingTimeInterval(56 * 60)
        )
        change(&state)
        return state
    }

    private func part(_ kind: StatusLine.Part.Kind, _ count: Int) -> StatusLine.Part {
        StatusLine.Part(kind: kind, count: count)
    }

    func testASyncSaysHowFarItHasGot() {
        let state = idle { $0.isSyncing = true; $0.done = 39; $0.total = 78 }
        XCTAssertEqual(StatusLine.headline(state), "Syncing 39 of 78")
        XCTAssertEqual(StatusLine.detail(state, now: now), "Last synced 4 min ago")
        XCTAssertEqual(StatusLine.parts(state), [part(.upToDate, 39), part(.waiting, 39)])
    }

    func testCloningSaysHowFarItHasGot() {
        let state = idle { $0.isSyncing = true; $0.isCloning = true; $0.done = 21; $0.total = 74 }
        XCTAssertEqual(StatusLine.headline(state), "Cloning 21 of 74")
    }

    func testTheFirstSyncSaysSo() {
        let state = idle { $0.isSyncing = true; $0.done = 1; $0.total = 74; $0.lastSync = nil }
        XCTAssertEqual(StatusLine.detail(state, now: now), "First sync")
    }

    func testStoppingClonesSaysSo() {
        let state = idle { $0.isSyncing = true; $0.isCloning = true; $0.isStoppingClones = true; $0.done = 21; $0.total = 74 }
        XCTAssertEqual(StatusLine.detail(state, now: now), StoppedCloningCopy.stopping)
    }

    func testASyncWithNoTotalYetIsCheckingGitHub() {
        let state = idle { $0.isSyncing = true }
        XCTAssertEqual(StatusLine.headline(state), "Syncing")
        XCTAssertEqual(StatusLine.detail(state, now: now), "Checking GitHub")
        XCTAssertEqual(StatusLine.parts(state), [part(.upToDate, 15), part(.waiting, 85)])
    }

    func testEverythingPulledLeadsWithHowManyAreUpToDate() {
        XCTAssertEqual(StatusLine.headline(idle()), "All 86 up to date")
        XCTAssertEqual(StatusLine.headline(idle { $0.tally = RepoTally(current: 1) }), "Up to date")
        XCTAssertEqual(StatusLine.headline(idle { $0.tally = RepoTally(current: 80, offDefault: 6) }), "All 86 up to date")
        XCTAssertEqual(StatusLine.detail(idle(), now: now), "Synced 4 min ago, next in 56 min")
    }

    func testWhatWasNotPulledComesOffTheCountAndColoursTheBar() {
        let state = idle { $0.tally = RepoTally(current: 80, offDefault: 3, notPulled: 2, failed: 1) }
        XCTAssertEqual(StatusLine.headline(state), "83 of 86 up to date")
        XCTAssertEqual(StatusLine.parts(state), [part(.upToDate, 80), part(.offDefault, 3), part(.notPulled, 2), part(.failed, 1)])
    }

    func testNothingToSyncAndNothingSyncedYetReadDifferently() {
        XCTAssertEqual(StatusLine.headline(idle { $0.tally = RepoTally() }), "No repos yet")
        XCTAssertEqual(StatusLine.headline(idle { $0.tally = RepoTally(waiting: 4) }), "Not synced yet")
        XCTAssertEqual(StatusLine.headline(idle { $0.lastSync = nil }), "Not synced yet")
        XCTAssertEqual(StatusLine.parts(idle { $0.tally = RepoTally() }), [part(.waiting, 1)])
    }

    func testARefusedLoginNamesGitHubsStateAndEmptiesTheBar() {
        let state = idle { $0.access = .refused(detail: "Permission denied (publickey)") }
        XCTAssertEqual(StatusLine.headline(state), "GitHub login refused")
        XCTAssertEqual(StatusLine.detail(state, now: now), "Synced 4 min ago, next in 56 min")
        XCTAssertEqual(StatusLine.parts(state), [part(.unknown, 1)])
    }

    func testARefusedRequestNamesGitHubsState() {
        let state = idle { $0.access = .refused(detail: "ERROR: Repository not found."); $0.overHTTPS = false }
        XCTAssertEqual(StatusLine.headline(state), "GitHub refused")
    }

    func testOfflineWaitsForTheNetwork() {
        let state = idle { $0.access = .unreachable(detail: "Could not resolve host"); $0.reachability = .offline }
        XCTAssertEqual(StatusLine.headline(state), "Offline")
        XCTAssertEqual(StatusLine.detail(state, now: now), "Synced 4 min ago, waiting for a connection")
        XCTAssertEqual(StatusLine.detail(idle { $0.reachability = .offline; $0.lastSync = nil }, now: now), "Waiting for a connection")
        XCTAssertEqual(StatusLine.parts(state), [part(.unknown, 1)])
    }

    func testAnUnansweredGitHubSaysWhenItTriesAgain() {
        let retrying = idle {
            $0.access = .unreachable(detail: "Connection timed out"); $0.reachability = .retrying; $0.nextSync = self.now.addingTimeInterval(50)
        }
        XCTAssertEqual(StatusLine.headline(retrying), "GitHub not reachable")
        XCTAssertEqual(StatusLine.detail(retrying, now: now), "Synced 4 min ago, next in 1 min")
    }

    func testADueOrUnscheduledSyncStillReadsAsASentence() {
        func detail(nextIn seconds: TimeInterval?) -> String {
            StatusLine.detail(idle { $0.nextSync = seconds.map(self.now.addingTimeInterval) }, now: now)
        }
        XCTAssertEqual(detail(nextIn: 30), "Synced 4 min ago, next due now")
        XCTAssertEqual(detail(nextIn: nil), "Synced 4 min ago, not scheduled")
        XCTAssertEqual(detail(nextIn: 3 * 3600), "Synced 4 min ago, next in 3 hr")
        XCTAssertEqual(StatusLine.detail(idle { $0.lastSync = nil }, now: now), "Next in 56 min")
    }

    func testTheSidebarOnlySaysWhenItLastSynced() {
        XCTAssertEqual(StatusLine.shortDetail(idle(), now: now), "Synced 4 min ago")
        XCTAssertEqual(StatusLine.shortDetail(idle { $0.lastSync = self.now.addingTimeInterval(-10) }, now: now), "Synced just now")
        XCTAssertEqual(StatusLine.shortDetail(idle { $0.isSyncing = true; $0.done = 1; $0.total = 2 }, now: now), "Last synced 4 min ago")
    }

    func testAGitHubCheckThatHasNotRunIsNotAProblem() {
        XCTAssertEqual(StatusLine.headline(idle { $0.access = .unknown }), "All 86 up to date")
    }

    func testProgressNeverRunsPastItsTotal() {
        XCTAssertEqual(StatusLine.progress(done: 9, total: 4), [part(.upToDate, 4)])
        XCTAssertEqual(StatusLine.progress(done: 0, total: 4), [part(.waiting, 4)])
        XCTAssertEqual(StatusLine.progress(done: 0, total: nil), [part(.upToDate, 1)])
    }

    func testEachRepoCountsOnceUnderItsMostPressingState() {
        func live(_ name: String, on branch: String = "main") -> RepoLive {
            RepoLive(name: name, path: "/code/\(name)", branch: branch, defaultBranch: "main", worktrees: [])
        }
        func status(_ name: String, _ outcome: RepoOutcome) -> RepoStatus { RepoStatus(name: name, path: "/code/\(name)", outcome: outcome) }
        let names = ["api", "web-app", "docs-site", "infra", "storefront", "new-repo"]
        let tally = RepoTally.count(
            paths: names.map { "/code/\($0)" },
            statuses: [
                status("api", .current), status("web-app", .pulled(commits: 2)), status("docs-site", .skipped(reason: "local changes", behind: 2)),
                status("infra", .failed(reason: "timed out")), status("storefront", .current), status("removed", .failed(reason: "gone"))
            ],
            live: [live("api"), live("web-app", on: "feature/login"), live("docs-site", on: "fix/links"), live("infra", on: "fix/links"), live("storefront")]
        )
        XCTAssertEqual(tally, RepoTally(current: 2, offDefault: 1, notPulled: 1, failed: 1, waiting: 1))
        XCTAssertEqual(tally.total, names.count)
    }
}
