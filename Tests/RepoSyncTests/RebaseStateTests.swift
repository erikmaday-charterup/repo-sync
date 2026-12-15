import XCTest
@testable import RepoSync

final class RebaseStateTests: XCTestCase {
    private var sandbox: TestRepos!
    private var repo: URL!
    private var tree: URL!
    private var locked: [URL] = []

    override func setUpWithError() throws {
        sandbox = try TestRepos.makeSandbox()
        try sandbox.makeRemote("api", commits: 2)
        repo = try sandbox.clone("api")
        tree = sandbox.root.appendingPathComponent("api-fix")
        try sandbox.git(["worktree", "add", "-q", "-b", "fix/rate-limits", tree.path], in: repo)
    }

    override func tearDown() {
        for item in locked { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: item.path) }
        sandbox.cleanup()
    }

    private func read(in folder: URL? = nil) async throws -> RebaseState {
        let state = await RebaseState.read(in: folder ?? repo)
        return try XCTUnwrap(state)
    }

    private func adminFile(_ name: String) -> URL {
        repo.appendingPathComponent(".git/worktrees/api-fix").appendingPathComponent(name)
    }

    private func makeUnreadable(_ url: URL) throws {
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: url.path)
        locked.append(url)
    }

    func testNothingInProgressNamesNothing() async throws {
        let state = try await read()
        XCTAssertEqual(state.branches, [])
        XCTAssertEqual(state.folders, [])
        XCTAssertFalse(state.isBusy(tree.path))
    }

    func testARebaseInAWorktreeNamesItsBranchAndFolder() async throws {
        try sandbox.pauseRebase(in: tree)
        for folder in [repo!, tree!] {
            let state = try await read(in: folder)
            XCTAssertEqual(state.branches, ["fix/rate-limits"])
            XCTAssertEqual(state.folders.count, 1)
            XCTAssertTrue(state.isBusy(tree.path))
            XCTAssertFalse(state.isBusy(repo.path))
        }
    }

    func testABisectHereNamesItsBranchAndFolder() async throws {
        try sandbox.git(["switch", "-q", "-c", "spike/cache"], in: repo)
        try sandbox.git(["bisect", "start"], in: repo)
        try sandbox.git(["switch", "-q", "--detach", "main"], in: repo)
        for folder in [repo!, tree!] {
            let state = try await read(in: folder)
            XCTAssertEqual(state.branches, ["spike/cache"])
            XCTAssertEqual(state.folders.count, 1)
            XCTAssertTrue(state.isBusy(repo.path))
        }
    }

    func testABisectInAWorktreeNamesItsBranchAndFolder() async throws {
        try sandbox.git(["bisect", "start"], in: tree)
        try sandbox.git(["switch", "-q", "--detach", "main"], in: tree)
        let state = try await read()
        XCTAssertEqual(state.branches, ["fix/rate-limits"])
        XCTAssertTrue(state.isBusy(tree.path))
        XCTAssertFalse(state.isBusy(repo.path))
    }

    func testAWorktreeThatRecordsItsFolderAsARelativePathIsStillNamed() async throws {
        try sandbox.pauseRebase(in: tree)
        try "../../../../../api-fix/.git\n".write(to: adminFile("gitdir"), atomically: true, encoding: .utf8)
        let state = try await read()
        XCTAssertTrue(state.isBusy(tree.path))
    }

    func testAFileThatCantBeReadMeansNoAnswer() async throws {
        try sandbox.pauseRebase(in: tree)
        try makeUnreadable(adminFile("rebase-merge/head-name"))
        let state = await RebaseState.read(in: repo)
        XCTAssertNil(state)
    }

    func testAWorktreesGitFolderThatCantBeOpenedMeansNoAnswer() async throws {
        try makeUnreadable(adminFile(""))
        let state = await RebaseState.read(in: repo)
        XCTAssertNil(state)
    }

    func testAFolderThatIsNoRepoMeansNoAnswer() async throws {
        let state = await RebaseState.read(in: sandbox.root)
        XCTAssertNil(state)
    }
}
