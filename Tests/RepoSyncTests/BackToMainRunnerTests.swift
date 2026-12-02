import XCTest
@testable import RepoSync

final class BackToMainRunnerTests: XCTestCase {
    private var sandbox: TestRepos!

    override func setUpWithError() throws {
        sandbox = try TestRepos.makeSandbox()
    }

    override func tearDown() {
        sandbox.cleanup()
    }

    private func item(_ name: String, branch: String? = "feature") -> BackToMainItem {
        BackToMainItem(
            name: name, path: sandbox.folder.appendingPathComponent(name).path,
            branch: branch, defaultBranch: "main", status: .ready
        )
    }

    private func repoURL(_ name: String) -> URL { sandbox.folder.appendingPathComponent(name) }

    private func makeOnBranch(_ name: String, branch: String = "feature") throws -> URL {
        try sandbox.makeRemote(name, commits: 2)
        let url = try sandbox.clone(name)
        try sandbox.git(["switch", "-q", "-c", branch], in: url)
        return url
    }

    func testStashMessage() {
        XCTAssertEqual(BackToMainRunner.stashMessage(branch: nil, head: "1a2b3c4d5e"), "repo-sync: from detached 1a2b3c4")
        XCTAssertEqual(BackToMainRunner.stashMessage(branch: "feature/x", head: "1a2b3c4d5e"), "repo-sync: from feature/x")
    }

    func testTheStashNoteFollowsGitsLineWithoutDoubledPunctuation() {
        let git = SyncEngine.firstLine("error: Your local changes would be overwritten by checkout:\n\tfile.txt\n")
        XCTAssertEqual(
            BackToMainRunner.switchFailureReason(git, stashed: true),
            "Your local changes would be overwritten by checkout. Your changes are under Stashed in the menu."
        )
        XCTAssertEqual(
            BackToMainRunner.switchFailureReason("pathspec 'main' did not match any file(s) known to git.  ", stashed: true),
            "pathspec 'main' did not match any file(s) known to git. Your changes are under Stashed in the menu."
        )
        XCTAssertEqual(BackToMainRunner.switchFailureReason("Something broke:", stashed: false), "Something broke:")
    }

    func testCleanRepoMovesAndPulls() async throws {
        let url = try makeOnBranch("app")
        try sandbox.advance("app", by: 2)

        let outcome = await BackToMainRunner.run(item("app"), owner: "test-org", stash: false)

        XCTAssertEqual(outcome, .moved(pulled: true))
        XCTAssertEqual(try sandbox.git(["rev-parse", "--abbrev-ref", "HEAD"], in: url), "main")
        XCTAssertEqual(try sandbox.git(["rev-parse", "main"], in: url), try sandbox.git(["rev-parse", "origin/main"], in: url))
    }

    func testStashAndMove() async throws {
        try sandbox.makeRemote("app", commits: 2)
        let url = try sandbox.clone("app")
        try sandbox.git(["switch", "-q", "-c", "feature/x"], in: url)
        try "one".write(to: url.appendingPathComponent("file.txt"), atomically: true, encoding: .utf8)
        try sandbox.git(["add", "file.txt"], in: url)
        try sandbox.git(["commit", "-q", "-m", "add file"], in: url)
        try "two".write(to: url.appendingPathComponent("file.txt"), atomically: true, encoding: .utf8)

        let outcome = await BackToMainRunner.run(item("app", branch: "feature/x"), owner: "test-org", stash: true)

        guard case .movedAndStashed(let hash, let pulled) = outcome else { return XCTFail("got \(outcome)") }
        XCTAssertTrue(pulled)
        XCTAssertTrue(try sandbox.git(["stash", "list", "--format=%gs"], in: url).contains("repo-sync: from feature/x"))
        XCTAssertEqual(try sandbox.git(["status", "--porcelain"], in: url), "")
        XCTAssertEqual(try sandbox.git(["rev-parse", "--abbrev-ref", "HEAD"], in: url), "main")
        XCTAssertEqual(hash, try sandbox.git(["rev-parse", "stash@{0}"], in: url))
    }

    func testNoLocalDefaultBranchTracksOrigin() async throws {
        let url = try makeOnBranch("app")
        try sandbox.git(["branch", "-D", "main"], in: url)
        try sandbox.git(["config", "checkout.guess", "false"], in: url)

        let outcome = await BackToMainRunner.run(item("app"), owner: "test-org", stash: false)

        guard case .moved = outcome else { return XCTFail("got \(outcome)") }
        XCTAssertEqual(try sandbox.git(["rev-parse", "--abbrev-ref", "main@{upstream}"], in: url), "origin/main")
    }

    func testStashThatSavesNothingFails() async throws {
        let url = try makeOnBranch("app")

        let outcome = await BackToMainRunner.run(item("app"), owner: "test-org", stash: true)

        XCTAssertEqual(outcome, .failed(reason: "Nothing was stashed, so the repo stayed on feature"))
        XCTAssertEqual(try sandbox.git(["rev-parse", "--abbrev-ref", "HEAD"], in: url), "feature")
    }

    func testSwitchFailureAfterStashingSaysWhereTheChangesWent() async throws {
        let url = try makeOnBranch("app")
        try "one".write(to: url.appendingPathComponent("file.txt"), atomically: true, encoding: .utf8)
        try sandbox.git(["add", "file.txt"], in: url)
        try sandbox.git(["commit", "-q", "-m", "add file"], in: url)
        try "two".write(to: url.appendingPathComponent("file.txt"), atomically: true, encoding: .utf8)
        try sandbox.git(["worktree", "add", "-q", sandbox.folder.appendingPathComponent("app-main").path, "main"], in: url)

        let outcome = await BackToMainRunner.run(item("app"), owner: "test-org", stash: true)

        guard case .failed(let reason) = outcome else { return XCTFail("got \(outcome)") }
        XCTAssertTrue(reason.hasSuffix(". Your changes are under Stashed in the menu."), reason)
        XCTAssertTrue(try sandbox.git(["stash", "list", "--format=%gs"], in: url).contains("repo-sync: from feature"))
    }

    func testSwitchFailureWithoutStashingAddsNoStashNote() async throws {
        _ = try makeOnBranch("app")
        try sandbox.git(["worktree", "add", "-q", sandbox.folder.appendingPathComponent("app-main").path, "main"], in: repoURL("app"))

        let outcome = await BackToMainRunner.run(item("app"), owner: "test-org", stash: false)

        guard case .failed(let reason) = outcome else { return XCTFail("got \(outcome)") }
        XCTAssertFalse(reason.contains("Stashed"), reason)
    }

    func testFetchFailureStillCountsAsMoved() async throws {
        let url = try makeOnBranch("app")
        try FileManager.default.removeItem(at: sandbox.remotes.appendingPathComponent("app.git"))

        let outcome = await BackToMainRunner.run(item("app"), owner: "test-org", stash: false)

        XCTAssertEqual(outcome, .moved(pulled: false))
        XCTAssertEqual(try sandbox.git(["rev-parse", "--abbrev-ref", "HEAD"], in: url), "main")
    }

    func testDetachedRepoStashesAsDetachedAndMovesBack() async throws {
        let url = try makeOnBranch("app")
        try "one".write(to: url.appendingPathComponent("file.txt"), atomically: true, encoding: .utf8)
        try sandbox.git(["add", "file.txt"], in: url)
        try sandbox.git(["commit", "-q", "-m", "add file"], in: url)
        try sandbox.git(["switch", "-q", "--detach"], in: url)
        let head = try sandbox.git(["rev-parse", "HEAD"], in: url)
        try "two".write(to: url.appendingPathComponent("file.txt"), atomically: true, encoding: .utf8)

        let outcome = await BackToMainRunner.run(item("app", branch: nil), owner: "test-org", stash: true)

        guard case .movedAndStashed = outcome else { return XCTFail("got \(outcome)") }
        XCTAssertEqual(try sandbox.git(["stash", "list", "--format=%gs"], in: url), "On (no branch): repo-sync: from detached \(head.prefix(7))")
        XCTAssertEqual(try sandbox.git(["rev-parse", "--abbrev-ref", "HEAD"], in: url), "main")
        let stashes = await Stashes.load(repoName: "app", repo: url)
        XCTAssertEqual(stashes.count, 1)
        XCTAssertNil(stashes.first?.branch)
    }

    func testBranchNamedDetachedIsStashedAsThatBranch() async throws {
        let url = try makeOnBranch("app", branch: "detached")
        try "one".write(to: url.appendingPathComponent("file.txt"), atomically: true, encoding: .utf8)
        try sandbox.git(["add", "file.txt"], in: url)
        try sandbox.git(["commit", "-q", "-m", "add file"], in: url)
        try "two".write(to: url.appendingPathComponent("file.txt"), atomically: true, encoding: .utf8)

        let outcome = await BackToMainRunner.run(item("app", branch: "detached"), owner: "test-org", stash: true)

        guard case .movedAndStashed = outcome else { return XCTFail("got \(outcome)") }
        let stashes = await Stashes.load(repoName: "app", repo: url)
        XCTAssertEqual(stashes.first?.branch, "detached")
    }

    func testFailedSwitchAfterAStashKeepsTheStash() async throws {
        let url = try makeOnBranch("app")
        try sandbox.git(["switch", "-q", "main"], in: url)
        try "main's".write(to: url.appendingPathComponent("clash"), atomically: true, encoding: .utf8)
        try sandbox.git(["add", "clash"], in: url)
        try sandbox.git(["commit", "-q", "-m", "add clash"], in: url)
        try sandbox.git(["switch", "-q", "feature"], in: url)
        try "one".write(to: url.appendingPathComponent("file.txt"), atomically: true, encoding: .utf8)
        try sandbox.git(["add", "file.txt"], in: url)
        try sandbox.git(["commit", "-q", "-m", "add file"], in: url)
        try "two".write(to: url.appendingPathComponent("file.txt"), atomically: true, encoding: .utf8)
        try "mine".write(to: url.appendingPathComponent("clash"), atomically: true, encoding: .utf8)

        let outcome = await BackToMainRunner.run(item("app"), owner: "test-org", stash: true)

        guard case .failed = outcome else { return XCTFail("got \(outcome)") }
        XCTAssertEqual(try sandbox.git(["rev-parse", "--abbrev-ref", "HEAD"], in: url), "feature")
        XCTAssertEqual(try sandbox.git(["stash", "list", "--format=%gs"], in: url), "On feature: repo-sync: from feature")
        XCTAssertEqual(try String(contentsOf: url.appendingPathComponent("clash"), encoding: .utf8), "mine")
        let stashes = await Stashes.load(repoName: "app", repo: url)
        XCTAssertEqual(stashes.first?.files, [ChangedFile(status: "M", path: "file.txt")])
    }

    func testRunAllContinuesPastFailures() async throws {
        _ = try makeOnBranch("first")
        let middle = try makeOnBranch("middle")
        _ = try makeOnBranch("last")
        try sandbox.git(["switch", "-q", "main"], in: middle)
        try "x".write(to: middle.appendingPathComponent("clash"), atomically: true, encoding: .utf8)
        try sandbox.git(["add", "clash"], in: middle)
        try sandbox.git(["commit", "-q", "-m", "add clash"], in: middle)
        try sandbox.git(["switch", "-q", "feature"], in: middle)
        try "mine".write(to: middle.appendingPathComponent("clash"), atomically: true, encoding: .utf8)

        let items = ["first", "middle", "last"].map { (item: item($0), stash: false) }
        let progress = ProgressLog()
        let outcomes = await BackToMainRunner.runAll(items, owner: { _ in "test-org" }, limit: 4) { done, total in
            progress.record(done, total)
        }

        XCTAssertEqual(outcomes[items[0].item.path], .moved(pulled: true))
        XCTAssertEqual(outcomes[items[2].item.path], .moved(pulled: true))
        guard case .failed = outcomes[items[1].item.path] else { return XCTFail("got \(String(describing: outcomes[items[1].item.path]))") }
        XCTAssertEqual(try sandbox.git(["rev-parse", "--abbrev-ref", "HEAD"], in: middle), "feature")
        XCTAssertEqual(progress.values.count, 3)
        XCTAssertEqual(progress.values.map(\.0), [1, 2, 3])
        XCTAssertEqual(progress.values.last?.0, 3)
        XCTAssertEqual(progress.values.last?.1, 3)
    }
}

private final class ProgressLog: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [(Int, Int)] = []

    var values: [(Int, Int)] {
        lock.lock()
        defer { lock.unlock() }
        return recorded
    }

    func record(_ done: Int, _ total: Int) {
        lock.lock()
        defer { lock.unlock() }
        recorded.append((done, total))
    }
}
