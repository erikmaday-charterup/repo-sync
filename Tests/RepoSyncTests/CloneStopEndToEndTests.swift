import XCTest
@testable import RepoSync

// Stopping a clone in flight, through a real AppModel on the stand-in GitHub.
@MainActor
final class CloneStopEndToEndTests: XCTestCase {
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

    private func org(_ owner: String, _ folder: String, clones: Bool = true) -> OrgFolder {
        OrgFolder(owner: owner, folderPath: world.path(folder), enabled: true, clones: clones)
    }

    private func tooltip(_ model: AppModel) -> String {
        MenuBarTooltip.text(
            isSyncing: model.isSyncing, isCloning: model.clonesInProgress, progress: model.progress, attentionCount: 0, needsFix: false, updateVersion: nil,
            lastSync: model.lastSync, now: Date()
        )
    }

    private func head(_ relative: String) throws -> String {
        try world.git(["rev-parse", "HEAD"], in: URL(fileURLWithPath: world.path(relative), isDirectory: true))
    }

    // MARK: Stop

    func testStoppingMidCloneLeavesNothingHalfClonedAndTheRestCloneOnTheNextSync() async throws {
        try world.makeOrigin("acme-web", "api")
        _ = try world.folder("Code")
        world.save(RepoSources(orgs: [org("acme-web", "Code")], other: nil))
        let model = try await world.launch()
        XCTAssertEqual(world.entries(in: "Code"), ["api"])
        let apiHead = try head("Code/api")

        let held = ["slow-a", "slow-b", "slow-c", "slow-d"]
        for name in ["docs"] + held + ["web"] { try world.makeOrigin("acme-web", name) }
        try world.holdClones(containing: "slow-")
        let sync = try XCTUnwrap(model.syncNow())
        let started = held.map { world.path("Code/.\($0)\(Cloner.inProgressSuffix)/\(SlowClones.startedMarker)") }
        await waitUntil("the clones to reach their hooks") { started.allSatisfy { FileManager.default.fileExists(atPath: $0) } }
        XCTAssertEqual(tooltip(model), "Repo Sync: cloning 1 of 6")
        XCTAssertTrue(model.canStopCloning)
        let hookPids = held.flatMap { SlowClones.pids(in: URL(fileURLWithPath: world.path("Code/.\($0)\(Cloner.inProgressSuffix)"))) }
        XCTAssertEqual(hookPids.count, 8)

        model.stopCloning()

        XCTAssertFalse(model.canStopCloning)
        XCTAssertFalse(tooltip(model).hasPrefix("Cloning"), tooltip(model))
        XCTAssertEqual(model.cloningStepCopy.status, "Stopping…")
        XCTAssertEqual(model.cloningStepCopy.body, CloningStepCopy.keepsGoing)
        await sync.value
        await world.settle(model)

        // Nothing half-cloned, not even a hidden partial folder, and the repos already here are untouched.
        XCTAssertEqual(world.entries(in: "Code"), ["api", "docs"])
        XCTAssertEqual(try head("Code/api"), apiHead)
        XCTAssertFalse(tooltip(model).hasPrefix("Cloning"), tooltip(model))
        await waitUntil("the held clones' hooks to end after the stop") { hookPids.allSatisfy(SlowClones.isGone) }

        let copy = "Stopped. 1 repo cloned; the rest clone on the next sync."
        let run = try XCTUnwrap(model.history.first)
        XCTAssertEqual(run.cloned, ["docs"])
        XCTAssertEqual(run.clonesStopped, ClonesStopped(done: 1, total: 6))
        XCTAssertNil(run.stopped)
        XCTAssertEqual(run.failed, [])
        XCTAssertEqual(run.summary, "Cloning stopped after 1 of 6")
        XCTAssertEqual(model.actionResult, copy)
        XCTAssertEqual(model.cloningStepCopy.status, "Stopped")
        XCTAssertEqual(model.cloningStepCopy.body, copy)
        XCTAssertFalse(model.actionResultFailed)
        XCTAssertTrue(model.cloneActivity.stopped)
        XCTAssertEqual(model.cloneActivity.items.map(\.name), ["docs"])

        // A stopped repo is neither known nor pending deletion, so the next sync clones it rather than asking about it.
        let known = try XCTUnwrap(model.knownPaths)
        XCTAssertTrue(RepoPaths.contains(known, world.path("Code/docs")))
        for name in held + ["web"] { XCTAssertFalse(RepoPaths.contains(known, world.path("Code/\(name)")), name) }
        XCTAssertEqual(model.pendingDeletionPaths, [])

        world.releaseClones()
        model.syncNow()
        await world.settle(model)

        XCTAssertEqual(world.entries(in: "Code"), Set(["api", "docs", "web"] + held))
        let next = try XCTUnwrap(model.history.first)
        XCTAssertEqual(next.cloned, held + ["web"])
        XCTAssertNil(next.clonesStopped)
        XCTAssertEqual(model.pendingDeletionPaths, [])
        XCTAssertEqual(try head("Code/api"), apiHead)
    }

    // A sync asked for while the stopped one ran still runs, but the rest wait for the next scheduled sync or Sync now.
    func testAFollowUpSyncAfterStopDoesntStartCloningAgain() async throws {
        try world.makeOrigin("acme-web", "api")
        _ = try world.folder("Code")
        world.save(RepoSources(orgs: [org("acme-web", "Code")], other: nil))
        let model = try await world.launch()
        for name in ["slow-a", "slow-b"] { try world.makeOrigin("acme-web", name) }
        try world.holdClones(containing: "slow-")
        model.syncNow()
        let started = ["slow-a", "slow-b"].map { world.path("Code/.\($0)\(Cloner.inProgressSuffix)/\(SlowClones.startedMarker)") }
        await waitUntil("the clones to reach their hooks") { started.allSatisfy { FileManager.default.fileExists(atPath: $0) } }

        model.requestSync()
        model.stopCloning()
        world.releaseClones()
        await world.settle(model)

        XCTAssertEqual(world.entries(in: "Code"), ["api"])
        XCTAssertEqual(model.history.count, 3, "the follow-up sync didn't run")
        XCTAssertEqual(model.history.first?.cloned, [])
        XCTAssertEqual(model.cloningStepCopy.status, "Stopped")

        model.syncNow()
        await world.settle(model)

        XCTAssertEqual(world.entries(in: "Code"), ["api", "slow-a", "slow-b"])
    }

    // Clone N in Choose repos asks for those clones, so the sync it asks for clones them even right after a Stop.
    func testChoosingReposRightAfterAStopClonesThemInTheFollowUp() async throws {
        try world.makeOrigin("acme-web", "api")
        _ = try world.folder("Code")
        world.save(RepoSources(orgs: [org("acme-web", "Code")], other: nil))
        let model = try await world.launch()
        for name in ["slow-a", "slow-b"] { try world.makeOrigin("acme-web", name) }
        try world.holdClones(containing: "slow-")
        model.syncNow()
        let started = ["slow-a", "slow-b"].map { world.path("Code/.\($0)\(Cloner.inProgressSuffix)/\(SlowClones.startedMarker)") }
        await waitUntil("the clones to reach their hooks") { started.allSatisfy { FileManager.default.fileExists(atPath: $0) } }
        let onboarding = OnboardingModel.live(settings: model, start: .repos, choosing: ["acme-web"], freeSpace: { _ in nil })
        onboarding.begin()
        await waitUntil("Choose repos to list acme-web") { onboarding.orgRepos.first?.state == .loaded }
        XCTAssertEqual(onboarding.cloneCount, 2)

        model.stopCloning()
        onboarding.finishRepos()
        world.releaseClones()
        await world.settle(model)
        onboarding.close()

        XCTAssertEqual(world.entries(in: "Code"), ["api", "slow-a", "slow-b"])
        XCTAssertEqual(model.history.first?.cloned, ["slow-a", "slow-b"])
        XCTAssertFalse(model.cloneStopped)
    }

    // Stop pressed as the last clone finished has nothing left to stop, so nothing says it stopped.
    func testAStopAfterTheLastCloneFinishedIsAnOrdinaryFinish() async throws {
        try world.makeOrigin("acme-web", "api")
        _ = try world.folder("Code")
        world.save(RepoSources(orgs: [org("acme-web", "Code")], other: nil))
        let box = ModelBox()
        let model = try await world.launch(cloneRepo: { repo, folder in
            let outcome = await Cloner.clone(repo, into: folder)
            if repo.name == "web" { await box.model?.stopCloning() }
            return outcome
        })
        box.model = model
        try world.makeOrigin("acme-web", "web")

        model.syncNow()
        await world.settle(model)

        XCTAssertEqual(world.entries(in: "Code"), ["api", "web"])
        let run = try XCTUnwrap(model.history.first)
        XCTAssertEqual(run.cloned, ["web"])
        XCTAssertNil(run.clonesStopped)
        XCTAssertNil(model.actionResult)
        XCTAssertEqual(model.cloningStepCopy.status, "Cloned 1 repo")
        XCTAssertEqual(model.cloningStepCopy.body, CloningStepCopy.keepsGoing)
    }

    // Quit ends the clones in flight the way Stop does, so nothing of them outlives the app.
    func testQuittingWhileCloningEndsTheClonesAndRemovesTheirFolders() async throws {
        try world.makeOrigin("acme-web", "api")
        _ = try world.folder("Code")
        world.save(RepoSources(orgs: [org("acme-web", "Code")], other: nil))
        let model = try await world.launch()
        for name in ["slow-a", "slow-b"] { try world.makeOrigin("acme-web", name) }
        try world.holdClones(containing: "slow-")
        model.syncNow()
        let partials = ["slow-a", "slow-b"].map { URL(fileURLWithPath: world.path("Code/.\($0)\(Cloner.inProgressSuffix)")) }
        await waitUntil("the clones to reach their hooks") {
            partials.allSatisfy { FileManager.default.fileExists(atPath: $0.appendingPathComponent(SlowClones.startedMarker).path) }
        }
        let pids = partials.flatMap(SlowClones.pids)
        XCTAssertTrue(model.clonesNeedEndingBeforeQuit)

        var replies = 0
        model.endCloningForQuit { replies += 1 }
        await waitUntil("Quit to get its answer") { replies == 1 }

        XCTAssertEqual(world.entries(in: "Code"), ["api"])
        XCTAssertTrue(pids.allSatisfy(SlowClones.isGone), "a clone outlived Quit")
        world.releaseClones()
    }

    // A clone step that ignores the stop can't hold Quit past its limit, and Quit is answered once.
    func testQuitIsAnsweredOnceWithinItsLimitWhenCloningWontEnd() async throws {
        try world.makeOrigin("acme-web", "api")
        _ = try world.folder("Code")
        world.save(RepoSources(orgs: [org("acme-web", "Code")], other: nil))
        let stuck = StuckClone()
        let model = try await world.launch(cloneRepo: { repo, folder in
            guard repo.name == "stuck" else { return await Cloner.clone(repo, into: folder) }
            // Waits without ever looking at cancellation, until the test lets it go.
            await stuck.hold()
            return .stopped
        })
        try world.makeOrigin("acme-web", "stuck")
        model.syncNow()
        await waitUntil("the stuck clone to start") { model.canStopCloning && stuck.isHeld }

        var replies = 0
        let quitAt = Date()
        model.endCloningForQuit(within: 0.5) { replies += 1 }
        await waitUntil("Quit to get its answer") { replies > 0 }

        // Answered while the clone step still ran, so the limit answered, not the step ending.
        XCTAssertTrue(stuck.isHeld, "Quit waited for the clone step instead of its limit")
        XCTAssertLessThan(Date().timeIntervalSince(quitAt), 30)
        stuck.release()
        await world.settle(model)
        XCTAssertEqual(replies, 1)
    }

    func testStopIsOfferedOnlyWhileReposAreCloning() async throws {
        try world.makeOrigin("acme-web", "api")
        _ = try world.folder("Code")
        world.save(RepoSources(orgs: [org("acme-web", "Code")], other: nil))
        let model = try await world.launch()

        XCTAssertFalse(model.canStopCloning)
        model.stopCloning()
        model.syncNow()
        await world.settle(model)

        XCTAssertNil(try XCTUnwrap(model.history.first).clonesStopped)
        XCTAssertNil(model.actionResult)
    }
}

@MainActor
private final class ModelBox {
    var model: AppModel?
}

// A clone that waits until the test releases it.
@MainActor
private final class StuckClone {
    private var waiting: CheckedContinuation<Void, Never>?
    private(set) var isHeld = false

    func hold() async {
        isHeld = true
        await withCheckedContinuation { waiting = $0 }
        isHeld = false
    }

    func release() {
        waiting?.resume()
        waiting = nil
    }
}
