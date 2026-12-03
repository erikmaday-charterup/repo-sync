import XCTest
@testable import RepoSync

final class WorktreeParsingTests: XCTestCase {
    func testParsesLockedPrunableAndHead() {
        let porcelain = """
        worktree /code/app
        HEAD 1111111111111111111111111111111111111111
        branch refs/heads/main

        worktree /code/app-wip
        HEAD 2222222222222222222222222222222222222222
        branch refs/heads/wip
        locked moving to new laptop

        worktree /tmp/gone
        HEAD 3333333333333333333333333333333333333333
        detached
        prunable gitdir file points to non-existent location

        """
        let trees = SyncEngine.parseWorktrees(porcelain)
        XCTAssertEqual(trees.map(\.branch), ["main", "wip", "detached"])
        XCTAssertEqual(trees[1].locked, "moving to new laptop")
        XCTAssertTrue(trees[2].prunable)
        XCTAssertEqual(trees[2].head, "3333333333333333333333333333333333333333")
    }

    func testLockedWithoutReasonIsEmptyString() {
        let porcelain = """
        worktree /code/app-wip
        HEAD 2222222222222222222222222222222222222222
        branch refs/heads/wip
        locked

        """
        let trees = SyncEngine.parseWorktrees(porcelain)
        XCTAssertEqual(trees.first?.locked, "")
        XCTAssertFalse(trees.first?.prunable ?? true)
    }

    func testBareBlocksAreSkipped() {
        let porcelain = """
        worktree /code/app.git
        bare

        worktree /code/app-wip
        HEAD 2222222222222222222222222222222222222222
        branch refs/heads/wip

        """
        XCTAssertEqual(SyncEngine.parseWorktrees(porcelain).map(\.path), ["/code/app-wip"])
    }

    func testRealRepoReportsLockedAndPrunable() async throws {
        let sandbox = try TestRepos.makeSandbox()
        defer { sandbox.cleanup() }
        try sandbox.makeRemote("wt", commits: 1)
        let repo = try sandbox.clone("wt")
        let wip = sandbox.folder.appendingPathComponent("wt-wip")
        let gone = sandbox.folder.appendingPathComponent("wt-gone")
        try sandbox.git(["worktree", "add", "-q", "-b", "wip", wip.path], in: repo)
        try sandbox.git(["worktree", "add", "-q", "-b", "gone", gone.path], in: repo)
        try sandbox.git(["worktree", "lock", wip.path], in: repo)
        try FileManager.default.removeItem(at: gone)

        let trees = await SyncEngine.worktrees(in: repo)

        let wipTree = try XCTUnwrap(trees.first { $0.branch == "wip" })
        let goneTree = try XCTUnwrap(trees.first { $0.branch == "gone" })
        XCTAssertEqual(wipTree.locked, "")
        XCTAssertFalse(wipTree.prunable)
        XCTAssertTrue(goneTree.prunable)
        XCTAssertNil(goneTree.locked)
        XCTAssertFalse(wipTree.head.isEmpty)
    }
}
