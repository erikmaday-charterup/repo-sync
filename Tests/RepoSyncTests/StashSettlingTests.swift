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

    func testOnlyAPlainRestoreSettlesOnTheRow() {
        XCTAssertTrue(StashSettling.settlesOnRow(.usual(branch: "main")))
        XCTAssertFalse(StashSettling.settlesOnRow(.inWorktree(branch: "main", path: "/tmp/w")))
        XCTAssertFalse(StashSettling.settlesOnRow(.newBranch(suggested: "x", reason: .deleted)))
        XCTAssertFalse(StashSettling.settlesOnRow(.waiting(folder: "web-app")))
    }

    func testHoldsForAboutASecondThenReleases() {
        let clock = FakeClock()
        let settler = StashSettler(schedule: clock.schedule)
        var released = 0
        let settling = SettlingStash(stash: stash("a"), index: 0)
        settler.begin(settling) { released += 1 }
        XCTAssertEqual(settler.current, settling)
        XCTAssertEqual(clock.pending.map(\.delay), [1])
        XCTAssertEqual(released, 0)
        clock.fire()
        XCTAssertNil(settler.current)
        XCTAssertEqual(released, 1)
    }

    func testANewRestoreReplacesTheOneInFlight() {
        let clock = FakeClock()
        let settler = StashSettler(schedule: clock.schedule)
        var released = 0
        settler.begin(SettlingStash(stash: stash("a"), index: 0)) { released += 1 }
        let second = SettlingStash(stash: stash("b"), index: 1)
        settler.begin(second) { released += 1 }
        clock.fire(0)
        XCTAssertEqual(settler.current, second)
        clock.fire(1)
        XCTAssertNil(settler.current)
        XCTAssertEqual(released, 1)
    }

    func testCancelDropsTheRowWithoutReleasing() {
        let clock = FakeClock()
        let settler = StashSettler(schedule: clock.schedule)
        var released = 0
        settler.begin(SettlingStash(stash: stash("a"), index: 0)) { released += 1 }
        settler.cancel()
        clock.fire()
        XCTAssertNil(settler.current)
        XCTAssertEqual(released, 0)
    }
}
