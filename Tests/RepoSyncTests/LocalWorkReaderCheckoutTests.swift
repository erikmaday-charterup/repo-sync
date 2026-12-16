import XCTest
@testable import RepoSync

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func increment() { lock.withLock { count += 1 } }
}

@MainActor
final class LocalWorkReaderCheckoutTests: XCTestCase {
    private var world: SandboxWorld!
    private var clone: URL!

    override func setUp() async throws {
        try await super.setUp()
        world = try SandboxWorld()
        try world.makeOrigin("acme-web", "api")
        clone = try world.clone("acme-web", "api", into: "Code")
    }

    override func tearDown() async throws {
        await world?.cleanup()
        world = nil
        try await super.tearDown()
    }

    private func work(
        inspect: @escaping @Sendable (String) -> Bool = { _ in true },
        modified: @escaping @Sendable (String) -> Date? = { LocalWorkReader.modificationDate($0) }
    ) async -> LocalWork {
        let entry = await SyncEngine.live(RepoRef(name: "api", url: clone, owner: "acme-web", folder: clone.deletingLastPathComponent().path))
        return await LocalWorkReader.checkoutWork(repoName: "api", repo: clone, entry: entry, stashes: await Stashes.list(in: clone), inspect: inspect, modified: modified)
    }

    func testAFailedWorktreeListingIsToldApartFromAnEmptyOne() async throws {
        let notARepo = try world.folder("Elsewhere/plain")
        let ref = { (url: URL) in RepoRef(name: url.lastPathComponent, url: url, owner: "acme-web", folder: url.deletingLastPathComponent().path) }
        let listed = await SyncEngine.live(ref(clone))
        let unlisted = await SyncEngine.live(ref(notARepo))
        XCTAssertEqual([listed.worktreesListed, unlisted.worktreesListed], [true, false])
        XCTAssertEqual(listed.worktrees, [])
    }

    func testTheLastCommitIsTheCheckedOutBranchsAndAnEmptyRepoHasNone() async throws {
        try write("x", to: "notes.txt", in: clone)
        try world.git(["add", "."], in: clone)
        try world.git(["-c", "user.name=Jo", "-c", "user.email=jo@example.com", "commit", "-q", "-m", "notes"], in: clone)
        let shown = try world.git(["log", "-1", "--format=%ct"], in: clone)
        let head = try world.git(["rev-parse", "HEAD"], in: clone).trimmingCharacters(in: .whitespacesAndNewlines)
        let found = await SyncEngine.lastCommit(head, in: clone)
        XCTAssertEqual(found?.timeIntervalSince1970, TimeInterval(shown.trimmingCharacters(in: .whitespacesAndNewlines)))
        let none = await SyncEngine.lastCommit(nil, in: clone)
        let unborn = await SyncEngine.lastCommit(String(repeating: "0", count: 40), in: clone)
        XCTAssertEqual([none, unborn], [nil, nil])
    }

    private func write(_ text: String, to name: String, in folder: URL) throws {
        try text.write(to: folder.appendingPathComponent(name), atomically: true, encoding: .utf8)
    }

    func testChangedAndUntrackedFilesAreCountedAndIgnoredFilesAreNot() async throws {
        try write("build/\n", to: ".gitignore", in: clone)
        try world.git(["add", ".gitignore"], in: clone); try world.git(["commit", "-m", "ignore"], in: clone)
        try FileManager.default.createDirectory(at: clone.appendingPathComponent("build"), withIntermediateDirectories: true)
        try write("x", to: "build/out.txt", in: clone)
        try write("x", to: "new.txt", in: clone)
        try write("build/\n# edited\n", to: ".gitignore", in: clone)
        let found = await work()
        XCTAssertEqual(found.items.map(\.kind), [.uncommitted(2)])
        XCTAssertEqual(found.items[0].branch, "main")
        XCTAssertEqual(found.items[0].folder, clone.path)
        XCTAssertNil(found.items[0].worktreeName)
        XCTAssertNotNil(found.items[0].lastTouched)
    }

    func testALinkedWorktreeIsReadOnlyInsideTheChosenFolders() async throws {
        let inside = try world.folder("Code").appendingPathComponent("api-login")
        let outside = try world.folder("Elsewhere").appendingPathComponent("api-cache")
        try world.git(["worktree", "add", "-b", "feature/login-form", inside.path], in: clone)
        try world.git(["worktree", "add", "-b", "spike/new-cache", outside.path], in: clone)
        for folder in [inside, outside] { try write("x", to: "new.txt", in: folder) }
        let code = try world.folder("Code").path
        let found = await work(inspect: { FolderScope.contains(code, $0) })
        XCTAssertEqual(found.items.map(\.worktreeName), ["api-login"])
        XCTAssertEqual(found.items.map(\.branch), ["feature/login-form"])
        XCTAssertEqual(found.failures, [])
    }

    func testTheAgeReadStopsAtTheFileLimit() async throws {
        for index in 0..<250 { try write("x", to: "file-\(index).txt", in: clone) }
        let asked = Counter()
        let found = await work(modified: { _ in asked.increment(); return Date(timeIntervalSince1970: 1_797_000_000) })
        XCTAssertEqual(found.items.map(\.kind), [.uncommitted(250)])
        XCTAssertEqual(asked.value, LocalWorkReader.ageFileLimit)
    }

    func testDetachedCommitsNothingKeepsAreListedAndKeptOnesAreNot() async throws {
        try world.git(["switch", "--detach"], in: clone)
        let kept = await work()
        XCTAssertEqual(kept.items, [])
        XCTAssertEqual(kept.failures, [])
        try world.git(["commit", "--allow-empty", "-m", "one"], in: clone)
        try world.git(["commit", "--allow-empty", "-m", "two"], in: clone)
        let listed = await work()
        XCTAssertEqual(listed.items.map(\.kind), [.detached(2)])
        XCTAssertNil(listed.items[0].branch)
        XCTAssertNotNil(listed.items[0].lastTouched)
        try world.git(["tag", "keep"], in: clone)
        let tagged = await work()
        XCTAssertEqual(tagged.items, [])
    }

    private func isDetached(_ item: LocalWorkItem) -> Bool {
        if case .detached = item.kind { return true } else { return false }
    }

    // The first commit replays cleanly and the second conflicts, so the rebase stops on a commit no branch keeps.
    private func commitTwoThenConflict(in folder: URL) throws {
        try write("x", to: "b.txt", in: folder)
        try world.git(["add", "b.txt"], in: folder); try world.git(["commit", "-m", "clean side"], in: folder)
        try write("a", to: "a.txt", in: folder)
        try world.git(["add", "a.txt"], in: folder); try world.git(["commit", "-m", "conflicting side"], in: folder)
    }

    private func commitConflictOnMain() throws {
        try write("b", to: "a.txt", in: clone)
        try world.git(["add", "a.txt"], in: clone); try world.git(["commit", "-m", "main side"], in: clone)
    }

    func testARebaseInProgressAddsNoDetachedRow() async throws {
        try world.git(["switch", "-c", "feature/login-form"], in: clone)
        try commitTwoThenConflict(in: clone)
        try world.git(["switch", "main"], in: clone)
        try commitConflictOnMain()
        try world.git(["switch", "feature/login-form"], in: clone)
        _ = try? world.git(["rebase", "main"], in: clone)
        XCTAssertTrue(FileManager.default.fileExists(atPath: clone.path + "/.git/rebase-merge"))
        let found = await work()
        XCTAssertFalse(found.items.contains(where: isDetached))
    }

    func testAMidRebaseLinkedWorktreeAddsNoDetachedRowEvenWhenItsFolderIsNotRead() async throws {
        let tree = try world.folder("Elsewhere").appendingPathComponent("api-rebase")
        try world.git(["worktree", "add", "-b", "feature/login-form", tree.path], in: clone)
        try commitTwoThenConflict(in: tree)
        try commitConflictOnMain()
        _ = try? world.git(["rebase", "main"], in: tree)
        XCTAssertTrue(FileManager.default.fileExists(atPath: tree.path + "/.git"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: clone.path + "/.git/worktrees/api-rebase/rebase-merge"))
        let found = await work(inspect: { _ in false })
        XCTAssertEqual(found.items, [])
        XCTAssertEqual(found.failures, [])
    }

    func testDetachedCommitsStayListedDuringAConflictingCherryPick() async throws {
        try world.git(["switch", "-c", "feature/login-form"], in: clone)
        try write("a", to: "a.txt", in: clone)
        try world.git(["add", "a.txt"], in: clone); try world.git(["commit", "-m", "branch side"], in: clone)
        try world.git(["switch", "--detach", "main"], in: clone)
        try commitConflictOnMain()
        try world.git(["commit", "--allow-empty", "-m", "loose"], in: clone)
        _ = try? world.git(["cherry-pick", "feature/login-form"], in: clone)
        XCTAssertTrue(FileManager.default.fileExists(atPath: clone.path + "/.git/CHERRY_PICK_HEAD"))
        let found = await work()
        XCTAssertEqual(found.items.filter(isDetached).map(\.kind), [.detached(2)])
    }

    func testARebaseOfADetachedCheckoutStoppedMidwayIsStillListed() async throws {
        try world.git(["switch", "-c", "feature/login-form"], in: clone)
        try commitConflictOnMain()
        try world.git(["switch", "--detach", "main"], in: clone)
        try commitTwoThenConflict(in: clone)
        _ = try? world.git(["rebase", "feature/login-form"], in: clone)
        XCTAssertTrue(FileManager.default.fileExists(atPath: clone.path + "/.git/rebase-merge"))
        let found = await work()
        // The replayed copy of the first commit plus the two original commits.
        XCTAssertEqual(found.items.filter(isDetached).map(\.kind), [.detached(3)])
    }

    func testADetachedLinkedWorktreeIsListedWithoutReadingItsFolder() async throws {
        let tree = try world.folder("Elsewhere").appendingPathComponent("api-detached")
        try world.git(["worktree", "add", "--detach", tree.path], in: clone)
        try world.git(["commit", "--allow-empty", "-m", "loose"], in: tree)
        try write("x", to: "new.txt", in: tree)
        let found = await work(inspect: { _ in false })
        XCTAssertEqual(found.items.map(\.kind), [.detached(1)])
        XCTAssertEqual(found.items.first?.worktreeName, "api-detached")
    }

    func testARebaseOfADetachedCheckoutStoppedBeforeAnyCommitStillCountsTheOriginalCommits() async throws {
        try world.git(["switch", "-c", "feature/login-form"], in: clone)
        try commitConflictOnMain()
        try world.git(["switch", "--detach", "main"], in: clone)
        try write("a", to: "a.txt", in: clone)
        try world.git(["add", "a.txt"], in: clone); try world.git(["commit", "-m", "conflicting side"], in: clone)
        try world.git(["commit", "--allow-empty", "-m", "loose"], in: clone)
        _ = try? world.git(["rebase", "feature/login-form"], in: clone)
        XCTAssertTrue(FileManager.default.fileExists(atPath: clone.path + "/.git/rebase-merge"))
        let head = try world.git(["rev-parse", "HEAD"], in: clone)
        let onto = try world.git(["rev-parse", "feature/login-form"], in: clone)
        XCTAssertEqual(head, onto)
        let found = await work()
        XCTAssertEqual(found.items.filter(isDetached).map(\.kind), [.detached(2)])
    }

    func testABisectOfADetachedCheckoutCountsTheCommitsItStartedFrom() async throws {
        try world.git(["switch", "--detach", "main"], in: clone)
        try world.git(["commit", "--allow-empty", "-m", "one"], in: clone)
        try world.git(["commit", "--allow-empty", "-m", "two"], in: clone)
        try world.git(["commit", "--allow-empty", "-m", "three"], in: clone)
        try world.git(["bisect", "start", "HEAD", "main"], in: clone)
        XCTAssertTrue(FileManager.default.fileExists(atPath: clone.path + "/.git/BISECT_START"))
        let found = await work()
        XCTAssertEqual(found.items.filter(isDetached).map(\.kind), [.detached(3)])
    }

    func testAMidRebaseLinkedWorktreeMadeWithRelativePathsAddsNoDetachedRow() async throws {
        let tree = try world.folder("Elsewhere").appendingPathComponent("api-rebase")
        try world.git(["worktree", "add", "--relative-paths", "-b", "feature/login-form", tree.path], in: clone)
        try commitTwoThenConflict(in: tree)
        try commitConflictOnMain()
        _ = try? world.git(["rebase", "main"], in: tree)
        let admin = clone.path + "/.git/worktrees/api-rebase"
        XCTAssertTrue(FileManager.default.fileExists(atPath: admin + "/rebase-merge"))
        let pointer = try String(contentsOfFile: admin + "/gitdir", encoding: .utf8)
        XCTAssertFalse(pointer.hasPrefix("/"))
        let found = await work(inspect: { _ in false })
        XCTAssertFalse(found.items.contains(where: isDetached))
        XCTAssertEqual(found.failures, [])
    }

    private func unmatchedDetachedCheckout(head: String) throws -> RepoLive {
        let path = try world.folder("Elsewhere").appendingPathComponent("api-unknown").path
        let tree = Worktree(path: path, branch: BackToMainItem.detachedLabel, head: head)
        return RepoLive(name: "api", path: clone.path, branch: "main", defaultBranch: "main", worktrees: [tree])
    }

    func testADetachedCheckoutWhoseGitFolderIsNotFoundAndWhoseHeadIsKeptIsAFailure() async throws {
        let entry = try unmatchedDetachedCheckout(head: try world.git(["rev-parse", "main"], in: clone))
        let found = await LocalWorkReader.checkoutWork(repoName: "api", repo: clone, entry: entry, stashes: await Stashes.list(in: clone), inspect: { _ in false })
        XCTAssertEqual(found.items, [])
        XCTAssertEqual(found.failures.map(\.part), [.worktrees])
        XCTAssertEqual(found.failures.map(\.reason), [LocalWorkCopy.gitFolderUnread])
    }

    func testADetachedCheckoutWhoseGitFolderIsNotFoundStillListsCommitsNothingKeeps() async throws {
        let loose = try world.git(["commit-tree", "HEAD^{tree}", "-p", "HEAD", "-m", "loose"], in: clone)
        let entry = try unmatchedDetachedCheckout(head: loose)
        let found = await LocalWorkReader.checkoutWork(repoName: "api", repo: clone, entry: entry, stashes: await Stashes.list(in: clone), inspect: { _ in false })
        XCTAssertEqual(found.items.map(\.kind), [.detached(1)])
        XCTAssertEqual(found.failures, [])
    }

    func testOnlyAnASCIICommitIDOfAnAllowedLengthIsAccepted() {
        let ascii = String(repeating: "a1B2", count: 10)
        XCTAssertTrue(LocalWorkReader.isCommitID(ascii))
        XCTAssertTrue(LocalWorkReader.isCommitID(String(repeating: "f", count: 64)))
        XCTAssertFalse(LocalWorkReader.isCommitID(String(repeating: "\u{FF41}", count: 40)))
        XCTAssertFalse(LocalWorkReader.isCommitID("-" + String(repeating: "a", count: 39)))
        XCTAssertFalse(LocalWorkReader.isCommitID(""))
        XCTAssertFalse(LocalWorkReader.isCommitID(String(repeating: "a", count: 39)))
    }

    func testADetachedLinkedWorktreeWithNoHeadIsAFailure() async throws {
        let tree = Worktree(path: try world.folder("Elsewhere").appendingPathComponent("api-detached").path, branch: BackToMainItem.detachedLabel, head: "")
        let entry = RepoLive(name: "api", path: clone.path, branch: "main", defaultBranch: "main", worktrees: [tree])
        let found = await LocalWorkReader.checkoutWork(repoName: "api", repo: clone, entry: entry, stashes: await Stashes.list(in: clone), inspect: { _ in false })
        XCTAssertEqual(found.items, [])
        XCTAssertEqual(found.failures.map(\.part), [.worktrees])
    }

    func testEveryStashIsCountedAndDatedByTheOldest() async throws {
        try write("x", to: "one.txt", in: clone)
        try world.git(["stash", "push", "--include-untracked", "-m", "mine"], in: clone)
        try write("x", to: "two.txt", in: clone)
        try world.git(["stash", "push", "--include-untracked", "-m", BackToMainRunner.stashMessage(branch: "main", head: "abc1234")], in: clone)
        let found = await work()
        XCTAssertEqual(found.items.map(\.kind), [.stashes(2)])
        XCTAssertNil(found.items[0].branch)
        XCTAssertNotNil(found.items[0].lastTouched)
    }

    func testARepoWithNoCommitsHasNoRowsAndNoFailures() async throws {
        let empty = try world.folder("Code/fresh")
        try world.git(["init", "-b", "main"], in: empty)
        let entry = await SyncEngine.live(RepoRef(name: "fresh", url: empty, owner: "acme-web", folder: empty.deletingLastPathComponent().path))
        let listing = await LocalBranches.list(in: empty)
        let found = await LocalWorkReader.read(
            repoName: "fresh", repo: empty, entry: entry, listing: listing, stashes: await Stashes.list(in: empty), proofs: [:], inspect: { _ in true }
        )
        XCTAssertEqual(found, LocalWork())
    }

    func testUnlistedWorktreesAreAFailureNeverADetachedCheckout() async throws {
        let entry = RepoLive(name: "api", path: clone.path, branch: "detached", defaultBranch: "main", worktrees: [], worktreesListed: false)
        let found = await LocalWorkReader.checkoutWork(repoName: "api", repo: clone, entry: entry, stashes: await Stashes.list(in: clone), inspect: { _ in true })
        XCTAssertEqual(found.items, [])
        XCTAssertEqual(found.failures.map(\.part), [.worktrees])
    }

    func testAFolderThatIsGoneIsAFailureForEachPartThatCouldNotBeRead() async throws {
        let gone = try world.folder("Code").appendingPathComponent("vanished")
        let entry = RepoLive(name: "vanished", path: gone.path, branch: "main", defaultBranch: "main", worktrees: [], worktreesListed: true)
        let found = await LocalWorkReader.checkoutWork(repoName: "vanished", repo: gone, entry: entry, stashes: await Stashes.list(in: gone), inspect: { _ in true })
        XCTAssertEqual(found.items, [])
        XCTAssertEqual(Set(found.failures.map(\.part)), [.uncommittedFiles, .stashes])
    }
}
