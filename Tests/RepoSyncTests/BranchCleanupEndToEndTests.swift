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
}
