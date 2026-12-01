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

    func testRemovalOfAnAbsentFolderSaysWhichKind() {
        XCTAssertEqual(WorktreeActions.removal(for: details(prunable: true)), .absent(.folderGone))
        XCTAssertEqual(WorktreeActions.removal(for: details(prunable: true, driveConnected: false)), .absent(.driveNotConnected(drive: nil)))
        XCTAssertEqual(WorktreeActions.removal(for: details(locked: "on a stick", prunable: true, driveConnected: false)), .absent(.driveNotConnected(drive: nil)))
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

    private func prunableWorktree(_ name: String) throws -> (repo: URL, details: WorktreeDetails) {
        try sandbox.makeRemote(name, commits: 2)
        let repo = try sandbox.clone(name)
        let folder = sandbox.root.appendingPathComponent("gone-\(name)")
        try sandbox.git(["worktree", "add", "-q", "-b", "wip", folder.path], in: repo)
        try FileManager.default.removeItem(at: folder)
        let entry = Worktree(path: gitPath(folder), branch: "wip", prunable: true)
        return (repo, WorktreeDetails(repoName: name, repoPath: repo.path, worktree: entry, changes: [], ignoredCount: 0, firstIgnored: nil, hasSubmodules: false, headIsKept: true, lastCommit: nil, driveConnected: true, readError: nil))
    }

    // The path as git lists it, with the temporary folder's symlinks resolved.
    private func gitPath(_ folder: URL) -> String {
        guard let parent = realpath(folder.deletingLastPathComponent().path, nil) else { return folder.path }
        defer { free(parent) }
        return String(cString: parent) + "/" + folder.lastPathComponent
    }

    private func with(driveConnected: Bool, _ source: WorktreeDetails) -> WorktreeDetails {
        WorktreeDetails(repoName: source.repoName, repoPath: source.repoPath, worktree: source.worktree, changes: source.changes, ignoredCount: source.ignoredCount, firstIgnored: source.firstIgnored, hasSubmodules: source.hasSubmodules, headIsKept: source.headIsKept, lastCommit: source.lastCommit, driveConnected: driveConnected, readError: source.readError)
    }

    func testCleanUpStaleSkipsDisconnectedDrive() async throws {
        let connected = try prunableWorktree("one")
        let away = try prunableWorktree("two")
        let awayPath = away.details.worktree.path
        let count = await WorktreeActions.cleanUpStale([connected.details, with(driveConnected: false, away.details)]) {
            URL(fileURLWithPath: $0).lastPathComponent != URL(fileURLWithPath: awayPath).lastPathComponent
        }
        XCTAssertEqual(count, 1)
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
            entries.append(WorktreeDetails(repoName: "mixed", repoPath: repo.path, worktree: Worktree(path: gitPath(folder), branch: name, prunable: true), changes: [], ignoredCount: 0, firstIgnored: nil, hasSubmodules: false, headIsKept: true, lastCommit: nil, driveConnected: connected, readError: nil))
        }
        let count = await WorktreeActions.cleanUpStale(entries) { !$0.hasSuffix("gone-away") }
        XCTAssertEqual(count, 1)
        let remaining = await SyncEngine.worktrees(in: repo)
        XCTAssertEqual(remaining.map(\.branch).sorted(), ["away", "main"])
    }

    func testCleanUpStaleSkipsAnEntryWhoseDriveWentAwayAfterTheListing() async throws {
        let stale = try prunableWorktree("late")
        XCTAssertTrue(stale.details.driveConnected)

        let count = await WorktreeActions.cleanUpStale([stale.details]) { _ in false }

        XCTAssertEqual(count, 0)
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
            changes: [], ignoredCount: 0, firstIgnored: nil, hasSubmodules: false, headIsKept: true, lastCommit: nil, driveConnected: true, readError: nil
        )

        let count = await WorktreeActions.cleanUpStale([stale.details, lockedEntry]) { _ in true }

        XCTAssertEqual(count, 1)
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

        XCTAssertEqual(result, .removed)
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
        XCTAssertNotEqual(refused, .removed)
        let cleared = await WorktreeActions.cleanUpStale(world.all)

        XCTAssertEqual(cleared, 1)
        let remaining = await branches(world.repo)
        XCTAssertEqual(remaining, ["feature/here", "main", "old/experiment"])
        XCTAssertEqual(WorktreeListing.staleCount(world.all), 1)
    }

    // A drive unplugged after the listing was read still shows as connected there, so the cleanup checks the drives again itself.
    func testTheTabsCleanupNeverPrunesAMissingDriveEvenWhenTheListingSaysItIsConnected() async throws {
        let world = try await goneAndAway()
        let outOfDate = world.all.map { with(driveConnected: true, $0) }

        let cleared = await WorktreeActions.cleanUpStale(outOfDate) { _ in true }

        XCTAssertEqual(cleared, 1)
        let remaining = await branches(world.repo)
        XCTAssertEqual(remaining, ["feature/here", "main", "old/experiment"])
    }

    func testClearEntryLeavesAFolderThatCameBack() async throws {
        let world = try await goneAndAway()
        let gone = try world.entry("feature/gone")
        let folder = URL(fileURLWithPath: gone.worktree.path)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try "keep".write(to: folder.appendingPathComponent("notes.txt"), atomically: true, encoding: .utf8)

        let result = await WorktreeActions.clearEntry(gone)

        XCTAssertNotEqual(result, .removed)
        XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent("notes.txt"), encoding: .utf8), "keep")
        let remaining = await branches(world.repo)
        XCTAssertEqual(remaining, ["feature/gone", "feature/here", "main", "old/experiment"])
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
}
