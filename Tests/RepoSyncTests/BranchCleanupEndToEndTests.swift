import XCTest
@testable import RepoSync

// Leftover branches read and checked with the stand-in GitHub through a real AppModel in sandbox mode.
@MainActor
final class BranchCleanupEndToEndTests: XCTestCase {
    private var world: SandboxWorld!

    override func setUp() async throws {
        try await super.setUp()
        world = try SandboxWorld()
        try world.makeOrigin("acme-web", "api")
        try world.clone("acme-web", "api", into: "Code")
        world.save(RepoSources(orgs: [OrgFolder(owner: "acme-web", folderPath: world.path("Code"), enabled: true, clones: true)], other: nil))
    }

    override func tearDown() async throws {
        await world?.cleanup()
        world = nil
        try await super.tearDown()
    }

    private func sync(_ model: AppModel) async {
        await model.syncNow()?.value
        await world.settle(model)
    }

    func testASquashMergedBranchIsProvenAtTheNextSync() async throws {
        let clone = try world.folder("Code").appendingPathComponent("api")
        let tip = try world.makeLeftoverBranch("feature/login-form", in: clone, org: "acme-web", name: "api", merged: .squash)
        try world.recordPullRequest("acme-web", "api", number: 88, head: "feature/login-form", headSHA: tip, merged: true)
        let model = try await world.launch()
        await sync(model)
        XCTAssertEqual(model.leftoverBranches.map(\.verdict), [.mergedInPullRequest(88)])
        XCTAssertEqual(model.deletableBranches.map(\.name), ["feature/login-form"])
        XCTAssertNil(model.menuBadge)

        world.setOffline(true)
        let relaunched = try await world.launch()
        XCTAssertEqual(relaunched.leftoverBranches.map(\.verdict), [.mergedInPullRequest(88)])
    }

    func testAFailedRequestSaysSoFailsNothingAndIsTriedAgain() async throws {
        let clone = try world.folder("Code").appendingPathComponent("api")
        try world.makeLeftoverBranch("feature/login-form", in: clone, org: "acme-web", name: "api", merged: .squash)
        world.setLookupDown(true)
        let model = try await world.launch()
        await sync(model)
        XCTAssertEqual(model.leftoverBranches.map(\.verdict), [.couldNotCheck])
        XCTAssertEqual(model.history.first?.failed.count, 0)
        XCTAssertNil(model.menuBadge)

        world.setLookupDown(false)
        await sync(model)
        XCTAssertEqual(model.leftoverBranches.map(\.verdict), [.notMerged])
    }

    // Offline from the launch, since launching syncs at once and that sync would ask.
    func testNothingIsAskedWhileOffline() async throws {
        let clone = try world.folder("Code").appendingPathComponent("api")
        try world.makeLeftoverBranch("feature/login-form", in: clone, org: "acme-web", name: "api", merged: .squash)
        world.setOffline(true)
        let model = try await world.launch()
        await sync(model)
        XCTAssertEqual(model.leftoverBranches.map(\.verdict), [.notChecked])
    }

    func testABranchWithAnExtraLocalCommitIsKept() async throws {
        let clone = try world.folder("Code").appendingPathComponent("api")
        let pushed = try world.makeLeftoverBranch("feature/login-form", in: clone, org: "acme-web", name: "api", merged: .squash)
        try world.recordPullRequest("acme-web", "api", number: 88, head: "feature/login-form", headSHA: pushed, merged: true)
        try world.git(["switch", "feature/login-form"], in: clone)
        try world.git(["commit", "--allow-empty", "-m", "one more"], in: clone)
        try world.git(["switch", "main"], in: clone)
        let model = try await world.launch()
        await sync(model)
        XCTAssertEqual(model.leftoverBranches.map(\.verdict), [.neverPushed])
    }

    func testAnExcludedRepoIsNeverAskedAbout() async throws {
        try world.makeOrigin("acme-web", "web-app")
        try world.clone("acme-web", "web-app", into: "Code")
        let clone = try world.folder("Code").appendingPathComponent("api")
        let tip = try world.makeLeftoverBranch("feature/login-form", in: clone, org: "acme-web", name: "api", merged: .squash)
        try world.recordPullRequest("acme-web", "api", number: 88, head: "feature/login-form", headSHA: tip, merged: true)
        SourcesStorage.saveExclusions([clone.path], defaults: world.defaults)
        let model = try await world.launch()
        await sync(model)
        XCTAssertEqual(model.leftoverBranches, [])
        XCTAssertEqual(model.deletableBranches, [])

        model.unexclude(path: clone.path)
        await sync(model)
        XCTAssertEqual(model.leftoverBranches.map(\.name), ["feature/login-form"])
        XCTAssertEqual(model.leftoverBranches.map(\.verdict), [.mergedInPullRequest(88)])
    }

    func testABranchDeletedOnGitHubIsSettledInTheSyncThatFetchesIt() async throws {
        let clone = try world.folder("Code").appendingPathComponent("api")
        try world.git(["switch", "-q", "-c", "feature/login-form"], in: clone)
        try world.git(["commit", "-q", "--allow-empty", "-m", "Work on feature/login-form"], in: clone)
        try world.git(["push", "-q", "-u", "origin", "feature/login-form"], in: clone)
        let tip = try world.git(["rev-parse", "HEAD"], in: clone).trimmingCharacters(in: .whitespacesAndNewlines)
        try world.git(["switch", "-q", "main"], in: clone)
        let model = try await world.launch()
        XCTAssertEqual(model.leftoverBranches, [])

        let elsewhere = try world.clone("acme-web", "api", into: "Elsewhere")
        try world.git(["push", "-q", "origin", "--delete", "feature/login-form"], in: elsewhere)
        try world.recordPullRequest("acme-web", "api", number: 88, head: "feature/login-form", headSHA: tip, merged: true)
        await sync(model)
        XCTAssertEqual(model.leftoverBranches.map(\.verdict), [.mergedInPullRequest(88)])
    }

    func testAFailedWorktreeListingIsToldApartFromAnEmptyOne() async throws {
        let clone = try world.folder("Code").appendingPathComponent("api")
        let notARepo = try world.folder("Elsewhere/plain")
        let ref = { (url: URL) in RepoRef(name: url.lastPathComponent, url: url, owner: "acme-web", folder: url.deletingLastPathComponent().path) }
        let listed = await SyncEngine.live(ref(clone))
        let unlisted = await SyncEngine.live(ref(notARepo))
        XCTAssertEqual([listed.worktreesListed, unlisted.worktreesListed], [true, false])
        XCTAssertEqual(listed.worktrees, [])
    }

    // Two leftovers in api: chore/typos (merge commit) and feature/login-form (squash, pull request 88 recorded); synced once.
    private func launchWithTwoMergedBranches() async throws -> (AppModel, URL) {
        let clone = try world.folder("Code").appendingPathComponent("api")
        try world.makeLeftoverBranch("chore/typos", in: clone, org: "acme-web", name: "api", merged: .mergeCommit)
        let squashed = try world.makeLeftoverBranch("feature/login-form", in: clone, org: "acme-web", name: "api", merged: .squash)
        try world.recordPullRequest("acme-web", "api", number: 88, head: "feature/login-form", headSHA: squashed, merged: true)
        let model = try await world.launch()
        await sync(model)
        XCTAssertEqual(model.deletableBranches.map(\.name), ["chore/typos", "feature/login-form"])
        return (model, clone)
    }

    private func branchExists(_ name: String, in clone: URL) throws -> Bool {
        try world.git(["branch", "--list", name], in: clone) != ""
    }

    func testDeletingAllMergedBranchesRecordsEachCommitAndLeavesGitHubAlone() async throws {
        let (model, clone) = try await launchWithTwoMergedBranches()
        let originRefs = try world.git(["for-each-ref"], in: world.bare("acme-web", "api"))
        let tips = Dictionary(uniqueKeysWithValues: model.leftoverBranches.map { ($0.name, BranchCopy.shortCommit($0.tip)) })
        await model.deleteMergedBranches(model.deletableBranches)?.value
        await world.settle(model)
        XCTAssertEqual(model.leftoverBranches, [])
        let lines = Set(model.actionHistory.map(\.summary))
        XCTAssertTrue(lines.contains("Deleted chore/typos in api (was \(tips["chore/typos"]!))"))
        XCTAssertTrue(lines.contains("Deleted feature/login-form in api (was \(tips["feature/login-form"]!))"))
        XCTAssertEqual(try world.git(["branch", "--list"], in: clone).contains("main"), true)
        XCTAssertEqual(try world.git(["for-each-ref"], in: world.bare("acme-web", "api")), originRefs)
        XCTAssertEqual(model.actionResult, ActionSummary.deletedBranches(2))
        XCTAssertNil(model.menuBadge)
    }

    func testABranchThatIsNotProvenMergedIsNeverDeleted() async throws {
        let clone = try world.folder("Code").appendingPathComponent("api")
        let tip = try world.makeLeftoverBranch("spike/new-cache", in: clone, org: "acme-web", name: "api", merged: .none)
        let model = try await world.launch()
        await sync(model)
        let kept = LeftoverBranch(repoName: "api", repoPath: clone.path, name: "spike/new-cache", upstream: "spike/new-cache", tip: tip, verdict: .notMerged)
        await model.deleteBranch(kept)?.value
        XCTAssertNotEqual(try world.git(["branch", "--list", "spike/new-cache"], in: clone), "")
    }

    func testABranchHandedInWithAForgedVerdictIsNeverDeleted() async throws {
        let clone = try world.folder("Code").appendingPathComponent("api")
        let tip = try world.makeLeftoverBranch("spike/new-cache", in: clone, org: "acme-web", name: "api", merged: .none)
        let model = try await world.launch()
        await sync(model)
        let forged = LeftoverBranch(repoName: "api", repoPath: clone.path, name: "spike/new-cache", upstream: "spike/new-cache", tip: tip, verdict: .mergedIntoDefault("main"))
        await model.deleteBranch(forged)?.value
        XCTAssertTrue(try branchExists("spike/new-cache", in: clone))
        XCTAssertEqual(model.actionHistory.first?.summary, ActionSummary.keptBranch("spike/new-cache", repo: "api", outcome: .changed))
        XCTAssertEqual(model.actionHistory.first?.failed, true)
    }

    func testABranchThatGainedACommitAfterTheListIsKept() async throws {
        let (model, clone) = try await launchWithTwoMergedBranches()
        let listed = model.deletableBranches
        try world.git(["switch", "-q", "chore/typos"], in: clone)
        try world.git(["commit", "-q", "--allow-empty", "-m", "one more"], in: clone)
        try world.git(["switch", "-q", "main"], in: clone)
        await model.deleteMergedBranches(listed)?.value
        XCTAssertTrue(try branchExists("chore/typos", in: clone))
        XCTAssertFalse(try branchExists("feature/login-form", in: clone))
        let lines = Set(model.actionHistory.map(\.summary))
        XCTAssertTrue(lines.contains(ActionSummary.keptBranch("chore/typos", repo: "api", outcome: .changed)))
        XCTAssertEqual(model.actionResult, ActionSummary.deletedBranches(1))
    }

    func testABranchStashedOnAfterTheListIsKept() async throws {
        let (model, clone) = try await launchWithTwoMergedBranches()
        let listed = model.deletableBranches
        try world.git(["switch", "-q", "chore/typos"], in: clone)
        try Data("unsaved".utf8).write(to: clone.appendingPathComponent("chore-typos.txt"))
        try world.git(["stash", "push", "-q", "-m", "\(BackToMainRunner.stashMarker)chore/typos"], in: clone)
        try world.git(["switch", "-q", "main"], in: clone)
        await model.deleteMergedBranches(listed)?.value
        XCTAssertTrue(try branchExists("chore/typos", in: clone))
        XCTAssertFalse(try branchExists("feature/login-form", in: clone))
    }

    func testABranchInARepoExcludedAfterTheListIsKept() async throws {
        let (model, clone) = try await launchWithTwoMergedBranches()
        let listed = model.deletableBranches
        model.exclude(path: clone.path)
        await model.deleteMergedBranches(listed)?.value
        XCTAssertTrue(try branchExists("chore/typos", in: clone))
        XCTAssertTrue(try branchExists("feature/login-form", in: clone))
    }

    func testNothingIsDeletedWhileASyncIsRunning() async throws {
        let (model, clone) = try await launchWithTwoMergedBranches()
        let listed = model.deletableBranches
        let running = model.syncNow()
        XCTAssertNotNil(running)
        XCTAssertNil(model.deleteMergedBranches(listed))
        XCTAssertNil(model.deleteBranch(listed[0]))
        await running?.value
        await world.settle(model)
        XCTAssertTrue(try branchExists("chore/typos", in: clone))
        XCTAssertTrue(try branchExists("feature/login-form", in: clone))
    }
}
