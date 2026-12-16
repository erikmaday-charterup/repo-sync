import XCTest
@testable import RepoSync

final class DeletedBranchesTests: XCTestCase {
    private static let day: TimeInterval = 24 * 60 * 60
    private static let branch = "fix/rate-limits"

    private var sandbox: TestRepos!
    private var repo: URL!

    override func setUpWithError() throws {
        sandbox = try TestRepos.makeSandbox()
        try sandbox.makeRemote("api", commits: 1)
        repo = try sandbox.clone("api")
    }

    override func tearDown() {
        sandbox.cleanup()
    }

    // MARK: Building

    @discardableResult
    private func git(_ arguments: String..., in folder: URL? = nil) throws -> String {
        try sandbox.git(arguments, in: folder ?? repo)
    }

    // One commit that is on no other branch, then back on main.
    @discardableResult
    private func makeBranch(_ name: String = branch, in folder: URL? = nil) throws -> String {
        let folder = folder ?? repo!
        let tree = try git("rev-parse", "main^{tree}", in: folder)
        let tip = try git("commit-tree", tree, "-p", "main", "-m", "Work on \(name)", in: folder)
        try git("update-ref", "refs/heads/\(name)", tip, in: folder)
        return tip
    }

    private func track(_ name: String = branch) throws {
        try git("config", "branch.\(name).remote", "origin")
        try git("config", "branch.\(name).merge", "refs/heads/\(name)")
    }

    private func delete(_ name: String = branch, in folder: URL? = nil) throws {
        try git("branch", "-q", "-D", "--", name, in: folder)
    }

    private func keep(_ name: String = branch, tip: String, now: Date = Date()) async throws -> DeletedBranch {
        let kept = await DeletedBranches.keep(branch: name, tip: tip, repoName: "api", repo: repo, now: now)
        return try XCTUnwrap(kept)
    }

    private func keptAndDeleted(_ name: String = branch, now: Date = Date()) async throws -> DeletedBranch {
        let kept = try await keep(name, tip: makeBranch(name), now: now)
        try delete(name)
        return kept
    }

    private func refs(_ prefix: String = "refs/", in folder: URL? = nil) throws -> [String] {
        try git("for-each-ref", "--format=%(refname)", prefix, in: folder).split(separator: "\n").map(String.init)
    }

    private func hiddenRefs(in folder: URL? = nil) throws -> [String] {
        try refs("refs/repo-sync", in: folder)
    }

    private func hide(_ commit: String, as name: String) throws {
        try git("update-ref", DeletedBranches.refPrefix + name, commit)
    }

    private func setting(_ key: String) -> String? {
        try? git("config", "--get", key)
    }

    // MARK: Keeping

    func testKeepSavesTheCommitUnderADatedRef() async throws {
        let tip = try makeBranch()
        try track()
        let kept = try await keep(tip: tip, now: Date(timeIntervalSince1970: 1_797_000_000.75))
        XCTAssertNotNil(kept.ref.range(of: #"^refs/repo-sync/deleted/1797000000-[0-9a-f]{8}/fix/rate-limits$"#, options: .regularExpression), kept.ref)
        XCTAssertEqual(kept, DeletedBranch(
            repoPath: repo.path, repoName: "api", branch: Self.branch, tip: tip, ref: kept.ref, remote: "origin", merge: "refs/heads/fix/rate-limits",
            deleted: Date(timeIntervalSince1970: 1_797_000_000)
        ))
        XCTAssertEqual(try git("rev-parse", kept.ref), tip)
        XCTAssertEqual(try git("rev-parse", "refs/heads/\(Self.branch)"), tip)
    }

    func testABranchThatTracksNothingRecordsNothing() async throws {
        let kept = try await keep(tip: makeBranch())
        XCTAssertNil(kept.remote)
        XCTAssertNil(kept.merge)
    }

    func testTheSameBranchKeptTwiceInASecondGetsTwoRefs() async throws {
        let tip = try makeBranch(), now = Date()
        let first = try await keep(tip: tip, now: now)
        let second = try await keep(tip: tip, now: now)
        XCTAssertNotEqual(first.ref, second.ref)
        XCTAssertEqual(try hiddenRefs().count, 2)
    }

    func testKeepReturnsNothingWhenTheRefCantBeWritten() async throws {
        let tip = try makeBranch()
        try Data().write(to: repo.appendingPathComponent(".git/refs/repo-sync"))
        let kept = await DeletedBranches.keep(branch: Self.branch, tip: tip, repoName: "api", repo: repo, now: Date())
        XCTAssertNil(kept)
    }

    // The next fetch would drop the ref along with everything else the remote doesn't have.
    func testKeepReturnsNothingWhenAFetchWouldDropTheRef() async throws {
        let tip = try makeBranch(), now = Date()
        for setting in ["+refs/*:refs/*", "refs/heads/*:refs/repo-sync/*", "+refs/heads/*:refs/repo-sync/deleted/*/rate-limits"] {
            try git("config", "remote.mirror.fetch", setting)
            let kept = await DeletedBranches.keep(branch: Self.branch, tip: tip, repoName: "api", repo: repo, now: now)
            XCTAssertNil(kept, setting)
        }
        XCTAssertEqual(try hiddenRefs(), [])

        for setting in ["+refs/pull/*:refs/remotes/mirror/pull/*", "refs/*", "^refs/heads/wip/*", "+refs/heads/*:refs/repo-sync/deleted/*/other"] {
            try git("config", "remote.mirror.fetch", setting)
            let kept = await DeletedBranches.keep(branch: Self.branch, tip: tip, repoName: "api", repo: repo, now: now)
            XCTAssertNotNil(kept, setting)
        }
        try git("config", "--unset", "remote.mirror.fetch")
        try git("remote", "remove", "origin")
        let withNoRemote = await DeletedBranches.keep(branch: Self.branch, tip: tip, repoName: "api", repo: repo, now: now)
        XCTAssertNotNil(withNoRemote)
    }

    func testKeepReturnsNothingForATipThatIsNoCommitHere() async throws {
        try makeBranch()
        for tip in [String(repeating: "a", count: 40), "main", "--no-deref", ""] {
            let kept = await DeletedBranches.keep(branch: Self.branch, tip: tip, repoName: "api", repo: repo, now: Date())
            XCTAssertNil(kept, tip)
        }
        XCTAssertEqual(try hiddenRefs(), [])
    }

    // MARK: Putting back

    // Moves every object's date to August, so git's two week wait for dropping what nothing keeps is long over.
    private func tidyUpAsIfMonthsLater() throws {
        let objects = repo.appendingPathComponent(".git/objects")
        let august = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-08-01T00:00:00Z"))
        let files = try XCTUnwrap(FileManager.default.enumerator(at: objects, includingPropertiesForKeys: [.isRegularFileKey]))
        for case let file as URL in files where try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true {
            try FileManager.default.setAttributes([.modificationDate: august], ofItemAtPath: file.path)
        }
        try git("reflog", "expire", "--expire=now", "--expire-unreachable=now", "--all")
        try git("gc", "-q")
    }

    func testAKeptBranchOutlivesGitsTidyUpAndComesBackAsItWas() async throws {
        let tip = try makeBranch()
        try track()
        let kept = try await keep(tip: tip)
        try delete()
        let unkept = try makeBranch("spike/new-cache")
        try delete("spike/new-cache")
        XCTAssertNil(setting("branch.fix/rate-limits.remote"))

        try tidyUpAsIfMonthsLater()
        XCTAssertThrowsError(try git("cat-file", "-e", unkept), "git drops a commit that nothing keeps")
        XCTAssertNoThrow(try git("cat-file", "-e", tip))

        let result = await DeletedBranches.putBack(kept)
        XCTAssertEqual(result, .done)
        XCTAssertEqual(try git("rev-parse", "refs/heads/\(Self.branch)"), tip)
        XCTAssertEqual(setting("branch.fix/rate-limits.remote"), "origin")
        XCTAssertEqual(setting("branch.fix/rate-limits.merge"), "refs/heads/fix/rate-limits")
        XCTAssertEqual(try hiddenRefs(), [])
    }

    func testABranchThatTrackedNothingComesBackTrackingNothing() async throws {
        let kept = try await keptAndDeleted()
        let result = await DeletedBranches.putBack(kept)
        XCTAssertEqual(result, .done)
        XCTAssertNil(setting("branch.fix/rate-limits.remote"))
        XCTAssertNil(setting("branch.fix/rate-limits.merge"))
    }

    func testATakenNameChangesNothing() async throws {
        let kept = try await keptAndDeleted()
        try git("branch", "-q", Self.branch, "main")
        let before = try git("for-each-ref"), settings = try git("config", "--local", "--list")
        let result = await DeletedBranches.putBack(kept)
        XCTAssertEqual(result, .nameTaken)
        XCTAssertEqual(try git("for-each-ref"), before)
        XCTAssertEqual(try git("config", "--local", "--list"), settings)
    }

    func testANameThatDiffersOnlyInLetterCaseIsTaken() async throws {
        let kept = try await keptAndDeleted()
        try git("branch", "-q", "Fix/Rate-Limits", "main")
        // Packed, git would make the second one without a word.
        try git("pack-refs", "--all")
        let before = try git("for-each-ref")
        let result = await DeletedBranches.putBack(kept)
        XCTAssertEqual(result, .nameTaken)
        XCTAssertEqual(try git("for-each-ref"), before)
    }

    func testANameThatCantExistBesideAnotherSaysWhichOne() async throws {
        let above = try await keptAndDeleted("feature")
        let below = try await keptAndDeleted("docs/intro/draft")
        try git("branch", "-q", "feature/login-form", "main")
        try git("branch", "-q", "docs/intro", "main")
        let before = try git("for-each-ref")
        let first = await DeletedBranches.putBack(above)
        XCTAssertEqual(first, .failed("the branch feature/login-form is in the way"))
        let second = await DeletedBranches.putBack(below)
        XCTAssertEqual(second, .failed("the branch docs/intro is in the way"))
        XCTAssertEqual(try git("for-each-ref"), before)
    }

    // On this disk git would make it in the other's folder and list it under that spelling.
    func testAFolderNameThatDiffersOnlyInLetterCaseIsRefused() async throws {
        let kept = try await keptAndDeleted("fix/api/rate")
        for (other, isRefused) in [("Fix/a", true), ("fix/API/a", true), ("fix/Docs/a", false), ("Docs/api/a", false)] {
            try git("branch", "-q", other, "main")
            try git("pack-refs", "--all")
            let before = try git("for-each-ref")
            let result = await DeletedBranches.putBack(kept)
            if isRefused {
                XCTAssertEqual(result, .failed("the branch \(other) spells its folder with different capital letters"), other)
                XCTAssertEqual(try git("for-each-ref"), before)
            } else {
                XCTAssertEqual(result, .done, other)
                XCTAssertTrue(try refs("refs/heads").contains("refs/heads/fix/api/rate"), other)
                try git("update-ref", kept.ref, kept.tip)
                try delete("fix/api/rate")
            }
            try delete(other)
        }
    }

    func testABranchGitListsUnderAnotherSpellingIsNotLeftBehind() async throws {
        let kept = try await keptAndDeleted()
        try FileManager.default.createDirectory(at: repo.appendingPathComponent(".git/refs/heads/Fix"), withIntermediateDirectories: true)
        let result = await DeletedBranches.putBack(kept)
        XCTAssertEqual(result, .failed("git couldn't make the branch again"))
        XCTAssertEqual(try refs("refs/heads"), ["refs/heads/main"])
        XCTAssertEqual(try hiddenRefs(), [kept.ref])
    }

    func testAnInterruptedPutBackCanBeFinished() async throws {
        try makeBranch()
        try track()
        let kept = try await keep(tip: git("rev-parse", Self.branch))
        try delete()
        try git("update-ref", "refs/heads/\(Self.branch)", kept.tip)
        let result = await DeletedBranches.putBack(kept)
        XCTAssertEqual(result, .done)
        XCTAssertEqual(setting("branch.fix/rate-limits.remote"), "origin")
        XCTAssertEqual(setting("branch.fix/rate-limits.merge"), "refs/heads/fix/rate-limits")
        XCTAssertEqual(try hiddenRefs(), [])

        let again = await DeletedBranches.putBack(kept)
        XCTAssertEqual(again, .done, "its ref has gone, but the branch is there as it was")
        try git("update-ref", "refs/heads/\(Self.branch)", "main")
        let moved = await DeletedBranches.putBack(kept)
        XCTAssertEqual(moved, .gone)
    }

    // The hook breaks the listing as soon as the branch is made, so nothing shows how git lists it.
    func testABranchThatCantBeCheckedKeepsItsSavedCommitAndCanBeFinished() async throws {
        let kept = try await keptAndDeleted()
        let hook = repo.appendingPathComponent(".git/hooks/reference-transaction"), packed = repo.appendingPathComponent(".git/packed-refs")
        try FileManager.default.createDirectory(at: hook.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/sh\n[ \"$1\" = committed ] && echo broken > .git/packed-refs\nexit 0\n".utf8).write(to: hook)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook.path)
        let result = await DeletedBranches.putBack(kept)
        XCTAssertEqual(result, .failed("its repo's branches couldn't be listed"))

        try FileManager.default.removeItem(at: hook)
        try FileManager.default.removeItem(at: packed)
        XCTAssertEqual(try hiddenRefs(), [kept.ref])
        let again = await DeletedBranches.putBack(kept)
        XCTAssertEqual(again, .done)
        XCTAssertEqual(try hiddenRefs(), [])
    }

    // git would otherwise make the branch it points at.
    func testANameThatPointsAtAMissingBranchMakesNothing() async throws {
        let kept = try await keptAndDeleted()
        try git("symbolic-ref", "refs/heads/\(Self.branch)", "refs/heads/elsewhere")
        let result = await DeletedBranches.putBack(kept)
        XCTAssertEqual(result, .failed("git couldn't make the branch again"))
        XCTAssertEqual(try git("for-each-ref", "--format=%(refname)", "refs/heads/elsewhere"), "")
        XCTAssertEqual(try git("rev-parse", kept.ref), kept.tip)
    }

    func testAMissingOrMovedRefIsGone() async throws {
        let missing = try await keptAndDeleted()
        try git("update-ref", "-d", missing.ref)
        let first = await DeletedBranches.putBack(missing)
        XCTAssertEqual(first, .gone)

        let moved = try await keptAndDeleted()
        try git("update-ref", moved.ref, "main")
        let second = await DeletedBranches.putBack(moved)
        XCTAssertEqual(second, .gone)
        XCTAssertEqual(try refs("refs/heads"), ["refs/heads/main"])
    }

    func testAFolderThatCantBeReadIsAFailureRatherThanGone() async throws {
        let kept = try await keptAndDeleted()
        let elsewhere = sandbox.root.appendingPathComponent("moved")
        try FileManager.default.moveItem(at: repo, to: elsewhere)
        let missing = await DeletedBranches.putBack(kept)
        XCTAssertEqual(missing, .failed("its folder is missing"))
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        let empty = await DeletedBranches.putBack(kept)
        XCTAssertEqual(empty, .failed("git couldn't read its saved commit"))
        XCTAssertEqual(try hiddenRefs(in: elsewhere), [kept.ref])
    }

    func testABranchGitCantMakeKeepsItsRef() async throws {
        try track()
        let kept = try await keptAndDeleted()
        let lock = repo.appendingPathComponent(".git/refs/heads/fix/rate-limits.lock")
        try FileManager.default.createDirectory(at: lock.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: lock)
        let result = await DeletedBranches.putBack(kept)
        XCTAssertEqual(result, .failed("git couldn't make the branch again"))
        XCTAssertEqual(try hiddenRefs(), [kept.ref])
        XCTAssertNil(setting("branch.fix/rate-limits.remote"), "tracking waits for the branch")

        try FileManager.default.removeItem(at: lock)
        let again = await DeletedBranches.putBack(kept)
        XCTAssertEqual(again, .done)
    }

    func testTrackingThatCantBeRestoredStillPutsTheBranchBackAndSaysSo() async throws {
        try track()
        let kept = try await keptAndDeleted()
        try Data().write(to: repo.appendingPathComponent(".git/config.lock"))
        let result = await DeletedBranches.putBack(kept)
        XCTAssertEqual(result, .untracked)
        XCTAssertEqual(try git("rev-parse", "refs/heads/\(Self.branch)"), kept.tip)
        XCTAssertNil(setting("branch.fix/rate-limits.remote"))
        XCTAssertEqual(try hiddenRefs(), [])
    }

    func testANameThatLooksLikeAnOptionIsOnlyEverAName() async throws {
        let tip = try makeBranch("-d")
        try track("-d")
        let kept = try await keep("-d", tip: tip)
        XCTAssertEqual(kept.remote, "origin")
        try git("update-ref", "-d", "refs/heads/-d")
        try git("config", "--remove-section", "branch.-d")
        let result = await DeletedBranches.putBack(kept)
        XCTAssertEqual(result, .done)
        XCTAssertEqual(try git("rev-parse", "refs/heads/-d"), tip)
        XCTAssertEqual(setting("branch.-d.merge"), "refs/heads/-d")
        XCTAssertEqual(try hiddenRefs(), [])
    }

    func testForgettingRemovesOnlyItsOwnRef() async throws {
        let tip = try makeBranch()
        let first = try await keep(tip: tip), second = try await keep(tip: tip)
        await DeletedBranches.forget(first)
        XCTAssertEqual(try hiddenRefs(), [second.ref])
        XCTAssertEqual(try git("rev-parse", "refs/heads/\(Self.branch)"), tip)

        try git("update-ref", second.ref, "main")
        await DeletedBranches.forget(second)
        XCTAssertEqual(try hiddenRefs(), [second.ref], "it holds another commit now")
    }

    // MARK: Expiring

    func testExpiryRemovesOnlyRefsPastThirtyDays() async throws {
        let now = Date()
        let old = try await keptAndDeleted("spike/old", now: now.addingTimeInterval(-31 * Self.day))
        let recent = try await keptAndDeleted("spike/recent", now: now.addingTimeInterval(-29 * Self.day))
        let future = try await keptAndDeleted("spike/future", now: now.addingTimeInterval(400 * Self.day))
        let failure = await DeletedBranches.expire(in: repo, now: now)
        XCTAssertNil(failure)
        XCTAssertEqual(Set(try hiddenRefs()), [recent.ref, future.ref])
        XCTAssertFalse(try hiddenRefs().contains(old.ref))
    }

    func testExpiryLeavesNamesItCantReadAndEverythingElse() async throws {
        let tip = try makeBranch()
        let unreadable = ["5-abcd", "notes/fix", "123/fix", "-5-abcd/fix", "+5-abcd/fix", "5x-abcd/fix", "-abcd/fix", "5-/fix", "99999999999999999999-abcd/fix"]
        for name in unreadable { try hide(tip, as: name) }
        try git("update-ref", "refs/repo-sync/other/5-abcd/fix", tip)
        try git("update-ref", "refs/repo-sync/deleted-too/5-abcd/fix", tip)
        try git("update-ref", "refs/heads/5-abcd/fix", tip)
        try git("tag", "5-abcd", tip)
        let before = try git("for-each-ref")
        let failure = await DeletedBranches.expire(in: repo, now: Date())
        XCTAssertNil(failure)
        XCTAssertEqual(try git("for-each-ref"), before)
    }

    func testARefIsOfferedForExactlyAsLongAsItsKept() async throws {
        let kept = try await keptAndDeleted()
        _ = await DeletedBranches.expire(in: repo, now: kept.deleted.addingTimeInterval(DeletedBranches.keptFor - 1))
        XCTAssertEqual(try hiddenRefs(), [kept.ref])
        _ = await DeletedBranches.expire(in: repo, now: kept.deleted.addingTimeInterval(DeletedBranches.keptFor))
        XCTAssertEqual(try hiddenRefs(), [])
    }

    func testOneRefThatCantGoIsReportedAndTriedAgain() async throws {
        let now = Date(), then = now.addingTimeInterval(-31 * Self.day)
        let stuck = try await keptAndDeleted("spike/stuck", now: then)
        _ = try await keptAndDeleted("spike/free", now: then)
        let lock = repo.appendingPathComponent(".git/\(stuck.ref).lock")
        try Data().write(to: lock)
        let failure = await DeletedBranches.expire(in: repo, now: now)
        XCTAssertNotNil(failure)
        XCTAssertEqual(try hiddenRefs(), [stuck.ref])

        try FileManager.default.removeItem(at: lock)
        let again = await DeletedBranches.expire(in: repo, now: now)
        XCTAssertNil(again)
        XCTAssertEqual(try hiddenRefs(), [])
    }

    func testExpiryListsOnceAndDeletesOnlyTheCommitItListed() async throws {
        let now = Date()
        let trace = try GitTrace(in: sandbox.root)
        _ = await DeletedBranches.expire(in: repo, now: now)
        XCTAssertEqual(try trace.commands().map { $0.arguments.first }, ["for-each-ref"])

        let old = try await keptAndDeleted(now: now.addingTimeInterval(-31 * Self.day))
        try trace.forget()
        _ = await DeletedBranches.expire(in: repo, now: now)
        let removals = try trace.commands().map(\.arguments).filter { $0.first == "update-ref" }
        XCTAssertEqual(removals.count, 1)
        XCTAssertEqual(removals.first?.suffix(2), [old.ref, old.tip])
    }

    // MARK: Staying on this Mac

    func testNeitherAPushNorAFetchCarriesTheRefs() async throws {
        let kept = try await keptAndDeleted()
        let bare = sandbox.remotes.appendingPathComponent("api.git")
        try git("commit", "-q", "--allow-empty", "-m", "More")
        try git("push", "-q")
        try git("push", "-q", "--all", "origin")
        try git("push", "-q", "--tags", "origin")
        XCTAssertEqual(try hiddenRefs(in: bare), [])
        try git("fetch", "-q", "--prune", "origin")
        XCTAssertEqual(try hiddenRefs(), [kept.ref])

        try git("update-ref", kept.ref, "main", in: bare)
        try git("update-ref", "-d", kept.ref)
        try git("fetch", "-q", "--prune", "origin")
        XCTAssertEqual(try hiddenRefs(), [])
        let second = try sandbox.clone("second", of: "api")
        XCTAssertEqual(try hiddenRefs(in: second), [])
    }

    // MARK: Never counting as keeping a commit

    func testAHiddenRefDoesntKeepADetachedCheckoutsCommit() async throws {
        let folder = sandbox.root.appendingPathComponent("api-look")
        try git("worktree", "add", "-q", "--detach", folder.path)
        try git("commit", "-q", "--allow-empty", "-m", "Only here", in: folder)
        try git("switch", "-q", "--detach")
        try git("commit", "-q", "--allow-empty", "-m", "Only here too")
        let heads = try [git("rev-parse", "HEAD", in: folder), git("rev-parse", "HEAD")]
        for (index, head) in heads.enumerated() { try hide(head, as: "1797000000-abcd\(index)/look") }

        let linked = await WorktreeActions.headIsKept(heads[0], in: repo)
        XCTAssertFalse(linked)
        let own = await RepoInspector.inspect(repo)
        XCTAssertFalse(own.headIsKept)
    }

    func testAHiddenRefDoesntKeepANestedReposCommits() async throws {
        let folder = sandbox.root.appendingPathComponent("api-fix")
        try git("worktree", "add", "-q", "-b", Self.branch, folder.path)
        let nested = folder.appendingPathComponent(".claude/api")
        try sandbox.git(["clone", "-q", "\(TestRepos.remoteURLPrefix)api.git", nested.path], in: sandbox.root)
        let clean = await NestedRepos.check(folder: folder, otherWorktrees: [])
        XCTAssertEqual(clean, .none)

        let tip = try makeBranch("spike", in: nested)
        try git("update-ref", DeletedBranches.refPrefix + "1797000000-abcd/spike", tip, in: nested)
        let onABranch = await NestedRepos.check(folder: folder, otherWorktrees: [])
        XCTAssertEqual(onABranch, .work(".claude/api"))
        try git("switch", "-q", "--detach", "spike", in: nested)
        try delete("spike", in: nested)
        let onNone = await NestedRepos.check(folder: folder, otherWorktrees: [])
        XCTAssertEqual(onNone, .work(".claude/api"))
        try git("switch", "-q", "main", in: nested)
        let onlyHidden = await NestedRepos.check(folder: folder, otherWorktrees: [])
        XCTAssertEqual(onlyHidden, .none)
    }
}
