import XCTest
@testable import RepoSync

// Offline (the network is down) is quiet and retries soon; GitHub not answering while online retries quietly, then goes red;
// refused access and missing folders stay loud.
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

    private func org(_ owner: String, _ folder: String) -> OrgFolder {
        OrgFolder(owner: owner, folderPath: world.path(folder), enabled: true)
    }

    private func launchedOnline() async throws -> AppModel {
        try world.makeOrigin("acme-web", "api")
        try world.clone("acme-web", "api", into: "Code")
        world.save(RepoSources(orgs: [org("acme-web", "Code")], other: nil))
        let model = try await world.launch()
        XCTAssertEqual(model.access, .working)
        XCTAssertNotNil(model.lastSync)
        return model
    }

    private func sync(_ model: AppModel, now: Date? = nil) async {
        if let now {
            model.syncIfDue(now: now)
        } else {
            model.syncNow(trigger: .schedule)
        }
        await world.settle(model)
    }

    // MARK: Offline

    func testOfflineIsQuietAndKeepsTheLastSync() async throws {
        let model = try await launchedOnline()
        let synced = model.lastSync
        world.setOffline(true)

        await sync(model)

        XCTAssertEqual(model.access, .unreachable(detail: SandboxGitHub.offlineDetail))
        XCTAssertEqual(model.reachability, .offline)
        XCTAssertEqual(model.lastSync, synced)
        XCTAssertFalse(model.hasFailure)
        XCTAssertNil(model.menuBadge)
        let guidance = try XCTUnwrap(model.accessGuidance)
        XCTAssertTrue(guidance.isQuiet)
        XCTAssertEqual(guidance.message, AccessGuidance.offline)
        XCTAssertEqual(AccessStatusText.header(model.access, reachability: model.reachability), "Offline")
        XCTAssertEqual(model.history.first?.stopped, AppModel.StopReason.unreachable)
    }

    // Each retry that stops offline again is the same news, so history keeps one entry for the stretch.
    func testOfflineRetriesInAMinuteThenFiveWithOneHistoryEntry() async throws {
        let model = try await launchedOnline()
        let runs = model.history.count
        world.setOffline(true)
        await sync(model)
        let first = try XCTUnwrap(model.schedule.lastAttempt)

        model.syncIfDue(now: first.addingTimeInterval(59))
        XCTAssertFalse(model.isSyncing)
        await sync(model, now: first.addingTimeInterval(60))
        let second = try XCTUnwrap(model.schedule.lastAttempt)
        XCTAssertNotEqual(second, first)

        XCTAssertEqual(model.nextSync(at: second), second.addingTimeInterval(5 * 60))
        XCTAssertNil(model.menuBadge)
        XCTAssertEqual(model.history.count, runs + 1)
    }

    func testASyncRunsSoonAfterTheNetworkComesBack() async throws {
        let model = try await launchedOnline()
        let synced = try XCTUnwrap(model.lastSync)
        world.setOffline(true)
        await sync(model)
        let returned = Date()

        model.syncIfDue(now: returned)
        XCTAssertFalse(model.isSyncing)
        world.setOffline(false)
        model.networkBecameAvailable(at: returned)
        await sync(model, now: returned.addingTimeInterval(SyncSchedule.networkSettleDelay))

        XCTAssertEqual(model.access, .working)
        XCTAssertEqual(model.reachability, .reachable)
        XCTAssertGreaterThan(try XCTUnwrap(model.lastSync), synced)
        XCTAssertNil(model.history.first?.stopped)
        XCTAssertNil(model.accessGuidance)
    }

    func testSleepAndWakeHoldADueSync() async throws {
        let model = try await launchedOnline()
        let woke = try XCTUnwrap(model.nextSync).addingTimeInterval(60)

        model.macWillSleep()
        model.syncIfDue(now: woke)
        XCTAssertFalse(model.isSyncing)
        model.macDidWake(at: woke)
        model.syncIfDue(now: woke.addingTimeInterval(SyncSchedule.wakeDelay - 1))
        XCTAssertFalse(model.isSyncing)
        model.syncIfDue(now: woke.addingTimeInterval(SyncSchedule.wakeDelay))
        XCTAssertTrue(model.isSyncing)
        await world.settle(model)
    }

    // MARK: Online, but GitHub doesn't answer

    func testGitHubNotAnsweringWhileOnlineRetriesQuietlyThenGoesRed() async throws {
        let model = try await launchedOnline()
        let synced = model.lastSync
        world.setGitHubDown(true)

        await sync(model)
        XCTAssertEqual(model.reachability, .retrying)
        XCTAssertEqual(model.lastSync, synced)
        XCTAssertNil(model.menuBadge)
        XCTAssertTrue(try XCTUnwrap(model.accessGuidance).isQuiet)
        XCTAssertEqual(AccessStatusText.header(model.access, reachability: model.reachability), "Not reachable")
        let first = try XCTUnwrap(model.schedule.lastAttempt)

        await sync(model, now: first.addingTimeInterval(60))
        XCTAssertEqual(model.reachability, .retrying)
        XCTAssertNil(model.menuBadge)
        let second = try XCTUnwrap(model.schedule.lastAttempt)

        await sync(model, now: second.addingTimeInterval(5 * 60))
        XCTAssertEqual(model.reachability, .failing)
        XCTAssertEqual(model.menuBadge, .failure)
        let guidance = try XCTUnwrap(model.accessGuidance)
        XCTAssertFalse(guidance.isQuiet)
        XCTAssertEqual(guidance.message, AccessGuidance.unreachableFailing)
        XCTAssertEqual(model.lastSync, synced)
    }

    // Port 22 blocked at the office, and Wi-Fi slow after wake: the offline try in between neither resets nor uses up the online retries.
    func testPortBlockedWithASlowWiFiTryBetweenGoesRedOnSchedule() async throws {
        let model = try await launchedOnline()
        world.setGitHubDown(true)
        await sync(model)
        XCTAssertEqual(model.reachability, .retrying)
        let first = try XCTUnwrap(model.schedule.lastAttempt)

        world.setOffline(true)
        await sync(model, now: first.addingTimeInterval(60))
        XCTAssertEqual(model.reachability, .offline)
        XCTAssertNil(model.menuBadge)
        let offline = try XCTUnwrap(model.schedule.lastAttempt)

        world.setOffline(false)
        model.networkBecameAvailable(at: offline)
        await sync(model, now: offline.addingTimeInterval(SyncSchedule.networkSettleDelay))
        XCTAssertEqual(model.reachability, .retrying)
        XCTAssertNil(model.menuBadge)
        let second = try XCTUnwrap(model.schedule.lastAttempt)
        XCTAssertEqual(model.nextSync(at: second), second.addingTimeInterval(5 * 60))

        await sync(model, now: second.addingTimeInterval(5 * 60))
        XCTAssertEqual(model.reachability, .failing)
        XCTAssertEqual(model.menuBadge, .failure)
        XCTAssertEqual(model.history.first?.stopped, AppModel.StopReason.unreachableRepeatedly)
    }

    // "Tries again in a few minutes" only while it will: a saved unreachable state makes a sync due at launch.
    func testASavedUnreachableStateSyncsAtLaunch() async throws {
        let first = try await launchedOnline()
        world.setGitHubDown(true)
        await sync(first)
        let before = try XCTUnwrap(first.schedule.lastAttempt)

        let relaunched = try await world.launch()

        XCTAssertGreaterThan(try XCTUnwrap(relaunched.schedule.lastAttempt), before)
        XCTAssertEqual(relaunched.reachability, .retrying)
        XCTAssertTrue(relaunched.schedule.quickRetryPending)
    }

    func testCheckNowThatCantReachGitHubSchedulesARetry() async throws {
        let model = try await launchedOnline()
        world.setGitHubDown(true)

        await model.checkAccessNow()?.value

        XCTAssertEqual(model.reachability, .retrying)
        let attempt = try XCTUnwrap(model.schedule.lastAttempt)
        XCTAssertEqual(model.nextSync(at: attempt), attempt.addingTimeInterval(60))
    }

    // The app keeps its repeating tick and sleep and wake observers; models built for tests leave them off and drive them by hand.
    func testTheAppWatchesTheClockAndTestModelsDont() async throws {
        world.save(RepoSources(orgs: [org("acme-web", "Code")], other: nil))
        _ = try world.folder("Code")

        let app = try await world.launchAsTheAppDoes()
        let test = try await world.launch()

        XCTAssertTrue(app.isWatchingSystem)
        XCTAssertFalse(test.isWatchingSystem)
        app.stopWatchingSystem()
        XCTAssertFalse(app.isWatchingSystem)
    }

    // The wake notification can come after the first timer tick; a long gap between ticks counts as a wake.
    func testALongGapBetweenTicksCountsAsAWake() async throws {
        let model = try await launchedOnline()
        let due = try XCTUnwrap(model.nextSync).addingTimeInterval(60)

        model.timerTicked(at: due.addingTimeInterval(-10 * 60))
        model.timerTicked(at: due)
        XCTAssertFalse(model.isSyncing)
        model.timerTicked(at: due.addingTimeInterval(SyncSchedule.wakeDelay))
        XCTAssertTrue(model.isSyncing)
        await world.settle(model)
    }

    // MARK: Loud problems stay loud

    func testOfflineStillShowsAMissingFolder() async throws {
        try world.makeOrigin("acme-web", "api")
        try world.makeOrigin("acme-data", "etl")
        try world.clone("acme-web", "api", into: "Code")
        try world.clone("acme-data", "etl", into: "Work")
        world.save(RepoSources(orgs: [org("acme-web", "Code"), org("acme-data", "Work")], other: nil))
        let model = try await world.launch()
        try FileManager.default.removeItem(atPath: world.path("Work"))
        world.setOffline(true)

        await sync(model)

        XCTAssertEqual(model.reachability, .offline)
        XCTAssertTrue(try XCTUnwrap(model.accessGuidance).isQuiet)
        XCTAssertEqual(model.menuBadge, .failure)
        XCTAssertEqual(model.menuNotices.count, 1)
        XCTAssertTrue(model.menuNotices.first?.contains("is missing") == true)
    }

    // git can't read the origin, which says nothing about the login: the icon goes red, Last sync stays, and the copy says what git said.
    func testAMissingOriginStaysLoudAndSaysWhatGitSaid() async throws {
        let model = try await launchedOnline()
        let synced = model.lastSync
        try FileManager.default.removeItem(at: SandboxGitHub.origins(in: world.root).appendingPathComponent("acme-web/api.git"))

        await sync(model)

        guard case .refused(let detail) = model.access else { return XCTFail("Expected refused access, got \(model.access)") }
        XCTAssertEqual(model.lastSync, synced)
        XCTAssertEqual(model.menuBadge, .failure)
        let guidance = try XCTUnwrap(model.accessGuidance)
        XCTAssertEqual(guidance.message, "\(AccessGuidance.refusedRequest) \(detail)")
        XCTAssertNil(guidance.command)
        let attempt = try XCTUnwrap(model.schedule.lastAttempt)
        XCTAssertEqual(model.nextSync(at: attempt), attempt.addingTimeInterval(TimeInterval(model.intervalMinutes * 60)))
    }

    func testAMissingFolderStaysLoudWithoutMovingTheLastSync() async throws {
        let model = try await launchedOnline()
        let synced = model.lastSync
        try FileManager.default.removeItem(atPath: world.path("Code"))

        await sync(model)

        XCTAssertTrue(model.folderMissing)
        XCTAssertEqual(model.lastSync, synced)
        XCTAssertEqual(model.menuBadge, .failure)
    }

    // MARK: First run into an empty folder

    private func launchedEmpty() async throws -> AppModel {
        try world.makeOrigin("acme-web", "api")
        _ = try world.folder("Code")
        world.save(RepoSources(orgs: [org("acme-web", "Code")], other: nil))
        return try await world.launch()
    }

    func testAFirstRunThatCantListOfflineIsQuietAndRetriesWhenTheNetworkReturns() async throws {
        world.setOffline(true)
        let model = try await launchedEmpty()

        XCTAssertNil(model.lastSync)
        XCTAssertEqual(model.reachability, .offline)
        XCTAssertNil(model.menuBadge)
        let copy = CloningStopCopy(problem: try XCTUnwrap(model.cloneProblem), guidance: model.accessGuidance)
        XCTAssertEqual(copy.headline, AccessGuidance.offline)
        XCTAssertEqual(copy.body, CloningStopCopy.offlineBody)
        XCTAssertTrue(model.schedule.isRetrying)

        world.setOffline(false)
        let returned = Date()
        model.networkBecameAvailable(at: returned)
        await sync(model, now: returned.addingTimeInterval(SyncSchedule.networkSettleDelay))

        XCTAssertNotNil(model.lastSync)
        XCTAssertEqual(model.access, .working)
        XCTAssertTrue(world.exists("Code/api"))
        XCTAssertNil(model.accessGuidance)
    }

    func testAFirstRunThatCantListWhileOnlineRetriesQuietly() async throws {
        world.setGitHubDown(true)
        let model = try await launchedEmpty()

        XCTAssertNil(model.lastSync)
        XCTAssertEqual(model.reachability, .retrying)
        XCTAssertNil(model.menuBadge)
        XCTAssertTrue(model.schedule.isRetrying)
    }

    // GitHub went from timing out to answering with an error, as it does during an incident: setup says what it answered.
    func testAFirstRunThatTimesOutThenGetsAnErrorSaysWhatGitHubAnswered() async throws {
        world.setGitHubDown(true)
        let model = try await launchedEmpty()
        XCTAssertEqual(model.reachability, .retrying)
        world.setGitHubDown(false)
        world.setGitHubError("500")

        await sync(model)

        XCTAssertNil(model.lastSync)
        XCTAssertEqual(model.reachability, .reachable)
        XCTAssertNil(model.accessGuidance)
        let problem = try XCTUnwrap(model.cloneProblem)
        XCTAssertEqual(problem, "GitHub didn't list the repos for acme-web (GitHub answered 500).")
        XCTAssertEqual(CloningStopCopy(problem: problem, guidance: model.accessGuidance, nextStep: model.cloneNextStep).body, CloningStopCopy.waitBody)
    }

    func testAFirstRunThatTimesOutThenNeedsSingleSignOnSaysSo() async throws {
        world.setGitHubDown(true)
        let model = try await launchedEmpty()
        world.setGitHubDown(false)
        world.setGitHubError("sso")

        await sync(model)

        XCTAssertNil(model.accessGuidance)
        let problem = try XCTUnwrap(model.cloneProblem)
        XCTAssertEqual(problem, "GitHub hides acme-web's repos until gh's login is approved for its single sign\u{2011}on.")
        XCTAssertEqual(
            CloningStopCopy(problem: problem, guidance: model.accessGuidance, nextStep: model.cloneNextStep).body, ListingStopCopy.singleSignOnStep
        )
    }

    // GitHub rejected gh's login while listing: a stop, so Last sync still says no sync has happened.
    func testAFirstRunWhoseLoginIsRejectedDoesntClaimASync() async throws {
        world.setGitHubError("401")
        let model = try await launchedEmpty()

        XCTAssertNil(model.lastSync)
        XCTAssertEqual(model.cloneProblem, AppModel.StopReason.loginRejected)
    }

    // GitHub answered with an error: nothing to fix on this Mac, so setup says what happened and to try again shortly.
    func testAFirstRunThatGitHubAnsweredWithAnErrorSaysSoWithoutMovingTheLastSync() async throws {
        world.setGitHubError("500")
        let model = try await launchedEmpty()

        XCTAssertNil(model.lastSync)
        XCTAssertFalse(model.schedule.isRetrying)
        let problem = try XCTUnwrap(model.cloneProblem)
        XCTAssertEqual(problem, "GitHub didn't list the repos for acme-web (GitHub answered 500).")
        let copy = CloningStopCopy(problem: problem, guidance: model.accessGuidance)
        XCTAssertEqual(copy.body, CloningStopCopy.waitBody)
        XCTAssertFalse(copy.body.contains("Fix this"))
    }
}
