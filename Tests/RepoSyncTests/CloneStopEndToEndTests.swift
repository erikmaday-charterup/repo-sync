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
            isSyncing: model.isSyncing, isCloning: model.clonesInProgress, progress: model.progress, attentionCount: 0, needsFix: false,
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
        let inHooks = await SlowClones.wait { started.allSatisfy { FileManager.default.fileExists(atPath: $0) } }
        XCTAssertTrue(inHooks, "the clones never reached their hooks")
        XCTAssertEqual(tooltip(model), "Cloning 1 of 6")
        XCTAssertTrue(model.canStopCloning)
        let hookPids = held.flatMap { SlowClones.pids(in: URL(fileURLWithPath: world.path("Code/.\($0)\(Cloner.inProgressSuffix)"))) }
        XCTAssertEqual(hookPids.count, 8)

        model.stopCloning()

        XCTAssertFalse(model.canStopCloning)
        XCTAssertFalse(tooltip(model).hasPrefix("Cloning"), tooltip(model))
        await sync.value
        await world.settle(model)

        // Nothing half-cloned, not even a hidden partial folder, and the repos already here are untouched.
        XCTAssertEqual(world.entries(in: "Code"), ["api", "docs"])
        XCTAssertEqual(try head("Code/api"), apiHead)
        XCTAssertFalse(tooltip(model).hasPrefix("Cloning"), tooltip(model))
        let hooksEnded = await SlowClones.wait(seconds: 2) { hookPids.allSatisfy(SlowClones.isGone) }
        XCTAssertTrue(hooksEnded, "a held clone's hook outlived the stop")

        let copy = "Stopped. 1 repo cloned; the rest clone on the next sync."
        let run = try XCTUnwrap(model.history.first)
        XCTAssertEqual(run.cloned, ["docs"])
        XCTAssertTrue(run.stoppedCloning)
        XCTAssertNil(run.stopped)
        XCTAssertEqual(run.failed, [])
        XCTAssertEqual(run.summary, copy)
        XCTAssertEqual(model.actionResult, copy)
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
        XCTAssertFalse(next.stoppedCloning)
        XCTAssertEqual(model.pendingDeletionPaths, [])
        XCTAssertEqual(try head("Code/api"), apiHead)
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

        XCTAssertFalse(try XCTUnwrap(model.history.first).stoppedCloning)
        XCTAssertNil(model.actionResult)
    }
}
