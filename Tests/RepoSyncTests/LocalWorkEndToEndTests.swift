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
        try world.recordPullRequest("acme-web", "api", number: 88, head: "feature/login-form", headSHA: tip, state: .merged)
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

    private func mergedGoneBranch(in api: URL) throws {
        let tip = try world.makeLeftoverBranch("feature/login-form", in: api, org: "acme-web", name: "api", merged: .squash)
        try world.recordPullRequest("acme-web", "api", number: 88, head: "feature/login-form", headSHA: tip, state: .merged)
    }

    func testASquashMergedBranchInALinkedWorktreeLeavesLocalWorkAndStaysUndeletable() async throws {
        let api = try world.folder("Code").appendingPathComponent("api")
        try mergedGoneBranch(in: api)
        try world.git(["worktree", "add", world.folder("Elsewhere").appendingPathComponent("api-login").path, "feature/login-form"], in: api)
        world.setOffline(true)
        let model = try await world.launch()
        await world.settle(model)
        XCTAssertEqual(model.localWork.items.map(\.kind), [.goneOnGitHub(1)])
        world.setOffline(false)
        await sync(model)
        XCTAssertEqual(model.localWork.items, [])
        XCTAssertEqual(model.leftoverBranches.map(\.verdict), [.inWorktree])
        XCTAssertEqual(model.deletableBranches, [])
    }

    func testASquashMergedBranchWithARepoSyncStashLeavesLocalWorkAndStaysUndeletable() async throws {
        let api = try world.folder("Code").appendingPathComponent("api")
        try mergedGoneBranch(in: api)
        try world.git(["switch", "feature/login-form"], in: api)
        try "x".write(to: api.appendingPathComponent("new.txt"), atomically: true, encoding: .utf8)
        let message = BackToMainRunner.stashMessage(branch: "feature/login-form", head: "")
        try world.git(["stash", "push", "--include-untracked", "-m", message], in: api)
        try world.git(["switch", "main"], in: api)
        world.setOffline(true)
        let model = try await world.launch()
        await world.settle(model)
        XCTAssertEqual(model.localWork.items.map { "\($0.kind)" }.sorted(), ["goneOnGitHub(1)", "stashes(1)"])
        world.setOffline(false)
        await sync(model)
        XCTAssertEqual(model.localWork.items.map(\.kind), [.stashes(1)])
        XCTAssertEqual(model.leftoverBranches.map(\.verdict), [.hasStash])
        XCTAssertEqual(model.deletableBranches, [])
    }

    func testASavedMergedAnswerForACheckedOutBranchStaysUndeletableAfterARelaunch() async throws {
        let api = try world.folder("Code").appendingPathComponent("api")
        try mergedGoneBranch(in: api)
        try world.git(["switch", "feature/login-form"], in: api)
        world.setOffline(true)
        let model = try await world.launch()
        await world.settle(model)
        world.setOffline(false)
        await sync(model)
        XCTAssertEqual(model.localWork.items, [])

        world.setOffline(true)
        let relaunched = try await world.launch()
        await world.settle(relaunched)
        XCTAssertEqual(relaunched.leftoverBranches.map(\.verdict), [.checkedOut])
        XCTAssertEqual(relaunched.deletableBranches, [])
        XCTAssertEqual(relaunched.localWork.items, [])
    }

    func testAFailedLookupForAKeptBranchIsAskedAgainAtTheNextSync() async throws {
        let api = try world.folder("Code").appendingPathComponent("api")
        try mergedGoneBranch(in: api)
        try world.git(["switch", "feature/login-form"], in: api)
        world.setOffline(true)
        let model = try await world.launch()
        await world.settle(model)
        world.setOffline(false)
        world.setPullsUnreachable(true)
        await sync(model)
        let failedLookups = world.pullRequestLookups
        XCTAssertGreaterThan(failedLookups, 0)
        XCTAssertEqual(model.localWork.items.map(\.kind), [.goneOnGitHub(1)])
        XCTAssertEqual(model.leftoverBranches.map(\.verdict), [.checkedOut])
        XCTAssertEqual(model.deletableBranches, [])

        world.setPullsUnreachable(false)
        await sync(model)
        XCTAssertGreaterThan(world.pullRequestLookups, failedLookups)
        XCTAssertEqual(model.localWork.items, [])
        XCTAssertEqual(model.leftoverBranches.map(\.verdict), [.checkedOut])
        XCTAssertEqual(model.deletableBranches, [])
    }

    func testAnExcludedRepoGivesNoLeftoversButKeepsItsLocalWork() async throws {
        let api = try world.folder("Code").appendingPathComponent("api")
        try mergedGoneBranch(in: api)
        SourcesStorage.saveExclusions([api.path], defaults: world.defaults)
        let model = try await world.launch()
        await sync(model)
        XCTAssertEqual(model.leftoverBranches, [])
        XCTAssertEqual(model.deletableBranches, [])
        XCTAssertEqual(world.pullRequestLookups, 0)
        XCTAssertEqual(model.localWork.items.map { "\($0.repoName) \($0.kind)" }, ["api goneOnGitHub(1)"])
    }

    func testRefreshingBranchWorkKeepsEveryOtherRowAndFailure() async throws {
        let api = try world.folder("Code").appendingPathComponent("api")
        let web = try world.folder("Code").appendingPathComponent("web-app")
        let detached = try world.folder("Elsewhere").appendingPathComponent("api-detached")
        try world.git(["worktree", "add", "--detach", detached.path], in: api)
        try world.git(["commit", "--allow-empty", "-m", "loose"], in: detached)
        try "x".write(to: api.appendingPathComponent("stashed.txt"), atomically: true, encoding: .utf8)
        try world.git(["stash", "push", "--include-untracked", "-m", "mine"], in: api)
        try "x".write(to: api.appendingPathComponent("new.txt"), atomically: true, encoding: .utf8)
        try world.git(["switch", "-c", "spike/new-cache"], in: api)
        try world.git(["commit", "--allow-empty", "-m", "one"], in: api)
        try "1234567890123456789012345678901234567890\n".write(to: web.appendingPathComponent(".git/refs/stash"), atomically: true, encoding: .utf8)
        world.setOffline(true)
        let model = try await world.launch()
        await world.settle(model)
        let before = model.localWork
        XCTAssertEqual(before.items.map { "\($0.kind)" }.sorted(), ["detached(1)", "neverPushed(1)", "stashes(1)", "uncommitted(1)"])
        XCTAssertEqual(before.failures.map(\.part), [.stashes])

        try world.git(["commit", "--allow-empty", "-m", "two"], in: api)
        await model.refreshBranchWork(repoKeys: [RepoPaths.key(api.path), RepoPaths.key(web.path)])
        let after = model.localWork
        XCTAssertEqual(after.items.map { "\($0.kind)" }.sorted(), ["detached(1)", "neverPushed(2)", "stashes(1)", "uncommitted(1)"])
        XCTAssertEqual(after.items.filter { !$0.kind.isCommits || $0.branch == nil }, before.items.filter { !$0.kind.isCommits || $0.branch == nil })
        XCTAssertEqual(after.failures, before.failures)
    }

    func testABranchRefreshDropsItsRowsWhenAReadPublishesWhileItRuns() async throws {
        let api = try world.folder("Code").appendingPathComponent("api")
        try world.git(["switch", "-c", "feature/login-form"], in: api)
        try world.git(["commit", "--allow-empty", "-m", "one"], in: api)
        world.setOffline(true)
        let model = try await world.launch()
        await world.settle(model)
        XCTAssertEqual(model.localWork.items.map(\.kind), [.neverPushed(1)])

        let earlier = model.beginLocalWorkRead()
        let refresh = Task { await model.refreshBranchWork(repoKeys: [RepoPaths.key(api.path)]) }
        await Task.yield()
        let newer = LocalWork(items: [], failures: [LocalWorkFailure(name: "api", path: api.path, part: .stashes, reason: LocalWorkCopy.commitsUnread)])
        model.publishLocalWork(newer, from: earlier)
        await refresh.value
        XCTAssertEqual(model.localWork, newer)
    }

    func testAPullRequestMergedIntoAnotherBranchStillLeavesItsCommitsOutOfLocalWork() async throws {
        let api = try world.folder("Code").appendingPathComponent("api")
        let tip = try world.makeLeftoverBranch("feature/login-form", in: api, org: "acme-web", name: "api", merged: .squash)
        try world.recordPullRequest("acme-web", "api", number: 88, head: "feature/login-form", headSHA: tip, state: .merged, base: "release/2.4")
        world.setOffline(true)
        let model = try await world.launch()
        await world.settle(model)
        XCTAssertEqual(model.localWork.items.map(\.kind), [.goneOnGitHub(1)])
        world.setOffline(false)
        await sync(model)
        XCTAssertEqual(model.localWork.items, [])
    }

    func testAnAnswerAskedUnderAnotherNameIsNoProof() async throws {
        let api = try world.folder("Code").appendingPathComponent("api")
        try mergedGoneBranch(in: api)
        let model = try await world.launch()
        await sync(model)
        guard case .listed(let branches) = await LocalBranches.list(in: api) else { return XCTFail("unreadable") }
        let branch = try XCTUnwrap(branches.first { $0.name == "feature/login-form" })
        let renamed = LocalBranch(name: branch.name, tip: branch.tip, upstream: "refs/remotes/origin/feature/old-name", state: .gone, tipDate: nil)
        let proofs = { (branch: LocalBranch) in model.mergedProofs(repoPath: api.path, defaultBranch: "main", branches: [branch]).mapValues(\.merged) }
        XCTAssertEqual(proofs(branch), ["feature/login-form": true])
        XCTAssertEqual(proofs(renamed), [:])
    }

    func testOneCommitAfterAMergedPullRequestReadsAsOneCommit() async throws {
        let api = try world.folder("Code").appendingPathComponent("api")
        let tip = try world.makeLeftoverBranch("feature/login-form", in: api, org: "acme-web", name: "api", merged: .squash)
        try world.recordPullRequest("acme-web", "api", number: 88, head: "feature/login-form", headSHA: tip, state: .merged)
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
        try world.recordPullRequest("acme-web", "api", number: 88, head: "feature/login-form", headSHA: tip, state: .merged)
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
        try world.recordPullRequest("acme-web", "api", number: 88, head: "feature/login-form", headSHA: tip, state: .merged)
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
        try world.recordPullRequest("acme-web", "api", number: 88, head: "feature/login-form", headSHA: tip, state: .merged)
        try world.git(["switch", "feature/login-form"], in: api)
        world.setOffline(true)
        let model = try await world.launch()
        await world.settle(model)
        XCTAssertEqual(model.backToMainPlan?.ready.map(\.unpushedCommits), [1])
        world.setOffline(false)
        await sync(model)
        XCTAssertEqual(model.backToMainPlan?.ready.map(\.unpushedCommits), [0])
    }

    func testTheUnpushedNoteIgnoresTheNameAGoneBranchWasAskedAs() async throws {
        let api = try world.folder("Code").appendingPathComponent("api")
        try world.makeLeftoverBranch("other-name", in: api, org: "acme-web", name: "api", merged: .squash)
        let pushed = try world.git(["rev-parse", "other-name"], in: api).trimmingCharacters(in: .whitespacesAndNewlines)
        try world.recordPullRequest("acme-web", "api", number: 88, head: "other-name", headSHA: pushed, state: .merged)
        try world.git(["branch", "-m", "other-name", "fix/x"], in: api)
        try world.git(["switch", "fix/x"], in: api)
        try world.git(["commit", "--allow-empty", "-m", "after the merge"], in: api)
        let model = try await world.launch()
        await sync(model)
        XCTAssertEqual(model.backToMainPlan?.ready.map(\.unpushedCommits), [1])
    }
}
