import XCTest
@testable import RepoSync

// A hold keeps scheduled syncs from starting; anything a person asks for still runs.
@MainActor
final class AppModelHoldTests: XCTestCase {
    private var world: SandboxWorld!
    private let script = SyncScript()
    private let minute: TimeInterval = 60
    private let hour: TimeInterval = 60 * 60

    override func setUp() async throws {
        try await super.setUp()
        world = try SandboxWorld()
    }

    override func tearDown() async throws {
        await world?.cleanup()
        world = nil
        try await super.tearDown()
    }

    private func makeWorld() throws {
        try world.makeOrigin("acme-web", "api")
        try world.clone("acme-web", "api", into: "Code")
        world.save(RepoSources(orgs: [OrgFolder(owner: "acme-web", folderPath: world.path("Code"), enabled: true)], other: nil))
    }

    private func launch(firstNetworkReport: (() async -> Void)? = nil) async throws -> AppModel {
        let script = script
        return try await world.launch(syncRepo: { await script.result(for: $0) }, firstNetworkReport: firstNetworkReport)
    }

    // One clean sync, then the count of syncs starts again.
    private func launched() async throws -> AppModel {
        try makeWorld()
        let model = try await launch()
        XCTAssertEqual(script.calls, 1)
        XCTAssertNotNil(model.lastSync)
        script.set { _ in .current }
        return model
    }

    // Launched paused, with a last sync long enough ago that only the pause holds the next one.
    private func launchedOverdueAndPaused() async throws -> AppModel {
        let first = try await launched()
        first.pauseSyncing(.untilResumed)
        var state = try JSONDecoder().decode(PersistedState.self, from: Data(contentsOf: first.stateURL))
        state.lastSync = Date().addingTimeInterval(-2 * hour)
        try JSONEncoder().encode(state).write(to: first.stateURL)
        let model = try await launch()
        XCTAssertEqual(script.calls, 0)
        return model
    }

    // MARK: Pause

    func testAPausedScheduleStartsNothing() async throws {
        let model = try await launched()
        model.intervalMinutes = 15
        let now = Date()
        model.pauseSyncing(.oneHour(from: now))

        model.syncIfDue(now: now.addingTimeInterval(20 * minute))
        model.syncIfDue(now: now.addingTimeInterval(59 * minute))
        XCTAssertFalse(model.isSyncing)
        XCTAssertEqual(model.nextSync(at: now), now.addingTimeInterval(hour))

        model.syncIfDue(now: now.addingTimeInterval(hour + 15 * minute))
        XCTAssertTrue(model.isSyncing)
        await world.settle(model)
        XCTAssertEqual(script.calls, 1)
    }

    func testSyncStillRunsWhilePausedAndThePauseStays() async throws {
        let model = try await launched()
        let pause = SyncPause.oneHour(from: Date())
        model.pauseSyncing(pause)

        XCTAssertNotNil(model.syncNow())
        await world.settle(model)
        model.requestSync()
        await world.settle(model)

        XCTAssertEqual(script.calls, 2)
        XCTAssertEqual(model.pause, pause)
    }

    func testAPauseSurvivesARelaunch() async throws {
        let model = try await launched()
        let pause = SyncPause.oneHour(from: Date())
        model.pauseSyncing(pause)

        let relaunched = try await launch()
        XCTAssertEqual(relaunched.pause, pause)

        relaunched.resumeSyncing()
        await world.settle(relaunched)
        let resumed = try await launch()
        XCTAssertNil(resumed.pause)
    }

    func testAPauseThatEndsDuringSleepIsOverAfterTheWake() async throws {
        let model = try await launched()
        let now = Date()
        let woke = now.addingTimeInterval(8 * hour)
        model.pauseSyncing(.oneHour(from: now))
        model.macWillSleep(at: now)
        model.macDidWake(at: woke)

        model.timerTicked(at: woke.addingTimeInterval(minute))
        XCTAssertNil(model.pause)
        await world.settle(model)

        XCTAssertEqual(script.calls, 1)
    }

    func testResumeStartsADueSync() async throws {
        let model = try await launchedOverdueAndPaused()

        model.resumeSyncing()

        XCTAssertNil(model.pause)
        XCTAssertTrue(model.isSyncing)
        await world.settle(model)
        XCTAssertEqual(script.calls, 1)
    }

    func testResumeStartsNothingWhenNoneIsDue() async throws {
        let model = try await launched()
        model.pauseSyncing(.untilResumed)

        model.resumeSyncing()

        XCTAssertNil(model.pause)
        XCTAssertFalse(model.isSyncing)
        XCTAssertEqual(script.calls, 0)
    }

    // MARK: Network and power

    func testLeavingAHotspotStartsADueSync() async throws {
        let model = try await launchedOverdueAndPaused()
        model.noteNetworkPath(up: true, cost: .hotspot)
        model.resumeSyncing()
        XCTAssertEqual(model.hold(at: Date()), .hotspot)
        XCTAssertFalse(model.isSyncing)

        model.noteNetworkPath(up: true, cost: .normal)
        await waitUntil("a sync after leaving the hotspot") { self.script.calls == 1 }
        await world.settle(model)
        XCTAssertNil(model.hold(at: Date()))
    }

    // Changing networks usually drops the connection for a moment.
    func testLeavingAHotspotThroughAGapStartsADueSync() async throws {
        let model = try await launchedOverdueAndPaused()
        model.noteNetworkPath(up: true, cost: .hotspot)
        model.resumeSyncing()

        model.noteNetworkPath(up: false)
        XCTAssertFalse(model.isSyncing)
        model.noteNetworkPath(up: true)

        await waitUntil("a sync on the new network") { self.script.calls == 1 }
        await world.settle(model)
    }

    // A phone's hotspot drops now and then, and a sync started in the gap would only fail.
    func testAHotspotThatDropsForAMomentStillHolds() async throws {
        let model = try await launchedOverdueAndPaused()
        model.noteNetworkPath(up: true, cost: .hotspot)
        model.resumeSyncing()

        world.setOffline(true)
        model.noteNetworkPath(up: false)
        model.timerTicked()
        XCTAssertFalse(model.isSyncing)
        await world.settle(model)
        world.setOffline(false)
        model.noteNetworkPath(up: true, cost: .hotspot)
        model.timerTicked()
        XCTAssertFalse(model.isSyncing)

        XCTAssertEqual(model.hold(at: Date()), .hotspot)
        XCTAssertNil(model.schedule.lastAttempt)
        XCTAssertNil(model.accessGuidance)
        XCTAssertEqual(script.calls, 0)
    }

    func testLowPowerLetsASyncStartADayAfterTheLastOne() async throws {
        let model = try await launchedOverdueAndPaused()
        model.noteLowPower(true)
        model.resumeSyncing()
        let dayLater = try XCTUnwrap(model.lastSync).addingTimeInterval(24 * hour)

        model.syncIfDue(now: dayLater.addingTimeInterval(-1))
        XCTAssertFalse(model.isSyncing)
        model.syncIfDue(now: dayLater)
        XCTAssertTrue(model.isSyncing)
        await world.settle(model)
        XCTAssertEqual(script.calls, 1)
    }

    func testWaitingInLowPowerCanBeTurnedOff() async throws {
        let model = try await launched()
        XCTAssertTrue(model.waitsInLowPower)
        model.noteLowPower(true)
        XCTAssertEqual(model.hold(at: Date()), .lowPower)

        model.waitsInLowPower = false
        XCTAssertNil(model.hold(at: Date()))

        let relaunched = try await launch()
        XCTAssertFalse(relaunched.waitsInLowPower)
        XCTAssertTrue(relaunched.waitsOnHotspots)
    }

    func testWaitingOnHotspotsCanBeTurnedOff() async throws {
        let model = try await launched()
        XCTAssertTrue(model.waitsOnHotspots)
        model.noteNetworkPath(up: true, cost: .hotspot)
        XCTAssertEqual(model.hold(at: Date()), .hotspot)

        model.waitsOnHotspots = false
        XCTAssertNil(model.hold(at: Date()))

        let relaunched = try await launch()
        XCTAssertFalse(relaunched.waitsOnHotspots)
        XCTAssertTrue(relaunched.waitsInLowPower)
    }

    func testLeavingLowPowerStartsADueSync() async throws {
        let model = try await launchedOverdueAndPaused()
        model.noteLowPower(true)
        model.resumeSyncing()
        XCTAssertEqual(model.hold(at: Date()), .lowPower)
        XCTAssertFalse(model.isSyncing)

        model.noteLowPower(false)
        XCTAssertTrue(model.isSyncing)
        await world.settle(model)
        XCTAssertEqual(script.calls, 1)
    }

    func testLaunchWaitsForTheFirstNetworkReport() async throws {
        try makeWorld()
        let script = script
        var callsWhenReported: Int?

        _ = try await launch(firstNetworkReport: {
            try? await Task.sleep(nanoseconds: 100_000_000)
            callsWhenReported = script.calls
        })

        XCTAssertEqual(callsWhenReported, 0)
        XCTAssertEqual(script.calls, 1)
    }

    // MARK: GitHub not answering

    func testAHoldAfterGitHubDidNotAnswerStaysQuiet() async throws {
        let model = try await launched()
        world.setGitHubDown(true)
        model.syncNow()
        await world.settle(model)
        XCTAssertEqual(model.accessGuidance?.message, AccessGuidance.unreachableRetrying)

        model.pauseSyncing(.untilResumed)

        XCTAssertEqual(model.reachability, .retrying)
        XCTAssertNil(model.menuBadge)
        XCTAssertEqual(model.accessGuidance?.message, AccessGuidance.unreachableHeld)
        XCTAssertEqual(model.accessGuidance?.isQuiet, true)
    }

    // Back online with the quick retries used up reads as a failure, unless a hold is what keeps the next try away.
    func testAHoldStaysQuietOnceTheQuickRetriesAreUsedUp() async throws {
        let model = try await launched()
        world.setOffline(true)
        for _ in 0...SyncSchedule.offlineRetries.count {
            model.syncNow()
            await world.settle(model)
        }
        world.setOffline(false)
        XCTAssertEqual(model.reachability, .failing)

        model.pauseSyncing(.untilResumed)

        XCTAssertEqual(model.reachability, .retrying)
        XCTAssertNil(model.menuBadge)
    }

    func testAHoldDoesNotHideThatTheRetriesFailed() async throws {
        let model = try await launched()
        world.setGitHubDown(true)
        for _ in 0..<SyncSchedule.failingAfter {
            model.syncNow()
            await world.settle(model)
        }

        model.pauseSyncing(.untilResumed)

        XCTAssertEqual(model.reachability, .failing)
        XCTAssertEqual(model.accessGuidance?.message, AccessGuidance.unreachableFailing)
    }

    // MARK: Actions

    func testAScheduledSyncHeldBackByAnActionRespectsAPause() async throws {
        let model = try await launchedOverdueAndPaused()
        XCTAssertEqual(model.repoCount, 1)

        await model.runAction {
            model.resumeSyncing()
            XCTAssertFalse(model.isSyncing)
            model.pauseSyncing(.untilResumed)
            _ = try? self.world.makeOrigin("acme-web", "web-app")
            _ = try? self.world.clone("acme-web", "web-app", into: "Code")
            return ("Done", false)
        }?.value
        XCTAssertFalse(model.isSyncing)
        await model.discoveryTask?.value

        XCTAssertEqual(script.calls, 0)
        // The sync would have scanned the folders, so the scan runs without it.
        XCTAssertEqual(model.repoCount, 2)
    }

    func testAScheduledSyncHeldBackByAnActionRunsAfterIt() async throws {
        let model = try await launchedOverdueAndPaused()

        await model.runAction {
            model.resumeSyncing()
            return ("Done", false)
        }?.value
        XCTAssertTrue(model.isSyncing)
        await world.settle(model)

        XCTAssertEqual(script.calls, 1)
        XCTAssertEqual(model.history.first?.trigger, .schedule)
    }
}
