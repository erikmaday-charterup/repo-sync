import XCTest
@testable import RepoSync

final class WorktreeActionsTests: XCTestCase {
    private var sandbox: TestRepos!

    override func setUpWithError() throws {
        sandbox = try TestRepos.makeSandbox()
    }

    private var unreadable: [URL] = []

    override func tearDown() {
        for folder in unreadable { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) }
        sandbox.cleanup()
    }

    private func details(
        branch: String = "wip",
        locked: String? = nil,
        changes: [ChangedFile] = [],
        hasSubmodules: Bool = false,
        headIsKept: Bool = true,
        prunable: Bool = false,
        readError: String? = nil,
        driveConnected: Bool = true,
        repoPath: String = "/repo",
        folderCheck: FolderCheck = .gone,
        worktreeInside: String? = nil,
        isRebasing: Bool = false
    ) -> WorktreeDetails {
        WorktreeDetails(
            repoName: "app",
            repoPath: repoPath,
            worktree: Worktree(path: "/wt/\(UUID().uuidString)", branch: branch, head: "abc", locked: locked, prunable: prunable),
            changes: changes,
            ignored: [],
            hasSubmodules: hasSubmodules,
            headIsKept: headIsKept,
            lastCommit: nil,
            driveConnected: driveConnected,
            readError: readError,
            folderCheck: prunable ? folderCheck : nil,
            worktreeInside: worktreeInside,
            isRebasing: isRebasing
        )
    }

    private func makeWorktree(branch: String = "wip") throws -> (repo: URL, folder: URL) {
        try sandbox.makeRemote("app", commits: 2)
        let repo = try sandbox.clone("app")
        let folder = sandbox.root.appendingPathComponent("wt-\(branch.replacingOccurrences(of: "/", with: "-"))")
        try sandbox.git(["worktree", "add", "-q", "-b", branch, folder.path], in: repo)
        return (repo, folder)
    }

    private func listed(_ repo: URL, _ folder: URL) async throws -> Worktree {
        let own = folder.resolvingSymlinksInPath().path
        let trees = await SyncEngine.worktrees(in: repo)
        return try XCTUnwrap(trees.first { URL(fileURLWithPath: $0.path).resolvingSymlinksInPath().path == own })
    }

    private func confirmed(_ repo: URL, _ folder: URL) async throws -> WorktreeDetails {
        await WorktreeActions.details(repoName: "app", repo: repo, worktree: try await listed(repo, folder))
    }

    func testRemovalLocked() {
        XCTAssertEqual(WorktreeActions.removal(for: details(locked: "on a usb stick")), .blocked(reason: "Locked: on a usb stick"))
        XCTAssertEqual(WorktreeActions.removal(for: details(locked: "")), .blocked(reason: "Locked"))
    }

    func testRemovalDetachedNotKept() {
        let blocked = details(branch: "detached", headIsKept: false)
        XCTAssertEqual(WorktreeActions.removal(for: blocked), .blocked(reason: "Detached on commits no branch keeps"))
        XCTAssertEqual(WorktreeActions.removal(for: details(branch: "detached", headIsKept: true)), .clean)
    }

    func testARebaseOrAWorktreeInsideIsTheReasonGivenBeforeTheRest() {
        let change = [ChangedFile(status: "M", path: "a.txt")]
        XCTAssertEqual(
            WorktreeActions.removal(for: details(branch: "detached", changes: change, headIsKept: false, isRebasing: true)),
            .blocked(reason: "In the middle of a rebase")
        )
        XCTAssertEqual(
            WorktreeActions.removal(for: details(changes: change, readError: "boom", worktreeInside: "trees/fix")),
            .blocked(reason: "Another repo is inside its folder")
        )
        XCTAssertEqual(WorktreeActions.removal(for: details(locked: "", worktreeInside: "trees/fix", isRebasing: true)), .blocked(reason: "Locked"))
    }

    func testRemovalOfAnAbsentFolderSaysWhichKind() {
        XCTAssertEqual(WorktreeActions.removal(for: details(prunable: true)), .absent(.folderGone))
        XCTAssertEqual(WorktreeActions.removal(for: details(prunable: true, driveConnected: false)), .absent(.driveNotConnected(drive: nil)))
        XCTAssertEqual(WorktreeActions.removal(for: details(locked: "on a stick", prunable: true, driveConnected: false)), .absent(.driveNotConnected(drive: nil)))
        XCTAssertEqual(WorktreeActions.removal(for: details(prunable: true, folderCheck: .unsure)), .absent(.cantTell))
        XCTAssertEqual(WorktreeActions.removal(for: details(branch: "detached", headIsKept: false, prunable: true)), .absent(.folderGone))
    }

    func testRemovalWithChangesOrSubmodules() {
        let change = [ChangedFile(status: "M", path: "a.txt")]
        XCTAssertEqual(WorktreeActions.removal(for: details(changes: change)), .withChanges)
        XCTAssertEqual(WorktreeActions.removal(for: details(hasSubmodules: true)), .withChanges)
        XCTAssertEqual(WorktreeActions.removal(for: details()), .clean)
    }

    func testRemovalFailsClosedWhenChangesUnreadable() {
        XCTAssertEqual(WorktreeActions.removal(for: details(readError: "boom")), .withChanges)
    }

    func testIsDriveConnected() {
        XCTAssertFalse(WorktreeActions.isDriveConnected(path: "/Volumes/Backup/app", mountedVolumes: ["Macintosh HD"]))
        XCTAssertTrue(WorktreeActions.isDriveConnected(path: "/Volumes/Backup/app", mountedVolumes: ["Backup"]))
        XCTAssertTrue(WorktreeActions.isDriveConnected(path: "/Users/me/Code/app", mountedVolumes: []))
    }

    func testIgnoredFilesCounted() async throws {
        let (repo, folder) = try makeWorktree()
        try ".env\n".write(to: folder.appendingPathComponent(".gitignore"), atomically: true, encoding: .utf8)
        try sandbox.git(["add", ".gitignore"], in: folder)
        try sandbox.git(["commit", "-q", "-m", "ignore"], in: folder)
        try "SECRET=1\n".write(to: folder.appendingPathComponent(".env"), atomically: true, encoding: .utf8)

        let found = await WorktreeActions.details(repoName: "app", repo: repo, worktree: Worktree(path: folder.path, branch: "wip"))
        XCTAssertEqual(found.ignoredCount, 1)
        XCTAssertEqual(found.firstIgnored, ".env")
        XCTAssertNil(found.readError)
        XCTAssertEqual(WorktreeActions.removal(for: found), .clean)
    }

    func testUntrackedFolderCountsEveryFile() async throws {
        let (repo, folder) = try makeWorktree()
        let dir = folder.appendingPathComponent("notes")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for name in ["a", "b", "c"] {
            try name.write(to: dir.appendingPathComponent("\(name).txt"), atomically: true, encoding: .utf8)
        }
        let head = try sandbox.git(["rev-parse", "HEAD"], in: folder)
        let found = await WorktreeActions.details(repoName: "app", repo: repo, worktree: Worktree(path: folder.path, branch: "wip", head: head))
        XCTAssertEqual(found.changes.count, 3)
        XCTAssertEqual(WorktreeActions.removal(for: found), .withChanges)
        XCTAssertNotNil(found.lastCommit)
    }

    func testDetailsFailsClosedWhenStatusUnreadable() async throws {
        let (repo, folder) = try makeWorktree()
        try FileManager.default.removeItem(at: folder.appendingPathComponent(".git"))
        let found = await WorktreeActions.details(repoName: "app", repo: repo, worktree: Worktree(path: folder.path, branch: "wip"))
        XCTAssertNotNil(found.readError)
        XCTAssertEqual(WorktreeActions.removal(for: found), .withChanges)
    }

    func testUninspectedWorktreeIsNotReadAndWaitsForACheckBeforeRemoval() async throws {
        let (repo, folder) = try makeWorktree()
        try "edit\n".write(to: folder.appendingPathComponent("new.txt"), atomically: true, encoding: .utf8)
        let tree = Worktree(path: folder.path, branch: "wip")

        let skipped = await WorktreeActions.details(repoName: "app", repo: repo, worktree: tree, inspect: false)
        XCTAssertFalse(skipped.inspected)
        XCTAssertEqual(skipped.changes, [])
        XCTAssertEqual(WorktreeActions.removal(for: skipped), .blocked(reason: "Checking this folder for changes…"))
        XCTAssertEqual(WorktreeChanges(skipped), .notChecked)
        let refused = await WorktreeActions.remove(confirmed: skipped)
        XCTAssertNotEqual(refused, .removed)
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.path))

        let checked = await WorktreeActions.details(repoName: "app", repo: repo, worktree: tree)
        XCTAssertTrue(checked.inspected)
        XCTAssertEqual(checked.changes.count, 1)
        XCTAssertEqual(WorktreeActions.removal(for: checked), .withChanges)
    }

    func testDetachedHeadKeptCheck() async throws {
        let (repo, folder) = try makeWorktree()
        try sandbox.git(["checkout", "-q", "--detach"], in: folder)
        try sandbox.git(["commit", "-q", "--allow-empty", "-m", "orphan"], in: folder)
        let head = try sandbox.git(["rev-parse", "HEAD"], in: folder)
        let found = await WorktreeActions.details(repoName: "app", repo: repo, worktree: Worktree(path: folder.path, branch: "detached", head: head))
        XCTAssertFalse(found.headIsKept)
        XCTAssertEqual(WorktreeActions.removal(for: found), .blocked(reason: "Detached on commits no branch keeps"))
    }

    func testRemoveCleanWorktree() async throws {
        let (repo, folder) = try makeWorktree()
        let found = try await confirmed(repo, folder)
        let removed = await WorktreeActions.remove(confirmed: found)
        XCTAssertEqual(removed, .removed)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
    }

    func testRemoveWithChangesUsesForceAndKeepsBranch() async throws {
        let (repo, folder) = try makeWorktree()
        try "x".write(to: folder.appendingPathComponent("new.txt"), atomically: true, encoding: .utf8)
        let found = try await confirmed(repo, folder)
        XCTAssertEqual(WorktreeActions.removal(for: found), .withChanges)
        let removed = await WorktreeActions.remove(confirmed: found)
        XCTAssertEqual(removed, .removed)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
        XCTAssertTrue(try sandbox.git(["branch", "--list", "wip"], in: repo).contains("wip"))
    }

    func testRemoveRefusesBlockedWorktree() async throws {
        let (repo, folder) = try makeWorktree()
        try sandbox.git(["worktree", "lock", "--reason", "keep", folder.path], in: repo)
        let found = try await confirmed(repo, folder)
        XCTAssertEqual(WorktreeActions.removal(for: found), .blocked(reason: "Locked: keep"))
        let removed = await WorktreeActions.remove(confirmed: found)
        XCTAssertEqual(removed, .failed(reason: "Locked: keep"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.path))
    }

    func testRemoveRefusesWhenAConfirmedCleanFolderGotChanges() async throws {
        let (repo, folder) = try makeWorktree()
        let found = try await confirmed(repo, folder)
        XCTAssertEqual(WorktreeActions.removal(for: found), .clean)
        try "new work".write(to: folder.appendingPathComponent("new.txt"), atomically: true, encoding: .utf8)

        let result = await WorktreeActions.remove(confirmed: found)

        XCTAssertEqual(result, .changed)
        XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent("new.txt"), encoding: .utf8), "new work")
    }

    func testRemoveRefusesWhenAnIgnoredFileAppearedAfterTheConfirmation() async throws {
        let (repo, folder) = try makeWorktree()
        let exclude = repo.appendingPathComponent(".git/info/exclude")
        try FileManager.default.createDirectory(at: exclude.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "*.env\n".write(to: exclude, atomically: true, encoding: .utf8)
        let found = try await confirmed(repo, folder)
        XCTAssertEqual(found.ignoredCount, 0)
        try "SECRET=1".write(to: folder.appendingPathComponent("local.env"), atomically: true, encoding: .utf8)

        let result = await WorktreeActions.remove(confirmed: found)

        XCTAssertEqual(result, .changed)
        XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent("local.env"), encoding: .utf8), "SECRET=1")
    }

    func testRemoveRefusesWhenMoreFilesChangedThanTheConfirmationNamed() async throws {
        let (repo, folder) = try makeWorktree()
        try "one".write(to: folder.appendingPathComponent("one.txt"), atomically: true, encoding: .utf8)
        let found = try await confirmed(repo, folder)
        XCTAssertEqual(found.changes.count, 1)
        try "two".write(to: folder.appendingPathComponent("two.txt"), atomically: true, encoding: .utf8)

        let result = await WorktreeActions.remove(confirmed: found)

        XCTAssertEqual(result, .changed)
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent("two.txt").path))
    }

    func testRemoveRefusesADetachedWorktreeThatGotNewCommits() async throws {
        let (repo, folder) = try makeWorktree()
        try sandbox.git(["checkout", "-q", "--detach"], in: folder)
        let found = try await confirmed(repo, folder)
        XCTAssertTrue(found.headIsKept)
        XCTAssertEqual(WorktreeActions.removal(for: found), .clean)
        try sandbox.git(["commit", "-q", "--allow-empty", "-m", "only here"], in: folder)

        let result = await WorktreeActions.remove(confirmed: found)

        XCTAssertEqual(result, .changed)
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.path))
    }

    func testRemoveRefusesAWorktreeLockedAfterTheConfirmation() async throws {
        let (repo, folder) = try makeWorktree()
        let found = try await confirmed(repo, folder)
        try sandbox.git(["worktree", "lock", folder.path], in: repo)

        let result = await WorktreeActions.remove(confirmed: found)

        XCTAssertEqual(result, .changed)
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.path))
    }

    // MARK: Another repo inside the folder

    private func ignore(_ pattern: String, in repo: URL) throws {
        let exclude = repo.appendingPathComponent(".git/info/exclude")
        try FileManager.default.createDirectory(at: exclude.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "\(pattern)\n".write(to: exclude, atomically: true, encoding: .utf8)
    }

    private func nestedClone(in folder: URL, at relative: String = ".claude/app") throws -> URL {
        let url = folder.appendingPathComponent(relative)
        try sandbox.git(["clone", "-q", "\(TestRepos.remoteURLPrefix)app.git", url.path], in: sandbox.root)
        return url
    }

    func testAWorktreeInsideAnIgnoredFolderIsSeenBeforeAskingAndKeepsTheFolder() async throws {
        let (repo, folder) = try makeWorktree()
        try ignore(".claude/", in: repo)
        let inner = folder.appendingPathComponent(".claude/worktrees/inner")
        try sandbox.git(["worktree", "add", "-q", "-b", "inner", inner.path], in: repo)
        let draft = inner.appendingPathComponent("draft.txt")
        try "draft".write(to: draft, atomically: true, encoding: .utf8)

        let found = try await confirmed(repo, folder)
        XCTAssertEqual(found.changes, [])
        XCTAssertEqual(found.worktreeInside, ".claude/worktrees/inner")
        XCTAssertEqual(WorktreeActions.removal(for: found), .blocked(reason: WorktreeRemoval.holdsRepo))
        let result = await WorktreeActions.remove(confirmed: found)
        XCTAssertEqual(result, .failed(reason: "Another repo is inside its folder, at .claude/worktrees/inner"))
        XCTAssertEqual(try String(contentsOf: draft, encoding: .utf8), "draft")

        let innerDetails = try await confirmed(repo, inner)
        XCTAssertFalse(innerDetails.holdsWorktree)
    }

    func testAWorktreeInsideIsSeenWithoutReadingAFolderOutsideTheReposFolders() async throws {
        let (repo, folder) = try makeWorktree()
        let inner = folder.appendingPathComponent("trees/inner")
        try sandbox.git(["worktree", "add", "-q", "-b", "inner", inner.path], in: repo)
        let clone = try nestedClone(in: folder)
        try "draft".write(to: clone.appendingPathComponent("draft.txt"), atomically: true, encoding: .utf8)
        let tree = try await listed(repo, folder)

        let alone = await WorktreeActions.details(repoName: "app", repo: repo, worktree: tree, others: [], inspect: false)
        XCTAssertFalse(alone.inspected)
        XCTAssertFalse(alone.holdsWorktree, "only listed paths are compared, so a repo inside isn't looked for")
        let beside = await WorktreeActions.details(repoName: "app", repo: repo, worktree: tree, inspect: false)
        XCTAssertTrue(beside.holdsWorktree)
    }

    func testAWorktreeInsideWhoseFolderIsGoneDoesNotKeepTheFolder() async throws {
        let (repo, folder) = try makeWorktree()
        let inner = folder.appendingPathComponent("inner")
        try sandbox.git(["worktree", "add", "-q", "-b", "inner", inner.path], in: repo)
        try FileManager.default.removeItem(at: inner)
        let found = try await confirmed(repo, folder)
        XCTAssertFalse(found.holdsWorktree)
        let result = await WorktreeActions.remove(confirmed: found)
        XCTAssertEqual(result, .removed)
    }

    func testASeparateRepoWithWorkInAnIgnoredFolderKeepsTheFolder() async throws {
        let (repo, folder) = try makeWorktree()
        try ignore("my tools/", in: repo)
        let clone = try nestedClone(in: folder, at: "my tools/app")
        let clean = try await confirmed(repo, folder)
        XCTAssertEqual(clean.firstIgnored, "my tools/")
        let draft = clone.appendingPathComponent("draft.txt")
        try "draft".write(to: draft, atomically: true, encoding: .utf8)

        let found = try await confirmed(repo, folder)
        XCTAssertEqual(WorktreeActions.removal(for: found), .clean)
        let result = await WorktreeActions.remove(confirmed: found)
        XCTAssertEqual(result, .failed(reason: "Another repo is inside its folder, at my tools/app"))
        XCTAssertEqual(try String(contentsOf: draft, encoding: .utf8), "draft")

        try FileManager.default.removeItem(at: draft)
        let removed = await WorktreeActions.remove(confirmed: found)
        XCTAssertEqual(removed, .removed)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
    }

    func testAHiddenRepoKeepsAFolderConfirmedWithItsChanges() async throws {
        let (repo, folder) = try makeWorktree()
        try ignore(".claude/", in: repo)
        let clone = try nestedClone(in: folder)
        try sandbox.git(["commit", "-q", "--allow-empty", "-m", "only here"], in: clone)
        let tip = try sandbox.git(["rev-parse", "HEAD"], in: clone)
        try "edit".write(to: folder.appendingPathComponent("new.txt"), atomically: true, encoding: .utf8)

        let found = try await confirmed(repo, folder)
        XCTAssertEqual(WorktreeActions.removal(for: found), .withChanges)
        let result = await WorktreeActions.remove(confirmed: found)
        XCTAssertEqual(result, .failed(reason: "Another repo is inside its folder, at .claude/app"))
        XCTAssertEqual(try sandbox.git(["rev-parse", "HEAD"], in: clone), tip)
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent("new.txt").path))
    }

    // git lists an untracked repo as one folder, so the list the person confirms never shows the work in it.
    func testAnUntrackedRepoWithWorkKeepsTheFolderToo() async throws {
        let (repo, folder) = try makeWorktree()
        let clone = try nestedClone(in: folder, at: "tools/app")
        let draft = clone.appendingPathComponent("draft.txt")
        try "draft".write(to: draft, atomically: true, encoding: .utf8)

        let found = try await confirmed(repo, folder)
        XCTAssertEqual(found.changes.map(\.path), ["tools/app/"])
        let result = await WorktreeActions.remove(confirmed: found)
        XCTAssertEqual(result, .failed(reason: "Another repo is inside its folder, at tools/app"))
        XCTAssertEqual(try String(contentsOf: draft, encoding: .utf8), "draft")
    }

    func testARepoMadeInAFolderGitTracksKeepsTheFolder() async throws {
        let (repo, folder) = try makeWorktree()
        let tools = folder.appendingPathComponent("tools")
        try FileManager.default.createDirectory(at: tools, withIntermediateDirectories: true)
        let file = tools.appendingPathComponent("build.sh")
        try "true".write(to: file, atomically: true, encoding: .utf8)
        try sandbox.git(["add", "."], in: folder)
        try sandbox.git(["commit", "-q", "-m", "Add tools"], in: folder)
        try sandbox.git(["init", "-q"], in: tools)
        let found = try await confirmed(repo, folder)
        XCTAssertEqual(WorktreeActions.removal(for: found), .clean)
        let result = await WorktreeActions.remove(confirmed: found)
        XCTAssertEqual(result, .failed(reason: "Another repo is inside its folder, at tools"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
    }

    // The search doesn't need git status, so a folder whose changes can't be listed can still go when the person says so.
    func testRemoveAnywayStillWorksWhenTheChangesCantBeListed() async throws {
        let (repo, folder) = try makeWorktree()
        try "broken".write(to: repo.appendingPathComponent(".git/worktrees/wt-wip/index"), atomically: true, encoding: .utf8)
        let found = try await confirmed(repo, folder)
        XCTAssertNotNil(found.readError)
        XCTAssertEqual(WorktreeActions.removal(for: found), .withChanges)
        let result = await WorktreeActions.remove(confirmed: found)
        XCTAssertEqual(result, .removed)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
    }

    private func addSubmodule(_ path: String = "lib", named name: String? = nil, to folder: URL) throws -> URL {
        try sandbox.git(
            ["-c", "protocol.file.allow=always", "submodule", "--quiet", "add", "--name", name ?? path, "\(TestRepos.remoteURLPrefix)app.git", path],
            in: folder
        )
        try sandbox.git(["commit", "-q", "-m", "Add \(path)"], in: folder)
        return folder.appendingPathComponent(path)
    }

    private func commitOnlyHere(in folder: URL) throws {
        try sandbox.git(["commit", "-q", "--allow-empty", "-m", "only here"], in: folder)
    }

    private func write(_ name: String, in folder: URL) throws {
        try "draft".write(to: folder.appendingPathComponent(name), atomically: true, encoding: .utf8)
    }

    func testASubmoduleLeftBehindByABranchSwitchKeepsTheFolderWhileItHasWork() async throws {
        let (repo, folder) = try makeWorktree()
        try sandbox.git(["switch", "-q", "-c", "with-lib"], in: folder)
        let lib = try addSubmodule(to: folder)
        try sandbox.git(["commit", "-q", "--allow-empty", "-m", "only here"], in: lib)
        let tip = try sandbox.git(["rev-parse", "HEAD"], in: lib)
        try sandbox.git(["switch", "-q", "wip"], in: folder)

        let found = try await confirmed(repo, folder)
        XCTAssertFalse(found.hasSubmodules)
        XCTAssertEqual(WorktreeActions.removal(for: found), .withChanges)
        let result = await WorktreeActions.remove(confirmed: found)
        XCTAssertEqual(result, .failed(reason: "Another repo is inside its folder, at lib"))
        XCTAssertEqual(try sandbox.git(["rev-parse", "HEAD"], in: lib), tip)
    }

    func testASubmoduleIsNamedInTheWarningEvenWhenGitCantSayHowItsDoing() async throws {
        let (repo, folder) = try makeWorktree()
        try commitOnlyHere(in: try addSubmodule(to: folder))
        _ = try nestedClone(in: folder, at: "embedded")
        try sandbox.git(["-c", "advice.addEmbeddedRepo=false", "add", "embedded"], in: folder)
        try sandbox.git(["commit", "-q", "-m", "Add embedded"], in: folder)
        XCTAssertThrowsError(try sandbox.git(["submodule", "status"], in: folder))
        try sandbox.git(["submodule", "update", "--no-fetch", "lib"], in: folder)
        try write("new.txt", in: folder)

        let found = try await confirmed(repo, folder)
        XCTAssertEqual(found.changes.map(\.path), ["new.txt"])
        XCTAssertTrue(ActionPaneCopy.removalWarning(found).contains("It also has submodules"), ActionPaneCopy.removalWarning(found))
        let result = await WorktreeActions.remove(confirmed: found)
        XCTAssertEqual(result, .removed)
    }

    func testASubmoduleIsNamedInTheWarningWithoutGitmodulesOrAReadableIndex() async throws {
        let (repo, folder) = try makeWorktree()
        _ = try addSubmodule(to: folder)
        try FileManager.default.removeItem(at: folder.appendingPathComponent(".gitmodules"))
        let unlisted = try await confirmed(repo, folder)
        XCTAssertTrue(ActionPaneCopy.removalWarning(unlisted).contains("It also has submodules"))

        try "broken".write(to: repo.appendingPathComponent(".git/worktrees/wt-wip/index"), atomically: true, encoding: .utf8)
        let unread = try await confirmed(repo, folder)
        XCTAssertTrue(ActionPaneCopy.removalWarning(unread).contains("It also has submodules"))
    }

    func testARemovalConfirmedWithoutTheSubmoduleWarningIsRefusedOnceThereAreSome() {
        let change = [ChangedFile(status: "M", path: "a.txt")]
        XCTAssertTrue(WorktreeActions.decisionChanged(from: details(changes: change), to: details(changes: change, hasSubmodules: true)))
        XCTAssertFalse(WorktreeActions.decisionChanged(from: details(changes: change), to: details(changes: change)))
        XCTAssertTrue(WorktreeActions.decisionChanged(from: details(branch: "fix/a"), to: details(branch: "fix/b")))
    }

    // MARK: A submodule's git folder that outlived its folder

    func testUnpushedCommitsOfASubmoduleTakenAwayByABranchSwitchKeepTheFolder() async throws {
        let (repo, folder) = try makeWorktree()
        try sandbox.git(["switch", "-q", "-c", "with-lib"], in: folder)
        try commitOnlyHere(in: try addSubmodule("vendor/lib", named: "libs/one", to: folder))
        try sandbox.git(["switch", "-q", "--recurse-submodules", "wip"], in: folder)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("vendor/lib").path))
        try write("new.txt", in: folder)

        let found = try await confirmed(repo, folder)
        let result = await WorktreeActions.remove(confirmed: found)
        XCTAssertEqual(result, .failed(reason: "A submodule it no longer uses has unpushed commits: libs/one"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent("new.txt").path))
    }

    func testAStashInASubmoduleWhoseFolderWasDeletedByHandKeepsTheFolder() async throws {
        let (repo, folder) = try makeWorktree()
        try sandbox.git(["switch", "-q", "-c", "with-lib"], in: folder)
        let lib = try addSubmodule(to: folder)
        try write("notes.txt", in: lib)
        try sandbox.git(["stash", "push", "-q", "--include-untracked"], in: lib)
        try sandbox.git(["switch", "-q", "wip"], in: folder)
        try FileManager.default.removeItem(at: lib)
        let modules = repo.appendingPathComponent(".git/worktrees/wt-wip/modules/lib")
        XCTAssertThrowsError(try sandbox.git(["--git-dir=.", "rev-parse", "HEAD"], in: modules), "its settings still point at the missing folder")
        try write("new.txt", in: folder)

        let found = try await confirmed(repo, folder)
        let result = await WorktreeActions.remove(confirmed: found)
        XCTAssertEqual(result, .failed(reason: "A submodule it no longer uses has unpushed commits: lib"))

        try sandbox.git(["--git-dir=.", "--work-tree=.", "update-ref", "-d", "refs/stash"], in: modules)
        let removed = await WorktreeActions.remove(confirmed: found)
        XCTAssertEqual(removed, .removed)
    }

    func testAnUnusedSubmoduleInsideARegisteredOneOrAnotherUnusedOneKeepsTheFolder() async throws {
        let (repo, folder) = try makeWorktree()
        let lib = try addSubmodule(to: folder)
        try sandbox.git(["switch", "-q", "-c", "with-deep"], in: lib)
        try commitOnlyHere(in: try addSubmodule("deep", to: lib))
        try sandbox.git(["switch", "-q", "--recurse-submodules", "main"], in: lib)
        try sandbox.git(["branch", "-q", "-D", "with-deep"], in: lib)

        let registered = try await confirmed(repo, folder)
        let first = await WorktreeActions.remove(confirmed: registered)
        XCTAssertEqual(first, .failed(reason: "A submodule it no longer uses has unpushed commits: lib/deep"))

        try sandbox.git(["reset", "-q", "--hard", "HEAD~1"], in: folder)
        try? FileManager.default.removeItem(at: lib)
        let unused = try await confirmed(repo, folder)
        let second = await WorktreeActions.remove(confirmed: unused)
        XCTAssertEqual(second, .failed(reason: "A submodule it no longer uses has unpushed commits: lib/deep"))
    }

    // A worktree on a branch without the submodule, whose own git folder still holds the submodule's, cloned from GitHub and with nothing unpushed.
    private func makeWorktreeWithAnUnusedSubmodule(_ name: String = "lib") async throws -> (found: WorktreeDetails, folder: URL, modules: URL) {
        let (repo, folder) = try makeWorktree()
        try sandbox.git(["switch", "-q", "-c", "with-lib"], in: folder)
        _ = try addSubmodule("lib", named: name, to: folder)
        try sandbox.git(["switch", "-q", "--recurse-submodules", "wip"], in: folder)
        return (try await confirmed(repo, folder), folder, repo.appendingPathComponent(".git/worktrees/wt-wip/modules/\(name)"))
    }

    func testAnUnusedSubmoduleGitCantReadKeepsTheFolderAndIsNamed() async throws {
        let (found, folder, modules) = try await makeWorktreeWithAnUnusedSubmodule("libs/one")
        let refusal = WorktreeRemovalResult.failed(reason: "Couldn't check a submodule it no longer uses: libs/one")
        try "[broken".write(to: modules.appendingPathComponent("config"), atomically: true, encoding: .utf8)
        let broken = await WorktreeActions.remove(confirmed: found)
        XCTAssertEqual(broken, refusal)

        try FileManager.default.removeItem(at: modules.appendingPathComponent("HEAD"))
        let headless = await WorktreeActions.remove(confirmed: found)
        XCTAssertEqual(headless, refusal)
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.path))
    }

    // With changed files the removal is forced, so nothing but this check stands between the damaged git folder and being deleted.
    func testADamagedUnusedSubmoduleIsntPassedOver() async throws {
        let (_, folder, modules) = try await makeWorktreeWithAnUnusedSubmodule("libs/one")
        try write("new.txt", in: folder)
        let found = try await confirmed(sandbox.folder.appendingPathComponent("app"), folder)
        let aside = sandbox.root.appendingPathComponent("aside")
        for part in ["objects", "refs"] {
            try FileManager.default.moveItem(at: modules.appendingPathComponent(part), to: aside)
            let result = await WorktreeActions.remove(confirmed: found)
            XCTAssertEqual(result, .failed(reason: "Couldn't check a submodule it no longer uses: libs/one"), part)
            XCTAssertTrue(FileManager.default.fileExists(atPath: folder.path), part)
            try FileManager.default.moveItem(at: aside, to: modules.appendingPathComponent(part))
        }
        // Finder leaves its own file in any folder it has shown, and that is no submodule.
        try write(".DS_Store", in: modules.deletingLastPathComponent())
        let harmless = await WorktreeActions.remove(confirmed: found)
        XCTAssertEqual(harmless, .removed)
    }

    // git won't take such a folder without force, whatever the submodule holds.
    func testAHarmlessUnusedSubmoduleIsGivenAsTheReasonGitRefuses() async throws {
        let (found, folder, _) = try await makeWorktreeWithAnUnusedSubmodule("libs/one")
        XCTAssertEqual(WorktreeActions.removal(for: found), .clean)
        for allowsForce in [true, false] {
            let result = await WorktreeActions.remove(confirmed: found, allowsForce: allowsForce)
            XCTAssertEqual(result, .failed(reason: "Git won't remove a folder that keeps a submodule it no longer uses: libs/one"))
            XCTAssertTrue(FileManager.default.fileExists(atPath: folder.path))
        }
    }

    // Cut off at once, git may have got anywhere, so the leftover submodule isn't given as why.
    func testARemovalThatRanOutOfTimeIsUnfinishedWhateverElseIsThere() async throws {
        let (found, folder, _) = try await makeWorktreeWithAnUnusedSubmodule("libs/one")
        let result = await WorktreeActions.remove(confirmed: found, timeLimit: 0)
        XCTAssertEqual(result, .unfinished(gitSaid: "Timed out"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.path))
    }

    func testAForcedRemovalThatLeavesFilesSaysSo() async throws {
        let (repo, folder) = try makeWorktree()
        let inner = folder.appendingPathComponent("inner", isDirectory: true)
        try FileManager.default.createDirectory(at: inner, withIntermediateDirectories: true)
        try write("kept.txt", in: inner)
        let found = try await confirmed(repo, folder)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: inner.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: inner.path) }
        let result = await WorktreeActions.remove(confirmed: found)
        guard case .filesLeft(let gitSaid) = result else { return XCTFail("\(result)") }
        XCTAssertTrue(gitSaid.contains("Permission denied"), gitSaid)
        let listed = await SyncEngine.worktrees(in: repo)
        XCTAssertEqual(listed.count, 1)
    }

    // MARK: Edits hidden from git status

    // `one.txt` and `two.txt` committed on the worktree's branch, and a link to the first.
    private func makeWorktreeWithFiles() async throws -> (repo: URL, folder: URL) {
        let (repo, folder) = try makeWorktree()
        for name in ["one.txt", "two.txt"] { try "line\n".write(to: folder.appendingPathComponent(name), atomically: true, encoding: .utf8) }
        try FileManager.default.createSymbolicLink(atPath: folder.appendingPathComponent("link").path, withDestinationPath: "one.txt")
        try sandbox.git(["add", "."], in: folder)
        try sandbox.git(["commit", "-q", "-m", "files"], in: folder)
        return (repo, folder)
    }

    private func edit(_ name: String, in folder: URL, to text: String = "mine\n") throws {
        try text.write(to: folder.appendingPathComponent(name), atomically: true, encoding: .utf8)
    }

    func testAnEditHiddenByEitherFlagIsAChangedFile() async throws {
        let (repo, folder) = try await makeWorktreeWithFiles()
        for flag in ["skip-worktree", "assume-unchanged"] {
            try sandbox.git(["update-index", "--\(flag)", "one.txt", "two.txt", "link"], in: folder)
            let unedited = try await confirmed(repo, folder)
            XCTAssertEqual(unedited.changes, [], flag)
            XCTAssertEqual(WorktreeActions.removal(for: unedited), .clean, flag)

            try edit("two.txt", in: folder)
            try write("new.txt", in: folder)
            XCTAssertEqual(try sandbox.git(["status", "--porcelain"], in: folder), "?? new.txt", flag)
            let edited = try await confirmed(repo, folder)
            XCTAssertEqual(edited.changes, [ChangedFile(status: "?", path: "new.txt"), ChangedFile(status: "M", path: "two.txt")], flag)
            XCTAssertNil(edited.readError)
            XCTAssertEqual(WorktreeActions.removal(for: edited), .withChanges, flag)
            let result = await WorktreeActions.remove(confirmed: unedited)
            XCTAssertEqual(result, .changed, flag)
            try sandbox.git(["update-index", "--no-\(flag)", "one.txt", "two.txt", "link"], in: folder)
            try edit("two.txt", in: folder, to: "line\n")
            try FileManager.default.removeItem(at: folder.appendingPathComponent("new.txt"))
        }
    }

    func testAFlaggedLinkIsComparedByWhereItPoints() async throws {
        let (repo, folder) = try await makeWorktreeWithFiles()
        try sandbox.git(["update-index", "--skip-worktree", "link", "one.txt"], in: folder)
        let link = folder.appendingPathComponent("link")
        try FileManager.default.removeItem(at: link)
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "two.txt")
        let moved = try await confirmed(repo, folder)
        XCTAssertEqual(moved.changes.map(\.path), ["link"])

        let file = folder.appendingPathComponent("one.txt")
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createSymbolicLink(atPath: file.path, withDestinationPath: "two.txt")
        let replaced = try await confirmed(repo, folder)
        XCTAssertEqual(replaced.changes.map(\.path), ["link", "one.txt"])
    }

    func testAFileLeftOutByASparseCheckoutIsNoChange() async throws {
        let (repo, folder) = try await makeWorktreeWithFiles()
        try sandbox.git(["sparse-checkout", "set", "--no-cone", "/one.txt"], in: folder)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("two.txt").path))
        let found = try await confirmed(repo, folder)
        XCTAssertEqual(found.changes, [])
        XCTAssertNil(found.readError)
        XCTAssertEqual(WorktreeActions.removal(for: found), .clean)
    }

    // Line endings the path's settings change aren't an edit, whichever of the two the index holds.
    func testLineEndingsAreNoHiddenEdit() async throws {
        let (repo, folder) = try await makeWorktreeWithFiles()
        try edit("two.txt", in: folder, to: "line\r\n")
        try sandbox.git(["commit", "-q", "-a", "-m", "endings"], in: folder)
        try sandbox.git(["config", "core.autocrlf", "true"], in: repo)
        try sandbox.git(["update-index", "--skip-worktree", "one.txt", "two.txt"], in: folder)
        try edit("one.txt", in: folder, to: "line\r\n")
        let same = try await confirmed(repo, folder)
        XCTAssertEqual(same.changes, [])
        try edit("one.txt", in: folder, to: "mine\r\n")
        let edited = try await confirmed(repo, folder)
        XCTAssertEqual(edited.changes.map(\.path), ["one.txt"])
    }

    func testAFileStagedAndEditedBehindAFlagIsListedOnce() async throws {
        let (repo, folder) = try await makeWorktreeWithFiles()
        try edit("one.txt", in: folder)
        try sandbox.git(["add", "one.txt"], in: folder)
        try sandbox.git(["update-index", "--assume-unchanged", "one.txt"], in: folder)
        try edit("one.txt", in: folder, to: "again\n")
        let found = try await confirmed(repo, folder)
        XCTAssertEqual(found.changes, [ChangedFile(status: "M", path: "one.txt")])
    }

    func testAFlaggedFileThatCantBeReadMakesTheFolderUnreadable() async throws {
        let (repo, folder) = try await makeWorktreeWithFiles()
        let file = folder.appendingPathComponent("one.txt")
        try sandbox.git(["update-index", "--skip-worktree", "one.txt"], in: folder)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
        let found = try await confirmed(repo, folder)
        XCTAssertNotNil(found.readError)
    }

    func testLookingForHiddenEditsStopsWhenTheTimeIsUp() async throws {
        let (_, folder) = try await makeWorktreeWithFiles()
        let found = await RepoInspector.hiddenEdits(in: folder, until: Date())
        XCTAssertEqual(found.failure, "Timed out")
    }

    func testLookingForHiddenEditsIsOneCallWhenNothingIsFlagged() async throws {
        let (_, folder) = try await makeWorktreeWithFiles()
        let trace = try GitTrace(in: sandbox.root)
        defer { Git.environment["GIT_TRACE2_EVENT"] = nil }
        let found = await RepoInspector.hiddenEdits(in: folder)
        XCTAssertEqual(found.files, [])
        XCTAssertNil(found.failure)
        XCTAssertEqual(try trace.commands().map(\.arguments.first), ["ls-files"])
    }

    // Taken out of the folder but still registered, so the submodule warning covers it.
    func testARegisteredSubmoduleThatIsntCheckedOutIsNotCalledUnused() async throws {
        let (repo, folder) = try makeWorktree()
        try commitOnlyHere(in: try addSubmodule("vendor/lib", named: "libs/one", to: folder))
        try sandbox.git(["submodule", "--quiet", "deinit", "-f", "vendor/lib"], in: folder)
        let found = try await confirmed(repo, folder)
        XCTAssertTrue(found.hasSubmodules)
        let result = await WorktreeActions.remove(confirmed: found)
        XCTAssertEqual(result, .removed)
    }

    func testARegisteredSubmoduleKeepsItsWarningAndCanStillBeRemoved() async throws {
        let (repo, folder) = try makeWorktree()
        let lib = try addSubmodule(to: folder)
        try "draft".write(to: lib.appendingPathComponent("notes.txt"), atomically: true, encoding: .utf8)
        let found = try await confirmed(repo, folder)
        XCTAssertTrue(found.hasSubmodules)
        XCTAssertEqual(WorktreeActions.removal(for: found), .withChanges)
        let result = await WorktreeActions.remove(confirmed: found)
        XCTAssertEqual(result, .removed)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
    }

    func testARepoThatCantBeReadKeepsTheFolderAndSaysSo() async throws {
        let (repo, folder) = try makeWorktree()
        try ignore(".claude/", in: repo)
        let broken = folder.appendingPathComponent(".claude/broken/.git")
        try FileManager.default.createDirectory(at: broken, withIntermediateDirectories: true)
        let found = try await confirmed(repo, folder)
        let result = await WorktreeActions.remove(confirmed: found)
        XCTAssertEqual(result, .failed(reason: WorktreeRemoval.notSearched))
        XCTAssertTrue(FileManager.default.fileExists(atPath: broken.path))
    }

    func testRemovalThatWouldNeedForceIsRefusedWhenForceIsNotAllowed() async throws {
        let (repo, folder) = try makeWorktree()
        let clean = try await confirmed(repo, folder)
        let file = folder.appendingPathComponent("new.txt")
        try "edit".write(to: file, atomically: true, encoding: .utf8)
        let withChanges = try await confirmed(repo, folder)
        XCTAssertEqual(WorktreeActions.removal(for: withChanges), .withChanges)

        let refused = await WorktreeActions.remove(confirmed: withChanges, allowsForce: false)
        XCTAssertEqual(refused, .changed)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "edit")

        try FileManager.default.removeItem(at: file)
        let removed = await WorktreeActions.remove(confirmed: clean, allowsForce: false)
        XCTAssertEqual(removed, .removed)
    }

    // MARK: A rebase in progress

    func testAWorktreePausedInARebaseReadsAsCleanButIsKept() async throws {
        let (repo, folder) = try makeWorktree()
        try sandbox.pauseRebase(in: folder)

        let found = try await confirmed(repo, folder)
        XCTAssertEqual(found.worktree.branch, WorktreeActions.detached)
        XCTAssertEqual(found.changes, [])
        XCTAssertNil(found.readError)
        XCTAssertTrue(found.isRebasing)
        XCTAssertEqual(WorktreeActions.removal(for: found), .blocked(reason: WorktreeRemoval.rebasing))
        let result = await WorktreeActions.remove(confirmed: found)
        XCTAssertEqual(result, .failed(reason: WorktreeRemoval.rebasing))
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.path))

        try sandbox.git(["rebase", "--abort"], in: folder)
        let after = try await confirmed(repo, folder)
        XCTAssertFalse(after.isRebasing)
        XCTAssertEqual(WorktreeActions.removal(for: after), .clean)
    }

    func testAWorktreeWhoseRebaseRecordCantBeReadIsKept() async throws {
        let (repo, folder) = try makeWorktree()
        try sandbox.pauseRebase(in: folder)
        let headName = repo.appendingPathComponent(".git/worktrees/wt-wip/rebase-merge/head-name")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: headName.path)
        unreadable.append(headName)

        let found = try await confirmed(repo, folder)
        XCTAssertFalse(found.isRebasing)
        XCTAssertEqual(WorktreeActions.removal(for: found), .blocked(reason: "Couldn't tell if it's in the middle of a rebase"))
        let refused = await WorktreeActions.remove(confirmed: found)
        XCTAssertEqual(refused, .failed(reason: WorktreeRemoval.rebaseUnknown))
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.path))
    }

    private func prunableWorktree(_ name: String) throws -> (repo: URL, details: WorktreeDetails) {
        try sandbox.makeRemote(name, commits: 2)
        let repo = try sandbox.clone(name)
        let folder = sandbox.root.appendingPathComponent("gone-\(name)")
        try sandbox.git(["worktree", "add", "-q", "-b", "wip", folder.path], in: repo)
        try FileManager.default.removeItem(at: folder)
        let entry = Worktree(path: gitPath(folder), branch: "wip", prunable: true)
        return (repo, WorktreeDetails(repoName: name, repoPath: repo.path, worktree: entry, changes: [], ignored: [], hasSubmodules: false, headIsKept: true, lastCommit: nil, driveConnected: true, readError: nil, folderCheck: .gone))
    }

    // The path as git lists it, with the temporary folder's symlinks resolved.
    private func gitPath(_ folder: URL) -> String {
        guard let parent = realpath(folder.deletingLastPathComponent().path, nil) else { return folder.path }
        defer { free(parent) }
        return String(cString: parent) + "/" + folder.lastPathComponent
    }

    private func with(driveConnected: Bool, _ source: WorktreeDetails) -> WorktreeDetails {
        WorktreeDetails(repoName: source.repoName, repoPath: source.repoPath, worktree: source.worktree, changes: source.changes, ignored: source.ignored, hasSubmodules: source.hasSubmodules, headIsKept: source.headIsKept, lastCommit: source.lastCommit, driveConnected: driveConnected, readError: source.readError, inspected: source.inspected, folderCheck: source.folderCheck)
    }

    func testCleanUpStaleSkipsDisconnectedDrive() async throws {
        let connected = try prunableWorktree("one")
        let away = try prunableWorktree("two")
        let awayPath = away.details.worktree.path
        let count = await WorktreeActions.cleanUpStale([connected.details, with(driveConnected: false, away.details)]) {
            URL(fileURLWithPath: $0).lastPathComponent != URL(fileURLWithPath: awayPath).lastPathComponent
        }
        XCTAssertEqual(count.cleared, 1)
        let first = await SyncEngine.worktrees(in: connected.repo)
        let second = await SyncEngine.worktrees(in: away.repo)
        XCTAssertEqual(first.count, 1)
        XCTAssertEqual(second.count, 2)
    }

    func testCleanUpStaleClearsOnlyTheConnectedEntryInARepoWithBoth() async throws {
        try sandbox.makeRemote("mixed", commits: 2)
        let repo = try sandbox.clone("mixed")
        var entries: [WorktreeDetails] = []
        for (name, connected) in [("here", true), ("away", true)] {
            let folder = sandbox.root.appendingPathComponent("gone-\(name)")
            try sandbox.git(["worktree", "add", "-q", "-b", name, folder.path], in: repo)
            try FileManager.default.removeItem(at: folder)
            entries.append(WorktreeDetails(repoName: "mixed", repoPath: repo.path, worktree: Worktree(path: gitPath(folder), branch: name, prunable: true), changes: [], ignored: [], hasSubmodules: false, headIsKept: true, lastCommit: nil, driveConnected: connected, readError: nil, folderCheck: .gone))
        }
        let count = await WorktreeActions.cleanUpStale(entries) { !$0.hasSuffix("gone-away") }
        XCTAssertEqual(count.cleared, 1)
        let remaining = await SyncEngine.worktrees(in: repo)
        XCTAssertEqual(remaining.map(\.branch).sorted(), ["away", "main"])
    }

    func testCleanUpStaleSkipsAnEntryWhoseDriveWentAwayAfterTheListing() async throws {
        let stale = try prunableWorktree("late")
        XCTAssertTrue(stale.details.driveConnected)

        let count = await WorktreeActions.cleanUpStale([stale.details]) { _ in false }

        XCTAssertEqual(count.cleared, 0)
        let remaining = await SyncEngine.worktrees(in: stale.repo)
        XCTAssertEqual(remaining.count, 2)
    }

    func testCleanUpStaleNeitherCountsNorPrunesALockedEntry() async throws {
        let stale = try prunableWorktree("kept")
        let locked = sandbox.root.appendingPathComponent("gone-kept-locked")
        try sandbox.git(["worktree", "add", "-q", "-b", "kept-locked", locked.path], in: stale.repo)
        try sandbox.git(["worktree", "lock", locked.path], in: stale.repo)
        try FileManager.default.removeItem(at: locked)
        let lockedEntry = WorktreeDetails(
            repoName: "kept", repoPath: stale.repo.path, worktree: Worktree(path: gitPath(locked), branch: "kept-locked", locked: "", prunable: true),
            changes: [], ignored: [], hasSubmodules: false, headIsKept: true, lastCommit: nil, driveConnected: true, readError: nil, folderCheck: .gone
        )

        let count = await WorktreeActions.cleanUpStale([stale.details, lockedEntry]) { _ in true }

        XCTAssertEqual(count.cleared, 1)
        let remaining = await SyncEngine.worktrees(in: stale.repo)
        XCTAssertEqual(remaining.map(\.branch).sorted(), ["kept-locked", "main"])
    }

    // MARK: Folder gone or drive not connected

    private struct GoneAndAway {
        let repo: URL
        let here: URL
        let drive: String
        let all: [WorktreeDetails]

        func entry(_ branch: String) throws -> WorktreeDetails {
            try XCTUnwrap(all.first { $0.worktree.branch == branch })
        }
    }

    // One repo with a worktree still here, one whose folder was deleted, and one on a drive that isn't plugged in.
    private func goneAndAway() async throws -> GoneAndAway {
        try sandbox.makeRemote("acme-api", commits: 2)
        let repo = try sandbox.clone("acme-api")
        let here = sandbox.root.appendingPathComponent("acme-api-here")
        let gone = sandbox.root.appendingPathComponent("acme-api-gone")
        let away = sandbox.root.appendingPathComponent("acme-api-away")
        try sandbox.git(["worktree", "add", "-q", "-b", "feature/here", here.path], in: repo)
        try sandbox.git(["worktree", "add", "-q", "-b", "feature/gone", gone.path], in: repo)
        try sandbox.git(["worktree", "add", "-q", "-b", "old/experiment", away.path], in: repo)
        try FileManager.default.removeItem(at: gone)
        try FileManager.default.removeItem(at: away)
        let drive = "acme-backup-\(UUID().uuidString)"
        let admin = repo.appendingPathComponent(".git/worktrees/\(away.lastPathComponent)/gitdir")
        try "/Volumes/\(drive)/acme-api-archive/.git\n".write(to: admin, atomically: true, encoding: .utf8)

        let own = repo.resolvingSymlinksInPath().path
        var all: [WorktreeDetails] = []
        for tree in await SyncEngine.worktrees(in: repo) where URL(fileURLWithPath: tree.path).resolvingSymlinksInPath().path != own {
            all.append(await WorktreeActions.details(repoName: "acme-api", repo: repo, worktree: tree))
        }
        return GoneAndAway(repo: repo, here: here, drive: drive, all: all)
    }

    private func branches(_ repo: URL) async -> [String] {
        await SyncEngine.worktrees(in: repo).map(\.branch).sorted()
    }

    func testAFolderGoneEntryOffersClearEntryAndClearingRemovesOnlyThatEntry() async throws {
        let world = try await goneAndAway()
        let gone = try world.entry("feature/gone")
        XCTAssertEqual(WorktreeActions.removal(for: gone), .absent(.folderGone))
        XCTAssertTrue(WorktreeListing.canClear(gone))

        let result = await WorktreeActions.clearEntry(gone)

        XCTAssertEqual(result, .cleared)
        let remaining = await branches(world.repo)
        XCTAssertEqual(remaining, ["feature/here", "main", "old/experiment"])
        XCTAssertTrue(try sandbox.git(["branch", "--list", "feature/gone"], in: world.repo).contains("feature/gone"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: world.here.appendingPathComponent(".git").path))
    }

    func testAWorktreeOnAMissingDriveReadsAsDriveNotConnectedAndIsNeverCleared() async throws {
        let world = try await goneAndAway()
        let away = try world.entry("old/experiment")
        XCTAssertTrue(away.worktree.prunable, "git itself would prune this entry")
        XCTAssertFalse(away.driveConnected)
        XCTAssertEqual(WorktreeActions.removal(for: away), .absent(.driveNotConnected(drive: world.drive)))
        XCTAssertFalse(WorktreeListing.canClear(away))

        let refused = await WorktreeActions.clearEntry(away)
        XCTAssertNotEqual(refused, .cleared)
        let cleared = await WorktreeActions.cleanUpStale(world.all)

        XCTAssertEqual(cleared.cleared, 1)
        let remaining = await branches(world.repo)
        XCTAssertEqual(remaining, ["feature/here", "main", "old/experiment"])
        XCTAssertEqual(WorktreeListing.staleCount(world.all), 1)
    }

    // A drive unplugged after the listing was read still shows as connected there, so the cleanup checks the drives again itself.
    func testTheTabsCleanupNeverPrunesAMissingDriveEvenWhenTheListingSaysItIsConnected() async throws {
        let world = try await goneAndAway()
        let outOfDate = world.all.map { with(driveConnected: true, $0) }

        let cleared = await WorktreeActions.cleanUpStale(outOfDate) { _ in true }

        XCTAssertEqual(cleared.cleared, 1)
        let remaining = await branches(world.repo)
        XCTAssertEqual(remaining, ["feature/here", "main", "old/experiment"])
    }

    // The folder comes back as a clean worktree just after git's listing and before the app looks, which git alone would delete.
    func testClearEntryLeavesAFolderThatCameBack() async throws {
        let (repo, folder) = try makeWorktree(branch: "feature/back")
        let exclude = repo.appendingPathComponent(".git/info/exclude")
        try FileManager.default.createDirectory(at: exclude.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "*.env\n".write(to: exclude, atomically: true, encoding: .utf8)
        try "SECRET=1".write(to: folder.appendingPathComponent("local.env"), atomically: true, encoding: .utf8)
        let path = try await listed(repo, folder).path
        let aside = sandbox.root.appendingPathComponent("aside")
        try FileManager.default.moveItem(at: folder, to: aside)
        let trees = await SyncEngine.worktrees(in: repo)
        let tree = try XCTUnwrap(trees.first { $0.path == path })
        let gone = await WorktreeActions.details(repoName: "app", repo: repo, worktree: tree)
        XCTAssertEqual(WorktreeAbsence(gone), .folderGone)
        var cameBack = FolderProbe.live
        cameBack.leafError = { path in
            try? FileManager.default.moveItem(at: aside, to: folder)
            return FolderProbe.live.leafError(path)
        }

        let result = await WorktreeActions.clearEntry(gone, probe: cameBack)

        XCTAssertNotEqual(result, .cleared)
        XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent("local.env"), encoding: .utf8), "SECRET=1")
        let remaining = await branches(repo)
        XCTAssertEqual(remaining, ["feature/back", "main"])
    }

    // MARK: Gone, or only somewhere Repo Sync can't see

    private func goneEntry(_ name: String, branch: String, detached: Bool = false, newCommit: Bool = false) async throws -> (repo: URL, details: WorktreeDetails) {
        try sandbox.makeRemote(name, commits: 2)
        let repo = try sandbox.clone(name)
        let folder = sandbox.root.appendingPathComponent("\(name)-wt")
        if detached {
            try sandbox.git(["worktree", "add", "-q", "--detach", folder.path], in: repo)
        } else {
            try sandbox.git(["worktree", "add", "-q", "-b", branch, folder.path], in: repo)
        }
        if newCommit { try sandbox.git(["commit", "-q", "--allow-empty", "-m", "only here"], in: folder) }
        let listed = try await listed(repo, folder)
        try FileManager.default.removeItem(at: folder)
        let trees = await SyncEngine.worktrees(in: repo)
        let tree = try XCTUnwrap(trees.first { $0.path == listed.path })
        return (repo, await WorktreeActions.details(repoName: name, repo: repo, worktree: tree))
    }

    func testADetachedGoneEntryOnCommitsNoBranchKeepsIsNeverCleared() async throws {
        let (repo, gone) = try await goneEntry("acme-bisect", branch: "detached", detached: true, newCommit: true)
        XCTAssertEqual(gone.worktree.branch, "detached")
        XCTAssertFalse(gone.headIsKept)
        XCTAssertEqual(WorktreeAbsence(gone), .folderGone)
        XCTAssertFalse(WorktreeListing.canClear(gone))
        XCTAssertEqual(WorktreeListing.keptCount([gone]), 1)

        let refused = await WorktreeActions.clearEntry(with(headIsKept: true, gone))
        let cleanUp = await WorktreeActions.cleanUpStale([gone, with(headIsKept: true, gone)])

        XCTAssertEqual(refused, .keptCommits)
        XCTAssertEqual(cleanUp.cleared, 0)
        XCTAssertEqual(cleanUp.kept, 2)
        let remaining = await branches(repo)
        XCTAssertEqual(remaining, ["detached", "main"])
        XCTAssertNoThrow(try sandbox.git(["cat-file", "-e", "\(gone.worktree.head)^{commit}"], in: repo))
    }

    func testADetachedGoneEntryOnAKeptCommitCanBeCleared() async throws {
        let (repo, gone) = try await goneEntry("acme-peek", branch: "detached", detached: true)
        XCTAssertTrue(gone.headIsKept)
        XCTAssertTrue(WorktreeListing.canClear(gone))
        XCTAssertEqual(WorktreeListing.keptCount([gone]), 0)

        let result = await WorktreeActions.clearEntry(gone)

        XCTAssertEqual(result, .cleared)
        let remaining = await branches(repo)
        XCTAssertEqual(remaining, ["main"])
    }

    func testAFolderUnderAnUnreadableParentIsNeverCleared() async throws {
        try sandbox.makeRemote("acme-locked", commits: 2)
        let repo = try sandbox.clone("acme-locked")
        let parent = sandbox.root.appendingPathComponent("private")
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        let folder = parent.appendingPathComponent("wt")
        try sandbox.git(["worktree", "add", "-q", "-b", "feature/work", folder.path], in: repo)
        try "work in progress".write(to: folder.appendingPathComponent("uncommitted.txt"), atomically: true, encoding: .utf8)
        let path = try await listed(repo, folder).path
        unreadable.append(parent)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: parent.path)

        let trees = await SyncEngine.worktrees(in: repo)

        let tree = try XCTUnwrap(trees.first { $0.path == path })
        XCTAssertTrue(tree.prunable, "git can't see past the parent, so it calls the entry prunable")
        let entry = await WorktreeActions.details(repoName: "acme-locked", repo: repo, worktree: tree)
        XCTAssertEqual(WorktreeAbsence(entry), .cantTell)
        XCTAssertFalse(WorktreeListing.canClear(entry))
        let refused = await WorktreeActions.clearEntry(entry)
        let cleanUp = await WorktreeActions.cleanUpStale([with(folderCheck: .gone, entry)])

        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: parent.path)
        XCTAssertNotEqual(refused, .cleared)
        XCTAssertEqual(cleanUp.cleared, 0)
        XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent("uncommitted.txt"), encoding: .utf8), "work in progress")
        XCTAssertNoThrow(try sandbox.git(["status", "--short"], in: folder))
    }

    func testAWorktreeUnderAMissingMountPointCantBeTold() async throws {
        try sandbox.makeRemote("acme-share", commits: 2)
        let repo = try sandbox.clone("acme-share")
        let folder = sandbox.root.appendingPathComponent("acme-share-wt")
        try sandbox.git(["worktree", "add", "-q", "-b", "feature/shared", folder.path], in: repo)
        try FileManager.default.removeItem(at: folder)
        let mountPoint = sandbox.root.appendingPathComponent("mnt")
        try FileManager.default.createDirectory(at: mountPoint, withIntermediateDirectories: true)
        let onShare = mountPoint.appendingPathComponent("team-share/acme-share-wt")
        let admin = repo.appendingPathComponent(".git/worktrees/\(folder.lastPathComponent)/gitdir")
        try "\(onShare.path)/.git\n".write(to: admin, atomically: true, encoding: .utf8)

        let trees = await SyncEngine.worktrees(in: repo)

        let tree = try XCTUnwrap(trees.first { $0.branch == "feature/shared" })
        let entry = await WorktreeActions.details(repoName: "acme-share", repo: repo, worktree: tree)

        XCTAssertTrue(entry.driveConnected)
        XCTAssertEqual(WorktreeAbsence(entry), .cantTell)
        XCTAssertEqual(WorktreeChanges(entry), .cantTell)
        XCTAssertEqual(WorktreeActions.removal(for: entry), .absent(.cantTell))
        XCTAssertFalse(WorktreeListing.canClear(entry))
        let refused = await WorktreeActions.clearEntry(entry)
        let cleanUp = await WorktreeActions.cleanUpStale([with(folderCheck: .gone, entry)])
        XCTAssertNotEqual(refused, .cleared)
        XCTAssertEqual(cleanUp.cleared, 0)
        let remaining = await branches(repo)
        XCTAssertEqual(remaining, ["feature/shared", "main"])
    }

    // An unmounted share leaves its mount point behind as an empty folder on the startup disk.
    func testAWorktreeDirectlyInsideAnEmptyMountPointCantBeTold() async throws {
        try sandbox.makeRemote("acme-demo", commits: 2)
        let repo = try sandbox.clone("acme-demo")
        let mountPoint = sandbox.root.appendingPathComponent("team-share")
        try FileManager.default.createDirectory(at: mountPoint, withIntermediateDirectories: true)
        let folder = mountPoint.appendingPathComponent("acme-demo-wt")
        try sandbox.git(["worktree", "add", "-q", "-b", "demo/review", folder.path], in: repo)
        try FileManager.default.removeItem(at: folder)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: mountPoint.path), [])

        let trees = await SyncEngine.worktrees(in: repo)
        let tree = try XCTUnwrap(trees.first { $0.branch == "demo/review" })
        let entry = await WorktreeActions.details(repoName: "acme-demo", repo: repo, worktree: tree)

        XCTAssertEqual(WorktreeAbsence(entry), .cantTell)
        XCTAssertFalse(WorktreeListing.canClear(entry))
        let refused = await WorktreeActions.clearEntry(entry)
        let cleanUp = await WorktreeActions.cleanUpStale([with(folderCheck: .gone, entry)])
        XCTAssertNotEqual(refused, .cleared)
        XCTAssertEqual(cleanUp.cleared, 0)
        let remaining = await branches(repo)
        XCTAssertEqual(remaining, ["demo/review", "main"])
    }

    func testAFolderOnAShareOrAnotherDriveCantBeTold() async throws {
        let mounts = [
            FolderProbe.Mount(isLocal: false, type: "smbfs", mountedOn: "/Users/jdoe/team-share"),
            FolderProbe.Mount(isLocal: true, type: "autofs", mountedOn: "/System/Volumes/Data"),
            FolderProbe.Mount(isLocal: true, type: "apfs", mountedOn: "/Volumes/Backup")
        ]
        for (index, mount) in mounts.enumerated() {
            let (repo, _) = try await goneEntry("acme-mount-\(index)", branch: "feature/m\(index)")
            var probe = FolderProbe.live
            probe.mount = { _ in mount }
            let trees = await SyncEngine.worktrees(in: repo)
            let tree = try XCTUnwrap(trees.first { $0.branch == "feature/m\(index)" })
            let entry = await WorktreeActions.details(repoName: "acme", repo: repo, worktree: tree, probe: probe)

            XCTAssertEqual(WorktreeAbsence(entry), .cantTell, mount.type)
            let refused = await WorktreeActions.clearEntry(with(folderCheck: .gone, entry), probe: probe)
            let cleanUp = await WorktreeActions.cleanUpStale([with(folderCheck: .gone, entry)], probe: probe)
            XCTAssertNotEqual(refused, .cleared, mount.type)
            XCTAssertEqual(cleanUp.cleared, 0, mount.type)
            let remaining = await branches(repo)
            XCTAssertEqual(remaining, ["feature/m\(index)", "main"], mount.type)
        }
    }

    func testFolderCheckSaysGoneOnlyForAMissingFolderInAReadableFolderOnTheStartupDisk() {
        let startup = FolderProbe.Mount(isLocal: true, type: "apfs", mountedOn: "/System/Volumes/Data")
        func probe(leaf: Int32?, entries: [String]? = ["acme-api", "acme-web-fix"], mount: FolderProbe.Mount? = startup) -> FolderProbe {
            FolderProbe(leafError: { _ in leaf }, parentEntries: { _ in entries }, mount: { _ in mount })
        }
        let path = "/Users/jdoe/Code/acme-api-fix"
        XCTAssertEqual(FolderCheck.of(path, probe: probe(leaf: ENOENT)), .gone)
        XCTAssertEqual(FolderCheck.of(path, probe: probe(leaf: ENOENT, mount: FolderProbe.Mount(isLocal: true, type: "apfs", mountedOn: "/"))), .gone)
        XCTAssertEqual(FolderCheck.of(path, probe: probe(leaf: nil)), .unsure)
        XCTAssertEqual(FolderCheck.of(path, probe: probe(leaf: EACCES)), .unsure)
        XCTAssertEqual(FolderCheck.of(path, probe: probe(leaf: ETIMEDOUT)), .unsure)
        XCTAssertEqual(FolderCheck.of(path, probe: probe(leaf: ENOENT, entries: nil)), .unsure)
        XCTAssertEqual(FolderCheck.of(path, probe: probe(leaf: ENOENT, entries: [])), .unsure, "an empty folder may be a mount point whose share is away")
        XCTAssertEqual(FolderCheck.of(path, probe: probe(leaf: ENOENT, entries: [".DS_Store", ".localized"])), .unsure)
        XCTAssertEqual(FolderCheck.of(path, probe: probe(leaf: ENOENT, mount: nil)), .unsure)
    }

    private func with(headIsKept: Bool, _ source: WorktreeDetails) -> WorktreeDetails {
        WorktreeDetails(repoName: source.repoName, repoPath: source.repoPath, worktree: source.worktree, changes: source.changes, ignored: source.ignored, hasSubmodules: source.hasSubmodules, headIsKept: headIsKept, lastCommit: source.lastCommit, driveConnected: source.driveConnected, readError: source.readError, inspected: source.inspected, folderCheck: source.folderCheck)
    }

    private func with(folderCheck: FolderCheck, _ source: WorktreeDetails) -> WorktreeDetails {
        WorktreeDetails(repoName: source.repoName, repoPath: source.repoPath, worktree: source.worktree, changes: source.changes, ignored: source.ignored, hasSubmodules: source.hasSubmodules, headIsKept: source.headIsKept, lastCommit: source.lastCommit, driveConnected: source.driveConnected, readError: source.readError, inspected: source.inspected, folderCheck: folderCheck)
    }

    func testTheTabRemoveWorktreeAndRestoreShowTheSameStateForEachEntry() async throws {
        let world = try await goneAndAway()
        let expected: [(String, WorktreeAbsence)] = [("feature/gone", .folderGone), ("old/experiment", .driveNotConnected(drive: world.drive))]
        for (branch, absence) in expected {
            let entry = try world.entry(branch)
            let tip = try sandbox.git(["rev-parse", branch], in: world.repo)
            let stash = RepoSyncStash(
                repoName: "acme-api", repoPath: world.repo.path, hash: "s-\(branch)", base: tip, branch: branch,
                created: Date(timeIntervalSince1970: 0), files: [ChangedFile(status: "M", path: "a.txt")]
            )
            let (facts, commits) = await RestorePlanner.facts(for: stash, mayRead: { _ in false })
            let mode = RestorePlanner.mode(for: stash, facts: facts, commitsSinceStash: commits)

            XCTAssertEqual(WorktreeChanges(entry), absence == .folderGone ? .folderGone : .driveNotConnected, branch)
            XCTAssertEqual(WorktreeActions.removal(for: entry), .absent(absence), branch)
            XCTAssertEqual(WorktreeAbsence.of(mode, repoPath: stash.repoPath, in: world.all), absence, branch)
            XCTAssertEqual(WorktreeListing.canClear(entry), absence == .folderGone, branch)
        }
        let here = try XCTUnwrap(world.all.first { $0.worktree.branch == "feature/here" })
        XCTAssertNil(WorktreeAbsence(here))
        XCTAssertEqual(WorktreeChanges(here), .clean)
    }

    func testVolumeName() {
        XCTAssertEqual(WorktreeActions.volumeName(of: "/Volumes/Backup/api"), "Backup")
        XCTAssertNil(WorktreeActions.volumeName(of: "/Users/jdoe/Code/api"))
        XCTAssertNil(WorktreeActions.volumeName(of: "/Volumes"))
    }

    // MARK: The remove command the person pastes when Repo Sync can't tell

    private func runPasted(_ command: String, home: String? = nil) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", command]
        var environment = Git.environment
        if let home { environment["HOME"] = home }
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }

    private func pastable(_ name: String, folder: String) async throws -> (repo: URL, folder: URL, path: String) {
        try sandbox.makeRemote(name, commits: 2)
        let repo = try sandbox.clone(name)
        let exclude = repo.appendingPathComponent(".git/info/exclude")
        try FileManager.default.createDirectory(at: exclude.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "*.env\n".write(to: exclude, atomically: true, encoding: .utf8)
        let worktree = sandbox.root.appendingPathComponent(folder)
        try FileManager.default.createDirectory(at: worktree.deletingLastPathComponent(), withIntermediateDirectories: true)
        try sandbox.git(["worktree", "add", "-q", "-b", "feature/pasted", worktree.path], in: repo)
        try "SECRET=1".write(to: worktree.appendingPathComponent("local.env"), atomically: true, encoding: .utf8)
        return (repo, worktree, try await listed(repo, worktree).path)
    }

    func testThePastedCommandLeavesAFolderThatIsThereWithItsIgnoredFiles() async throws {
        let (repo, folder, path) = try await pastable("acme-paste-there", folder: "acme-paste-there-wt")

        let output = try runPasted(ActionPaneCopy.removeEntryCommand(repo: repo.path, path: path))

        XCTAssertTrue(output.contains(ActionPaneCopy.folderStillThere), output)
        XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent("local.env"), encoding: .utf8), "SECRET=1")
        let remaining = await branches(repo)
        XCTAssertEqual(remaining, ["feature/pasted", "main"])
    }

    func testThePastedCommandLeavesASymlinkAtThePath() async throws {
        let (repo, folder, path) = try await pastable("acme-paste-link", folder: "acme-paste-link-wt")
        try FileManager.default.removeItem(at: folder)
        try FileManager.default.createSymbolicLink(atPath: folder.path, withDestinationPath: sandbox.root.appendingPathComponent("nowhere").path)

        let output = try runPasted(ActionPaneCopy.removeEntryCommand(repo: repo.path, path: path))

        XCTAssertTrue(output.contains(ActionPaneCopy.folderStillThere), output)
        XCTAssertNotNil(try? FileManager.default.destinationOfSymbolicLink(atPath: folder.path))
        let remaining = await branches(repo)
        XCTAssertEqual(remaining, ["feature/pasted", "main"])
    }

    func testThePastedCommandClearsAMissingFolderAndKeepsTheBranch() async throws {
        let (repo, folder, path) = try await pastable("acme-paste-gone", folder: "acme-paste-gone-wt")
        try FileManager.default.removeItem(at: folder)

        let output = try runPasted(ActionPaneCopy.removeEntryCommand(repo: repo.path, path: path))

        XCTAssertFalse(output.contains(ActionPaneCopy.folderStillThere), output)
        let remaining = await branches(repo)
        XCTAssertEqual(remaining, ["main"])
        XCTAssertTrue(try sandbox.git(["branch", "--list", "feature/pasted"], in: repo).contains("feature/pasted"))
    }

    func testThePastedCommandHandlesSpacesQuotesDollarsAndHome() async throws {
        let (repo, folder, path) = try await pastable("acme-paste-odd", folder: "My Code/it's $HOME wt")
        let command = ActionPaneCopy.removeEntryCommand(repo: repo.path, path: path)

        let kept = try runPasted(command)
        XCTAssertTrue(kept.contains(ActionPaneCopy.folderStillThere), kept)
        XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent("local.env"), encoding: .utf8), "SECRET=1")

        try FileManager.default.removeItem(at: folder)
        _ = try runPasted(command)
        let remaining = await branches(repo)
        XCTAssertEqual(remaining, ["main"])

        let (homeRepo, homeFolder, homePath) = try await pastable("acme-paste-home", folder: "home/Code/acme-paste-home-wt")
        let home = URL(fileURLWithPath: homePath).deletingLastPathComponent().deletingLastPathComponent().path
        let short = ActionPaneCopy.removeEntryCommand(repo: homeRepo.path, path: homePath, home: home)
        XCTAssertTrue(short.contains("~/Code/acme-paste-home-wt"), short)
        XCTAssertTrue(try runPasted(short, home: home).contains(ActionPaneCopy.folderStillThere))
        try FileManager.default.removeItem(at: homeFolder)
        _ = try runPasted(short, home: home)
        let homeRemaining = await branches(homeRepo)
        XCTAssertEqual(homeRemaining, ["main"])
    }
}
