import XCTest
@testable import RepoSync

final class RepoMoverTests: XCTestCase {
    private var sandbox: TestRepos!

    override func setUpWithError() throws {
        sandbox = try TestRepos.makeSandbox()
    }

    override func tearDown() {
        sandbox.cleanup()
    }

    private var destination: URL { sandbox.root.appendingPathComponent("infra") }

    private func makeRepo() throws -> RepoRef {
        try sandbox.makeRemote("api", commits: 2)
        let url = try sandbox.clone("api")
        return RepoRef(name: "api", url: url, owner: "test-org", folder: sandbox.folder.path)
    }

    private func addWorktree(to repo: RepoRef, at folder: URL, relative: Bool) throws {
        if relative { try TestRepos.requireGit(2, 48, for: "git worktree add --relative-paths") }
        let flags = relative ? ["--relative-paths"] : []
        try sandbox.git(["worktree", "add", "-q"] + flags + ["-b", "feature", folder.path], in: repo.url)
    }

    func testARepoWhoseGitFolderIsElsewhereSaysSoAndStays() async throws {
        let url = sandbox.folder.appendingPathComponent("split")
        let gitDirectory = sandbox.root.appendingPathComponent("git-dirs/split.git")
        try FileManager.default.createDirectory(at: gitDirectory.deletingLastPathComponent(), withIntermediateDirectories: true)
        try sandbox.git(["init", "-q", "--separate-git-dir", gitDirectory.path, url.path], in: sandbox.root)

        let outcome = await move(RepoRef(name: "split", url: url, owner: "test-org", folder: sandbox.folder.path))

        XCTAssertEqual(outcome, .failed(reason: "Its .git folder is elsewhere"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
    }

    private func move(_ repo: RepoRef) async -> MoveOutcome {
        let inside = await RepoMover.worktreesInside(repo)
        return await RepoMover.move(MoveItem(repo: repo, worktreesInside: inside), to: destination)
    }

    private func resolved(_ path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().path
    }

    private func assertWorks(_ worktree: URL, from repo: URL, relative: Bool, file: StaticString = #filePath, line: UInt = #line) throws {
        XCTAssertNoThrow(try sandbox.git(["status"], in: worktree), file: file, line: line)
        let listed = SyncEngine.parseWorktrees(try sandbox.git(["worktree", "list", "--porcelain"], in: repo))
        let entry = listed.first { resolved($0.path) == resolved(worktree.path) }
        XCTAssertNotNil(entry, "\(worktree.path) missing from \(listed.map(\.path))", file: file, line: line)
        XCTAssertEqual(entry?.prunable, false, file: file, line: line)
        let link = try String(contentsOf: worktree.appendingPathComponent(".git"), encoding: .utf8)
        XCTAssertEqual(link.hasPrefix("gitdir: /"), !relative, link, file: file, line: line)
    }

    private func checkMove(insideRepo: Bool, relative: Bool) async throws {
        let repo = try makeRepo()
        let worktree = insideRepo ? repo.url.appendingPathComponent(".worktrees/feature") : sandbox.folder.appendingPathComponent("api-feature")
        try addWorktree(to: repo, at: worktree, relative: relative)
        let inside = await RepoMover.worktreesInside(repo)
        XCTAssertEqual(inside, insideRepo ? 1 : 0)

        let outcome = await move(repo)

        let moved = destination.appendingPathComponent("api")
        XCTAssertEqual(outcome, .moved(newPath: moved.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: repo.url.path))
        XCTAssertNoThrow(try sandbox.git(["status"], in: moved))
        let newWorktree = insideRepo ? moved.appendingPathComponent(".worktrees/feature") : worktree
        try assertWorks(newWorktree, from: moved, relative: relative)
        let listed = SyncEngine.parseWorktrees(try sandbox.git(["worktree", "list", "--porcelain"], in: moved)).map { resolved($0.path) }
        XCTAssertFalse(listed.contains { $0.hasPrefix(resolved(repo.url.path) + "/") || $0 == resolved(repo.url.path) }, "\(listed)")
    }

    func testWorktreeInsideWithAbsoluteLinksMovesAndWorks() async throws {
        try await checkMove(insideRepo: true, relative: false)
    }

    func testWorktreeOutsideWithAbsoluteLinksStaysAndWorks() async throws {
        try await checkMove(insideRepo: false, relative: false)
    }

    func testWorktreeInsideWithRelativeLinksMovesAndStaysRelative() async throws {
        try await checkMove(insideRepo: true, relative: true)
    }

    func testWorktreeOutsideWithRelativeLinksStaysAndStaysRelative() async throws {
        try await checkMove(insideRepo: false, relative: true)
    }

    func testRelativeLinksFromConfigAreKept() async throws {
        try TestRepos.requireGit(2, 48, for: "worktree.useRelativePaths")
        let repo = try makeRepo()
        let worktree = sandbox.folder.appendingPathComponent("api-feature")
        try addWorktree(to: repo, at: worktree, relative: false)
        try sandbox.git(["config", "worktree.useRelativePaths", "true"], in: repo.url)
        XCTAssertThrowsError(try sandbox.git(["config", "--get", "extensions.relativeWorktrees"], in: repo.url))

        let outcome = await move(repo)

        let moved = destination.appendingPathComponent("api")
        XCTAssertEqual(outcome, .moved(newPath: moved.path))
        try assertWorks(worktree, from: moved, relative: true)
    }

    func testGitVersionIsReadFromAppleAndPlainBuilds() {
        XCTAssertEqual(TestRepos.gitVersion(from: "git version 2.54.0 (Apple Git-157)\n"), [2, 54])
        XCTAssertEqual(TestRepos.gitVersion(from: "git version 2.39.5"), [2, 39])
        XCTAssertNil(TestRepos.gitVersion(from: "not git"))
        XCTAssertTrue([2, 39].lexicographicallyPrecedes([2, 48]))
        XCTAssertFalse([2, 48].lexicographicallyPrecedes([2, 48]))
        XCTAssertFalse([3, 0].lexicographicallyPrecedes([2, 48]))
    }

    func testDestinationFolderIsCreatedWhenMissing() async throws {
        let repo = try makeRepo()
        let nested = sandbox.root.appendingPathComponent("work/infra")
        XCTAssertFalse(FileManager.default.fileExists(atPath: nested.path))

        let outcome = await RepoMover.move(MoveItem(repo: repo, worktreesInside: 0), to: nested)

        XCTAssertEqual(outcome, .moved(newPath: nested.appendingPathComponent("api").path))
        XCTAssertNoThrow(try sandbox.git(["status"], in: nested.appendingPathComponent("api")))
    }

    func testMoveKeepsStashUncommittedUntrackedAndIgnoredFiles() async throws {
        let repo = try makeRepo()
        try "notes\n".write(to: repo.url.appendingPathComponent("notes.txt"), atomically: true, encoding: .utf8)
        try "*.log\n".write(to: repo.url.appendingPathComponent(".gitignore"), atomically: true, encoding: .utf8)
        try sandbox.git(["add", "notes.txt", ".gitignore"], in: repo.url)
        try sandbox.git(["commit", "-q", "-m", "notes"], in: repo.url)
        try "stashed\n".write(to: repo.url.appendingPathComponent("notes.txt"), atomically: true, encoding: .utf8)
        try sandbox.git(["stash", "push", "-q", "-m", "kept"], in: repo.url)
        try "edited\n".write(to: repo.url.appendingPathComponent("notes.txt"), atomically: true, encoding: .utf8)
        try "new\n".write(to: repo.url.appendingPathComponent("draft.txt"), atomically: true, encoding: .utf8)
        try "debug\n".write(to: repo.url.appendingPathComponent("build.log"), atomically: true, encoding: .utf8)

        let outcome = await move(repo)

        let moved = destination.appendingPathComponent("api")
        XCTAssertEqual(outcome, .moved(newPath: moved.path))
        XCTAssertTrue(try sandbox.git(["stash", "list"], in: moved).contains("kept"))
        let status = try sandbox.git(["status", "--porcelain", "--ignored"], in: moved)
        XCTAssertTrue(status.contains("M notes.txt"), status)
        XCTAssertTrue(status.contains("?? draft.txt"), status)
        XCTAssertTrue(status.contains("!! build.log"), status)
        XCTAssertEqual(try String(contentsOf: moved.appendingPathComponent("notes.txt"), encoding: .utf8), "edited\n")
    }

    func testRepairFailureIsReportedWithTheNewPath() async throws {
        let repo = try makeRepo()
        let worktree = sandbox.folder.appendingPathComponent("api-feature")
        try addWorktree(to: repo, at: worktree, relative: false)
        try "garbage\n".write(to: worktree.appendingPathComponent(".git"), atomically: true, encoding: .utf8)

        let outcome = await move(repo)

        let moved = destination.appendingPathComponent("api")
        guard case .movedWithoutRepair(let newPath, let reason) = outcome else { return XCTFail("Expected moved without repair, got \(outcome)") }
        XCTAssertEqual(newPath, moved.path)
        XCTAssertEqual(outcome.newPath, moved.path)
        XCTAssertTrue(reason.hasPrefix("unable to locate repository"), reason)
        XCTAssertEqual(outcome.description, "Moved to \(moved.path.abbreviatingHome), but couldn't repair its worktrees: \(reason)")
        XCTAssertTrue(FileManager.default.fileExists(atPath: moved.appendingPathComponent(".git").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: repo.url.path))
    }

    func testTakenDestinationNameFailsWithoutMoving() async throws {
        let repo = try makeRepo()
        try FileManager.default.createDirectory(at: destination.appendingPathComponent("API"), withIntermediateDirectories: true)

        let outcome = await move(repo)

        XCTAssertEqual(outcome, .failed(reason: "Name taken in \(destination.path.abbreviatingHome)"))
        XCTAssertNoThrow(try sandbox.git(["status"], in: repo.url))
    }

    func testLockedWorktreeWithMissingFolderBlocksTheMove() async throws {
        let repo = try makeRepo()
        let worktree = sandbox.folder.appendingPathComponent("api-feature")
        try addWorktree(to: repo, at: worktree, relative: false)
        try sandbox.git(["worktree", "lock", worktree.path], in: repo.url)
        try FileManager.default.moveItem(at: worktree, to: sandbox.root.appendingPathComponent("unplugged"))

        let blocker = await RepoMover.blocker(for: repo)
        let outcome = await move(repo)

        XCTAssertEqual(blocker, "A worktree's folder is missing")
        XCTAssertEqual(outcome, .failed(reason: "A worktree's folder is missing"))
        XCTAssertNil(outcome.newPath)
        XCTAssertNoThrow(try sandbox.git(["status"], in: repo.url))
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
    }

    func testUnlockedWorktreeWithMissingFolderDoesNotBlockTheMove() async throws {
        let repo = try makeRepo()
        let worktree = sandbox.folder.appendingPathComponent("api-feature")
        try addWorktree(to: repo, at: worktree, relative: false)
        try FileManager.default.removeItem(at: worktree)

        let blocker = await RepoMover.blocker(for: repo)
        let outcome = await move(repo)

        XCTAssertNil(blocker)
        XCTAssertEqual(outcome, .moved(newPath: destination.appendingPathComponent("api").path))
    }

    func testLinkedWorktreeIsNeverMovedAsARepo() async throws {
        let repo = try makeRepo()
        let worktree = sandbox.folder.appendingPathComponent("api-feature")
        try addWorktree(to: repo, at: worktree, relative: false)
        let asRepo = RepoRef(name: "api-feature", url: worktree, owner: "test-org", folder: sandbox.folder.path)

        let outcome = await RepoMover.move(MoveItem(repo: asRepo, worktreesInside: 0), to: destination)

        XCTAssertEqual(outcome, .failed(reason: "It's a worktree, not a repo"))
        XCTAssertNoThrow(try sandbox.git(["status"], in: worktree))
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
    }

    func testOutcomeDescriptions() {
        XCTAssertEqual(MoveOutcome.moved(newPath: "/tmp/infra/api").description, "Moved to /tmp/infra/api")
        XCTAssertEqual(MoveOutcome.failed(reason: "Another drive").description, "Another drive")
    }

    func testSameVolumeComparesTheNearestExistingFolder() {
        XCTAssertTrue(RepoMover.sameVolume(sandbox.folder.path, sandbox.root.appendingPathComponent("not/yet/here").path))
    }
}
