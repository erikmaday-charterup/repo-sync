import XCTest
@testable import RepoSync

final class NestedReposTests: XCTestCase {
    private static let hidden = ".claude"
    private static let tracked = "settings.txt"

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
        others: [String] = [], timeLimit: TimeInterval = NestedRepos.timeLimit
    ) async -> NestedRepos.Finding {
        await NestedRepos.check(folder: folder, otherWorktrees: others, timeLimit: timeLimit)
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
        let found = await check(others: others)
        XCTAssertEqual(found, .worktree("trees/inner"))
    }

    func testAListedWorktreeWhoseFolderIsGoneOrThatOnlySharesTheStartOfTheNameIsNotInside() async throws {
        let beside = folder.path + "-2"
        try FileManager.default.createDirectory(atPath: beside, withIntermediateDirectories: true)
        let found = await check(others: [folder.appendingPathComponent("gone").path, beside, repo.path])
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

    // A clean clone with one file, which the remote has too.
    private func nestedCloneWithAFile() throws -> (nested: URL, file: URL) {
        let nested = try nestedClone(".claude/api"), file = nested.appendingPathComponent(Self.tracked)
        try write("line\n", to: file)
        try sandbox.git(["add", Self.tracked], in: nested)
        try sandbox.git(["commit", "-q", "-m", "file"], in: nested)
        try sandbox.git(["push", "-q", "origin", "main"], in: nested)
        return (nested, file)
    }

    func testAnEditHiddenFromGitStatusIsWork() async throws {
        let (nested, file) = try nestedCloneWithAFile()
        for flag in ["skip-worktree", "assume-unchanged"] {
            try sandbox.git(["update-index", "--\(flag)", Self.tracked], in: nested)
            let unedited = await check()
            XCTAssertEqual(unedited, .none, flag)

            try write("mine\n", to: file)
            XCTAssertEqual(try sandbox.git(["status", "--porcelain"], in: nested), "", flag)
            let edited = await check()
            XCTAssertEqual(edited, .work(".claude/api"), flag)

            try write("line\n", to: file)
            try sandbox.git(["update-index", "--no-\(flag)", Self.tracked], in: nested)
        }
    }

    func testAFlaggedFileThatCantBeReadIsUnsure() async throws {
        let (nested, file) = try nestedCloneWithAFile()
        try sandbox.git(["update-index", "--skip-worktree", Self.tracked], in: nested)
        try makeUnreadable(file)
        let found = await check()
        XCTAssertEqual(found, .unsure)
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

    // MARK: Branches, tags and shallow clones

    func testATagOnlyOnThisMacDoesNotExcuseABranch() async throws {
        let nested = try nestedClone(".claude/api")
        try sandbox.git(["commit", "-q", "--allow-empty", "-m", "only here"], in: nested)
        try sandbox.git(["tag", "before-cleanup"], in: nested)
        let found = await check()
        XCTAssertEqual(found, .work(".claude/api"))
    }

    func testAShallowCloneOfATagIsNotInTheWay() async throws {
        try sandbox.git(["tag", "v1"], in: repo)
        try sandbox.git(["push", "-q", "origin", "v1"], in: repo)
        let source = "file://" + sandbox.remotes.appendingPathComponent("api.git").path
        let nested = inside(".claude/api")
        try sandbox.git(["-c", "advice.detachedHead=false", "clone", "-q", "--depth", "1", "--branch", "v1", source, nested.path], in: sandbox.root)
        XCTAssertEqual(try sandbox.git(["rev-parse", "--is-shallow-repository"], in: nested), "true")
        XCTAssertEqual(try sandbox.git(["for-each-ref", "--format=%(refname)"], in: nested), "refs/tags/v1")
        let found = await check()
        XCTAssertEqual(found, .none)
    }

    // MARK: Worktrees of a repo inside

    func testARepoInsideWithAWorktreeElsewhereIsWork() async throws {
        let nested = try nestedClone(".claude/api")
        let elsewhere = sandbox.root.appendingPathComponent("elsewhere")
        try sandbox.git(["worktree", "add", "-q", "--detach", elsewhere.path], in: nested)
        let found = await check()
        XCTAssertEqual(found, .work(".claude/api"))

        try FileManager.default.removeItem(at: elsewhere)
        let gone = await check()
        XCTAssertEqual(gone, .none)
    }

    func testAWorktreeInsideAFoundReposGitFolderIsFound() async throws {
        let nested = try nestedClone(".claude/api")
        try sandbox.git(["worktree", "add", "-q", "--detach", nested.appendingPathComponent(".git/trees/fix").path], in: nested)
        let found = await check()
        XCTAssertEqual(found, .worktree(".claude/api/.git/trees/fix"))
    }

    // MARK: Bare repos

    private func bareClone(_ relative: String, _ option: String) throws -> URL {
        let url = inside(relative)
        try sandbox.git(["clone", "-q", option, "\(TestRepos.remoteURLPrefix)api.git", url.path], in: sandbox.root)
        return url
    }

    func testAMirrorOfARemoteIsNotInTheWayButABareRepoWithNoRemoteIs() async throws {
        _ = try bareClone(".claude/api.git", "--mirror")
        let mirror = await check()
        XCTAssertEqual(mirror, .none)
        try sandbox.git(["init", "-q", "--bare", inside(".claude/mine.git").path], in: sandbox.root)
        let own = await check()
        XCTAssertEqual(own, .work(".claude/mine.git"))
    }

    func testAWorktreeInsideABareRepoIsFound() async throws {
        let bare = try bareClone(".claude/proj", "--bare")
        try sandbox.git(["worktree", "add", "-q", "-b", "feat", bare.appendingPathComponent("feat").path], in: bare)
        let found = await check()
        XCTAssertEqual(found, .worktree(".claude/proj/feat"))
    }

    func testAMirrorWithAWorktreeElsewhereIsWork() async throws {
        let mirror = try bareClone(".claude/api.git", "--mirror")
        try sandbox.git(["worktree", "add", "-q", "--detach", sandbox.root.appendingPathComponent("elsewhere").path], in: mirror)
        let found = await check()
        XCTAssertEqual(found, .work(".claude/api.git"))
    }

    func testABareRepoWithARemoteIsWorkWhenItsCommitsAreOnNoRemote() async throws {
        let bare = try bareClone(".claude/api.git", "--bare")
        try sandbox.git(["config", "remote.origin.fetch", "+refs/heads/*:refs/remotes/origin/*"], in: bare)
        try sandbox.git(["fetch", "-q"], in: bare)
        let pushed = await check()
        XCTAssertEqual(pushed, .none)

        let commit = try sandbox.git(["commit-tree", "-p", "main", "-m", "only here", "main^{tree}"], in: bare)
        try sandbox.git(["update-ref", "refs/heads/spike", commit], in: bare)
        let unpushed = await check()
        XCTAssertEqual(unpushed, .work(".claude/api.git"))
    }

    func testARemoteThatIsOnlyPushedToAsAMirrorDoesNotExcuseUnpushedCommits() async throws {
        let bare = try bareClone(".claude/api.git", "--bare")
        try sandbox.git(["config", "remote.origin.fetch", "+refs/heads/*:refs/remotes/origin/*"], in: bare)
        try sandbox.git(["fetch", "-q"], in: bare)
        try sandbox.git(["remote", "add", "--mirror=push", "backup", "\(TestRepos.remoteURLPrefix)backup.git"], in: bare)
        XCTAssertEqual(try sandbox.git(["config", "remote.backup.mirror"], in: bare), "true")
        let pushed = await check()
        XCTAssertEqual(pushed, .none)

        let commit = try sandbox.git(["commit-tree", "-p", "main", "-m", "only here", "main^{tree}"], in: bare)
        try sandbox.git(["update-ref", "refs/heads/spike", commit], in: bare)
        let unpushed = await check()
        XCTAssertEqual(unpushed, .work(".claude/api.git"))
    }

    // MARK: Folders git tracks

    private func trackFolder(_ name: String) throws -> URL {
        let url = inside(name)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try write("tracked", to: url.appendingPathComponent("readme.txt"))
        try sandbox.git(["add", name], in: folder)
        try sandbox.git(["commit", "-q", "-m", "Track \(name)"], in: folder)
        return url
    }

    func testARepoMadeInATrackedFolderIsFound() async throws {
        let tools = try trackFolder("tools")
        try sandbox.git(["init", "-q"], in: tools)
        try sandbox.git(["add", "."], in: tools)
        try sandbox.git(["commit", "-q", "-m", "only here"], in: tools)
        XCTAssertEqual(try sandbox.git(["status", "--porcelain", "--ignored"], in: folder), "")
        let found = await check()
        XCTAssertEqual(found, .work("tools"))
    }

    func testARepoAddedAsALinkIsFound() async throws {
        let nested = try nestedClone("lib")
        try sandbox.git(["-c", "advice.addEmbeddedRepo=false", "add", "lib"], in: folder)
        try sandbox.git(["commit", "-q", "-m", "Add lib"], in: folder)
        let clean = await check()
        XCTAssertEqual(clean, .none)
        try write("draft", to: nested.appendingPathComponent("notes.txt"))
        let found = await check()
        XCTAssertEqual(found, .work("lib"))
    }

    private func addSubmodule(_ name: String, in parent: URL) throws -> URL {
        try sandbox.git(["-c", "protocol.file.allow=always", "submodule", "--quiet", "add", "\(TestRepos.remoteURLPrefix)api.git", name], in: parent)
        try sandbox.git(["commit", "-q", "-m", "Add \(name)"], in: parent)
        return parent.appendingPathComponent(name)
    }

    func testASubmoduleLeftBehindByABranchSwitchIsASeparateRepo() async throws {
        try sandbox.git(["switch", "-q", "-c", "with-lib"], in: folder)
        let lib = try addSubmodule("lib", in: folder)
        try sandbox.git(["switch", "-q", "fix/rate-limits"], in: folder)
        XCTAssertEqual(try sandbox.git(["status", "--porcelain"], in: folder), "?? lib/")
        let clean = await check()
        XCTAssertEqual(clean, .none)

        try sandbox.git(["commit", "-q", "--allow-empty", "-m", "only here"], in: lib)
        let leftBehind = await check()
        XCTAssertEqual(leftBehind, .work("lib"))

        try sandbox.git(["switch", "-q", "with-lib"], in: folder)
        let registered = await check()
        XCTAssertEqual(registered, .none)
    }

    func testASubmoduleInsideTheFoldersOwnSubmoduleIsSkippedToo() async throws {
        let lib = try addSubmodule("lib", in: folder)
        let deep = try addSubmodule("deep", in: lib)
        try write("draft", to: deep.appendingPathComponent("notes.txt"))
        let found = await check()
        XCTAssertEqual(found, .none)
    }

    func testARegisteredSubmoduleIsSkippedWithoutGitmodulesToo() async throws {
        let lib = try addSubmodule("lib", in: folder)
        try write("draft", to: lib.appendingPathComponent("notes.txt"))
        try FileManager.default.removeItem(at: inside(".gitmodules"))
        let found = await check()
        XCTAssertEqual(found, .none)
    }

    func testAnIndexThatCantBeReadSkipsNoSubmodule() async throws {
        let lib = try addSubmodule("lib", in: folder)
        try write("draft", to: lib.appendingPathComponent("notes.txt"))
        try write("broken", to: repo.appendingPathComponent(".git/worktrees/api-fix/index"))
        let found = await check()
        XCTAssertEqual(found, .work("lib"))
    }

    func testTheFoldersOwnSubmodulesAreSkippedButAWorktreeInsideOneIsNot() async throws {
        let lib = try addSubmodule("lib", in: folder)
        try write("draft", to: lib.appendingPathComponent("notes.txt"))
        let own = await check()
        XCTAssertEqual(own, .none)

        try sandbox.git(["worktree", "add", "-q", "--detach", lib.appendingPathComponent("trees/fix").path], in: lib)
        let withWorktree = await check()
        XCTAssertEqual(withWorktree, .worktree("lib/trees/fix"))
    }

    func testARepoWhoseGitFolderIsKeptElsewhereIsASeparateRepo() async throws {
        let nested = try nestedClone("lib")
        let kept = sandbox.root.appendingPathComponent("kept/modules/lib")
        try FileManager.default.createDirectory(at: kept.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: nested.appendingPathComponent(".git"), to: kept)
        try write("gitdir: \(kept.path)\n", to: nested.appendingPathComponent(".git"))
        try write("draft", to: nested.appendingPathComponent("notes.txt"))
        let found = await check()
        XCTAssertEqual(found, .work("lib"))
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
        let found = await check()
        XCTAssertEqual(found, .none)
    }

    func testPlainFilesAndFoldersAreNotInTheWay() async throws {
        try write("SECRET=1", to: inside(".env"))
        try FileManager.default.createDirectory(at: inside(".claude/node_modules/left-pad"), withIntermediateDirectories: true)
        let found = await check()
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

    func testAnUneditedFlaggedFileRunsNoFilterAFoundReposSettingsName() async throws {
        let (nested, _) = try nestedCloneWithAFile()
        let ran = sandbox.root.appendingPathComponent("ran")
        try sandbox.git(["update-index", "--skip-worktree", Self.tracked], in: nested)
        try sandbox.git(["config", "filter.mine.clean", "touch '\(ran.path)'; cat"], in: nested)
        try write("* filter=mine\n", to: nested.appendingPathComponent(".git/info/attributes"))
        let found = await check()
        XCTAssertEqual(found, .none)
        XCTAssertFalse(FileManager.default.fileExists(atPath: ran.path))
    }
}
