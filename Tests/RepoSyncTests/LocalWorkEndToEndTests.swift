import XCTest
@testable import RepoSync

// Local work read in the refresh through a real AppModel in sandbox mode.
@MainActor
final class LocalWorkEndToEndTests: XCTestCase {
    private var world: SandboxWorld!

    override func setUp() async throws {
        try await super.setUp()
        world = try SandboxWorld()
        try world.makeOrigin("acme-web", "api")
        try world.makeOrigin("acme-web", "web-app")
        try world.clone("acme-web", "api", into: "Code")
        try world.clone("acme-web", "web-app", into: "Code")
        world.save(RepoSources(orgs: [org(leftIn: [])], other: nil))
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

    private func org(leftIn: [String]) -> OrgFolder {
        OrgFolder(owner: "acme-web", folderPath: world.path("Code"), enabled: true, clones: true, leftIn: leftIn)
    }

    func testLaunchListsLocalWorkAcrossRepos() async throws {
        let api = try world.folder("Code").appendingPathComponent("api")
        let web = try world.folder("Code").appendingPathComponent("web-app")
        try world.git(["switch", "-c", "feature/login-form"], in: api)
        try world.git(["commit", "--allow-empty", "-m", "one"], in: api)
        try "x".write(to: web.appendingPathComponent("new.txt"), atomically: true, encoding: .utf8)
        let model = try await world.launch()
        await world.settle(model)
        XCTAssertEqual(model.localWork.items.map { "\($0.repoName) \($0.kind)" }.sorted(), ["api neverPushed(1)", "web-app uncommitted(1)"])
        XCTAssertEqual(model.localWork.failures, [])
    }

    func testAnExcludedRepoIsStillListed() async throws {
        let api = try world.folder("Code").appendingPathComponent("api")
        try world.git(["switch", "-c", "feature/login-form"], in: api)
        try world.git(["commit", "--allow-empty", "-m", "one"], in: api)
        let model = try await world.launch()
        await world.settle(model)
        model.exclude(path: api.path)
        await model.discoveryTask?.value
        await world.settle(model)
        let excluded = model.repos.filter(\.excluded).map(\.name)
        XCTAssertEqual(excluded, ["api"])
        XCTAssertEqual(model.localWork.items.map { "\($0.repoName) \($0.kind)" }, ["api neverPushed(1)"])
        XCTAssertEqual(model.localWork.failures, [])
    }

    func testAMissingChosenFolderIsACouldNotCheckRow() async throws {
        world.save(RepoSources(orgs: [org(leftIn: [])], other: OtherRepos(enabled: true, folderPath: world.path("Gone"))))
        let model = try await world.launch()
        await world.settle(model)
        XCTAssertEqual(model.localWork.failures.map(\.part), [.folder])
        XCTAssertEqual(model.localWork.failures.first?.reason, LocalWorkCopy.folderMissing)
        XCTAssertEqual(model.localWork.failures.first?.path, world.path("Gone"))
    }

    func testTheSameRepoInTwoFoldersGivesTwoDistinctRows() async throws {
        let code = try world.folder("Code").appendingPathComponent("api")
        let work = try world.clone("acme-web", "api", into: "Work")
        try "x".write(to: code.appendingPathComponent("new.txt"), atomically: true, encoding: .utf8)
        try "x".write(to: work.appendingPathComponent("new.txt"), atomically: true, encoding: .utf8)
        world.save(RepoSources(orgs: [org(leftIn: [world.path("Work")])], other: nil))
        let model = try await world.launch()
        await world.settle(model)
        XCTAssertEqual(model.localWork.items.map(\.repoPath).sorted(), [code.path, work.path])
        XCTAssertEqual(Set(model.localWork.items.map(\.id)).count, 2)
    }

    func testLeftoversAreUnchangedByTheSharedListing() async throws {
        let api = try world.folder("Code").appendingPathComponent("api")
        try world.makeLeftoverBranch("feature/login-form", in: api, org: "acme-web", name: "api", merged: .mergeCommit)
        let model = try await world.launch()
        await world.settle(model)
        XCTAssertEqual(model.leftoverBranches.map(\.verdict), [.mergedIntoDefault("main")])
    }

    func testASquashMergedBranchStillCheckedOutLeavesLocalWorkAndStaysUndeletable() async throws {
        let api = try world.folder("Code").appendingPathComponent("api")
        let tip = try world.makeLeftoverBranch("feature/login-form", in: api, org: "acme-web", name: "api", merged: .squash)
        try world.recordPullRequest("acme-web", "api", number: 88, head: "feature/login-form", headSHA: tip, merged: true)
        try world.git(["switch", "feature/login-form"], in: api)
        world.setOffline(true)
        let model = try await world.launch()
        await world.settle(model)
        XCTAssertEqual(model.localWork.items.map(\.kind), [.goneOnGitHub(1)])
        world.setOffline(false)
        await sync(model)
        XCTAssertEqual(model.localWork.items, [])
        XCTAssertEqual(model.leftoverBranches.map(\.verdict), [.checkedOut])
        XCTAssertEqual(model.deletableBranches, [])
        let asked = world.pullRequestLookups
        await sync(model)
        XCTAssertEqual(world.pullRequestLookups, asked)
    }

    func testOneCommitAfterAMergedPullRequestReadsAsOneCommit() async throws {
        let api = try world.folder("Code").appendingPathComponent("api")
        let tip = try world.makeLeftoverBranch("feature/login-form", in: api, org: "acme-web", name: "api", merged: .squash)
        try world.recordPullRequest("acme-web", "api", number: 88, head: "feature/login-form", headSHA: tip, merged: true)
        try world.git(["switch", "feature/login-form"], in: api)
        try world.git(["commit", "--allow-empty", "-m", "after the merge"], in: api)
        let model = try await world.launch()
        await sync(model)
        XCTAssertEqual(model.localWork.items.map(\.kind), [.goneOnGitHub(1)])
        XCTAssertEqual(model.leftoverBranches.map(\.verdict), [.checkedOut])
    }

    func testOfflineAGoneBranchStaysListed() async throws {
        let api = try world.folder("Code").appendingPathComponent("api")
        let tip = try world.makeLeftoverBranch("feature/login-form", in: api, org: "acme-web", name: "api", merged: .squash)
        try world.recordPullRequest("acme-web", "api", number: 88, head: "feature/login-form", headSHA: tip, merged: true)
        try world.git(["switch", "feature/login-form"], in: api)
        world.setOffline(true)
        let model = try await world.launch()
        await sync(model)
        XCTAssertEqual(model.localWork.items.count, 1)
        XCTAssertEqual(model.leftoverBranches.map(\.verdict), [.checkedOut])
    }

    func testALeftoverThatCleanupCanDeleteIsNotInLocalWork() async throws {
        let api = try world.folder("Code").appendingPathComponent("api")
        let tip = try world.makeLeftoverBranch("feature/login-form", in: api, org: "acme-web", name: "api", merged: .squash)
        try world.recordPullRequest("acme-web", "api", number: 88, head: "feature/login-form", headSHA: tip, merged: true)
        let model = try await world.launch()
        await sync(model)
        XCTAssertEqual(model.deletableBranches.map(\.name), ["feature/login-form"])
        XCTAssertEqual(model.localWork.items, [])
    }

    func testMovingBackFromABranchWithUnpushedCommitsSaysSoAndKeepsThem() async throws {
        let api = try world.folder("Code").appendingPathComponent("api")
        try world.git(["switch", "-c", "feature/login-form"], in: api)
        try world.git(["commit", "--allow-empty", "-m", "one"], in: api)
        try world.git(["commit", "--allow-empty", "-m", "two"], in: api)
        let model = try await world.launch()
        await world.settle(model)
        XCTAssertEqual(model.backToMainPlan?.ready.map(\.unpushedCommits), [2])
        model.backToMain(path: api.path)
        await waitUntil("the move back to finish") { !model.isActing && !model.actionHistory.isEmpty }
        XCTAssertTrue(model.actionHistory.first?.summary.contains("keeps 2 commits that aren't on GitHub") == true)
        XCTAssertEqual(try world.git(["rev-list", "--count", "main..feature/login-form"], in: api).trimmingCharacters(in: .whitespacesAndNewlines), "2")
    }

    func testAMergedBranchGetsNoUnpushedNote() async throws {
        let api = try world.folder("Code").appendingPathComponent("api")
        let tip = try world.makeLeftoverBranch("feature/login-form", in: api, org: "acme-web", name: "api", merged: .squash)
        try world.recordPullRequest("acme-web", "api", number: 88, head: "feature/login-form", headSHA: tip, merged: true)
        try world.git(["switch", "feature/login-form"], in: api)
        world.setOffline(true)
        let model = try await world.launch()
        await world.settle(model)
        XCTAssertEqual(model.backToMainPlan?.ready.map(\.unpushedCommits), [1])
        world.setOffline(false)
        await sync(model)
        XCTAssertEqual(model.backToMainPlan?.ready.map(\.unpushedCommits), [0])
    }
}
