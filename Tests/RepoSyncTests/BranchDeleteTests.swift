import XCTest
@testable import RepoSync

@MainActor
final class BranchDeleteTests: XCTestCase {
    private var world: SandboxWorld!
    private var clone: URL!
    private var leftover: LeftoverBranch!

    override func setUp() async throws {
        try await super.setUp()
        world = try SandboxWorld()
        try world.makeOrigin("acme-web", "api")
        clone = try world.clone("acme-web", "api", into: "Code")
        let tip = try world.makeLeftoverBranch("fix/rate-limits", in: clone, org: "acme-web", name: "api", merged: .mergeCommit)
        leftover = LeftoverBranch(
            repoName: "api", repoPath: clone.path, name: "fix/rate-limits", askName: "fix/rate-limits", tip: tip, verdict: .mergedIntoDefault("main")
        )
    }

    override func tearDown() async throws {
        await world?.cleanup()
        world = nil
        try await super.tearDown()
    }

    private func trimmed(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func testDeletingRemovesTheBranchAndTheCommitCanBringItBack() async throws {
        let outcome = await BranchDelete.delete(leftover.name, tip: leftover.tip, repo: clone)
        XCTAssertEqual(outcome, .deleted)
        XCTAssertEqual(try world.git(["branch", "--list", "fix/rate-limits"], in: clone), "")
        try world.git(["branch", "fix/rate-limits", BranchCopy.shortCommit(leftover.tip)], in: clone)
        XCTAssertEqual(trimmed(try world.git(["rev-parse", "fix/rate-limits"], in: clone)), leftover.tip)
    }

    func testDeletingRemovesTheBranchSettingsAndNothingElse() async throws {
        XCTAssertNotEqual(trimmed(try world.git(["config", "--get", "branch.fix/rate-limits.merge"], in: clone)), "")
        let before = trimmed(try world.git(["for-each-ref", "--format=%(refname) %(objectname)"], in: clone))
        let outcome = await BranchDelete.delete(leftover.name, tip: leftover.tip, repo: clone)
        XCTAssertEqual(outcome, .deleted)
        XCTAssertThrowsError(try world.git(["config", "--get", "branch.fix/rate-limits.merge"], in: clone))
        XCTAssertNotEqual(trimmed(try world.git(["config", "--get", "branch.main.merge"], in: clone)), "")
        let after = trimmed(try world.git(["for-each-ref", "--format=%(refname) %(objectname)"], in: clone))
        let removed = Set(before.split(separator: "\n")).subtracting(after.split(separator: "\n"))
        XCTAssertEqual(removed, ["refs/heads/fix/rate-limits \(leftover.tip)"])
    }

    func testABranchThatMovedSinceItWasReadIsKept() async throws {
        try world.git(["switch", "fix/rate-limits"], in: clone)
        try world.git(["commit", "--allow-empty", "-m", "new work"], in: clone)
        try world.git(["switch", "main"], in: clone)
        let outcome = await BranchDelete.delete(leftover.name, tip: leftover.tip, repo: clone)
        XCTAssertEqual(outcome, .changed)
        XCTAssertNotEqual(try world.git(["branch", "--list", "fix/rate-limits"], in: clone), "")
    }

    func testABranchCheckedOutSinceItWasReadIsKept() async throws {
        try world.git(["worktree", "add", world.path("Trees/fix"), "fix/rate-limits"], in: clone)
        let inTree = await BranchDelete.delete(leftover.name, tip: leftover.tip, repo: clone)
        XCTAssertEqual(inTree, .inUse)
        try world.git(["worktree", "remove", world.path("Trees/fix")], in: clone)
        try world.git(["switch", "fix/rate-limits"], in: clone)
        let here = await BranchDelete.delete(leftover.name, tip: leftover.tip, repo: clone)
        XCTAssertEqual(here, .inUse)
    }

    // git shows a worktree that is rebasing as detached, so only the rebase's own record says which branch it is on.
    func testABranchBeingRebasedInAWorktreeIsKept() async throws {
        let tree = world.path("Trees/fix")
        try world.git(["worktree", "add", tree, "fix/rate-limits"], in: clone)
        let treeURL = URL(fileURLWithPath: tree)
        try Data("conflicting".utf8).write(to: treeURL.appendingPathComponent("fix-rate-limits.txt"))
        try world.git(["commit", "-q", "-am", "Change the same file"], in: treeURL)
        let moved = trimmed(try world.git(["rev-parse", "HEAD"], in: treeURL))
        try world.git(["switch", "-q", "-c", "conflict", "main"], in: clone)
        try Data("other".utf8).write(to: clone.appendingPathComponent("fix-rate-limits.txt"))
        try world.git(["add", "fix-rate-limits.txt"], in: clone)
        try world.git(["commit", "-q", "-m", "Change it differently"], in: clone)
        try world.git(["switch", "-q", "main"], in: clone)
        XCTAssertThrowsError(try world.git(["rebase", "conflict"], in: treeURL))
        XCTAssertTrue(try world.git(["worktree", "list", "--porcelain"], in: clone).contains("detached"))

        let rebasing = LeftoverBranch(
            repoName: "api", repoPath: clone.path, name: "fix/rate-limits", askName: "fix/rate-limits", tip: moved, verdict: .mergedIntoDefault("main")
        )
        let outcome = await BranchDelete.delete(rebasing.name, tip: rebasing.tip, repo: clone)
        XCTAssertEqual(outcome, .inUse)
        XCTAssertEqual(trimmed(try world.git(["rev-parse", "refs/heads/fix/rate-limits"], in: clone)), moved)
    }

    // `git rebase --update-refs` moves the branches stacked under the one it rebases when it finishes, so those are in use too.
    func testABranchARebaseWillMoveIsKept() async throws {
        let tree = URL(fileURLWithPath: world.path("Trees/stack"))
        try world.git(["worktree", "add", "-q", "-b", "feature/stack", tree.path, "main"], in: clone)
        try Data("stacked".utf8).write(to: tree.appendingPathComponent("stack.txt"))
        try world.git(["add", "stack.txt"], in: tree)
        try world.git(["commit", "-q", "-m", "Stack a change"], in: tree)
        try world.git(["branch", "fix/stack-base"], in: tree)
        let base = trimmed(try world.git(["rev-parse", "HEAD"], in: tree))
        try world.git(["commit", "-q", "--allow-empty", "-m", "Stack another"], in: tree)
        try world.git(["switch", "-q", "-c", "conflict", "main"], in: clone)
        try Data("other".utf8).write(to: clone.appendingPathComponent("stack.txt"))
        try world.git(["add", "stack.txt"], in: clone)
        try world.git(["commit", "-q", "-m", "Change it differently"], in: clone)
        try world.git(["switch", "-q", "main"], in: clone)
        XCTAssertThrowsError(try world.git(["rebase", "--update-refs", "conflict"], in: tree))

        let stacked = LeftoverBranch(
            repoName: "api", repoPath: clone.path, name: "fix/stack-base", askName: "fix/stack-base", tip: base, verdict: .mergedIntoDefault("main")
        )
        let outcome = await BranchDelete.delete(stacked.name, tip: stacked.tip, repo: clone)
        XCTAssertEqual(outcome, .inUse)
        XCTAssertEqual(trimmed(try world.git(["rev-parse", "refs/heads/fix/stack-base"], in: clone)), base)
    }

    func testABranchInAWorktreeWhoseFolderWasDeletedByHandIsKept() async throws {
        let tree = URL(fileURLWithPath: world.path("Trees/fix"))
        try world.git(["worktree", "add", tree.path, "fix/rate-limits"], in: clone)
        try FileManager.default.removeItem(at: tree)
        XCTAssertTrue(try world.git(["worktree", "list", "--porcelain"], in: clone).contains("prunable"))
        let outcome = await BranchDelete.delete(leftover.name, tip: leftover.tip, repo: clone)
        XCTAssertEqual(outcome, .inUse)
        XCTAssertNotEqual(try world.git(["branch", "--list", "fix/rate-limits"], in: clone), "")
    }

    // Run from a linked worktree, the main checkout and every other worktree still count.
    func testABranchCheckedOutInTheMainCheckoutIsKeptWhenDeletingFromALinkedWorktree() async throws {
        let tree = URL(fileURLWithPath: world.path("Trees/side"))
        try world.git(["worktree", "add", "-q", "-b", "side", tree.path, "main"], in: clone)
        try world.git(["switch", "-q", "fix/rate-limits"], in: clone)
        let checkedOut = await BranchDelete.delete(leftover.name, tip: leftover.tip, repo: tree)
        XCTAssertEqual(checkedOut, .inUse)
        try world.git(["bisect", "start"], in: clone)
        try world.git(["switch", "-q", "--detach", "main"], in: clone)
        let bisecting = await BranchDelete.delete(leftover.name, tip: leftover.tip, repo: tree)
        XCTAssertEqual(bisecting, .inUse)
        XCTAssertNotEqual(try world.git(["branch", "--list", "fix/rate-limits"], in: clone), "")
    }

    func testABranchBeingBisectedHereIsKept() async throws {
        try world.git(["switch", "-q", "fix/rate-limits"], in: clone)
        try world.git(["bisect", "start"], in: clone)
        try world.git(["switch", "-q", "--detach", "main"], in: clone)
        XCTAssertTrue(try world.git(["worktree", "list", "--porcelain"], in: clone).contains("detached"))
        let outcome = await BranchDelete.delete(leftover.name, tip: leftover.tip, repo: clone)
        XCTAssertEqual(outcome, .inUse)
        XCTAssertNotEqual(try world.git(["branch", "--list", "fix/rate-limits"], in: clone), "")
    }

    func testNothingIsDeletedWhenTheWorktreesCantBeListed() async throws {
        let notARepo = try world.folder("Elsewhere/plain")
        let outcome = await BranchDelete.delete(leftover.name, tip: leftover.tip, repo: notARepo)
        XCTAssertEqual(outcome, .failed(ActionSummary.worktreesNotListed))
        XCTAssertNotEqual(try world.git(["branch", "--list", "fix/rate-limits"], in: clone), "")
    }

    func testANameThatLooksLikeAnOptionIsOnlyEverAName() async throws {
        try world.git(["update-ref", "refs/heads/-D", leftover.tip], in: clone)
        let dashed = LeftoverBranch(repoName: "api", repoPath: clone.path, name: "-D", askName: "-D", tip: leftover.tip, verdict: .mergedIntoDefault("main"))
        let outcome = await BranchDelete.delete(dashed.name, tip: dashed.tip, repo: clone)
        XCTAssertEqual(outcome, .deleted)
        XCTAssertThrowsError(try world.git(["rev-parse", "--verify", "--quiet", "refs/heads/-D"], in: clone))
        XCTAssertNotEqual(try world.git(["branch", "--list", "fix/rate-limits"], in: clone), "")
        XCTAssertNotEqual(try world.git(["branch", "--list", "main"], in: clone), "")
    }

    func testATipThatIsNotACommitIdDeletesNothing() async throws {
        let forged = LeftoverBranch(repoName: "api", repoPath: clone.path, name: "fix/rate-limits", askName: "fix/rate-limits", tip: "--no-deref", verdict: .mergedIntoDefault("main"))
        let outcome = await BranchDelete.delete(forged.name, tip: forged.tip, repo: clone)
        XCTAssertEqual(outcome, .changed)
        XCTAssertNotEqual(try world.git(["branch", "--list", "fix/rate-limits"], in: clone), "")
    }

    func testTheHistoryLineCarriesTheCommit() {
        XCTAssertEqual(ActionSummary.deletedBranch("fix/rate-limits", repo: "api", commit: "a1b2c3d4e5f60718293a4b5c6d7e8f9012345678"), "Deleted fix/rate-limits in api (was a1b2c3d)")
        XCTAssertEqual(ActionSummary.branchLine("fix/rate-limits", repo: "api", commit: "a1b2c3d4e5f60718293a4b5c6d7e8f9012345678", outcome: .changed), "Kept fix/rate-limits in api: it changed since it was checked")
        XCTAssertEqual(ActionSummary.branchLine("fix/rate-limits", repo: "api", commit: "a1b2c3d4e5f60718293a4b5c6d7e8f9012345678", outcome: .inUse), "Kept fix/rate-limits in api: it's checked out")
        XCTAssertEqual(ActionSummary.branchLine("fix/rate-limits", repo: "api", commit: "a1b2c3d4e5f60718293a4b5c6d7e8f9012345678", outcome: .failed("its worktrees couldn't be listed")), "Couldn't delete fix/rate-limits in api: its worktrees couldn't be listed")
        XCTAssertEqual(ActionSummary.branchLine("fix/rate-limits", repo: "api", commit: "a1b2c3d4e5f60718293a4b5c6d7e8f9012345678", outcome: .deleted), "Deleted fix/rate-limits in api (was a1b2c3d)")
        XCTAssertEqual(
            ActionSummary.deletedBranchLog("fix/rate-limits", repo: "api", commit: "a1b2c3d4e5f60718293a4b5c6d7e8f9012345678"),
            "Deleted fix/rate-limits in api, which was at commit a1b2c3d4e5f60718293a4b5c6d7e8f9012345678"
        )
        XCTAssertEqual(ActionSummary.deletedBranches(3), "Deleted 3 merged branches")
        XCTAssertEqual(ActionSummary.deletedBranches(1), "Deleted 1 merged branch")
    }
}
