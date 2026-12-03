import XCTest
@testable import RepoSync

@MainActor
final class StashSettlingTests: XCTestCase {
    private func stash(_ hash: String) -> RepoSyncStash {
        RepoSyncStash(repoName: "acme-\(hash)", repoPath: "/code/acme-\(hash)", hash: hash, base: "b", branch: "wip", created: Date(timeIntervalSince1970: 0), files: [])
    }

    private final class FakeClock {
        var pending: [(delay: TimeInterval, action: @MainActor () -> Void, cancelled: Bool)] = []
        var cancels = 0

        func schedule(_ delay: TimeInterval, _ action: @escaping @MainActor () -> Void) -> () -> Void {
            pending.append((delay, action, false))
            let index = pending.count - 1
            return { [self] in cancels += 1; pending[index].cancelled = true }
        }

        @MainActor func fire(_ index: Int = 0) {
            guard !pending[index].cancelled else { return }
            pending[index].action()
        }
    }

    func testRestoredRowIsPutBackWhereItWas() {
        let rows = StashSettling.rows([stash("a"), stash("c")], settling: SettlingStash(stash: stash("b"), index: 1))
        XCTAssertEqual(rows.map(\.hash), ["a", "b", "c"])
    }

    func testIndexPastTheEndAppends() {
        let rows = StashSettling.rows([stash("a")], settling: SettlingStash(stash: stash("b"), index: 9))
        XCTAssertEqual(rows.map(\.hash), ["a", "b"])
    }

    func testLastStashKeepsItsSectionWhileSettling() {
        XCTAssertEqual(StashSettling.rows([], settling: SettlingStash(stash: stash("a"), index: 0)).map(\.hash), ["a"])
        XCTAssertTrue(StashSettling.rows([], settling: nil).isEmpty)
    }

    func testRowStillListedIsNotDuplicated() {
        let rows = StashSettling.rows([stash("a"), stash("b")], settling: SettlingStash(stash: stash("b"), index: 0))
        XCTAssertEqual(rows.map(\.hash), ["a", "b"])
    }

    func testOnlyAPlainRestoreThatStayedOnItsBranchSettlesOnTheRow() {
        let stayed = RestoreOutcome.restored(files: 1, branch: "main", repo: "api", switchedBranch: false)
        let switched = RestoreOutcome.restored(files: 1, branch: "main", repo: "api", switchedBranch: true)
        XCTAssertTrue(StashSettling.settlesOnRow(stayed, mode: .usual(branch: "main")))
        XCTAssertFalse(StashSettling.settlesOnRow(switched, mode: .usual(branch: "main")))
        XCTAssertFalse(StashSettling.settlesOnRow(stayed, mode: .inWorktree(branch: "main", path: "/tmp/w")))
        XCTAssertFalse(StashSettling.settlesOnRow(switched, mode: .newBranch(suggested: "x", reason: .deleted)))
        XCTAssertFalse(StashSettling.settlesOnRow(.refused(reason: "api has uncommitted changes"), mode: .usual(branch: "main")))
        XCTAssertFalse(StashSettling.settlesOnRow(.failed(reason: "conflict"), mode: .usual(branch: "main")))
        XCTAssertFalse(StashSettling.settlesOnRow(stayed, mode: .waiting(folder: "web-app")))
    }

    func testQuickReloadHoldsTheCheckForTheFullSecond() {
        let clock = FakeClock()
        let settler = StashSettler(schedule: clock.schedule)
        var released = 0
        let settling = SettlingStash(stash: stash("a"), index: 0)
        settler.begin(settling) { released += 1 }
        XCTAssertEqual(clock.pending.map(\.delay), [1])
        settler.reloadFinished(settling)
        XCTAssertEqual(settler.current, settling)
        XCTAssertEqual(released, 0)
        clock.fire()
        XCTAssertNil(settler.current)
        XCTAssertEqual(released, 1)
    }

    func testSlowReloadHoldsTheCheckUntilTheListHasReloaded() {
        let clock = FakeClock()
        let settler = StashSettler(schedule: clock.schedule)
        var released = 0
        let settling = SettlingStash(stash: stash("a"), index: 0)
        settler.begin(settling) { released += 1 }
        clock.fire()
        XCTAssertEqual(settler.current, settling)
        XCTAssertEqual(released, 0)
        settler.reloadFinished(settling)
        XCTAssertNil(settler.current)
        XCTAssertEqual(released, 1)
    }

    func testClosingThePanelDuringASlowReloadLetsTheRowGoOnceTheListReloads() {
        let clock = FakeClock()
        let settler = StashSettler(schedule: clock.schedule)
        var released = 0
        let settling = SettlingStash(stash: stash("a"), index: 0)
        settler.begin(settling) { released += 1 }
        settler.panelClosed()
        XCTAssertEqual(settler.current, settling)
        XCTAssertEqual(released, 0)
        XCTAssertEqual(clock.cancels, 1)
        settler.reloadFinished(settling)
        XCTAssertNil(settler.current)
        XCTAssertEqual(released, 1)
        clock.fire()
        XCTAssertEqual(released, 1)
    }

    func testClosingThePanelAfterTheReloadLetsTheRowGoAtOnce() {
        let clock = FakeClock()
        let settler = StashSettler(schedule: clock.schedule)
        var released = 0
        let settling = SettlingStash(stash: stash("a"), index: 0)
        settler.begin(settling) { released += 1 }
        settler.reloadFinished(settling)
        settler.panelClosed()
        XCTAssertNil(settler.current)
        XCTAssertEqual(released, 1)
    }

    func testClosingThePanelWithNothingSettlingDoesNothing() {
        let clock = FakeClock()
        let settler = StashSettler(schedule: clock.schedule)
        settler.panelClosed()
        XCTAssertTrue(clock.pending.isEmpty)
        XCTAssertEqual(clock.cancels, 0)
    }

    func testANewRestoreReplacesTheOneInFlight() {
        let clock = FakeClock()
        let settler = StashSettler(schedule: clock.schedule)
        var released: [String] = []
        let first = SettlingStash(stash: stash("a"), index: 0)
        settler.begin(first) { released.append("a") }
        settler.reloadFinished(first)
        let second = SettlingStash(stash: stash("b"), index: 1)
        settler.begin(second) { released.append("b") }
        clock.fire(0)
        settler.reloadFinished(first)
        XCTAssertEqual(settler.current, second)
        XCTAssertEqual(released, [])
        settler.reloadFinished(second)
        clock.fire(1)
        XCTAssertNil(settler.current)
        XCTAssertEqual(released, ["b"])
    }

    func testCancelDropsTheRowWithoutReleasing() {
        let clock = FakeClock()
        let settler = StashSettler(schedule: clock.schedule)
        var released = 0
        let settling = SettlingStash(stash: stash("a"), index: 0)
        settler.begin(settling) { released += 1 }
        settler.cancel()
        settler.reloadFinished(settling)
        clock.fire()
        XCTAssertNil(settler.current)
        XCTAssertEqual(released, 0)
    }
}
