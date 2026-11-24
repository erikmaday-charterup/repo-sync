import XCTest
@testable import RepoSync

final class ActionGateTests: XCTestCase {
    func testActionStartsWhenNothingIsSyncing() {
        var gate = ActionGate()

        XCTAssertTrue(gate.requestAction(isSyncing: false))
    }

    func testActionRequestedWhileSyncingDoesNotStart() {
        var gate = ActionGate()

        XCTAssertFalse(gate.requestAction(isSyncing: true))
        XCTAssertFalse(gate.actionFinished())
    }

    func testSyncRequestedWhileActingIsDeferredUntilTheActionEnds() {
        var gate = ActionGate()

        XCTAssertFalse(gate.requestSync(isActing: true))
        XCTAssertTrue(gate.actionFinished())
        XCTAssertFalse(gate.actionFinished())
    }

    func testSyncRequestedWhileIdleStartsImmediately() {
        var gate = ActionGate()

        XCTAssertTrue(gate.requestSync(isActing: false))
        XCTAssertFalse(gate.actionFinished())
    }

    func testRepeatedSyncRequestsWhileActingDeferOnlyOnce() {
        var gate = ActionGate()

        XCTAssertFalse(gate.requestSync(isActing: true))
        XCTAssertFalse(gate.requestSync(isActing: true))
        XCTAssertTrue(gate.actionFinished())
        XCTAssertFalse(gate.actionFinished())
    }

    func testBackgroundRefreshWaitsForARunningAction() {
        let gate = ActionGate()

        XCTAssertFalse(gate.allowsBackgroundRefresh(isActing: true))
        XCTAssertTrue(gate.allowsBackgroundRefresh(isActing: false))
    }
}
