import XCTest
@testable import RepoSync

final class RestorePlannerTests: XCTestCase {
    private var sandbox: TestRepos!

    override func setUpWithError() throws {
        sandbox = try TestRepos.makeSandbox()
    }

    override func tearDown() {
        sandbox.cleanup()
    }

    // MARK: Pure mode

    private func stash(branch: String? = "feature/promo") -> RepoSyncStash {
        RepoSyncStash(
            repoName: "checkout", repoPath: "/code/checkout", hash: "stash1", base: "base1",
            branch: branch, created: Date(timeIntervalSince1970: 0), files: [ChangedFile(status: "M", path: "a.txt")]
        )
    }

    private func facts(
        tip: String? = "base1",
        worktree: String? = nil,
        mainDirty: Bool = false,
        worktreeDirty: Bool = false,
        existing: Set<String> = ["main", "feature/promo"]
    ) -> RestoreFacts {
        RestoreFacts(
            branchTip: tip, branchWorktree: worktree, mainCheckoutDirty: mainDirty,
            worktreeDirty: worktreeDirty, existingBranches: existing
        )
    }

    func testUsualWhenTipIsBase() {
        XCTAssertEqual(RestorePlanner.mode(for: stash(), facts: facts(), commitsSinceStash: 0), .usual(branch: "feature/promo"))
    }

    func testMovedBranchRestoresOnNewBranch() {
        let mode = RestorePlanner.mode(for: stash(), facts: facts(tip: "other"), commitsSinceStash: 2)
        XCTAssertEqual(mode, .newBranch(suggested: "feature/promo-restored", reason: .moved(commits: 2)))
    }

    func testDeletedBranchRestoresOnNewBranch() {
        let mode = RestorePlanner.mode(for: stash(), facts: facts(tip: nil, existing: ["main"]), commitsSinceStash: 0)
        XCTAssertEqual(mode, .newBranch(suggested: "feature/promo-restored", reason: .deleted))
    }

    func testDetachedRestoresOnNewBranch() {
        let first = RestorePlanner.mode(for: stash(branch: nil), facts: facts(tip: nil), commitsSinceStash: 0)
        XCTAssertEqual(first, .newBranch(suggested: "restored", reason: .detached))
        let deduped = RestorePlanner.mode(for: stash(branch: nil), facts: facts(tip: nil, existing: ["restored"]), commitsSinceStash: 0)
        XCTAssertEqual(deduped, .newBranch(suggested: "restored-2", reason: .detached))
    }

    func testInWorktreeWhenNotMoved() {
        let mode = RestorePlanner.mode(for: stash(), facts: facts(worktree: "/code/promo-tree"), commitsSinceStash: 0)
        XCTAssertEqual(mode, .inWorktree(branch: "feature/promo", path: "/code/promo-tree"))
    }

    func testInWorktreeAndMovedNeverUsesWorktree() {
        let mode = RestorePlanner.mode(for: stash(), facts: facts(tip: "other", worktree: "/code/promo-tree"), commitsSinceStash: 1)
        XCTAssertEqual(mode, .newBranch(suggested: "feature/promo-restored", reason: .moved(commits: 1)))
    }

    func testMainDirtyWaits() {
        let usual = RestorePlanner.mode(for: stash(), facts: facts(mainDirty: true), commitsSinceStash: 0)
        XCTAssertEqual(usual, .waiting(folder: "checkout"))
        let moved = RestorePlanner.mode(for: stash(), facts: facts(tip: "other", mainDirty: true), commitsSinceStash: 1)
        XCTAssertEqual(moved, .waiting(folder: "checkout"))
    }

    func testWorktreeDirtyWaitsNamingTheWorktreeFolder() {
        let mode = RestorePlanner.mode(
            for: stash(), facts: facts(worktree: "/code/promo-tree", worktreeDirty: true), commitsSinceStash: 0
        )
        XCTAssertEqual(mode, .waiting(folder: "promo-tree"))
    }

    func testSuggestedNameDedupes() {
        XCTAssertEqual(RestorePlanner.suggestedName(for: "feature/promo", existing: []), "feature/promo-restored")
        XCTAssertEqual(RestorePlanner.suggestedName(for: "feature/promo", existing: ["feature/promo-restored"]), "feature/promo-restored-2")
        XCTAssertEqual(
            RestorePlanner.suggestedName(for: "feature/promo", existing: ["feature/promo-restored", "feature/promo-restored-2"]),
            "feature/promo-restored-3"
        )
    }

    // MARK: Sandbox

    private func stashedRepo() async throws -> (url: URL, stash: RepoSyncStash) {
        try sandbox.makeRemote("app", commits: 2)
        let url = try sandbox.clone("app")
        try "base\n".write(to: url.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        try sandbox.git(["add", "a.txt"], in: url)
        try sandbox.git(["commit", "-q", "-m", "add a"], in: url)
        try sandbox.git(["push", "-q", "origin", "main"], in: url)
        try sandbox.git(["switch", "-q", "-c", "feature/x"], in: url)
        try "changed\n".write(to: url.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)

        let item = BackToMainItem(name: "app", path: url.path, branch: "feature/x", defaultBranch: "main", status: .ready)
        let outcome = await BackToMainRunner.run(item, owner: "test-org", stash: true)
        guard case .movedAndStashed = outcome else { throw TestRepos.GitFailure(arguments: ["back to main"], output: "\(outcome)") }
        let stashes = await Stashes.load(repoName: "app", repo: url)
        guard stashes.count == 1 else { throw TestRepos.GitFailure(arguments: ["stash list"], output: "\(stashes)") }
        return (url, stashes[0])
    }

    private func read(_ url: URL, _ file: String = "a.txt") throws -> String {
        try String(contentsOf: url.appendingPathComponent(file), encoding: .utf8)
    }

    func testUsualRestorePutsChangesBackAndDrops() async throws {
        let (url, stash) = try await stashedRepo()

        let planned = await RestorePlanner.facts(for: stash)
        let mode = RestorePlanner.mode(for: stash, facts: planned.0, commitsSinceStash: planned.commitsSinceStash)
        XCTAssertEqual(mode, .usual(branch: "feature/x"))

        let outcome = await RestorePlanner.restore(stash, mode: mode, newBranch: nil)

        XCTAssertEqual(outcome, .restored(files: 1, branch: "feature/x", repo: "app", switchedBranch: true))
        XCTAssertEqual(try sandbox.git(["rev-parse", "--abbrev-ref", "HEAD"], in: url), "feature/x")
        XCTAssertEqual(try sandbox.git(["status", "--porcelain"], in: url), "M a.txt")
        XCTAssertEqual(try read(url), "changed\n")
        XCTAssertEqual(try sandbox.git(["stash", "list"], in: url), "")
    }

    func testUsualRestoreOnTheBranchAlreadyOutSaysItStayed() async throws {
        let (url, stash) = try await stashedRepo()
        try sandbox.git(["switch", "-q", "feature/x"], in: url)

        let outcome = await RestorePlanner.restore(stash, mode: .usual(branch: "feature/x"), newBranch: nil)

        XCTAssertEqual(outcome, .restored(files: 1, branch: "feature/x", repo: "app", switchedBranch: false))
        XCTAssertEqual(try read(url), "changed\n")
    }

    func testUsualRestoreFromADetachedHeadCountsAsASwitch() async throws {
        let (url, stash) = try await stashedRepo()
        try sandbox.git(["switch", "-q", "--detach", "main"], in: url)

        let outcome = await RestorePlanner.restore(stash, mode: .usual(branch: "feature/x"), newBranch: nil)

        XCTAssertEqual(outcome, .restored(files: 1, branch: "feature/x", repo: "app", switchedBranch: true))
        XCTAssertEqual(try sandbox.git(["rev-parse", "--abbrev-ref", "HEAD"], in: url), "feature/x")
    }

    func testNewBranchRestoreWhenMoved() async throws {
        let (url, stash) = try await stashedRepo()
        try sandbox.git(["switch", "-q", "feature/x"], in: url)
        try "moved on\n".write(to: url.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        try sandbox.git(["commit", "-q", "-am", "move on"], in: url)
        try sandbox.git(["switch", "-q", "main"], in: url)

        let planned = await RestorePlanner.facts(for: stash)
        let mode = RestorePlanner.mode(for: stash, facts: planned.0, commitsSinceStash: planned.commitsSinceStash)
        XCTAssertEqual(mode, .newBranch(suggested: "feature/x-restored", reason: .moved(commits: 1)))

        let outcome = await RestorePlanner.restore(stash, mode: mode, newBranch: "feature/x-restored")

        XCTAssertEqual(outcome, .restored(files: 1, branch: "feature/x-restored", repo: "app", switchedBranch: true))
        XCTAssertEqual(try sandbox.git(["rev-parse", "--abbrev-ref", "HEAD"], in: url), "feature/x-restored")
        XCTAssertEqual(try sandbox.git(["rev-parse", "feature/x-restored"], in: url), stash.base)
        XCTAssertEqual(try read(url), "changed\n")
        XCTAssertFalse(try read(url).contains("<<<<<<<"))
        XCTAssertEqual(try sandbox.git(["stash", "list"], in: url), "")
        XCTAssertNotEqual(try sandbox.git(["rev-parse", "feature/x"], in: url), stash.base)
    }

    func testRestoreAfterManualStashUsesHash() async throws {
        let (url, stash) = try await stashedRepo()
        try "mine\n".write(to: url.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        try sandbox.git(["stash", "push", "-q", "-m", "mine"], in: url)

        let outcome = await RestorePlanner.restore(stash, mode: .usual(branch: "feature/x"), newBranch: nil)

        XCTAssertEqual(outcome, .restored(files: 1, branch: "feature/x", repo: "app", switchedBranch: true))
        XCTAssertEqual(try read(url), "changed\n")
        XCTAssertEqual(try sandbox.git(["stash", "list", "--format=%gs"], in: url), "On main: mine")
    }

    func testRestoreInWorktreeFolder() async throws {
        let (url, stash) = try await stashedRepo()
        let tree = sandbox.folder.appendingPathComponent("app-x")
        try sandbox.git(["worktree", "add", "-q", tree.path, "feature/x"], in: url)

        let planned = await RestorePlanner.facts(for: stash)
        let mode = RestorePlanner.mode(for: stash, facts: planned.0, commitsSinceStash: planned.commitsSinceStash)
        guard case .inWorktree(let branch, let path) = mode else { return XCTFail("got \(mode)") }
        XCTAssertEqual(branch, "feature/x")
        XCTAssertEqual(URL(fileURLWithPath: path).resolvingSymlinksInPath().path, tree.resolvingSymlinksInPath().path)

        let outcome = await RestorePlanner.restore(stash, mode: mode, newBranch: nil)

        XCTAssertEqual(outcome, .restored(files: 1, branch: "feature/x", repo: "app", switchedBranch: false))
        XCTAssertEqual(try read(tree), "changed\n")
        XCTAssertEqual(try sandbox.git(["rev-parse", "--abbrev-ref", "HEAD"], in: url), "main")
        XCTAssertEqual(try sandbox.git(["status", "--porcelain"], in: url), "")
        XCTAssertEqual(try sandbox.git(["stash", "list"], in: url), "")
    }

    func testBackgroundFactsSkipAWorktreeOutsideTheScopeAndRestoreStillChecksIt() async throws {
        let (url, stash) = try await stashedRepo()
        let tree = sandbox.folder.appendingPathComponent("app-x")
        try sandbox.git(["worktree", "add", "-q", tree.path, "feature/x"], in: url)
        try "mine\n".write(to: tree.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)

        let scoped = await RestorePlanner.facts(for: stash, mayRead: { _ in false })
        XCTAssertFalse(scoped.0.worktreeDirty)
        let unscoped = await RestorePlanner.facts(for: stash)
        XCTAssertTrue(unscoped.0.worktreeDirty)

        let mode = RestorePlanner.mode(for: stash, facts: scoped.0, commitsSinceStash: scoped.commitsSinceStash)
        let outcome = await RestorePlanner.restore(stash, mode: mode, newBranch: nil)
        XCTAssertEqual(outcome, .refused(reason: "app-x has uncommitted changes, so nothing was restored"))
        XCTAssertEqual(try read(tree), "mine\n")
    }

    func testRestoreRefusesWhenCheckoutBecameDirty() async throws {
        let (url, stash) = try await stashedRepo()
        try "mine\n".write(to: url.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)

        let outcome = await RestorePlanner.restore(stash, mode: .usual(branch: "feature/x"), newBranch: nil)

        XCTAssertEqual(outcome, .refused(reason: "app has uncommitted changes, so nothing was restored"))
        XCTAssertEqual(try read(url), "mine\n")
        XCTAssertEqual(try sandbox.git(["rev-parse", "--abbrev-ref", "HEAD"], in: url), "main")
        let kept = await Stashes.position(of: stash.hash, in: url)
        XCTAssertNotNil(kept)
    }

    func testNewBranchRestoreKeepsLaterManualStash() async throws {
        let (url, stash) = try await stashedRepo()
        try sandbox.git(["switch", "-q", "feature/x"], in: url)
        try sandbox.git(["commit", "-q", "--allow-empty", "-m", "move on"], in: url)
        try sandbox.git(["switch", "-q", "main"], in: url)
        try "mine\n".write(to: url.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        try sandbox.git(["stash", "push", "-q", "-m", "mine"], in: url)

        let mode = RestoreMode.newBranch(suggested: "feature/x-restored", reason: .moved(commits: 1))
        let outcome = await RestorePlanner.restore(stash, mode: mode, newBranch: nil)

        XCTAssertEqual(outcome, .restored(files: 1, branch: "feature/x-restored", repo: "app", switchedBranch: true))
        XCTAssertEqual(try read(url), "changed\n")
        XCTAssertEqual(try sandbox.git(["stash", "list", "--format=%gs"], in: url), "On main: mine")
    }

    func testFailedStatusReadRefusesRestore() async throws {
        let (url, stash) = try await stashedRepo()
        try "not an index".write(to: url.appendingPathComponent(".git/index"), atomically: true, encoding: .utf8)

        let planned = await RestorePlanner.facts(for: stash)
        XCTAssertTrue(planned.0.mainCheckoutDirty)
        let mode = RestorePlanner.mode(for: stash, facts: planned.0, commitsSinceStash: planned.commitsSinceStash)
        guard case .waiting = mode else { return XCTFail("got \(mode)") }

        let outcome = await RestorePlanner.restore(stash, mode: .usual(branch: "feature/x"), newBranch: nil)

        guard case .failed(let reason) = outcome else { return XCTFail("got \(outcome)") }
        XCTAssertTrue(reason.hasPrefix("Couldn't check app for uncommitted changes: "), reason)
        XCTAssertEqual(try sandbox.git(["symbolic-ref", "--short", "HEAD"], in: url), "main")
        let kept = await Stashes.position(of: stash.hash, in: url)
        XCTAssertEqual(kept, "stash@{0}")
    }

    func testFailedApplyKeepsTheStash() async throws {
        try sandbox.makeRemote("app", commits: 2)
        let url = try sandbox.clone("app")
        try sandbox.git(["switch", "-q", "-c", "feature/x"], in: url)
        try "stashed\n".write(to: url.appendingPathComponent("new.txt"), atomically: true, encoding: .utf8)
        try sandbox.git(["add", "new.txt"], in: url)
        let item = BackToMainItem(name: "app", path: url.path, branch: "feature/x", defaultBranch: "main", status: .ready)
        guard case .movedAndStashed = await BackToMainRunner.run(item, owner: "test-org", stash: true) else { return XCTFail("stash failed") }
        let loaded = await Stashes.load(repoName: "app", repo: url)
        let stash = try XCTUnwrap(loaded.first)
        try "in the way\n".write(to: url.appendingPathComponent("new.txt"), atomically: true, encoding: .utf8)

        let outcome = await RestorePlanner.restore(stash, mode: .usual(branch: "feature/x"), newBranch: nil)

        guard case .failed = outcome else { return XCTFail("got \(outcome)") }
        XCTAssertEqual(try read(url, "new.txt"), "in the way\n")
        let kept = await Stashes.position(of: stash.hash, in: url)
        XCTAssertEqual(kept, "stash@{0}")
    }

    func testRestoreGoneStashFails() async throws {
        let (url, stash) = try await stashedRepo()
        try sandbox.git(["stash", "drop", "-q"], in: url)

        let outcome = await RestorePlanner.restore(stash, mode: .usual(branch: "feature/x"), newBranch: nil)

        XCTAssertEqual(outcome, .failed(reason: "This stash no longer exists"))
        XCTAssertEqual(try sandbox.git(["rev-parse", "--abbrev-ref", "HEAD"], in: url), "main")
    }

    func testDeleteDropsOnlyThatStash() async throws {
        let (url, stash) = try await stashedRepo()
        try "mine\n".write(to: url.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        try sandbox.git(["stash", "push", "-q", "-m", "mine"], in: url)

        let deleted = await RestorePlanner.delete(stash)
        XCTAssertTrue(deleted)
        XCTAssertEqual(try sandbox.git(["stash", "list", "--format=%gs"], in: url), "On main: mine")

        let again = await RestorePlanner.delete(stash)
        XCTAssertFalse(again)
        XCTAssertEqual(try sandbox.git(["stash", "list", "--format=%gs"], in: url), "On main: mine")
    }
}
