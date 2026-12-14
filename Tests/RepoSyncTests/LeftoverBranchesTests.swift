import XCTest
@testable import RepoSync

@MainActor
final class LeftoverBranchesTests: XCTestCase {
    private var world: SandboxWorld!
    private var clone: URL!

    override func setUp() async throws {
        try await super.setUp()
        world = try SandboxWorld()
        try world.makeOrigin("acme-web", "api")
        clone = try world.clone("acme-web", "api", into: "Code")
    }

    override func tearDown() async throws {
        await world?.cleanup()
        world = nil
        try await super.tearDown()
    }

    private func read() async -> [LeftoverBranch] {
        await LeftoverBranches.read(repoName: "api", repo: clone, defaultBranch: "main", worktrees: await SyncEngine.worktrees(in: clone), stashedBranches: [])
    }

    func testLeftoversDerivedFromAListingMatchAFreshRead() async throws {
        try world.makeLeftoverBranch("fix/rate-limits", in: clone, org: "acme-web", name: "api", merged: .none)
        guard case .listed(let branches) = await LocalBranches.list(in: clone) else { return XCTFail("unreadable") }
        let derived = await LeftoverBranches.leftovers(
            from: branches, repoName: "api", repo: clone, defaultBranch: "main", worktrees: await SyncEngine.worktrees(in: clone), stashedBranches: []
        )
        let fresh = await read()
        XCTAssertEqual(derived, fresh)
    }

    func testABranchWhoseGitHubBranchIsGoneIsALeftover() async throws {
        let tip = try world.makeLeftoverBranch("fix/rate-limits", in: clone, org: "acme-web", name: "api", merged: .none)
        try world.git(["switch", "-c", "local-only"], in: clone)
        try world.git(["switch", "main"], in: clone)
        let found = await read()
        XCTAssertEqual(found, [LeftoverBranch(repoName: "api", repoPath: clone.path, name: "fix/rate-limits", upstream: "fix/rate-limits", tip: tip, verdict: .notChecked)])
    }

    func testABranchThatStillExistsOnGitHubIsNotALeftover() async throws {
        try world.git(["switch", "-c", "feature/open"], in: clone)
        try world.git(["push", "-u", "origin", "feature/open"], in: clone)
        try world.git(["switch", "main"], in: clone)
        let found = await read()
        XCTAssertEqual(found, [])
    }

    func testAMergeCommitIsProvenByGitAloneAndASquashIsNot() async throws {
        try world.makeLeftoverBranch("chore/typos", in: clone, org: "acme-web", name: "api", merged: .mergeCommit)
        try world.makeLeftoverBranch("feature/login-form", in: clone, org: "acme-web", name: "api", merged: .squash)
        let verdicts = Dictionary(uniqueKeysWithValues: await read().map { ($0.name, $0.verdict) })
        XCTAssertEqual(verdicts, ["chore/typos": .mergedIntoDefault("main"), "feature/login-form": .notChecked])
    }

    func testABranchInUseIsKeptWhateverElseIsTrue() async throws {
        try world.makeLeftoverBranch("here", in: clone, org: "acme-web", name: "api", merged: .mergeCommit)
        try world.makeLeftoverBranch("elsewhere", in: clone, org: "acme-web", name: "api", merged: .mergeCommit)
        try world.makeLeftoverBranch("stashed", in: clone, org: "acme-web", name: "api", merged: .mergeCommit)
        try world.git(["switch", "here"], in: clone)
        try world.git(["worktree", "add", world.path("Trees/elsewhere"), "elsewhere"], in: clone)
        let found = await LeftoverBranches.read(repoName: "api", repo: clone, defaultBranch: "main", worktrees: await SyncEngine.worktrees(in: clone), stashedBranches: ["stashed"])
        XCTAssertEqual(Dictionary(uniqueKeysWithValues: found.map { ($0.name, $0.verdict) }), ["here": .checkedOut, "elsewhere": .inWorktree, "stashed": .hasStash])
    }

    func testABranchMergedOnGitHubWithAFurtherLocalCommitIsNotCalledMerged() async throws {
        try world.makeLeftoverBranch("chore/typos", in: clone, org: "acme-web", name: "api", merged: .mergeCommit)
        try world.git(["switch", "-q", "chore/typos"], in: clone)
        try world.git(["commit", "-q", "--allow-empty", "-m", "One more"], in: clone)
        try world.git(["switch", "-q", "main"], in: clone)
        let verdicts = await read().map(\.verdict)
        XCTAssertEqual(verdicts, [.notChecked])
    }

    func testABranchWhoseUpstreamIsGoneFromAnotherRemoteIsNotListed() async throws {
        try world.git(["remote", "add", "fork", world.bare("acme-web", "api").path], in: clone)
        try world.git(["switch", "-q", "-c", "feature/forked"], in: clone)
        try world.git(["commit", "-q", "--allow-empty", "-m", "Work on the fork"], in: clone)
        try world.git(["push", "-q", "-u", "fork", "feature/forked"], in: clone)
        try world.git(["switch", "-q", "main"], in: clone)
        try world.git(["push", "-q", "fork", "--delete", "feature/forked"], in: clone)
        try world.git(["fetch", "-q", "--prune", "fork"], in: clone)
        XCTAssertTrue(try world.git(["for-each-ref", "--format=%(upstream:track)", "refs/heads/feature/forked"], in: clone).contains("gone"))
        let found = await read()
        XCTAssertEqual(found, [])
    }

    func testNothingIsCalledMergedWhenTheOriginHasNoDefaultBranchRef() async throws {
        try world.makeLeftoverBranch("chore/typos", in: clone, org: "acme-web", name: "api", merged: .mergeCommit)
        try world.git(["update-ref", "-d", "refs/remotes/origin/main"], in: clone)
        let verdicts = await read().map(\.verdict)
        XCTAssertEqual(verdicts, [.notChecked])
    }

    func testEachVerdictHasItsStatusText() {
        XCTAssertEqual(BranchCopy.status(.mergedIntoDefault("main")), "Merged into main")
        XCTAssertEqual(BranchCopy.status(.mergedInPullRequest(412)), "Merged in #412")
        XCTAssertEqual(BranchCopy.status(.neverPushed), "Has commits that were never pushed")
        XCTAssertEqual(BranchCopy.status(.inWorktree), "Open in a worktree")
        XCTAssertEqual(BranchCopy.status(.couldNotCheck), "Couldn't check with GitHub")
        XCTAssertEqual(BranchCopy.status(.notChecked), "Checks at the next sync")
        XCTAssertTrue(BranchVerdict.mergedInPullRequest(1).isDeletable)
        XCTAssertFalse(BranchVerdict.notMerged.isDeletable)
        XCTAssertEqual(BranchCopy.shortCommit("a1b2c3d4e5f60718293a4b5c6d7e8f9012345678"), "a1b2c3d")
    }
}
