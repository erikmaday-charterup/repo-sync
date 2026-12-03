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
        XCTAssertNil(gate.actionFinished())
    }

    func testSyncRequestedWhileActingIsDeferredUntilTheActionEnds() {
        var gate = ActionGate()

        XCTAssertFalse(gate.requestSync(isActing: true, trigger: .manual))
        XCTAssertEqual(gate.actionFinished(), .manual)
        XCTAssertNil(gate.actionFinished())
    }

    func testSyncRequestedWhileIdleStartsImmediately() {
        var gate = ActionGate()

        XCTAssertTrue(gate.requestSync(isActing: false, trigger: .manual))
        XCTAssertNil(gate.actionFinished())
    }

    func testRepeatedSyncRequestsWhileActingDeferOnlyOnce() {
        var gate = ActionGate()

        XCTAssertFalse(gate.requestSync(isActing: true, trigger: .manual))
        XCTAssertFalse(gate.requestSync(isActing: true, trigger: .manual))
        XCTAssertEqual(gate.actionFinished(), .manual)
        XCTAssertNil(gate.actionFinished())
    }

    func testDeferredScheduledSyncKeepsItsTrigger() {
        var gate = ActionGate()

        XCTAssertFalse(gate.requestSync(isActing: true, trigger: .schedule))
        XCTAssertEqual(gate.actionFinished(), .schedule)
    }

    func testManualRequestOutranksTheScheduleEitherWay() {
        var gate = ActionGate()
        XCTAssertFalse(gate.requestSync(isActing: true, trigger: .schedule))
        XCTAssertFalse(gate.requestSync(isActing: true, trigger: .manual))
        XCTAssertEqual(gate.actionFinished(), .manual)

        XCTAssertFalse(gate.requestSync(isActing: true, trigger: .manual))
        XCTAssertFalse(gate.requestSync(isActing: true, trigger: .schedule))
        XCTAssertEqual(gate.actionFinished(), .manual)
    }

    func testBackgroundRefreshWaitsForARunningAction() {
        let gate = ActionGate()

        XCTAssertFalse(gate.allowsBackgroundRefresh(isActing: true))
        XCTAssertTrue(gate.allowsBackgroundRefresh(isActing: false))
    }

    func testDiscoveryRequestedWhileActingWaitsForTheActionToEnd() {
        var gate = ActionGate()

        XCTAssertFalse(gate.requestDiscovery(isActing: true))
        XCTAssertFalse(gate.requestDiscovery(isActing: true))
        XCTAssertTrue(gate.takeDeferredDiscovery())
        XCTAssertFalse(gate.takeDeferredDiscovery())
    }

    func testDiscoveryRequestedWhileIdleRunsNow() {
        var gate = ActionGate()

        XCTAssertTrue(gate.requestDiscovery(isActing: false))
        XCTAssertFalse(gate.takeDeferredDiscovery())
    }

    func testADiscoveryAskedForDuringTheActionsLastRefreshRunsOnceTheActionEnds() {
        var gate = ActionGate()
        XCTAssertFalse(gate.requestDiscovery(isActing: true))
        XCTAssertTrue(gate.takeDeferredDiscovery())

        XCTAssertFalse(gate.requestDiscovery(isActing: true))
        let after = gate.afterAction()

        XCTAssertNil(after.sync)
        XCTAssertTrue(after.discover)
        XCTAssertFalse(gate.afterAction().discover)
    }

    func testAHeldSyncScansFirstSoItCoversAHeldDiscovery() {
        var gate = ActionGate()
        XCTAssertFalse(gate.requestSync(isActing: true, trigger: .schedule))
        XCTAssertFalse(gate.requestDiscovery(isActing: true))

        let after = gate.afterAction()

        XCTAssertEqual(after.sync, .schedule)
        XCTAssertFalse(after.discover)
        XCTAssertFalse(gate.takeDeferredDiscovery())
    }
}
