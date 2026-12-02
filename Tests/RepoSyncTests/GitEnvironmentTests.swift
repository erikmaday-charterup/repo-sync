import XCTest
@testable import RepoSync

final class GitEnvironmentTests: XCTestCase {
    private var sandbox: TestRepos!

    override func setUpWithError() throws {
        sandbox = try TestRepos.makeSandbox()
    }

    override func tearDown() {
        sandbox.cleanup()
    }

    // A stuck git fails the test that ran it instead of holding up the suite.
    func testTheTestGitHelperGivesUpOnAStuckGit() throws {
        XCTAssertThrowsError(
            try TestRepos.runGit(["-c", "alias.stuck=!sleep 120", "stuck"], in: sandbox.root, environment: Git.environment, timeout: 1)
        ) { error in
            XCTAssertTrue(error is TestRepos.GitTimedOut, "\(error)")
        }
    }

    func testOptionalLocksAreOff() {
        XCTAssertEqual(Git.environment["GIT_OPTIONAL_LOCKS"], "0")
    }

    func testStatusLeavesTheIndexAlone() async throws {
        try sandbox.makeRemote("app", commits: 1)
        let repo = try sandbox.clone("app")
        let file = repo.appendingPathComponent("a.txt")
        try "a\n".write(to: file, atomically: true, encoding: .utf8)
        try sandbox.git(["add", "a.txt"], in: repo)
        try sandbox.git(["commit", "-q", "-m", "add a"], in: repo)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-3600)], ofItemAtPath: file.path)
        let index = repo.appendingPathComponent(".git/index")
        let before = try Data(contentsOf: index)

        let status = await Git.run(["status", "--porcelain"], in: repo, timeout: 30)

        XCTAssertTrue(status.ok, status.stderr)
        XCTAssertEqual(try Data(contentsOf: index), before)

        var locking = Git.environment
        locking["GIT_OPTIONAL_LOCKS"] = "1"
        let control = await Subprocess.run(Git.executable, ["-C", repo.path, "status", "--porcelain"], environment: locking, timeout: 30)
        XCTAssertTrue(control.ok)
        XCTAssertNotEqual(try Data(contentsOf: index), before, "a status that may lock rewrites the stale entry, so the check above means something")
    }
}
