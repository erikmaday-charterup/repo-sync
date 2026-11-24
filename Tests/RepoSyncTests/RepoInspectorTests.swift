import XCTest
@testable import RepoSync

final class RepoInspectorTests: XCTestCase {
    private var sandbox: TestRepos!

    override func setUpWithError() throws {
        sandbox = try TestRepos.makeSandbox()
    }

    override func tearDown() {
        sandbox.cleanup()
    }

    private func cloneWithFile(_ name: String) throws -> URL {
        try sandbox.makeRemote(name, commits: 1)
        let repo = try sandbox.clone(name)
        try "one\n".write(to: repo.appendingPathComponent("README"), atomically: true, encoding: .utf8)
        try sandbox.git(["add", "README"], in: repo)
        try sandbox.git(["commit", "-q", "-m", "readme"], in: repo)
        try sandbox.git(["push", "-q", "origin", "main"], in: repo)
        return repo
    }

    func testCleanFeatureBranch() async throws {
        let repo = try cloneWithFile("clean")
        try sandbox.git(["switch", "-q", "-c", "feature"], in: repo)

        let checkout = await RepoInspector.inspect(repo)

        XCTAssertEqual(checkout.path, repo.path)
        XCTAssertEqual(checkout.branch, "feature")
        XCTAssertEqual(checkout.head, try sandbox.git(["rev-parse", "HEAD"], in: repo))
        XCTAssertEqual(checkout.defaultBranch, "main")
        XCTAssertNil(checkout.operation)
        XCTAssertTrue(checkout.headIsKept)
        XCTAssertEqual(checkout.changedFiles, [])
        XCTAssertFalse(checkout.submoduleChanged)
        XCTAssertNil(checkout.defaultBranchWorktree)
        XCTAssertNil(checkout.inspectionError)
    }

    func testNonRepoFolderReportsInspectionError() async throws {
        let plain = sandbox.folder.appendingPathComponent("not-a-repo")
        try FileManager.default.createDirectory(at: plain, withIntermediateDirectories: true)

        let checkout = await RepoInspector.inspect(plain)

        XCTAssertNotNil(checkout.inspectionError)
    }

    func testDetachedHeadIsNotAnInspectionError() async throws {
        let repo = try cloneWithFile("detached-ok")
        try sandbox.git(["switch", "-q", "--detach"], in: repo)

        let checkout = await RepoInspector.inspect(repo)

        XCTAssertNil(checkout.branch)
        XCTAssertNil(checkout.inspectionError)
    }

    func testIgnoredFileCollision() async throws {
        let repo = try cloneWithFile("ignored")
        try sandbox.git(["switch", "-q", "-c", "feature"], in: repo)
        try sandbox.git(["switch", "-q", "main"], in: repo)
        try "shared\n".write(to: repo.appendingPathComponent("shared.txt"), atomically: true, encoding: .utf8)
        try sandbox.git(["add", "shared.txt"], in: repo)
        try sandbox.git(["commit", "-q", "-m", "shared"], in: repo)
        try sandbox.git(["switch", "-q", "feature"], in: repo)
        try "shared.txt\n".write(to: repo.appendingPathComponent(".gitignore"), atomically: true, encoding: .utf8)
        try "mine\n".write(to: repo.appendingPathComponent("shared.txt"), atomically: true, encoding: .utf8)

        let checkout = await RepoInspector.inspect(repo)

        XCTAssertEqual(checkout.untrackedCollisions, ["shared.txt"])
    }

    func testTrackedChangesListed() async throws {
        let repo = try cloneWithFile("tracked")
        try "two\n".write(to: repo.appendingPathComponent("README"), atomically: true, encoding: .utf8)
        try "x\n".write(to: repo.appendingPathComponent("new.txt"), atomically: true, encoding: .utf8)
        try sandbox.git(["add", "new.txt"], in: repo)
        try "y\n".write(to: repo.appendingPathComponent("loose.txt"), atomically: true, encoding: .utf8)

        let checkout = await RepoInspector.inspect(repo)

        XCTAssertEqual(checkout.changedFiles, [ChangedFile(status: "M", path: "README"), ChangedFile(status: "A", path: "new.txt")])
    }

    func testRenameCountsOnce() async throws {
        let repo = try cloneWithFile("rename")
        try sandbox.git(["mv", "README", "GUIDE"], in: repo)

        let files = await RepoInspector.changedFiles(in: repo, includeUntracked: false)

        XCTAssertEqual(files, [ChangedFile(status: "R", path: "GUIDE")])
    }

    func testOperationDetection() throws {
        let markers: [(String, InProgressOperation)] = [
            ("rebase-merge", .rebase), ("rebase-apply/rebasing", .rebase), ("rebase-apply/applying", .am),
            ("MERGE_HEAD", .merge), ("CHERRY_PICK_HEAD", .cherryPick), ("sequencer", .cherryPick),
            ("REVERT_HEAD", .revert), ("BISECT_LOG", .bisect),
        ]
        for (marker, expected) in markers {
            let gitDir = sandbox.root.appendingPathComponent("gitdir-\(UUID().uuidString)")
            let target = gitDir.appendingPathComponent(marker)
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            if marker == "rebase-merge" || marker == "sequencer" {
                try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
            } else {
                try "".write(to: target, atomically: true, encoding: .utf8)
            }
            XCTAssertEqual(RepoInspector.operation(gitDir: gitDir), expected, marker)
        }
        let empty = sandbox.root.appendingPathComponent("empty-gitdir")
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        XCTAssertNil(RepoInspector.operation(gitDir: empty))
    }

    func testMergeInProgressDetectedInRealRepo() async throws {
        let repo = try cloneWithFile("merging")
        try sandbox.git(["switch", "-q", "-c", "feature"], in: repo)
        try "feature\n".write(to: repo.appendingPathComponent("README"), atomically: true, encoding: .utf8)
        try sandbox.git(["commit", "-q", "-am", "feature"], in: repo)
        try sandbox.git(["switch", "-q", "main"], in: repo)
        try "main\n".write(to: repo.appendingPathComponent("README"), atomically: true, encoding: .utf8)
        try sandbox.git(["commit", "-q", "-am", "main"], in: repo)
        _ = try? sandbox.git(["merge", "feature"], in: repo)

        let checkout = await RepoInspector.inspect(repo)

        XCTAssertEqual(checkout.operation, .merge)
    }

    func testDefaultBranchOpenInWorktree() async throws {
        let repo = try cloneWithFile("app")
        try sandbox.git(["switch", "-q", "-c", "feature"], in: repo)
        let other = sandbox.folder.appendingPathComponent("app-main")
        try sandbox.git(["worktree", "add", "-q", other.path, "main"], in: repo)

        let checkout = await RepoInspector.inspect(repo)

        XCTAssertEqual(checkout.defaultBranchWorktree.map { URL(fileURLWithPath: $0).lastPathComponent }, "app-main")
    }

    func testDetachedOnUnkeptCommit() async throws {
        let repo = try cloneWithFile("detached")
        try sandbox.git(["switch", "-q", "--detach"], in: repo)
        try sandbox.git(["commit", "-q", "--allow-empty", "-m", "orphan"], in: repo)

        let checkout = await RepoInspector.inspect(repo)

        XCTAssertNil(checkout.branch)
        XCTAssertFalse(checkout.headIsKept)
    }

    func testDetachedOnRemoteBranchIsKept() async throws {
        let repo = try cloneWithFile("remote-kept")
        try sandbox.git(["switch", "-q", "--detach", "origin/main"], in: repo)

        let checkout = await RepoInspector.inspect(repo)

        XCTAssertNil(checkout.branch)
        XCTAssertTrue(checkout.headIsKept)
    }

    func testUntrackedCollision() async throws {
        let repo = try cloneWithFile("collide")
        try sandbox.git(["switch", "-q", "-c", "feature"], in: repo)
        try sandbox.git(["switch", "-q", "main"], in: repo)
        try "shared\n".write(to: repo.appendingPathComponent("shared.txt"), atomically: true, encoding: .utf8)
        try sandbox.git(["add", "shared.txt"], in: repo)
        try sandbox.git(["commit", "-q", "-m", "shared"], in: repo)
        try sandbox.git(["switch", "-q", "feature"], in: repo)
        try "mine\n".write(to: repo.appendingPathComponent("shared.txt"), atomically: true, encoding: .utf8)
        try "other\n".write(to: repo.appendingPathComponent("unrelated.txt"), atomically: true, encoding: .utf8)

        let checkout = await RepoInspector.inspect(repo)

        XCTAssertEqual(checkout.untrackedCollisions, ["shared.txt"])
    }

    func testChangedFilesWithUntrackedCountsEveryFile() async throws {
        let repo = try cloneWithFile("untracked")
        let folder = repo.appendingPathComponent("stuff")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for name in ["a", "b", "c"] {
            try name.write(to: folder.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }

        let files = await RepoInspector.changedFiles(in: repo, includeUntracked: true)

        XCTAssertEqual(files.map(\.status), ["?", "?", "?"])
        XCTAssertEqual(files.map(\.path), ["stuff/a", "stuff/b", "stuff/c"])
    }

    func testChangedSubmoduleParsing() {
        let changed = "1 .M S.M. 160000 160000 160000 aaa bbb libs/dep\n"
        let plain = "1 .M N... 100644 100644 100644 aaa bbb README\n1 .M S... 160000 160000 160000 aaa bbb libs/dep\n"
        XCTAssertTrue(RepoInspector.hasChangedSubmodule(porcelainV2: changed))
        XCTAssertFalse(RepoInspector.hasChangedSubmodule(porcelainV2: plain))
        XCTAssertFalse(RepoInspector.hasChangedSubmodule(porcelainV2: ""))
    }

    func testChangedSubmoduleInRealRepo() async throws {
        try sandbox.makeRemote("dep", commits: 1)
        let repo = try cloneWithFile("host")
        try sandbox.git(["-c", "protocol.file.allow=always", "submodule", "add", "-q", sandbox.remotes.appendingPathComponent("dep.git").path, "libs/dep"], in: repo)
        try sandbox.git(["commit", "-q", "-m", "add submodule"], in: repo)
        let clean = await RepoInspector.inspect(repo)
        XCTAssertFalse(clean.submoduleChanged)

        let inner = repo.appendingPathComponent("libs/dep")
        try sandbox.git(["commit", "-q", "--allow-empty", "-m", "inner"], in: inner)

        let changed = await RepoInspector.inspect(repo)
        XCTAssertTrue(changed.submoduleChanged)
        XCTAssertEqual(changed.changedFiles, [ChangedFile(status: "M", path: "libs/dep")])
    }

    func testStagedNewFileTheDefaultBranchTracksIsAChangeNotACollision() async throws {
        let repo = try cloneWithFile("staged")
        try sandbox.git(["switch", "-q", "-c", "feature"], in: repo)
        try sandbox.git(["switch", "-q", "main"], in: repo)
        try "shared\n".write(to: repo.appendingPathComponent("shared.txt"), atomically: true, encoding: .utf8)
        try sandbox.git(["add", "shared.txt"], in: repo)
        try sandbox.git(["commit", "-q", "-m", "shared"], in: repo)
        try sandbox.git(["switch", "-q", "feature"], in: repo)
        try "mine\n".write(to: repo.appendingPathComponent("shared.txt"), atomically: true, encoding: .utf8)
        try sandbox.git(["add", "shared.txt"], in: repo)

        let checkout = await RepoInspector.inspect(repo)

        XCTAssertEqual(checkout.untrackedCollisions, [])
        XCTAssertEqual(checkout.changedFiles, [ChangedFile(status: "A", path: "shared.txt")])
    }

    func testCollisionWithAFileOnlyOriginsDefaultBranchTracks() async throws {
        let repo = try cloneWithFile("origin-only")
        try sandbox.git(["switch", "-q", "-c", "feature"], in: repo)
        let seed = sandbox.root.appendingPathComponent("seeds/origin-only")
        try sandbox.git(["pull", "-q", "origin", "main"], in: seed)
        try "upstream\n".write(to: seed.appendingPathComponent("added.txt"), atomically: true, encoding: .utf8)
        try sandbox.git(["add", "added.txt"], in: seed)
        try sandbox.git(["commit", "-q", "-m", "added upstream"], in: seed)
        try sandbox.git(["push", "-q", "origin", "main"], in: seed)
        try sandbox.git(["fetch", "-q", "origin"], in: repo)
        try "mine\n".write(to: repo.appendingPathComponent("added.txt"), atomically: true, encoding: .utf8)

        let checkout = await RepoInspector.inspect(repo)

        XCTAssertEqual(checkout.untrackedCollisions, ["added.txt"])
    }

    func testIgnoredFolderTheDefaultBranchDoesNotTrackIsNoCollision() async throws {
        let repo = try cloneWithFile("build-output")
        try "build/\n".write(to: repo.appendingPathComponent(".gitignore"), atomically: true, encoding: .utf8)
        try sandbox.git(["add", ".gitignore"], in: repo)
        try sandbox.git(["commit", "-q", "-m", "ignore build"], in: repo)
        try sandbox.git(["switch", "-q", "-c", "feature"], in: repo)
        let build = repo.appendingPathComponent("build")
        try FileManager.default.createDirectory(at: build, withIntermediateDirectories: true)
        try "x".write(to: build.appendingPathComponent("out.o"), atomically: true, encoding: .utf8)

        let checkout = await RepoInspector.inspect(repo)

        XCTAssertEqual(checkout.untrackedCollisions, [])
        XCTAssertNil(checkout.inspectionError)
        XCTAssertEqual(BackToMainPlanner.status(of: checkout), .ready)
    }
}
