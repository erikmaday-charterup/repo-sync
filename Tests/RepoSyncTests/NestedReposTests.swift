import XCTest
@testable import RepoSync

final class NestedReposTests: XCTestCase {
    private static let hidden = ".claude"
    private static let ignored = [hidden + "/"]

    private var sandbox: TestRepos!
    private var repo: URL!
    private var folder: URL!
    private var locked: [URL] = []

    override func setUpWithError() throws {
        sandbox = try TestRepos.makeSandbox()
        try sandbox.makeRemote("api", commits: 2)
        repo = try sandbox.clone("api")
        folder = sandbox.root.appendingPathComponent("api-fix")
        try sandbox.git(["worktree", "add", "-q", "-b", "fix/rate-limits", folder.path], in: repo)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent(Self.hidden), withIntermediateDirectories: true)
    }

    override func tearDown() {
        for item in locked { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: item.path) }
        sandbox.cleanup()
    }

    private func inside(_ relative: String) -> URL { folder.appendingPathComponent(relative) }

    private func check(
        _ ignored: [String] = NestedReposTests.ignored, others: [String] = [], timeLimit: TimeInterval = NestedRepos.timeLimit
    ) async -> NestedRepos.Finding {
        await NestedRepos.check(folder: folder, ignored: ignored, otherWorktrees: others, timeLimit: timeLimit)
    }

    @discardableResult
    private func nestedClone(_ relative: String) throws -> URL {
        let url = inside(relative)
        try sandbox.git(["clone", "-q", "\(TestRepos.remoteURLPrefix)api.git", url.path], in: sandbox.root)
        return url
    }

    private func makeUnreadable(_ url: URL) throws {
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: url.path)
        locked.append(url)
    }

    private func write(_ text: String, to url: URL) throws {
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    // MARK: Another worktree

    func testACleanLinkedWorktreeInAnIgnoredFolderIsFoundByItsFiles() async throws {
        try sandbox.git(["worktree", "add", "-q", "-b", "inner", inside(".claude/worktrees/inner").path], in: repo)
        let found = await check()
        XCTAssertEqual(found, .worktree(".claude/worktrees/inner"))
    }

    func testAWorktreeOfAnotherRepoIsFoundToo() async throws {
        try sandbox.makeRemote("infra", commits: 1)
        let infra = try sandbox.clone("infra")
        try sandbox.git(["worktree", "add", "-q", "-b", "inner", inside(".claude/infra").path], in: infra)
        let found = await check()
        XCTAssertEqual(found, .worktree(".claude/infra"))
    }

    func testAListedWorktreeIsFoundByItsPathAlone() async throws {
        try sandbox.git(["worktree", "add", "-q", "-b", "inner", inside("trees/inner").path], in: repo)
        let others = await SyncEngine.worktrees(in: repo).map(\.path).filter { !$0.hasSuffix("/api-fix") }
        let found = await check([], others: others)
        XCTAssertEqual(found, .worktree("trees/inner"))
    }

    func testAListedWorktreeWhoseFolderIsGoneOrThatOnlySharesTheStartOfTheNameIsNotInside() async throws {
        let beside = folder.path + "-2"
        try FileManager.default.createDirectory(atPath: beside, withIntermediateDirectories: true)
        let found = await check([], others: [folder.appendingPathComponent("gone").path, beside, repo.path])
        XCTAssertEqual(found, .none)
    }

    // MARK: A separate repo

    func testACleanCloneIsNotInTheWay() async throws {
        try nestedClone(".claude/api")
        let found = await check()
        XCTAssertEqual(found, .none)
    }

    func testACloneDetachedAtATagIsNotInTheWay() async throws {
        let seed = try sandbox.clone("api-seed", of: "api")
        try sandbox.git(["checkout", "-q", "--detach"], in: seed)
        try sandbox.git(["commit", "-q", "--allow-empty", "-m", "release"], in: seed)
        try sandbox.git(["tag", "v1.0.0"], in: seed)
        try sandbox.git(["push", "-q", "origin", "v1.0.0"], in: seed)
        let package = try nestedClone(".claude/api")
        try sandbox.git(["checkout", "-q", "v1.0.0"], in: package)
        let found = await check()
        XCTAssertEqual(found, .none)
    }

    func testAnUncommittedFileIsWork() async throws {
        let nested = try nestedClone(".claude/deep/api")
        try write("draft", to: nested.appendingPathComponent("notes.txt"))
        let found = await check()
        XCTAssertEqual(found, .work(".claude/deep/api"))
    }

    func testAStashIsWork() async throws {
        let nested = try nestedClone(".claude/api")
        try write("draft", to: nested.appendingPathComponent("notes.txt"))
        try sandbox.git(["stash", "push", "-q", "--include-untracked"], in: nested)
        XCTAssertEqual(try sandbox.git(["status", "--porcelain"], in: nested), "")
        let found = await check()
        XCTAssertEqual(found, .work(".claude/api"))
    }

    func testACommitOnNoRemoteIsWorkOnAnyBranchOrNone() async throws {
        let nested = try nestedClone(".claude/api")
        try sandbox.git(["switch", "-q", "-c", "spike"], in: nested)
        try sandbox.git(["commit", "-q", "--allow-empty", "-m", "only here"], in: nested)
        try sandbox.git(["switch", "-q", "main"], in: nested)
        let onABranch = await check()
        XCTAssertEqual(onABranch, .work(".claude/api"))

        try sandbox.git(["switch", "-q", "--detach", "spike"], in: nested)
        try sandbox.git(["branch", "-q", "-D", "spike"], in: nested)
        let detached = await check()
        XCTAssertEqual(detached, .work(".claude/api"))
    }

    func testARepoWithNoRemoteIsWorkEvenWhenItsCommitsAreTagged() async throws {
        let nested = inside(".claude/scratch")
        try sandbox.git(["init", "-q", nested.path], in: sandbox.root)
        try sandbox.git(["commit", "-q", "--allow-empty", "-m", "only here"], in: nested)
        try sandbox.git(["tag", "v1"], in: nested)
        let found = await check()
        XCTAssertEqual(found, .work(".claude/scratch"))
    }

    func testARepoInsideACleanCloneStillCounts() async throws {
        try nestedClone(".claude/api")
        let inner = try nestedClone(".claude/api/vendor/api")
        try write("vendor/\n", to: inside(".claude/api/.git/info/exclude"))
        try write("draft", to: inner.appendingPathComponent("notes.txt"))
        let found = await check()
        XCTAssertEqual(found, .work(".claude/api/vendor/api"))
    }

    func testACleanSubmoduleOfACleanCloneIsNotAWorktree() async throws {
        let origin = try sandbox.clone("api-seed", of: "api")
        try sandbox.git(["-c", "protocol.file.allow=always", "submodule", "--quiet", "add", "\(TestRepos.remoteURLPrefix)api.git", "lib"], in: origin)
        try sandbox.git(["commit", "-q", "-m", "Add lib"], in: origin)
        try sandbox.git(["push", "-q", "origin", "main"], in: origin)
        let nested = try nestedClone(".claude/api")
        try sandbox.git(["-c", "protocol.file.allow=always", "submodule", "--quiet", "update", "--init"], in: nested)
        let pointer = try String(contentsOf: nested.appendingPathComponent("lib/.git"), encoding: .utf8)
        XCTAssertTrue(pointer.hasPrefix("gitdir: "))
        let clean = await check()
        XCTAssertEqual(clean, .none)

        try sandbox.git(["commit", "-q", "--allow-empty", "-m", "only here"], in: nested.appendingPathComponent("lib"))
        try sandbox.git(["checkout", "-q", "-B", "spike"], in: nested.appendingPathComponent("lib"))
        try sandbox.git(["checkout", "-q", "--detach", "origin/main"], in: nested.appendingPathComponent("lib"))
        try sandbox.git(["-c", "protocol.file.allow=always", "submodule", "--quiet", "update"], in: nested)
        XCTAssertEqual(try sandbox.git(["status", "--porcelain"], in: nested), "")
        let unpushed = await check()
        XCTAssertEqual(unpushed, .work(".claude/api/lib"))
    }

    // MARK: Bare repos

    func testABareCopyOfARemoteIsNotInTheWayButOneWithNoRemoteIs() async throws {
        try sandbox.git(["clone", "-q", "--mirror", "\(TestRepos.remoteURLPrefix)api.git", inside(".claude/api.git").path], in: sandbox.root)
        let mirror = await check()
        XCTAssertEqual(mirror, .none)
        try sandbox.git(["init", "-q", "--bare", inside(".claude/mine.git").path], in: sandbox.root)
        let own = await check()
        XCTAssertEqual(own, .work(".claude/mine.git"))
    }

    // MARK: Can't tell

    func testARepoGitCantReadIsUnsureRatherThanReadAsTheFolderAroundIt() async throws {
        try FileManager.default.createDirectory(at: inside(".claude/broken/.git"), withIntermediateDirectories: true)
        let broken = await check()
        XCTAssertEqual(broken, .unsure)
    }

    func testAFolderThatCantBeListedIsUnsure() async throws {
        let closed = inside(".claude/closed")
        try FileManager.default.createDirectory(at: closed, withIntermediateDirectories: true)
        try makeUnreadable(closed)
        let found = await check()
        XCTAssertEqual(found, .unsure)
    }

    func testAWorktreeWhoseRepoIsGoneIsUnsure() async throws {
        try FileManager.default.createDirectory(at: inside(".claude/lost"), withIntermediateDirectories: true)
        try write("gitdir: /nowhere/.git/worktrees/lost\n", to: inside(".claude/lost/.git"))
        let found = await check()
        XCTAssertEqual(found, .unsure)
    }

    func testRunningOutOfTimeIsUnsure() async throws {
        let found = await check(timeLimit: 0)
        XCTAssertEqual(found, .unsure)
    }

    func testWorkIsReportedEvenWhenAnotherRepoCantBeRead() async throws {
        try FileManager.default.createDirectory(at: inside(".claude/a/.git"), withIntermediateDirectories: true)
        let nested = try nestedClone(".claude/b")
        try write("draft", to: nested.appendingPathComponent("notes.txt"))
        let found = await check()
        XCTAssertEqual(found, .work(".claude/b"))
    }

    // MARK: What is searched

    func testSymlinksAreNotFollowed() async throws {
        let outside = try sandbox.clone("outside", of: "api")
        try write("draft", to: outside.appendingPathComponent("notes.txt"))
        try FileManager.default.createSymbolicLink(at: inside(".claude/linked"), withDestinationURL: outside)
        try FileManager.default.createSymbolicLink(at: inside(".claude/loop"), withDestinationURL: inside(".claude"))
        try FileManager.default.createSymbolicLink(at: inside("top"), withDestinationURL: outside)
        let found = await check([".claude/", "top"])
        XCTAssertEqual(found, .none)
    }

    func testPlainFilesAndFoldersAreNotInTheWay() async throws {
        try write("SECRET=1", to: inside(".env"))
        try FileManager.default.createDirectory(at: inside(".claude/node_modules/left-pad"), withIntermediateDirectories: true)
        let found = await check([".env", ".claude/"])
        XCTAssertEqual(found, .none)
    }

    // A found repo's settings can name a program for git to run, so reading it must not start one.
    func testReadingAFoundRepoRunsNothingItsSettingsName() async throws {
        let nested = try nestedClone(".claude/api")
        let ran = sandbox.root.appendingPathComponent("ran")
        try sandbox.git(["config", "core.fsmonitor", "touch '\(ran.path)'; false"], in: nested)
        let found = await check()
        XCTAssertEqual(found, .none)
        XCTAssertFalse(FileManager.default.fileExists(atPath: ran.path))
    }
}
