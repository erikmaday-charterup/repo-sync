import XCTest
@testable import RepoSync

final class WorktreeActionsTests: XCTestCase {
    private var sandbox: TestRepos!

    override func setUpWithError() throws {
        sandbox = try TestRepos.makeSandbox()
    }

    override func tearDown() {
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
        repoPath: String = "/repo"
    ) -> WorktreeDetails {
        WorktreeDetails(
            repoName: "app",
            repoPath: repoPath,
            worktree: Worktree(path: "/wt/\(UUID().uuidString)", branch: branch, head: "abc", locked: locked, prunable: prunable),
            changes: changes,
            ignoredCount: 0,
            firstIgnored: nil,
            hasSubmodules: hasSubmodules,
            headIsKept: headIsKept,
            lastCommit: nil,
            driveConnected: driveConnected,
            readError: readError
        )
    }

    private func makeWorktree(branch: String = "wip") throws -> (repo: URL, folder: URL) {
        try sandbox.makeRemote("app", commits: 2)
        let repo = try sandbox.clone("app")
        let folder = sandbox.root.appendingPathComponent("wt-\(branch.replacingOccurrences(of: "/", with: "-"))")
        try sandbox.git(["worktree", "add", "-q", "-b", branch, folder.path], in: repo)
        return (repo, folder)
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

    func testRemovalPrunableIsBlocked() {
        XCTAssertEqual(WorktreeActions.removal(for: details(prunable: true)), .blocked(reason: "Folder is gone"))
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
        let refused = await WorktreeActions.remove(skipped)
        XCTAssertFalse(refused)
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
        let found = await WorktreeActions.details(repoName: "app", repo: repo, worktree: Worktree(path: folder.path, branch: "wip"))
        let removed = await WorktreeActions.remove(found)
        XCTAssertTrue(removed)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
    }

    func testRemoveWithChangesUsesForceAndKeepsBranch() async throws {
        let (repo, folder) = try makeWorktree()
        try "x".write(to: folder.appendingPathComponent("new.txt"), atomically: true, encoding: .utf8)
        let found = await WorktreeActions.details(repoName: "app", repo: repo, worktree: Worktree(path: folder.path, branch: "wip"))
        XCTAssertEqual(WorktreeActions.removal(for: found), .withChanges)
        let removed = await WorktreeActions.remove(found)
        XCTAssertTrue(removed)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
        XCTAssertTrue(try sandbox.git(["branch", "--list", "wip"], in: repo).contains("wip"))
    }

    func testRemoveRefusesBlockedWorktree() async throws {
        let (repo, folder) = try makeWorktree()
        let found = await WorktreeActions.details(repoName: "app", repo: repo, worktree: Worktree(path: folder.path, branch: "wip", locked: "keep"))
        let removed = await WorktreeActions.remove(found)
        XCTAssertFalse(removed)
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.path))
    }

    private func prunableWorktree(_ name: String) throws -> (repo: URL, details: WorktreeDetails) {
        try sandbox.makeRemote(name, commits: 2)
        let repo = try sandbox.clone(name)
        let folder = sandbox.root.appendingPathComponent("gone-\(name)")
        try sandbox.git(["worktree", "add", "-q", "-b", "wip", folder.path], in: repo)
        try FileManager.default.removeItem(at: folder)
        let entry = Worktree(path: folder.path, branch: "wip", prunable: true)
        return (repo, WorktreeDetails(repoName: name, repoPath: repo.path, worktree: entry, changes: [], ignoredCount: 0, firstIgnored: nil, hasSubmodules: false, headIsKept: true, lastCommit: nil, driveConnected: true, readError: nil))
    }

    private func with(driveConnected: Bool, _ source: WorktreeDetails) -> WorktreeDetails {
        WorktreeDetails(repoName: source.repoName, repoPath: source.repoPath, worktree: source.worktree, changes: source.changes, ignoredCount: source.ignoredCount, firstIgnored: source.firstIgnored, hasSubmodules: source.hasSubmodules, headIsKept: source.headIsKept, lastCommit: source.lastCommit, driveConnected: driveConnected, readError: source.readError)
    }

    func testCleanUpStaleSkipsDisconnectedDrive() async throws {
        let connected = try prunableWorktree("one")
        let away = try prunableWorktree("two")
        let count = await WorktreeActions.cleanUpStale([connected.details, with(driveConnected: false, away.details)])
        XCTAssertEqual(count, 1)
        let first = await SyncEngine.worktrees(in: connected.repo)
        let second = await SyncEngine.worktrees(in: away.repo)
        XCTAssertEqual(first.count, 1)
        XCTAssertEqual(second.count, 2)
    }

    func testCleanUpStaleSkipsRepoWithMixedDrives() async throws {
        try sandbox.makeRemote("mixed", commits: 2)
        let repo = try sandbox.clone("mixed")
        var entries: [WorktreeDetails] = []
        for (name, connected) in [("here", true), ("away", false)] {
            let folder = sandbox.root.appendingPathComponent("gone-\(name)")
            try sandbox.git(["worktree", "add", "-q", "-b", name, folder.path], in: repo)
            try FileManager.default.removeItem(at: folder)
            entries.append(WorktreeDetails(repoName: "mixed", repoPath: repo.path, worktree: Worktree(path: folder.path, branch: name, prunable: true), changes: [], ignoredCount: 0, firstIgnored: nil, hasSubmodules: false, headIsKept: true, lastCommit: nil, driveConnected: connected, readError: nil))
        }
        let count = await WorktreeActions.cleanUpStale(entries)
        XCTAssertEqual(count, 0)
        let remaining = await SyncEngine.worktrees(in: repo)
        XCTAssertEqual(remaining.count, 3)
    }
}
