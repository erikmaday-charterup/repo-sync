import XCTest
@testable import RepoSync

final class SingleSyncCopyTests: XCTestCase {
    private func result(_ outcome: RepoOutcome) -> (summary: String, failed: Bool) {
        SingleSyncCopy.result(outcome, name: "acme-web")
    }

    func testTheResultSaysWhatHappened() {
        XCTAssertEqual(result(.pulled(commits: 1)).summary, "acme-web pulled 1 commit")
        XCTAssertEqual(result(.pulled(commits: 3)).summary, "acme-web pulled 3 commits")
        XCTAssertEqual(result(.current).summary, "acme-web is already up to date")
        XCTAssertFalse(result(.pulled(commits: 1)).failed)
        XCTAssertFalse(result(.current).failed)
    }

    func testTheResultSaysWhyNothingWasPulled() {
        let skipped = result(.skipped(reason: "Uncommitted changes on main", behind: 2))
        XCTAssertEqual(skipped.summary, "acme-web wasn't pulled: Uncommitted changes on main")
        XCTAssertTrue(skipped.failed)

        let refused = result(.failed(reason: OrgAccess.refusedReason))
        XCTAssertEqual(refused.summary, "Couldn't sync acme-web: GitHub refused access")
        XCTAssertTrue(refused.failed)

        let unreachable = result(.failed(reason: SyncEngine.unreachableReason))
        XCTAssertEqual(unreachable.summary, "Couldn't reach GitHub, so acme-web wasn't synced")
        XCTAssertTrue(unreachable.failed)
    }
}

// Syncing one repo changes that repo's status and nothing a whole sync would.
@MainActor
final class SingleSyncTests: XCTestCase {
    private static let org = "acme-web"
    private static let otherOrg = "acme-infrastructure"
    private static let others = ["docs-site", "web-app"]
    private static let dirtyReason = "Uncommitted changes on main"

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

    private func makeWorld() throws {
        for name in ["api"] + Self.others {
            try world.makeOrigin(Self.org, name)
            try world.clone(Self.org, name, into: "Code")
        }
        world.save(RepoSources(orgs: [OrgFolder(owner: Self.org, folderPath: world.path("Code"), enabled: true)], other: nil))
    }

    // Three clones, synced once against the real origins.
    private func launched() async throws -> AppModel {
        try makeWorld()
        return try await world.launch()
    }

    // Three clones whose sync results come from the script, synced once.
    private func launched(_ script: SyncScript, notifier: Notifier = .silent) async throws -> AppModel {
        try makeWorld()
        return try await world.launch(
            syncRepo: { await script.result(for: $0) }, probeAccess: { _ in script.probe() }, awakeTime: { script.awakeTime() }, notifier: notifier
        )
    }

    private var api: String { world.path("Code/api") }

    private func status(_ model: AppModel, _ name: String = "api") -> RepoStatus? {
        RepoStatuses.byPath(model.statuses)[RepoPaths.key(world.path("Code/\(name)"))]
    }

    private func savedStatuses() throws -> [RepoStatus] {
        try JSONDecoder().decode(PersistedState.self, from: Data(contentsOf: world.support.appendingPathComponent("state.json"))).statuses
    }

    // MARK: What it changes

    func testAPullUpdatesOnlyThatRepo() async throws {
        let model = try await launched()
        for name in ["api"] + Self.others { try world.advanceOrigin(Self.org, name) }
        let before = (lastSync: model.lastSync, schedule: model.schedule, runs: model.history.map(\.id), others: Self.others.map { status(model, $0) })

        await model.syncThisRepo(path: api)?.value

        XCTAssertEqual(status(model)?.outcome, .pulled(commits: 1))
        XCTAssertEqual(try world.git(["log", "-1", "--format=%s"], in: URL(fileURLWithPath: api)), "Change api")
        XCTAssertEqual(Self.others.map { status(model, $0) }, before.others)
        XCTAssertEqual(model.statuses.map(\.name), ["api"] + Self.others)
        XCTAssertEqual(model.lastSync, before.lastSync)
        XCTAssertEqual(model.schedule, before.schedule)
        XCTAssertEqual(model.history.map(\.id), before.runs)
        XCTAssertEqual(model.actionHistory.map(\.summary), ["api pulled 1 commit"])
        XCTAssertEqual(model.actionHistory.map(\.failed), [false])
        XCTAssertEqual(model.actionResult, "api pulled 1 commit")
        XCTAssertFalse(model.actionResultFailed)
        XCTAssertFalse(model.isActing)
        XCTAssertNil(model.singleSyncPath)
        XCTAssertEqual(model.movingPaths, [])
    }

    func testTheNewStatusSurvivesARelaunch() async throws {
        let model = try await launched()
        try world.advanceOrigin(Self.org, "api")
        await model.syncThisRepo(path: api)?.value

        XCTAssertEqual(try savedStatuses(), model.statuses)
        let relaunched = try await world.launch()
        XCTAssertEqual(status(relaunched), status(model))
        XCTAssertEqual(relaunched.actionHistory.map(\.summary), ["api pulled 1 commit"])
    }

    func testARepoAlreadyUpToDateAddsNothingToHistory() async throws {
        let model = try await launched()
        let pulledBefore = try XCTUnwrap(status(model)?.lastPulled)

        await model.syncThisRepo(path: api)?.value

        XCTAssertEqual(status(model)?.outcome, .current)
        XCTAssertGreaterThan(try XCTUnwrap(status(model)?.lastPulled), pulledBefore)
        XCTAssertEqual(model.actionResult, "api is already up to date")
        XCTAssertEqual(model.actionHistory, [])
    }

    func testASkippedRepoSaysWhyAndAddsNothingToHistory() async throws {
        let model = try await launched()
        let clone = URL(fileURLWithPath: api)
        try Data("one".utf8).write(to: clone.appendingPathComponent("notes.txt"))
        try world.git(["add", "notes.txt"], in: clone)
        try world.advanceOrigin(Self.org, "api")

        await model.syncThisRepo(path: api)?.value

        XCTAssertEqual(status(model)?.outcome, .skipped(reason: Self.dirtyReason, behind: 1))
        XCTAssertEqual(model.actionResult, "api wasn't pulled: Uncommitted changes on main")
        XCTAssertTrue(model.actionResultFailed)
        XCTAssertEqual(model.actionHistory, [])
    }

    func testARepoRenamedAndArchivedOnGitHubStillPulls() async throws {
        let model = try await launched()
        try world.advanceOrigin(Self.org, "api")
        try world.renameOrigin(Self.org, "api", to: "core-api")
        world.archive(Self.org, "core-api")

        await model.syncThisRepo(path: api)?.value

        XCTAssertEqual(status(model)?.outcome, .pulled(commits: 1))
        XCTAssertEqual(status(model)?.name, "api")
    }

    func testAFailureGoesInHistoryAndSendsNoNotification() async throws {
        let script = SyncScript()
        var posted: [FailureNotice] = []
        let model = try await launched(script, notifier: Notifier(requestPermission: { true }, post: { posted.append($0) }, postUpdate: { _ in }))
        await model.setNotifiesFailures(true)?.value
        script.set { _ in .failed(reason: OrgAccess.refusedReason) }

        await model.syncThisRepo(path: api)?.value

        XCTAssertEqual(status(model)?.outcome, .failed(reason: OrgAccess.refusedReason))
        XCTAssertEqual(model.actionHistory.map(\.summary), ["Couldn't sync api: GitHub refused access"])
        XCTAssertEqual(model.actionHistory.map(\.failed), [true])
        XCTAssertEqual(posted, [])
    }

    // MARK: An organization GitHub refuses

    // The organization of `launched`, its access check failing, beside one that works, so the sync goes on.
    private func launchedRefused() async throws -> AppModel {
        try makeWorld()
        try world.makeOrigin(Self.otherOrg, "core-api")
        try world.clone(Self.otherOrg, "core-api", into: "Infra")
        world.save(RepoSources(orgs: [
            OrgFolder(owner: Self.org, folderPath: world.path("Code"), enabled: true),
            OrgFolder(owner: Self.otherOrg, folderPath: world.path("Infra"), enabled: true)
        ], other: nil))
        let model = try await world.launch()
        try FileManager.default.moveItem(at: origin, to: parkedOrigin)
        await model.syncNow()?.value
        await world.settle(model)
        XCTAssertEqual(model.notPulledRows, [line(count: 3)])
        return model
    }

    private var origin: URL { world.bare(Self.org, "api") }
    private var parkedOrigin: URL { world.root.appendingPathComponent("parked.git") }

    private func line(count: Int) -> NotPulledRow {
        .org(owner: Self.org, count: count, reason: OrgAccess.refusedReason)
    }

    func testOneRepoPullingAgainLeavesTheRestOfARefusedOrgOnOneLine() async throws {
        let model = try await launchedRefused()
        try FileManager.default.moveItem(at: parkedOrigin, to: origin)

        await model.syncThisRepo(path: api)?.value

        XCTAssertEqual(status(model)?.outcome, .current)
        XCTAssertEqual(model.notPulledRows, [line(count: 2)])
        XCTAssertEqual(model.menuLists.failed, [line(count: 2)])
        XCTAssertEqual(MenuCursor.rows(model.menuLists.cursor, expanded: []), [])
    }

    func testARepoStillRefusedStaysOnItsOrgsLine() async throws {
        let model = try await launchedRefused()
        let before = status(model)

        await model.syncThisRepo(path: api)?.value

        XCTAssertEqual(status(model), before)
        XCTAssertEqual(model.notPulledRows, [line(count: 3)])
        XCTAssertEqual(model.actionResult, "Couldn't sync api: GitHub refused access")
    }

    // Only the whole sync's check speaks for an organization.
    func testARefusedRepoOfAWorkingOrgKeepsWhatItsOwnPullSaid() async throws {
        let model = try await launched()
        try FileManager.default.moveItem(at: origin, to: parkedOrigin)

        await model.syncThisRepo(path: api)?.value

        guard case .failed(let reason)? = status(model)?.outcome else { return XCTFail("api didn't fail") }
        XCTAssertNotEqual(reason, OrgAccess.refusedReason)
        XCTAssertEqual(model.notPulledRows, try [.repo(XCTUnwrap(status(model)))])
    }

    func testARepoWithNoStatusYetGetsOne() async throws {
        world.setOffline(true)
        let model = try await launched(SyncScript())
        XCTAssertEqual(model.statuses, [])
        world.setOffline(false)

        await model.syncThisRepo(path: api)?.value

        XCTAssertEqual(model.statuses.map(\.name), ["api"])
        XCTAssertNil(model.lastSync)
    }

    func testAFailureKeepsItsFirstDateUntilItClears() async throws {
        let script = SyncScript()
        script.set { $0.name == "api" ? .failed(reason: "Timed out") : .current }
        let model = try await launched(script)
        let since = try XCTUnwrap(status(model)?.failingSince)

        script.set { _ in .failed(reason: OrgAccess.refusedReason) }
        await model.syncThisRepo(path: api)?.value
        XCTAssertEqual(status(model)?.failingSince, since)

        script.set { _ in .current }
        await model.syncThisRepo(path: api)?.value
        XCTAssertEqual(status(model)?.outcome, .current)
        XCTAssertNil(status(model)?.failingSince)
    }

    // MARK: GitHub out of reach

    func testOfflineTheOldStatusStaysAndNothingGoesInHistory() async throws {
        let model = try await launched()
        let before = (status: status(model), schedule: model.schedule, access: model.access)
        try world.advanceOrigin(Self.org, "api")
        world.setOffline(true)

        await model.syncThisRepo(path: api)?.value

        XCTAssertEqual(status(model), before.status)
        XCTAssertEqual(model.schedule, before.schedule)
        XCTAssertEqual(model.access, before.access)
        XCTAssertEqual(model.actionHistory, [])
        XCTAssertEqual(model.actionResult, "Couldn't reach GitHub, so api wasn't synced")
        XCTAssertTrue(model.actionResultFailed)
        XCTAssertNil(model.singleSyncPath)
    }

    func testAConnectionLostDuringThePullLeavesTheOldStatus() async throws {
        let script = SyncScript()
        let model = try await launched(script)
        let before = model.statuses
        script.set { _ in .failed(reason: SyncEngine.unreachableReason) }

        await model.syncThisRepo(path: api)?.value

        XCTAssertEqual(script.calls, 1)
        XCTAssertEqual(model.statuses, before)
        XCTAssertEqual(model.actionHistory, [])
    }

    // A sync cut short leaves repos to go first in the next one; one judged on its own has had its turn.
    func testARepoTheLastSyncMissedStopsWaitingOnceJudged() async throws {
        let script = SyncScript()
        let model = try await launched(script)
        script.set { $0.name == "api" ? .failed(reason: SyncEngine.unreachableReason) : .current }
        script.sleepsDuringNextRun()
        await model.syncNow()?.value
        await world.settle(model)
        XCTAssertEqual(model.unjudgedPaths, [RepoPaths.key(api)])

        await model.syncThisRepo(path: api)?.value
        XCTAssertEqual(model.unjudgedPaths, [RepoPaths.key(api)])

        script.set { _ in .current }
        await model.syncThisRepo(path: api)?.value
        XCTAssertEqual(model.unjudgedPaths, [])
    }

    // MARK: When it runs

    func testAPauseDoesNotStopIt() async throws {
        let model = try await launched()
        try world.advanceOrigin(Self.org, "api")
        model.pauseSyncing(.untilResumed)

        await model.syncThisRepo(path: api)?.value

        XCTAssertEqual(status(model)?.outcome, .pulled(commits: 1))
        XCTAssertEqual(model.pause, .untilResumed)
    }

    func testAnExcludedOrUnknownRepoIsNotSynced() async throws {
        let script = SyncScript()
        let model = try await launched(script)
        script.set { _ in .current }
        model.exclude(path: api)

        XCTAssertNil(model.syncThisRepo(path: api))
        XCTAssertNil(model.syncThisRepo(path: world.path("Code/gone")))
        XCTAssertNil(model.singleSyncPath)
        XCTAssertEqual(script.calls, 0)
    }

    func testARepoDeletedSinceTheLastScanLosesItsStatusInsteadOfFailing() async throws {
        let model = try await launched()
        try FileManager.default.removeItem(atPath: api)

        await model.syncThisRepo(path: api)?.value

        XCTAssertNil(status(model))
        XCTAssertEqual(model.repos.map(\.name), Self.others)
        XCTAssertEqual(model.actionResult, "Couldn't sync api: Its folder is missing")
        XCTAssertEqual(model.actionHistory, [])
    }

    func testItWaitsForASyncOrAnotherActionToFinish() async throws {
        let script = SyncScript()
        let model = try await launched(script)
        script.set { _ in .current }
        let syncGate = Gate()
        script.hold(syncGate)
        let sync = model.syncNow()
        await script.waitForCalls(1)
        XCTAssertNil(model.syncThisRepo(path: api))
        XCTAssertNil(model.singleSyncPath)
        XCTAssertEqual(model.actionResult, ActionSummary.waitingForSync)
        syncGate.open()
        await sync?.value
        await world.settle(model)

        script.set { _ in .current }
        let actionGate = Gate()
        script.hold(actionGate)
        let action = model.syncThisRepo(path: api)
        await script.waitForCalls(1)
        XCTAssertEqual(model.singleSyncPath.map(RepoPaths.key), RepoPaths.key(api))
        XCTAssertEqual(model.movingPaths.map(RepoPaths.key), [RepoPaths.key(api)])
        XCTAssertNil(model.syncThisRepo(path: world.path("Code/web-app")))
        XCTAssertEqual(model.singleSyncPath.map(RepoPaths.key), RepoPaths.key(api))
        actionGate.open()
        await action?.value
        XCTAssertEqual(script.calls, 1)
        XCTAssertNil(model.singleSyncPath)
    }
}
