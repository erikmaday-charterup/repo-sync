import XCTest
@testable import RepoSync

// Waking before the network is up, or working offline, is a quiet state that retries soon; refused access and missing folders stay loud.
@MainActor
final class AppModelOfflineTests: XCTestCase {
    private var world: SandboxWorld!

    override func setUp() async throws {
        try await super.setUp()
        world = try SandboxWorld()
    }

    override func tearDown() async throws {
        await world?.cleanup()
        world = nil
        try await super.tearDown()
    }

    private func launchedOnline() async throws -> AppModel {
        try world.makeOrigin("acme-web", "api")
        try world.clone("acme-web", "api", into: "Code")
        world.save(RepoSources(orgs: [OrgFolder(owner: "acme-web", folderPath: world.path("Code"), enabled: true)], other: nil))
        let model = try await world.launch()
        XCTAssertEqual(model.access, .working)
        XCTAssertNotNil(model.lastSync)
        return model
    }

    private func syncOffline(_ model: AppModel) async {
        world.setOffline(true)
        await model.syncNow(trigger: .schedule)?.value
        await world.settle(model)
    }

    func testOfflineIsQuietAndKeepsTheLastSync() async throws {
        let model = try await launchedOnline()
        let synced = model.lastSync

        await syncOffline(model)

        XCTAssertEqual(model.access, .unreachable(detail: SandboxGitHub.offlineDetail))
        XCTAssertEqual(model.lastSync, synced)
        XCTAssertFalse(model.hasFailure)
        XCTAssertNil(model.menuBadge)
        let guidance = try XCTUnwrap(model.accessGuidance)
        XCTAssertTrue(guidance.isOffline)
        XCTAssertEqual(guidance.message, AccessGuidance.offline)
        XCTAssertEqual(model.history.first?.stopped, AppModel.StopReason.unreachable)
    }

    func testOfflineRetriesInAMinuteThenFiveThenTheInterval() async throws {
        let model = try await launchedOnline()
        await syncOffline(model)
        let first = try XCTUnwrap(model.history.first?.started)

        model.syncIfDue(now: first.addingTimeInterval(59))
        XCTAssertFalse(model.isSyncing)
        model.syncIfDue(now: first.addingTimeInterval(60))
        XCTAssertTrue(model.isSyncing)
        await world.settle(model)
        let second = try XCTUnwrap(model.history.first?.started)
        XCTAssertNotEqual(second, first)

        XCTAssertEqual(model.nextSync(at: second), second.addingTimeInterval(5 * 60))
        XCTAssertNil(model.menuBadge)
    }

    func testASyncRunsSoonAfterTheNetworkComesBack() async throws {
        let model = try await launchedOnline()
        let synced = try XCTUnwrap(model.lastSync)
        await syncOffline(model)
        let returned = Date()

        model.syncIfDue(now: returned)
        XCTAssertFalse(model.isSyncing)
        world.setOffline(false)
        model.networkBecameAvailable(at: returned)
        model.syncIfDue(now: returned.addingTimeInterval(SyncSchedule.networkSettleDelay))
        XCTAssertTrue(model.isSyncing)
        await world.settle(model)

        XCTAssertEqual(model.access, .working)
        XCTAssertGreaterThan(try XCTUnwrap(model.lastSync), synced)
        XCTAssertNil(model.history.first?.stopped)
        XCTAssertNil(model.accessGuidance)
    }

    func testWakingWaitsAMomentBeforeADueSync() async throws {
        let model = try await launchedOnline()
        let woke = try XCTUnwrap(model.nextSync).addingTimeInterval(60)

        model.macDidWake(at: woke)
        XCTAssertFalse(model.isSyncing)
        model.syncIfDue(now: woke.addingTimeInterval(SyncSchedule.wakeDelay - 1))
        XCTAssertFalse(model.isSyncing)
        model.syncIfDue(now: woke.addingTimeInterval(SyncSchedule.wakeDelay))
        XCTAssertTrue(model.isSyncing)
        await world.settle(model)
    }

    // git can't read the origin, which isn't a network problem: the icon goes red, but the last sync stays and no retry is rushed.
    func testRefusedAccessStaysLoudWithoutMovingTheLastSync() async throws {
        let model = try await launchedOnline()
        let synced = model.lastSync
        try FileManager.default.removeItem(at: SandboxGitHub.origins(in: world.root).appendingPathComponent("acme-web/api.git"))

        await model.syncNow(trigger: .schedule)?.value
        await world.settle(model)

        guard case .refused = model.access else { return XCTFail("Expected refused access, got \(model.access)") }
        XCTAssertEqual(model.lastSync, synced)
        XCTAssertTrue(model.hasFailure)
        XCTAssertEqual(model.menuBadge, .failure)
        let attempt = try XCTUnwrap(model.history.first?.started)
        XCTAssertEqual(model.nextSync(at: attempt), attempt.addingTimeInterval(TimeInterval(model.intervalMinutes * 60)))
    }

    func testAMissingFolderStaysLoudWithoutMovingTheLastSync() async throws {
        let model = try await launchedOnline()
        let synced = model.lastSync
        try FileManager.default.removeItem(atPath: world.path("Code"))

        await model.syncNow(trigger: .schedule)?.value
        await world.settle(model)

        XCTAssertTrue(model.folderMissing)
        XCTAssertEqual(model.lastSync, synced)
        XCTAssertEqual(model.menuBadge, .failure)
    }
}
