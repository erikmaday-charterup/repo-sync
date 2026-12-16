import XCTest
@testable import RepoSync

final class CleanUpReaderTests: XCTestCase {
    private var sandbox: TestRepos!
    private var repo: URL!
    private var unreadable: [URL] = []
    private let defaultRef = "refs/remotes/origin/main"

    // A day and more after every commit and branch the tests make.
    private var later: Date { Date().addingTimeInterval(2 * CleanUpRules.recentWithin) }

    override func setUpWithError() throws {
        sandbox = try TestRepos.makeSandbox()
        try sandbox.makeRemote("api", commits: 2)
        repo = try sandbox.clone("api")
    }

    override func tearDown() {
        for item in unreadable { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: item.path) }
        sandbox.cleanup()
    }

    // MARK: Building

    @discardableResult
    private func git(_ arguments: String..., in folder: URL? = nil) throws -> String {
        try sandbox.git(arguments, in: folder ?? repo)
    }

    private func commit(_ file: String, _ text: String = "text\n", in folder: URL? = nil) throws {
        let folder = folder ?? repo!
        try text.write(to: folder.appendingPathComponent(file), atomically: true, encoding: .utf8)
        try git("add", "--", file, in: folder)
        try git("commit", "-q", "-m", "Add \(file)", in: folder)
    }

    private func tip(_ branch: String) throws -> String {
        try git("rev-parse", "refs/heads/\(branch)")
    }

    // Cut from main with one commit for each file, then back on main.
    @discardableResult
    private func makeBranch(_ name: String, files: [String] = []) throws -> String {
        try git("switch", "-q", "--no-track", "-c", name, "origin/main")
        for file in files { try commit(file) }
        try git("switch", "-q", "main")
        return try tip(name)
    }

    private func mergeIntoMain(_ name: String) throws {
        try git("merge", "-q", "--no-ff", "-m", "Merge \(name)", name)
        try git("push", "-q", "origin", "main")
    }

    private func squashIntoMain(_ name: String) throws {
        try git("merge", "-q", "--squash", name)
        try git("commit", "-q", "-m", "Squash \(name)")
        try git("push", "-q", "origin", "main")
    }

    private func push(_ name: String) throws {
        try git("push", "-q", "-u", "origin", name)
    }

    private func deleteOnOrigin(_ name: String) throws {
        try git("push", "-q", "origin", "--delete", name)
        try git("fetch", "-q", "--prune")
    }

    private func addWorktree(_ name: String, files: [String] = []) throws -> URL {
        try makeBranch(name, files: files)
        let folder = sandbox.root.appendingPathComponent("api-" + name.replacingOccurrences(of: "/", with: "-"))
        try git("worktree", "add", "-q", folder.path, name)
        return folder
    }

    private func checks(
        _ branch: String, _ pulls: [(number: Int, state: PullRequestRef.State, base: String, containsTip: Bool)], askedAs: String? = nil, head: String? = nil
    ) throws -> [String: BranchCheck] {
        let tip = try tip(branch)
        let found = pulls.map {
            BranchCheck.Pull(ref: PullRequestRef(number: $0.number, headSHA: head ?? tip, state: $0.state, base: $0.base), containsTip: $0.containsTip)
        }
        return [BranchCheckCache.key(repoPath: repo.path, branch: branch): BranchCheck(tip: tip, askedAs: askedAs ?? branch, wasGone: true, checked: Date(), pulls: found)]
    }

    // MARK: Reading

    private func details(_ entry: RepoLive, inspect: (String) -> Bool = { _ in true }, probe: FolderProbe = .live) async -> [WorktreeDetails] {
        var details: [WorktreeDetails] = []
        for tree in entry.worktrees {
            details.append(await WorktreeActions.details(
                repoName: "api", repo: repo, worktree: tree, others: entry.worktrees, inspect: inspect(tree.path), probe: probe
            ))
        }
        return details
    }

    private func items(_ entry: RepoLive, inspect: (String) -> Bool) async -> [CleanUpItem] {
        await items(entry, details: await details(entry, inspect: inspect))
    }

    private func items(
        _ entry: RepoLive, branches: [LocalBranch]? = nil, details: [WorktreeDetails], stashed: Set<String> = [], checks: [String: BranchCheck] = [:],
        failed: [String: String] = [:], reach: GitHubReach = .reachable, same: SameChangesCache = SameChangesCache(),
        memory: CleanUpMemory = CleanUpMemory(), limit: ReadLimit = ReadLimit(8), now: Date? = nil
    ) async -> [CleanUpItem] {
        var found = branches ?? []
        if branches == nil, case .listed(let listed) = await LocalBranches.list(in: repo) { found = listed }
        return await CleanUpReader.items(
            repo: RepoRef(name: "api", url: repo, owner: "test-org", folder: sandbox.folder.path), entry: entry, branches: found, worktrees: details,
            stashed: stashed, checks: checks, failedTips: failed, reach: reach, same: same, memory: memory, limit: limit, now: now ?? later
        )
    }

    private func live(worktreesListed: Bool = true) async -> RepoLive {
        var entry = await SyncEngine.live(RepoRef(name: "api", url: repo, owner: "test-org", folder: sandbox.folder.path))
        entry.worktreesListed = entry.worktreesListed && worktreesListed
        return entry
    }

    private func items(
        stashed: Set<String> = [], checks: [String: BranchCheck] = [:], failed: [String: String] = [:], reach: GitHubReach = .reachable,
        same: SameChangesCache = SameChangesCache(), memory: CleanUpMemory = CleanUpMemory(),
        inspect: Bool = true, probe: FolderProbe = .live, now: Date? = nil, worktreesListed: Bool = true
    ) async throws -> [CleanUpItem] {
        let entry = await live(worktreesListed: worktreesListed)
        let details = await details(entry, inspect: { _ in inspect }, probe: probe)
        return await items(entry, details: details, stashed: stashed, checks: checks, failed: failed, reach: reach, same: same, memory: memory, now: now)
    }

    private func only(_ items: [CleanUpItem], file: StaticString = #filePath, line: UInt = #line) throws -> CleanUpItem {
        XCTAssertEqual(items.count, 1, "\(items.map { ($0.branch, $0.reason) })", file: file, line: line)
        return try XCTUnwrap(items.first, file: file, line: line)
    }

    // MARK: Merged

    func testABranchMergedWithAMergeCommit() async throws {
        let tip = try makeBranch("fix/rate-limits", files: ["a.txt"])
        try mergeIntoMain("fix/rate-limits")
        let item = try only(await items(checks: try checks("fix/rate-limits", [])))
        XCTAssertEqual(item.reason, .mergedInto("main"))
        XCTAssertEqual(item.tip, tip)
        XCTAssertEqual(item.repoName, "api")
        XCTAssertEqual(item.repoPath, repo.path)
        XCTAssertNil(item.tracking)
        XCTAssertNil(item.folder)
        XCTAssertEqual([item.unmergedCommits, item.onlyHereCommits], [0, 0])
        XCTAssertTrue(item.startsTicked, "it was never pushed")

        let named = try only(await items(checks: try checks("fix/rate-limits", [(412, .merged, "main", true)])))
        XCTAssertEqual(named.reason, .mergedInPullRequest(412))
        let open = try only(await items(checks: try checks("fix/rate-limits", [(412, .merged, "main", true), (420, .open, "main", false)])))
        XCTAssertEqual(open.reason, .openPullRequest(420))
    }

    func testWithoutAnAnswerGitsProofStillShowsButNothingStartsTicked() async throws {
        let tip = try makeBranch("fix/rate-limits", files: ["a.txt"])
        try mergeIntoMain("fix/rate-limits")
        let key = BranchCheckCache.key(repoPath: repo.path, branch: "fix/rate-limits")
        for failed in [[:], [key: tip]] {
            let item = try only(await items(failed: failed))
            XCTAssertEqual(item.reason, .mergedInto("main"))
            XCTAssertFalse(item.startsTicked)
        }
    }

    func testASingleCommitSquashIsKnownByItsChanges() async throws {
        try makeBranch("fix/rate-limits", files: ["a.txt"])
        try squashIntoMain("fix/rate-limits")
        let item = try only(await items(checks: try checks("fix/rate-limits", [])))
        XCTAssertEqual(item.reason, .sameChanges("main"))
        XCTAssertFalse(item.startsTicked)
        XCTAssertEqual(item.unmergedCommits, 0)
        XCTAssertEqual(item.onlyHereCommits, 1, "the commit itself is still on no remote")
        let unasked = try only(await items())
        XCTAssertEqual(unasked.reason, .sameChanges("main"))
    }

    func testASquashOfTwoCommitsNeedsItsPullRequest() async throws {
        let tip = try makeBranch("feature/login-form", files: ["a.txt", "b.txt"])
        try squashIntoMain("feature/login-form")
        let unasked = try only(await items())
        XCTAssertEqual(unasked.reason, .notAskedYet)
        XCTAssertEqual([unasked.unmergedCommits, unasked.onlyHereCommits], [2, 2])
        let merged = try only(await items(checks: try checks("feature/login-form", [(98, .merged, "main", true)])))
        XCTAssertEqual(merged.reason, .mergedInPullRequest(98))
        XCTAssertEqual([merged.unmergedCommits, merged.onlyHereCommits], [0, 0])
        XCTAssertTrue(merged.startsTicked)
        let failed = try only(await items(failed: [BranchCheckCache.key(repoPath: repo.path, branch: "feature/login-form"): tip]))
        XCTAssertEqual(failed.reason, .onlyHere(2))
    }

    func testABranchWithItsOwnMergeCommitIsNotKnownByItsChanges() async throws {
        try makeBranch("fix/rate-limits", files: ["a.txt"])
        try makeBranch("side", files: ["b.txt"])
        try git("switch", "-q", "fix/rate-limits")
        try git("merge", "-q", "--no-ff", "--no-commit", "side")
        try "only in the merge\n".write(to: repo.appendingPathComponent("c.txt"), atomically: true, encoding: .utf8)
        try git("add", "c.txt")
        try git("commit", "-q", "-m", "Merge side")
        try git("switch", "-q", "main")
        try commit("d.txt")
        try git("cherry-pick", "side", "fix/rate-limits^1")
        try git("push", "-q", "origin", "main")
        try git("branch", "-q", "-D", "side")
        XCTAssertFalse(try git("cherry", "origin/main", "fix/rate-limits").contains("+"))

        let item = try only(await items(checks: try checks("fix/rate-limits", [])))
        XCTAssertEqual(item.reason, .onlyHere(3))
    }

    func testABranchCutTodayFromAYearOldCommitDoesNotStartTicked() async throws {
        let yearAgo = "\(Int(Date().timeIntervalSince1970) - 365 * 86_400) +0000"
        let dated = Git.environment.merging(["GIT_AUTHOR_DATE": yearAgo, "GIT_COMMITTER_DATE": yearAgo]) { _, new in new }
        _ = try TestRepos.runGit(["commit", "-q", "--allow-empty", "-m", "old"], in: repo, environment: dated)
        try git("push", "-q", "origin", "main")
        try makeBranch("fix/nav-focus")
        let answered = try checks("fix/nav-focus", [])

        let today = try only(await items(checks: answered, now: Date()))
        XCTAssertEqual(today.reason, .mergedInto("main"))
        XCTAssertFalse(today.startsTicked)
        XCTAssertEqual(try XCTUnwrap(today.lastMoved).timeIntervalSinceNow, 0, accuracy: 600)
        let nextWeek = try only(await items(checks: answered))
        XCTAssertTrue(nextWeek.startsTicked)

        try FileManager.default.removeItem(at: repo.appendingPathComponent(".git/logs/refs/heads/fix/nav-focus"))
        let unlogged = try only(await items(checks: answered, now: Date()))
        XCTAssertTrue(unlogged.startsTicked, "with no reflog its last commit says how old it is")
        XCTAssertEqual(try XCTUnwrap(unlogged.lastMoved).timeIntervalSinceNow, -365 * 86_400, accuracy: 600)
    }

    func testALongLivedBranchLevelWithMainIsListedButNotTicked() async throws {
        try makeBranch("staging", files: ["a.txt"])
        try push("staging")
        try mergeIntoMain("staging")
        let answered = try checks("staging", [])
        let item = try only(await items(checks: answered))
        XCTAssertEqual(item.reason, .mergedInto("main"))
        XCTAssertEqual(item.tracking, "refs/remotes/origin/staging")
        XCTAssertFalse(item.startsTicked)

        try git("branch", "-q", "--unset-upstream", "staging")
        let untracked = try only(await items(checks: answered))
        XCTAssertFalse(untracked.startsTicked, "origin still has a branch of its name")
    }

    func testABranchPromotedByAPullRequestIsTickedOnlyOnceGitHubNoLongerHasIt() async throws {
        try makeBranch("staging", files: ["a.txt"])
        try push("staging")
        try mergeIntoMain("staging")
        let answered = try checks("staging", [(412, .merged, "main", true)])
        let kept = try only(await items(checks: answered))
        XCTAssertEqual(kept.reason, .mergedInPullRequest(412))
        XCTAssertFalse(kept.startsTicked)
        try deleteOnOrigin("staging")
        let gone = try only(await items(checks: answered))
        XCTAssertEqual(gone.reason, .mergedInPullRequest(412))
        XCTAssertTrue(gone.startsTicked)
    }

    func testABranchTrackingMainCountsAsNeverPushed() async throws {
        try git("branch", "-q", "--track", "fix/nav-focus", "origin/main")
        let item = try only(await items(checks: try checks("fix/nav-focus", [])))
        XCTAssertEqual(item.reason, .mergedInto("main"))
        XCTAssertEqual(item.tracking, defaultRef)
        XCTAssertTrue(item.startsTicked)
    }

    func testABranchGoneOnGitHubStartsTicked() async throws {
        try makeBranch("fix/rate-limits", files: ["a.txt"])
        try push("fix/rate-limits")
        try mergeIntoMain("fix/rate-limits")
        try deleteOnOrigin("fix/rate-limits")
        let item = try only(await items(checks: try checks("fix/rate-limits", [])))
        XCTAssertEqual(item.reason, .mergedInto("main"))
        XCTAssertTrue(item.startsTicked)
    }

    // MARK: Not merged

    func testCommitsNeverPushed() async throws {
        try makeBranch("spike/new-cache", files: ["a.txt", "b.txt"])
        let item = try only(await items(checks: try checks("spike/new-cache", [])))
        XCTAssertEqual(item.reason, .onlyHere(2))
        XCTAssertEqual([item.unmergedCommits, item.onlyHereCommits], [2, 2])
        XCTAssertFalse(item.startsTicked)
    }

    func testPushedAndUnmerged() async throws {
        let tip = try makeBranch("feature/offline", files: ["a.txt", "b.txt"])
        try push("feature/offline")
        func reason(_ pulls: [(number: Int, state: PullRequestRef.State, base: String, containsTip: Bool)]) async throws -> CleanUpReason {
            try only(await items(checks: try checks("feature/offline", pulls))).reason
        }
        let item = try only(await items(checks: try checks("feature/offline", [])))
        XCTAssertEqual(item.reason, .notMerged)
        XCTAssertEqual([item.unmergedCommits, item.onlyHereCommits], [2, 0])
        let closed = try await reason([(64, .closed, "main", true)])
        XCTAssertEqual(closed, .closedUnmerged(64))
        let elsewhere = try await reason([(71, .merged, "release/2.4", true)])
        XCTAssertEqual(elsewhere, .mergedElsewhere(number: 71, base: "release/2.4", defaultBranch: "main"))
        let failed = try only(await items(failed: [BranchCheckCache.key(repoPath: repo.path, branch: "feature/offline"): tip]))
        XCTAssertEqual(failed.reason, .couldNotAsk)
        let failedBefore = try only(await items(failed: [BranchCheckCache.key(repoPath: repo.path, branch: "feature/offline"): try self.tip("main")]))
        XCTAssertEqual(failedBefore.reason, .notAskedYet, "that was about another commit")
    }

    func testACommitAfterAMergeCommitIsNotCalledMerged() async throws {
        try makeBranch("chore/typos", files: ["a.txt"])
        try mergeIntoMain("chore/typos")
        try git("switch", "-q", "chore/typos")
        try commit("b.txt")
        try git("switch", "-q", "main")
        let item = try only(await items(checks: try checks("chore/typos", [])))
        XCTAssertEqual(item.reason, .onlyHere(1))
        XCTAssertFalse(item.startsTicked)
    }

    func testCommitsAfterAMergedPullRequestAreCountedAlone() async throws {
        let merged = try makeBranch("feature/login-form", files: ["a.txt", "b.txt"])
        try squashIntoMain("feature/login-form")
        try git("switch", "-q", "feature/login-form")
        try commit("c.txt")
        try git("switch", "-q", "main")
        let item = try only(await items(checks: try checks("feature/login-form", [(98, .merged, "main", false)], head: merged)))
        XCTAssertEqual(item.reason, .onlyHere(1))
        XCTAssertEqual([item.unmergedCommits, item.onlyHereCommits], [3, 1])
    }

    func testAnAnswerForAnotherCommitOrNameCountsAsNotAsked() async throws {
        try makeBranch("feature/login-form", files: ["a.txt", "b.txt"])
        let otherName = try checks("feature/login-form", [(98, .merged, "main", true)], askedAs: "feature/old")
        let renamed = try only(await items(checks: otherName))
        XCTAssertEqual(renamed.reason, .notAskedYet)
        let old = try checks("feature/login-form", [(98, .merged, "main", true)])
        try git("switch", "-q", "feature/login-form")
        try commit("c.txt")
        try git("switch", "-q", "main")
        let moved = try only(await items(checks: old))
        XCTAssertEqual(moved.reason, .notAskedYet)
    }

    func testNothingIsReadyWithoutOriginsDefaultBranch() async throws {
        try makeBranch("fix/rate-limits", files: ["a.txt"])
        try mergeIntoMain("fix/rate-limits")
        try makeBranch("feature/login-form", files: ["b.txt"])
        try squashIntoMain("feature/login-form")
        let answers = try checks("fix/rate-limits", [(98, .merged, "main", true)]).merging(try checks("feature/login-form", [])) { first, _ in first }
        try git("symbolic-ref", "--delete", "refs/remotes/origin/HEAD")
        try git("update-ref", "-d", defaultRef)
        let found = try await items(checks: answers)
        XCTAssertEqual(found.map(\.branch), ["feature/login-form", "fix/rate-limits"])
        XCTAssertEqual(found.map(\.reason.group), [.lookFirst, .lookFirst])
        XCTAssertFalse(found.contains(where: \.startsTicked))
        XCTAssertEqual(found.map(\.unmergedCommits), [1, 1], "a count git can't give reads as one, so deleting still asks")
        XCTAssertEqual(found.map(\.isUnmergedCounted), [false, false])
        XCTAssertEqual(found.map(\.reason), [.notCompared("main"), .notCompared("main")])
        XCTAssertFalse(found.contains(where: \.canBeTicked))
    }

    func testABranchThatMovedAfterItWasListedIsJudgedByTheListedCommit() async throws {
        let tip = try makeBranch("spike/new-cache", files: ["a.txt"])
        let entry = await live()
        guard case .listed(let branches) = await LocalBranches.list(in: repo) else { return XCTFail("not listed") }
        let answered = try checks("spike/new-cache", [])
        try git("update-ref", "refs/heads/spike/new-cache", defaultRef)
        let found = await items(entry, branches: branches, details: [], checks: answered)
        let item = try only(found)
        XCTAssertEqual(item.tip, tip)
        XCTAssertEqual(item.reason, .onlyHere(1))
    }

    func testACommitCountThatCantBeReadStillWarns() async throws {
        try makeBranch("fix/rate-limits")
        let missing = String(repeating: "f", count: 40)
        let entry = await live()
        let lost = LocalBranch(name: "spike/lost", tip: missing, upstream: "", state: .none, tipDate: nil)
        let other = LocalBranch(name: "main", tip: missing, upstream: "", state: .none, tipDate: nil)
        let key = BranchCheckCache.key(repoPath: repo.path, branch: "spike/lost")
        let answered = [key: BranchCheck(tip: missing, askedAs: "spike/lost", wasGone: false, checked: Date(), pulls: [])]
        let found = await items(entry, branches: [lost, other], details: [], checks: answered)
        let item = try only(found)
        XCTAssertEqual(item.reason, .notMerged)
        XCTAssertEqual([item.unmergedCommits, item.onlyHereCommits], [1, 1])
        XCTAssertEqual([item.isUnmergedCounted, item.isOnlyHereCounted], [false, false])
    }

    // MARK: In use

    func testABranchInTheMainFolder() async throws {
        try makeBranch("fix/rate-limits")
        try git("switch", "-q", "fix/rate-limits")
        let item = try only(await items(checks: try checks("fix/rate-limits", [])))
        XCTAssertEqual(item.reason, .checkedOut)
        XCTAssertNil(item.folder)
    }

    func testABranchWithStashedChanges() async throws {
        try makeBranch("fix/rate-limits")
        let item = try only(await items(stashed: ["fix/rate-limits"], checks: try checks("fix/rate-limits", [])))
        XCTAssertEqual(item.reason, .stashed)
    }

    func testABranchInARebase() async throws {
        let folder = try addWorktree("fix/rate-limits", files: ["a.txt"])
        try sandbox.pauseRebase(in: folder)
        let found = try await items()
        let branch = try XCTUnwrap(found.first { $0.branch == "fix/rate-limits" })
        XCTAssertEqual(branch.reason, .rebasing)
        XCTAssertEqual(branch.onlyHereCommits, 2)
        XCTAssertFalse(found.contains { $0.reason.group != .inUse }, "its folder isn't offered either")
    }

    func testARebaseRecordThatCantBeReadKeepsEveryBranch() async throws {
        let folder = try addWorktree("fix/rate-limits")
        try makeBranch("fix/nav-focus")
        try git("switch", "-q", "--detach", in: folder)
        let record = repo.appendingPathComponent(".git/worktrees/api-fix-rate-limits/rebase-merge")
        try FileManager.default.createDirectory(at: record, withIntermediateDirectories: true)
        let name = record.appendingPathComponent("head-name")
        try "refs/heads/fix/rate-limits".write(to: name, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: name.path)
        unreadable.append(name)
        let found = try await items()
        XCTAssertEqual(found.map(\.branch), ["fix/nav-focus", "fix/rate-limits", nil])
        XCTAssertEqual(found.map(\.reason), [.rebaseUnknown, .rebaseUnknown, .rebaseUnknown])
    }

    // MARK: Folders

    // The temporary folder isn't proof enough on every Mac, so the probe stands in for one that is.
    private let gone = FolderProbe(
        leafError: { _ in ENOENT }, parentEntries: { _ in ["other"] }, mount: { _ in .init(isLocal: true, type: "apfs", mountedOn: "/") }
    )

    private func mergedWorktree() throws -> URL {
        let folder = try addWorktree("fix/rate-limits", files: ["a.txt"])
        try mergeIntoMain("fix/rate-limits")
        return folder
    }

    func testACleanWorktreeGoesWithItsBranch() async throws {
        let folder = try mergedWorktree()
        let item = try only(await items(checks: try checks("fix/rate-limits", [])))
        XCTAssertEqual(item.reason, .mergedInto("main"))
        XCTAssertEqual(item.folder?.worktree.folderName, folder.lastPathComponent)
        XCTAssertNil(item.missingEntry)
        XCTAssertTrue(item.startsTicked)
    }

    func testAWorktreeWithChangedFiles() async throws {
        let folder = try mergedWorktree()
        for name in ["new.txt", "a.txt"] { try "edit\n".write(to: folder.appendingPathComponent(name), atomically: true, encoding: .utf8) }
        let item = try only(await items())
        XCTAssertEqual(item.reason, .changedFiles(2))
        let unread = try only(await items(inspect: false))
        XCTAssertEqual(unread.reason, .folderNotChecked)
    }

    func testALockedWorktree() async throws {
        let folder = try mergedWorktree()
        try git("worktree", "lock", folder.path)
        let item = try only(await items())
        XCTAssertEqual(item.reason, .locked)
        try FileManager.default.removeItem(at: folder)
        let gone = try only(await items())
        XCTAssertEqual(gone.reason, .locked)
        XCTAssertNil(gone.missingEntry)
    }

    func testAWorktreeWithSubmodules() async throws {
        let folder = try mergedWorktree()
        try git("-c", "protocol.file.allow=always", "submodule", "--quiet", "add", "\(TestRepos.remoteURLPrefix)api.git", "lib", in: folder)
        try git("commit", "-q", "-m", "Add lib", in: folder)
        let item = try only(await items())
        XCTAssertEqual(item.reason, .hasSubmodules)
    }

    // git only removes such a folder when forced, so the row never offers it.
    func testAWorktreeThatKeepsASubmoduleItNoLongerUses() async throws {
        let folder = try mergedWorktree()
        try git("switch", "-q", "-c", "with-lib", in: folder)
        try git("-c", "protocol.file.allow=always", "submodule", "--quiet", "add", "\(TestRepos.remoteURLPrefix)api.git", "lib", in: folder)
        try git("commit", "-q", "-m", "Add lib", in: folder)
        try git("switch", "-q", "--recurse-submodules", "fix/rate-limits", in: folder)
        let found = try await items()
        let item = try XCTUnwrap(found.first { $0.branch == "fix/rate-limits" })
        XCTAssertEqual(item.reason, .keepsUnusedSubmodule)
        XCTAssertFalse(item.canBeTicked)
    }

    func testAWorktreeWithAnotherInsideIt() async throws {
        let folder = try mergedWorktree()
        try git("worktree", "add", "-q", "--detach", folder.appendingPathComponent("trees/fix").path, "origin/main")
        let found = try await items(inspect: false)
        XCTAssertEqual(found.map(\.branch), ["fix/rate-limits", nil])
        XCTAssertEqual(found.map(\.reason), [.holdsRepo, .folderNotChecked])
    }

    func testAWorktreeWhoseFolderIsGoneCountsAsHavingNone() async throws {
        let folder = try mergedWorktree()
        try FileManager.default.removeItem(at: folder)
        let item = try only(await items(checks: try checks("fix/rate-limits", []), probe: gone))
        XCTAssertEqual(item.reason, .mergedInto("main"))
        XCTAssertNil(item.folder)
        XCTAssertEqual(item.missingEntry?.worktree.folderName, folder.lastPathComponent)
        XCTAssertTrue(item.startsTicked)
    }

    func testAWorktreeWhoseFolderCantBeSeenKeepsItsBranch() async throws {
        let folder = try mergedWorktree()
        try FileManager.default.removeItem(at: folder)
        let refused = FolderProbe(leafError: { _ in EACCES }, parentEntries: { _ in nil }, mount: { _ in nil })
        let item = try only(await items(probe: refused))
        XCTAssertEqual(item.reason, .folderUnreadable)
        XCTAssertNotNil(item.folder)
        XCTAssertNil(item.missingEntry)
    }

    func testAWorktreeOnADriveThatIsntConnected() async throws {
        let folder = try mergedWorktree()
        let away = "/Volumes/RepoSyncTests-\(UUID().uuidString)/api-fix"
        try "\(away)/.git\n".write(
            to: repo.appendingPathComponent(".git/worktrees/\(folder.lastPathComponent)/gitdir"), atomically: true, encoding: .utf8
        )
        let item = try only(await items(probe: gone))
        XCTAssertEqual(item.reason, .driveNotConnected)
        XCTAssertEqual(item.folder?.worktree.path, away)
        XCTAssertNil(item.missingEntry)
    }

    func testABranchInTwoWorktreesIsKeptByEither() async throws {
        let first = try mergedWorktree()
        let second = sandbox.root.appendingPathComponent("api-second")
        try git("worktree", "add", "-q", "--force", second.path, "fix/rate-limits")
        for dirty in [first, second] {
            let file = dirty.appendingPathComponent("new.txt")
            try "edit\n".write(to: file, atomically: true, encoding: .utf8)
            let item = try only(await items())
            XCTAssertEqual(item.reason, .changedFiles(1))
            XCTAssertEqual(item.folder?.worktree.folderName, dirty.lastPathComponent)
            try FileManager.default.removeItem(at: file)
        }
        for inspect in [true, false] {
            let item = try only(await items(inspect: inspect))
            XCTAssertEqual(item.reason, .inSeveralFolders(2))
        }
        try FileManager.default.removeItem(at: second)
        let alone = try only(await items(probe: gone))
        XCTAssertEqual(alone.reason, .mergedInto("main"))
    }

    func testAnUncheckedFolderDoesNotHideWhatKeepsTheOther() async throws {
        _ = try mergedWorktree()
        let second = sandbox.root.appendingPathComponent("api-second")
        try git("worktree", "add", "-q", "--force", second.path, "fix/rate-limits")
        let entry = await live()
        for changed in entry.worktrees {
            try "edit\n".write(to: URL(fileURLWithPath: changed.path).appendingPathComponent("new.txt"), atomically: true, encoding: .utf8)
            let item = try only(await items(entry, inspect: { $0 == changed.path }))
            XCTAssertEqual(item.reason, .changedFiles(1))
            XCTAssertEqual(item.folder?.worktree, changed)
        }
    }

    func testAFolderOnNoBranchIsListedOnlyWhenItsCommitIsKept() async throws {
        let folder = sandbox.root.appendingPathComponent("api-look")
        try git("worktree", "add", "-q", "--detach", folder.path, "origin/main")
        let item = try only(await items())
        XCTAssertEqual(item.reason, .noBranch)
        XCTAssertNil(item.branch)
        XCTAssertEqual(item.tip, try git("rev-parse", "HEAD", in: folder))
        XCTAssertEqual(item.folder?.worktree.folderName, "api-look")
        XCTAssertNotNil(item.lastMoved)
        XCTAssertFalse(item.startsTicked)
        XCTAssertTrue(item.id.hasPrefix(repo.path) && item.id.hasSuffix("/api-look"), item.id)

        try commit("a.txt", in: folder)
        let unkept = try await items()
        XCTAssertEqual(unkept, [])
    }

    func testAFolderOnNoBranchThatIsGoneIsLeftToTheWorktreesPage() async throws {
        let folder = sandbox.root.appendingPathComponent("api-look")
        try git("worktree", "add", "-q", "--detach", folder.path, "origin/main")
        try FileManager.default.removeItem(at: folder)
        let found = try await items(probe: gone)
        XCTAssertEqual(found, [])
    }

    func testAWorktreeNobodyReadHidesItsBranch() async throws {
        _ = try mergedWorktree()
        let found = await items(await live(), details: [])
        XCTAssertEqual(found, [])
    }

    func testDetailsReadWhileTheFolderWasOnAnotherBranchCountAsUnread() async throws {
        let folder = try mergedWorktree()
        try makeBranch("fix/nav-focus")
        let before = await live()
        let details = await self.details(before)
        try git("switch", "-q", "fix/nav-focus", in: folder)
        let found = await items(await live(), details: details)
        XCTAssertEqual(found.map(\.branch), ["fix/rate-limits"])
        XCTAssertEqual(found.map(\.folder), [nil], "the folder is on the other branch now")
    }

    // MARK: What's listed

    func testLongLivedBranchesAreNeverListed() async throws {
        for name in ["develop", "master"] { try git("branch", "-q", "--no-track", name, "origin/main") }
        let found = try await items()
        XCTAssertEqual(found, [])
    }

    func testABranchNamedLikeNoBranchNeverTakesAnotherFolderAlong() async throws {
        try makeBranch(WorktreeActions.detached)
        try git("worktree", "add", "-q", "--detach", sandbox.root.appendingPathComponent("api-look").path, "origin/main")
        let item = try only(await items())
        XCTAssertNil(item.branch)
        XCTAssertEqual(item.reason, .noBranch)
    }

    func testTheDefaultBranchIsNotListedUnderAnotherName() async throws {
        try git("branch", "-q", "--no-track", "trunk", "origin/main")
        try git("push", "-q", "origin", "trunk")
        try git("remote", "set-head", "origin", "trunk")
        try makeBranch("fix/nav-focus")
        let found = try await items()
        XCTAssertEqual(found.map(\.branch), ["fix/nav-focus"])
        XCTAssertEqual(found.map(\.reason), [.mergedInto("trunk")])
    }

    func testAReposOnlyBranchIsNotListed() async throws {
        try git("switch", "-q", "-c", "wip")
        try git("branch", "-q", "-D", "main")
        try git("switch", "-q", "--detach")
        let found = try await items()
        XCTAssertEqual(found, [])
    }

    func testARepoWhoseWorktreesWerentListedGivesNothing() async throws {
        try makeBranch("fix/nav-focus")
        let found = try await items(worktreesListed: false)
        XCTAssertEqual(found, [])
    }

    func testBranchesNamedLikeAnOptionOrAFile() async throws {
        let tip = try makeBranch("data", files: ["a.txt"])
        try git("update-ref", "refs/heads/-d", tip)
        try commit("data")
        try git("push", "-q", "origin", "main")
        let answers = try checks("data", []).merging(try checks("-d", [])) { first, _ in first }
        let unmerged = try await items(checks: answers)
        XCTAssertEqual(Set(unmerged.map(\.branch)), ["-d", "data"])
        XCTAssertEqual(unmerged.map(\.reason), [.onlyHere(1), .onlyHere(1)])
        XCTAssertEqual(unmerged.compactMap(\.lastMoved).count, 2)
        for item in unmerged {
            let subjects = await CleanUpReader.subjects(of: item)
            XCTAssertEqual(subjects, ["Add a.txt"])
        }
        try git("cherry-pick", "refs/heads/data")
        try git("push", "-q", "origin", "main")
        let same = try await items(checks: answers)
        XCTAssertEqual(same.map(\.reason), [.sameChanges("main"), .sameChanges("main")])
    }

    func testItemsComeBackByRepoThenBranchWithFoldersOnNoBranchLast() async throws {
        for name in ["fix/item-10", "fix/item-2", "chore/typos"] { try makeBranch(name) }
        try git("worktree", "add", "-q", "--detach", sandbox.root.appendingPathComponent("api-look").path, "origin/main")
        let found = try await items()
        XCTAssertEqual(found.map(\.branch), ["chore/typos", "fix/item-2", "fix/item-10", nil])
        XCTAssertEqual(Set(found.map(\.id)).count, 4)
        let web = found.map { item in
            CleanUpItem(
                repoName: "acme-web", repoPath: "/code/acme-web", branch: item.branch, tip: item.tip, tracking: nil, folder: item.folder, missingEntry: nil,
                reason: item.reason, startsTicked: false, unmergedCommits: 0, onlyHereCommits: 0, lastMoved: nil
            )
        }
        XCTAssertEqual(CleanUpRules.ordered(found.reversed() + web.reversed()), web + found)
    }

    // MARK: Commits shown

    func testSubjectsAreTheNewestCommitsNotOnTheDefaultBranch() async throws {
        try makeBranch("spike/new-cache", files: ["1.txt", "2.txt", "3.txt", "4.txt", "5.txt", "6.txt"])
        let item = try only(await items())
        let five = await CleanUpReader.subjects(of: item)
        XCTAssertEqual(five, ["Add 6.txt", "Add 5.txt", "Add 4.txt", "Add 3.txt", "Add 2.txt"])
        let two = await CleanUpReader.subjects(of: item, limit: 2)
        XCTAssertEqual(two, ["Add 6.txt", "Add 5.txt"])
        XCTAssertEqual(item.unmergedCommits, 6)
    }

    func testSubjectsThatCantBeReadAreNotAnEmptyList() async throws {
        try makeBranch("spike/new-cache", files: ["1.txt"])
        let item = try only(await items())
        try git("symbolic-ref", "--delete", "refs/remotes/origin/HEAD")
        try git("update-ref", "-d", defaultRef)
        let subjects = await CleanUpReader.subjects(of: item)
        XCTAssertNil(subjects)
    }

    func testAMergedBranchAndAFolderOnNoBranchHaveNoSubjects() async throws {
        _ = try mergedWorktree()
        try git("worktree", "add", "-q", "--detach", sandbox.root.appendingPathComponent("api-look").path, "fix/rate-limits")
        let found = try await items()
        XCTAssertEqual(found.count, 2)
        for item in found {
            let subjects = await CleanUpReader.subjects(of: item)
            XCTAssertEqual(subjects, [])
        }
    }

    // MARK: Comparing changes

    private actor Comparisons {
        private(set) var tips: [String] = []
        private var answers: [Bool?]

        init(_ answers: [Bool?]) { self.answers = answers }

        func next(_ tip: String) -> Bool? {
            tips.append(tip)
            return answers.isEmpty ? nil : answers.removeFirst()
        }
    }

    func testChangesAreComparedOnlyWhenNothingElseSettledTheBranch() async throws {
        let open = try makeBranch("feature/login-form", files: ["a.txt"])
        try makeBranch("fix/rate-limits", files: ["b.txt"])
        try mergeIntoMain("fix/rate-limits")
        let asked = Comparisons([])
        let same = SameChangesCache { tip, _, _ in await asked.next(tip) }
        _ = try await items(checks: try checks("feature/login-form", [(98, .merged, "main", true)]), same: same)
        _ = try await items(stashed: ["feature/login-form"], same: same)
        let none = await asked.tips
        XCTAssertEqual(none, [])
        _ = try await items(same: same)
        let once = await asked.tips
        XCTAssertEqual(once, [open])
    }

    func testAnAnswerIsKeptUntilEitherBranchMovesAndATimeoutNever() async throws {
        let asked = Comparisons([nil, true, false, true, false])
        let same = SameChangesCache { tip, _, _ in await asked.next(tip) }
        func answer(_ tip: String, _ defaultTip: String, in other: URL? = nil) async -> Bool? {
            await same.hasSameChanges(tip: tip, defaultTip: defaultTip, in: other ?? repo)
        }
        let timedOut = await answer("a", "m")
        let first = await answer("a", "m")
        let again = await answer("a", "m")
        let otherTip = await answer("b", "m")
        let stillKept = await answer("a", "m")
        let otherRepo = await answer("a", "m", in: sandbox.root)
        let mainMoved = await answer("a", "n")
        XCTAssertEqual([timedOut, first, again, otherTip, stillKept, otherRepo, mainMoved], [nil, true, true, false, true, true, false])
        let tips = await asked.tips
        XCTAssertEqual(tips, ["a", "a", "b", "a", "a"])
    }

    func testAComparisonThatFailsFallsThroughToTheNextRule() async throws {
        try makeBranch("fix/rate-limits", files: ["a.txt"])
        try squashIntoMain("fix/rate-limits")
        let item = try only(await items(checks: try checks("fix/rate-limits", []), same: SameChangesCache { _, _, _ in nil }))
        XCTAssertEqual(item.reason, .onlyHere(1))
    }

    // MARK: Remembering what git said

    private func reads(_ trace: GitTrace) throws -> [String: Int] {
        let counts = try ["reflog", "rev-list"].map { ($0, try trace.count(of: $0)) }
        try trace.forget()
        return Dictionary(uniqueKeysWithValues: counts)
    }

    func testABranchIsReadAgainOnlyOnceItOrARemoteMoves() async throws {
        try makeBranch("spike/new-cache", files: ["a.txt", "b.txt"])
        let memory = CleanUpMemory(), same = SameChangesCache()
        let answered = try checks("spike/new-cache", [])
        let trace = try GitTrace(in: sandbox.root)
        let first = try await items(checks: answered, same: same, memory: memory)
        XCTAssertEqual(first.map(\.reason), [.onlyHere(2)])
        _ = try reads(trace)

        let again = try await items(checks: answered, same: same, memory: memory)
        XCTAssertEqual(again, first)
        XCTAssertEqual(try reads(trace), ["reflog": 0, "rev-list": 0])

        try git("push", "-q", "origin", "spike/new-cache~1:refs/heads/spike/first-half")
        try trace.forget()
        let pushed = try await items(checks: answered, same: same, memory: memory)
        XCTAssertEqual(pushed.map(\.reason), [.onlyHere(1)])
        XCTAssertEqual(try reads(trace)["reflog"], 0, "a push doesn't move the branch")

        try git("switch", "-q", "spike/new-cache")
        try commit("c.txt")
        try git("switch", "-q", "main")
        try trace.forget()
        let moved = try await items(checks: try checks("spike/new-cache", []), same: same, memory: memory)
        XCTAssertEqual(moved.map(\.reason), [.onlyHere(2)])
        XCTAssertEqual(moved.map(\.unmergedCommits), [3])
        XCTAssertEqual(try reads(trace)["reflog"], 1)
    }

    func testANewAnswerCountsTheCommitsAgain() async throws {
        try makeBranch("feature/login-form", files: ["a.txt", "b.txt"])
        let merged = try git("rev-parse", "feature/login-form~1")
        let memory = CleanUpMemory()
        let before = try only(await items(checks: try checks("feature/login-form", []), memory: memory))
        XCTAssertEqual(before.reason, .onlyHere(2))
        let after = try only(await items(checks: try checks("feature/login-form", [(98, .merged, "main", false)], head: merged), memory: memory))
        XCTAssertEqual(after.reason, .onlyHere(1))
    }

    // Deleted and made again at the same commit, it's as new as its reflog says.
    func testABranchThatWentAndCameBackIsReadAgain() async throws {
        Git.environment["GIT_COMMITTER_DATE"] = "@\(Int(Date().timeIntervalSince1970) - 30 * 86_400) +0000"
        try makeBranch("fix/rate-limits")
        Git.environment["GIT_COMMITTER_DATE"] = nil
        try makeBranch("spike/new-cache", files: ["a.txt"])
        let memory = CleanUpMemory()
        let before = try await items(memory: memory).first { $0.branch == "fix/rate-limits" }
        try git("branch", "-D", "fix/rate-limits")
        _ = try await items(memory: memory)
        try makeBranch("fix/rate-limits")
        let after = try await items(memory: memory).first { $0.branch == "fix/rate-limits" }
        XCTAssertEqual(before?.tip, after?.tip)
        let moved = try XCTUnwrap(after?.lastMoved).timeIntervalSince(try XCTUnwrap(before?.lastMoved))
        XCTAssertEqual(moved, 30 * 86_400, accuracy: 600)
    }

    // With nothing else to list, the repo still has to be forgotten.
    func testTheOnlyBranchThatWentAndCameBackIsReadAgain() async throws {
        let old = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded() - 30 * 86_400)
        Git.environment["GIT_COMMITTER_DATE"] = "@\(Int(old.timeIntervalSince1970)) +0000"
        try makeBranch("fix/rate-limits")
        Git.environment["GIT_COMMITTER_DATE"] = nil
        let memory = CleanUpMemory()
        let before = try only(await items(memory: memory))
        XCTAssertEqual(before.lastMoved, old)
        try git("branch", "-D", "fix/rate-limits")
        let without = try await items(memory: memory)
        XCTAssertEqual(without, [])
        try makeBranch("fix/rate-limits")
        let after = try only(await items(memory: memory))
        XCTAssertEqual(after.tip, before.tip)
        XCTAssertGreaterThan(try XCTUnwrap(after.lastMoved), old)
    }

    // Between two reads only the reflog tells, so it's read again before a row starts ticked.
    func testABranchBackAtTheSameCommitDoesNotStartTicked() async throws {
        for change in [[["branch", "-f", "fix/rate-limits", "main"]], [["branch", "-D", "fix/rate-limits"]]] {
            Git.environment["GIT_COMMITTER_DATE"] = "@\(Int(Date().timeIntervalSince1970) - 30 * 86_400) +0000"
            let tip = try makeBranch("fix/rate-limits", files: ["a-\(change[0][1]).txt"])
            Git.environment["GIT_COMMITTER_DATE"] = nil
            let answered = try checks("fix/rate-limits", [(412, .merged, "main", true)])
            let memory = CleanUpMemory()
            let before = try only(await items(checks: answered, memory: memory, now: Date()))
            XCTAssertTrue(before.startsTicked)
            let again = try only(await items(checks: answered, memory: memory, now: Date()))
            XCTAssertEqual(again, before)

            for arguments in change { try sandbox.git(arguments, in: repo) }
            try git("branch", "-f", "fix/rate-limits", tip)
            let after = try only(await items(checks: answered, memory: memory, now: Date()))
            XCTAssertEqual(after.tip, before.tip)
            XCTAssertFalse(after.startsTicked, "\(change)")
            XCTAssertGreaterThan(try XCTUnwrap(after.lastMoved), try XCTUnwrap(before.lastMoved))
            try git("branch", "-D", "fix/rate-limits")
        }
    }

    func testAFailureIsNeverRemembered() async throws {
        try makeBranch("fix/rate-limits")
        let missing = String(repeating: "f", count: 40)
        let entry = await live()
        let lost = LocalBranch(name: "spike/lost", tip: missing, upstream: "", state: .none, tipDate: nil)
        let other = LocalBranch(name: "main", tip: missing, upstream: "", state: .none, tipDate: nil)
        let memory = CleanUpMemory()
        let trace = try GitTrace(in: sandbox.root)
        _ = await items(entry, branches: [lost, other], details: [], memory: memory)
        let first = try reads(trace)
        _ = await items(entry, branches: [lost, other], details: [], memory: memory)
        XCTAssertGreaterThan(first["rev-list"] ?? 0, 1)
        XCTAssertEqual(try reads(trace), first)
    }

    // MARK: Reading side by side

    func testRowsAreTheSameWhateverOrderTheReadsFinishIn() async throws {
        for index in 1...12 {
            try makeBranch("spike/cache-\(index)", files: ["cache-\(index).txt"])
            if index.isMultiple(of: 3) { try squashIntoMain("spike/cache-\(index)") }
        }
        guard case .listed(let branches) = await LocalBranches.list(in: repo) else { return XCTFail("unreadable") }
        let entry = await live()
        let last = branches.count - 1
        let tips = branches.map(\.tip)
        // The first branches take longest.
        let lateFirst = SameChangesCache { tip, defaultTip, repo in
            try? await Task.sleep(nanoseconds: UInt64(last - (tips.firstIndex(of: tip) ?? 0)) * 20_000_000)
            return await CleanUpReader.compareChanges(tip: tip, defaultTip: defaultTip, in: repo)
        }
        let memory = CleanUpMemory()
        let inTurn = await items(entry, branches: branches, details: [], limit: ReadLimit(1))
        let atOnce = await items(entry, branches: branches, details: [], same: lateFirst, memory: memory, limit: ReadLimit(8))
        let again = await items(entry, branches: branches, details: [], same: lateFirst, memory: memory, limit: ReadLimit(8))
        XCTAssertEqual(inTurn.count, 12)
        XCTAssertEqual(inTurn.filter { $0.reason == .sameChanges("main") }.count, 4)
        XCTAssertEqual(atOnce, inTurn)
        XCTAssertEqual(again, inTurn)
    }

    private actor Running {
        private(set) var most = 0
        private var now = 0

        func start() { now += 1; most = max(most, now) }
        func stop() { now -= 1 }
    }

    func testOneLimitHoldsForEveryRepoTogether() async {
        let limit = ReadLimit(3), running = Running()
        let values = await concurrentMap(Array(0..<4), limit: 4) { repo in
            await concurrentMap(Array(0..<10), limit: 10) { branch in
                await limit.run {
                    await running.start()
                    try? await Task.sleep(nanoseconds: 2_000_000)
                    await running.stop()
                    return repo * 10 + branch
                }
            }
        }.flatMap { $0 }
        let most = await running.most
        XCTAssertEqual(most, 3)
        XCTAssertEqual(values, Array(0..<40))
    }

    // MARK: When GitHub can't be asked

    func testSignedOutReadsAsCouldntAskAndOfflineAsNotAskedYet() async throws {
        try makeBranch("spike/new-cache", files: ["a.txt"])
        try push("spike/new-cache")
        var reasons: [CleanUpReason] = []
        for reach in [GitHubReach.reachable, .offline, .signedOut] { reasons.append(try only(await items(reach: reach)).reason) }
        XCTAssertEqual(reasons, [.notAskedYet, .notAskedYet, .couldNotAsk])
    }

    func testNothingStartsTickedWhileGitHubCantBeAsked() async throws {
        try makeBranch("fix/rate-limits", files: ["a.txt"])
        try mergeIntoMain("fix/rate-limits")
        let answered = try checks("fix/rate-limits", [(412, .merged, "main", true)])
        var items: [CleanUpItem] = []
        for reach in [GitHubReach.reachable, .offline, .signedOut] { items.append(try only(await self.items(checks: answered, reach: reach))) }
        XCTAssertEqual(items.map(\.reason), Array(repeating: .mergedInPullRequest(412), count: 3))
        XCTAssertEqual(items.map(\.startsTicked), [true, false, false])
    }
}
