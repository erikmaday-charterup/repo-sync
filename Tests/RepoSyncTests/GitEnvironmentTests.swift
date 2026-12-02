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

    // git exits at once, but the alias's background sleep keeps git's output open for two minutes.
    func testAGitWhoseChildKeepsItsOutputOpenStillReturns() async throws {
        let pidFile = sandbox.root.appendingPathComponent("linger-pid")
        let started = Date()

        let result = await Git.run(["-c", "alias.linger=!sleep 120 & echo $! > '\(pidFile.path)'", "linger"], in: sandbox.root, timeout: 30)

        XCTAssertLessThan(Date().timeIntervalSince(started), 60, "the run waited for the child that held its output")
        XCTAssertEqual(result.status, 0)
        let pid = try XCTUnwrap(pid_t(String(contentsOf: pidFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)))
        await waitUntil("the lingering child to be ended") { SlowClones.isGone(pid) }
    }

    // The stray child starts its own session, so it holds git's output open from outside git's process group.
    static func strayChildScript(pidFile: URL, sleepSeconds: Int = 30) -> String {
        """
        perl -MPOSIX -e 'if (fork() == 0) { POSIX::setsid(); open(F, ">", $ARGV[0]); print F $$; close F; sleep \(sleepSeconds); exit }' '\(pidFile.path)'
        """
    }

    private func endStrayChild(pidFile: URL) {
        addTeardownBlock {
            if let text = try? String(contentsOf: pidFile, encoding: .utf8), let pid = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)) {
                kill(pid, SIGKILL)
            }
        }
    }

    func testASuccessfulGitStaysOkWhenAStrayChildInAnotherSessionHoldsItsOutput() async throws {
        let pidFile = sandbox.root.appendingPathComponent("stray-pid")
        endStrayChild(pidFile: pidFile)
        let script = sandbox.root.appendingPathComponent("stray.sh")
        try (Self.strayChildScript(pidFile: pidFile) + "\necho hello\nexit 0\n").write(to: script, atomically: true, encoding: .utf8)
        let started = Date()

        let result = await Git.run(["-c", "alias.stray=!sh '\(script.path)'", "stray"], in: sandbox.root, timeout: 30)

        XCTAssertLessThan(Date().timeIntervalSince(started), 10, "the run waited for the stray child")
        XCTAssertEqual(result.status, 0)
        XCTAssertFalse(result.timedOut, "git succeeded, only its output was cut short")
        XCTAssertTrue(result.ok)
        XCTAssertEqual(result.trimmed, "hello", "the output read before the cut is kept")
    }

    func testAFailingGitIsStillNotOkWhenAStrayChildHoldsItsOutput() async throws {
        let pidFile = sandbox.root.appendingPathComponent("stray-fail-pid")
        endStrayChild(pidFile: pidFile)
        let script = sandbox.root.appendingPathComponent("stray-fail.sh")
        try (Self.strayChildScript(pidFile: pidFile) + "\nexit 3\n").write(to: script, atomically: true, encoding: .utf8)

        let result = await Git.run(["-c", "alias.stray=!sh '\(script.path)'", "stray"], in: sandbox.root, timeout: 30)

        XCTAssertTrue(result.timedOut)
        XCTAssertFalse(result.ok)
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
