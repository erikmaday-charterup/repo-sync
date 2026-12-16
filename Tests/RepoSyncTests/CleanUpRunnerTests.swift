import Combine
import XCTest
@testable import RepoSync

// Branches and their folders deleted through a real AppModel. The repos are in the temp folder, so no git run here can find another repo around them.
@MainActor
final class CleanUpRunnerTests: XCTestCase {
    private nonisolated static let branch = "fix/rate-limits"
    private static let hour: TimeInterval = 60 * 60

    private var world: SandboxWorld!
    private var api: URL!
    private var locked: [URL] = []

    override func setUp() async throws {
        try await super.setUp()
        world = try SandboxWorld(inTemporaryFolder: true)
        try world.makeOrigin("acme-web", "api")
        api = try world.clone("acme-web", "api", into: "Code")
        world.save(RepoSources(orgs: [OrgFolder(owner: "acme-web", folderPath: world.path("Code"), enabled: true, clones: true)], other: nil))
    }

    override func tearDown() async throws {
        for folder in locked { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) }
        await world?.cleanup()
        world = nil
        api = nil
        try await super.tearDown()
    }

    // MARK: Building

    @discardableResult
    private func git(_ arguments: String..., in folder: URL? = nil) throws -> String {
        try world.git(arguments, in: folder ?? api)
    }

    private func write(_ name: String, in folder: URL) throws {
        try Data("draft".utf8).write(to: folder.appendingPathComponent(name))
    }

    private func commit(_ file: String, in folder: URL? = nil) throws {
        let folder = folder ?? api!
        try write(file, in: folder)
        try git("add", file, in: folder)
        try git("commit", "-q", "-m", "Add \(file)", in: folder)
    }

    // Cut from main with two commits of its own, then back on main.
    @discardableResult
    private func makeBranch(_ name: String = branch) throws -> String {
        let file = name.replacingOccurrences(of: "/", with: "-")
        try git("switch", "-q", "--no-track", "-c", name, "main")
        try commit("\(file)-1.txt")
        try commit("\(file)-2.txt")
        try git("switch", "-q", "main")
        return try git("rev-parse", name)
    }

    private func merge(_ name: String = branch) throws {
        try git("merge", "-q", "--no-ff", "-m", "Merge \(name)", name)
        try git("push", "-q", "origin", "main")
    }

    @discardableResult
    private func makeMergedBranch(_ name: String = branch) throws -> String {
        let tip = try makeBranch(name)
        try merge(name)
        return tip
    }

    // Beside the clone, so the folder it's in is never left empty.
    @discardableResult
    private func addFolder(_ name: String = branch, under parent: String = "Code") throws -> URL {
        let folder = try world.folder(parent).appendingPathComponent("api-" + name.replacingOccurrences(of: "/", with: "-"))
        try git("worktree", "add", "-q", folder.path, name)
        return folder
    }

    private func addFolderOnNoBranch(at commit: String) throws -> URL {
        let folder = try world.folder("Code").appendingPathComponent("api-look")
        try git("worktree", "add", "-q", "--detach", folder.path, commit)
        return folder
    }

    // Launched offline, so the launch's own sync asks nothing and every answer is as old as the test says.
    private func launched(answered age: TimeInterval = 0) async throws -> AppModel {
        world.setOffline(true)
        let model = try await world.launch()
        world.setOffline(false)
        await model.askAboutBranches(now: Date().addingTimeInterval(-age))
        return model
    }

    private func item(_ model: AppModel, _ branch: String? = branch, file: StaticString = #filePath, line: UInt = #line) throws -> CleanUpItem {
        try XCTUnwrap(model.cleanUpItems.first { $0.branch == branch }, "\(model.cleanUpItems.map(\.id))", file: file, line: line)
    }

    private func forged(_ item: CleanUpItem, tip: String? = nil, reason: CleanUpReason? = nil, repoPath: String? = nil) -> CleanUpItem {
        CleanUpItem(
            repoName: item.repoName, repoPath: repoPath ?? item.repoPath, branch: item.branch, tip: tip ?? item.tip, tracking: item.tracking,
            folder: item.folder, missingEntry: item.missingEntry, reason: reason ?? item.reason, startsTicked: true,
            unmergedCommits: 0, onlyHereCommits: 0, lastMoved: item.lastMoved
        )
    }

    // Refuses, or is stopped by, a change to a branch under fix/. git tells the hook about each change to a ref as it's made.
    private func addHook(when state: String, _ action: String) throws {
        let hook = api.appendingPathComponent(".git/hooks/reference-transaction")
        try FileManager.default.createDirectory(at: hook.deletingLastPathComponent(), withIntermediateDirectories: true)
        try """
        #!/bin/sh
        [ "$1" = \(state) ] || exit 0
        while read old new ref; do case "$ref" in refs/heads/fix/*) \(action);; esac; done
        """.write(to: hook, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook.path)
    }

    // git can delete nothing in a folder closed this way, and gives up with the rest already gone.
    private func close(_ folder: URL) throws {
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
        locked.append(folder)
    }

    // A tracked file in a folder of its own, so closing that folder leaves the file behind.
    private func addKeptFile(in folder: URL) throws -> URL {
        let inner = folder.appendingPathComponent("inner", isDirectory: true)
        try FileManager.default.createDirectory(at: inner, withIntermediateDirectories: true)
        try commit("inner/kept.txt", in: folder)
        return inner
    }

    private func logged(_ model: AppModel) throws -> String {
        try String(contentsOf: model.logURL, encoding: .utf8)
    }

    // MARK: Looking

    private func branches() throws -> [String] {
        try git("for-each-ref", "--format=%(refname:lstrip=2)", "refs/heads").split(separator: "\n").map(String.init)
    }

    private func hiddenRefs() throws -> [String] {
        try git("for-each-ref", "--format=%(objectname) %(refname)", "refs/repo-sync").split(separator: "\n").map(String.init)
    }

    private func exists(_ folder: URL) -> Bool {
        FileManager.default.fileExists(atPath: folder.path)
    }

    private func listedFolders() throws -> Int {
        try git("worktree", "list", "--porcelain").components(separatedBy: "\n").filter { $0.hasPrefix("worktree ") }.count
    }

    private func savedHistory() -> [ActionRun] {
        ActionHistoryStore(url: world.support.appendingPathComponent("actions.json")).load()
    }

    private func wasDeleted(_ tip: String, _ name: String = branch) -> String {
        "Deleted \(name) in api (was \(BranchCopy.shortCommit(tip)))"
    }

    private let keptLine = "Kept fix/rate-limits in api: it changed since it was checked"

    // The branch, its folder and everything else are as they were, with one line and one sentence saying so.
    private func assertKept(
        _ model: AppModel, _ item: CleanUpItem, folder: URL? = nil, line expected: String? = nil, file: StaticString = #filePath, line: UInt = #line
    ) async throws {
        let before = try git("for-each-ref"), folders = try listedFolders()
        await model.cleanUp([item])?.value
        XCTAssertEqual(try git("for-each-ref"), before, "a ref changed", file: file, line: line)
        XCTAssertEqual(try listedFolders(), folders, file: file, line: line)
        if let folder { XCTAssertTrue(exists(folder), file: file, line: line) }
        XCTAssertEqual(model.actionHistory.map(\.summary), [expected ?? keptLine], file: file, line: line)
        XCTAssertEqual(model.actionHistory.map(\.failed), [true], file: file, line: line)
        XCTAssertEqual(model.actionHistory.compactMap(\.deleted), [], file: file, line: line)
        XCTAssertEqual(model.actionResult, (expected ?? keptLine) + ".", file: file, line: line)
        XCTAssertTrue(model.actionResultFailed, file: file, line: line)
        XCTAssertEqual(model.lastDeleted, [], file: file, line: line)
    }

    // MARK: What goes

    func testABranchAloneGoesAndCanBePutBack() async throws {
        let tip = try makeMergedBranch()
        try git("push", "-q", "-u", "origin", Self.branch)
        let onGitHub = try git("for-each-ref", in: world.bare("acme-web", "api"))
        let model = try await launched()
        await model.cleanUp([try item(model)])?.value

        XCTAssertEqual(try branches(), ["main"])
        let kept = try XCTUnwrap(model.lastDeleted.first)
        XCTAssertEqual(model.lastDeleted.count, 1)
        XCTAssertEqual(try hiddenRefs(), ["\(tip) \(kept.ref)"])
        XCTAssertEqual([kept.branch, kept.tip, kept.remote, kept.merge], [Self.branch, tip, "origin", "refs/heads/fix/rate-limits"])
        XCTAssertEqual(model.actionHistory.map(\.summary), [wasDeleted(tip)])
        XCTAssertEqual(model.actionHistory.map(\.deleted), [kept])
        XCTAssertEqual(savedHistory(), model.actionHistory)
        XCTAssertEqual(model.actionResult, wasDeleted(tip) + ".")
        XCTAssertFalse(model.actionResultFailed)
        XCTAssertEqual(model.cleanUpItems, [])
        XCTAssertEqual(try git("for-each-ref", in: world.bare("acme-web", "api")), onGitHub)
        XCTAssertTrue(try String(contentsOf: model.logURL, encoding: .utf8).contains("which was at commit \(tip)"))

        await model.putBack(model.lastDeleted)?.value
        XCTAssertEqual(try git("rev-parse", Self.branch), tip)
        XCTAssertEqual(try git("rev-parse", "--abbrev-ref", "\(Self.branch)@{upstream}"), "origin/fix/rate-limits")
        XCTAssertEqual(model.lastDeleted, [])
    }

    func testABranchGoesWithItsCleanFolder() async throws {
        let tip = try makeMergedBranch(), folder = try addFolder()
        let model = try await launched()
        await model.cleanUp([try item(model)])?.value
        XCTAssertFalse(exists(folder))
        XCTAssertEqual(try listedFolders(), 1)
        XCTAssertEqual(try branches(), ["main"])
        XCTAssertEqual(try hiddenRefs().count, 1)
        let line = wasDeleted(tip) + " with its folder \(folder.path.abbreviatingHome)"
        XCTAssertEqual(model.actionHistory.map(\.summary), [line])
        XCTAssertEqual(model.actionResult, line + ".")
        XCTAssertEqual(model.lastDeleted.map(\.branch), [Self.branch])
    }

    func testABranchWhoseFolderIsMissingGoesWithItsLeftoverEntry() async throws {
        let tip = try makeMergedBranch(), folder = try addFolder()
        try FileManager.default.removeItem(at: folder)
        let model = try await launched()
        let item = try item(model)
        XCTAssertNil(item.folder)
        XCTAssertNotNil(item.missingEntry)
        await model.cleanUp([item])?.value
        XCTAssertEqual(try listedFolders(), 1)
        XCTAssertEqual(try branches(), ["main"])
        XCTAssertEqual(model.actionHistory.map(\.summary), [wasDeleted(tip)])
    }

    func testAFolderOnNoBranchGoesAlone() async throws {
        let folder = try addFolderOnNoBranch(at: "main")
        let model = try await launched()
        await model.cleanUp([try item(model, nil)])?.value
        XCTAssertFalse(exists(folder))
        XCTAssertEqual(try listedFolders(), 1)
        XCTAssertEqual(try branches(), ["main"])
        XCTAssertEqual(try hiddenRefs(), [])
        let line = "Removed the folder \(folder.path.abbreviatingHome) from api"
        XCTAssertEqual(model.actionHistory.map(\.summary), [line])
        XCTAssertEqual(model.actionHistory.map(\.deleted), [nil])
        XCTAssertEqual(model.actionResult, line + ".")
        XCTAssertFalse(model.actionResultFailed)
        XCTAssertEqual(model.lastDeleted, [])
    }

    func testCommitsThatAreOnlyOnThisMacGoWhenChosenAndComeBack() async throws {
        let tip = try makeBranch()
        let model = try await launched()
        let item = try item(model)
        XCTAssertEqual(item.reason, .onlyHere(2))
        await model.cleanUp([item])?.value
        XCTAssertEqual(try branches(), ["main"])
        try git("reflog", "expire", "--expire=now", "--all")
        try git("gc", "-q", "--prune=now")
        await model.putBack(model.lastDeleted)?.value
        XCTAssertEqual(try git("rev-parse", Self.branch), tip)
    }

    func testALookFirstBranchThatBecameReadyGoes() async throws {
        try makeBranch()
        let model = try await launched()
        let item = try item(model)
        XCTAssertEqual(item.reason.group, .lookFirst)
        try merge()
        await model.cleanUp([item])?.value
        XCTAssertEqual(try branches(), ["main"])
    }

    func testANewReasonInTheSameGroupIsFine() async throws {
        let tip = try makeMergedBranch()
        let model = try await launched(answered: 2 * Self.hour)
        let item = try item(model)
        XCTAssertEqual(item.reason, .mergedInto("main"))
        try world.recordPullRequest("acme-web", "api", number: 98, head: Self.branch, headSHA: tip, state: .merged)
        await model.cleanUp([item])?.value
        XCTAssertEqual(try branches(), ["main"])
    }

    // MARK: Changed since it was shown

    func testABranchWhoseCommitMovedIsKept() async throws {
        try makeMergedBranch()
        let model = try await launched()
        let item = try item(model)
        try git("branch", "-q", "-f", Self.branch, "main")
        try await assertKept(model, item)
    }

    func testAFolderThatGotAFileIsKept() async throws {
        try makeMergedBranch()
        let folder = try addFolder(), model = try await launched()
        let item = try item(model)
        try write("draft.txt", in: folder)
        try await assertKept(model, item, folder: folder)
        XCTAssertTrue(exists(folder.appendingPathComponent("draft.txt")))
    }

    func testAFolderThatGotAnIgnoredFileIsKept() async throws {
        try makeMergedBranch()
        let folder = try addFolder(), model = try await launched()
        let item = try item(model)
        try ".env\n".write(to: api.appendingPathComponent(".git/info/exclude"), atomically: true, encoding: .utf8)
        try write(".env", in: folder)
        try await assertKept(model, item, folder: folder)
    }

    // As many ignored files as before, with the same one first.
    func testAFolderWhoseIgnoredFilesAreOthersNowIsKept() async throws {
        try makeMergedBranch()
        let folder = try addFolder()
        try "*.env\n".write(to: api.appendingPathComponent(".git/info/exclude"), atomically: true, encoding: .utf8)
        try write("a.env", in: folder)
        try write("b.env", in: folder)
        let model = try await launched()
        let item = try item(model)
        try FileManager.default.moveItem(at: folder.appendingPathComponent("b.env"), to: folder.appendingPathComponent("c.env"))
        try await assertKept(model, item, folder: folder)
    }

    func testAFolderWithAnEditHiddenFromStatusSinceIsKept() async throws {
        try makeMergedBranch()
        let folder = try addFolder(), model = try await launched()
        let item = try item(model)
        try git("update-index", "--skip-worktree", "fix-rate-limits-1.txt", in: folder)
        try Data("mine".utf8).write(to: folder.appendingPathComponent("fix-rate-limits-1.txt"))
        XCTAssertEqual(try git("status", "--porcelain", in: folder), "")
        try await assertKept(model, item, folder: folder)
        XCTAssertEqual(try self.item(model).reason, .changedFiles(1))
    }

    func testAFolderLockedSinceIsKept() async throws {
        try makeMergedBranch()
        let folder = try addFolder(), model = try await launched()
        let item = try item(model)
        try git("worktree", "lock", folder.path)
        try await assertKept(model, item, folder: folder)
    }

    func testAFolderThatIsSomewhereElseNowIsKept() async throws {
        try makeMergedBranch()
        let folder = try addFolder(), model = try await launched()
        let item = try item(model)
        let moved = folder.deletingLastPathComponent().appendingPathComponent("api-moved")
        try git("worktree", "move", folder.path, moved.path)
        try await assertKept(model, item, folder: moved)
    }

    func testAFolderSwitchedToAnotherBranchAtTheSameCommitIsKept() async throws {
        try makeMergedBranch()
        let folder = try addFolder(), model = try await launched()
        let item = try item(model)
        try git("switch", "-q", "-c", "fix/other", in: folder)
        try await assertKept(model, item, folder: folder)
    }

    func testABranchCheckedOutSinceIsKept() async throws {
        try makeMergedBranch()
        let model = try await launched()
        let item = try item(model)
        try git("switch", "-q", Self.branch)
        try await assertKept(model, item)
    }

    // The new folder may be one the app was never asked to read, so it isn't.
    func testABranchThatGotAFolderSinceIsKeptAndTheFolderIsNotRead() async throws {
        try makeMergedBranch()
        let model = try await launched()
        let item = try item(model)
        let folder = try addFolder(under: "Elsewhere")
        let trace = try GitTrace(in: world.root)
        try await assertKept(model, item, folder: folder)
        XCTAssertEqual(try trace.commands().filter { $0.folder.hasPrefix(folder.path) }.map(\.arguments), [])
    }

    func testABranchWhoseMissingFolderCameBackIsKept() async throws {
        try makeMergedBranch()
        let folder = try addFolder(), aside = world.root.appendingPathComponent("aside")
        try FileManager.default.moveItem(at: folder, to: aside)
        let model = try await launched()
        let item = try item(model)
        XCTAssertNotNil(item.missingEntry)
        try FileManager.default.moveItem(at: aside, to: folder)
        try await assertKept(model, item, folder: folder)
    }

    // Only one of the two folders could go, and the branch would stay.
    func testABranchThatGotASecondFolderIsKept() async throws {
        try makeMergedBranch()
        let folder = try addFolder(), model = try await launched()
        let item = try item(model)
        let second = try world.folder("Elsewhere").appendingPathComponent("api-second")
        try git("worktree", "add", "-q", "--force", second.path, Self.branch)
        try await assertKept(model, item, folder: folder)
        XCTAssertTrue(exists(second))
    }

    func testABranchStashedOnSinceIsKept() async throws {
        try makeMergedBranch()
        let model = try await launched()
        let item = try item(model)
        try write("draft.txt", in: api)
        try git("stash", "push", "-q", "-u", "-m", BackToMainRunner.stashMarker + Self.branch)
        try await assertKept(model, item)
    }

    func testABranchOfARepoExcludedSinceIsKept() async throws {
        try makeMergedBranch()
        let model = try await launched()
        let item = try item(model)
        model.exclude(path: api.path)
        try await assertKept(model, item)
    }

    // Its commits were on GitHub when it was shown, and aren't now.
    func testABranchWithMoreCommitsOnlyOnThisMacIsKept() async throws {
        let tip = try makeBranch()
        try git("push", "-q", "-u", "origin", Self.branch)
        try world.recordPullRequest("acme-web", "api", number: 64, head: Self.branch, headSHA: tip, state: .closed)
        let model = try await launched()
        let item = try item(model)
        XCTAssertEqual(item.reason, .closedUnmerged(64))
        XCTAssertEqual(item.onlyHereCommits, 0)
        try git("push", "-q", "origin", "--delete", Self.branch)
        try await assertKept(model, item)
    }

    func testABranchWithMoreUnmergedCommitsIsKept() async throws {
        let tip = try makeBranch()
        try git("push", "-q", "-u", "origin", Self.branch)
        try world.recordPullRequest("acme-web", "api", number: 64, head: Self.branch, headSHA: tip, state: .closed)
        try git("push", "-q", "origin", "\(tip)~1:refs/heads/main")
        try git("fetch", "-q")
        let model = try await launched()
        let item = try item(model)
        XCTAssertEqual(item.unmergedCommits, 1)
        try git("update-ref", "refs/remotes/origin/main", "main")
        try await assertKept(model, item)
    }

    func testTheOnlyBranchLeftInARepoIsKept() async throws {
        try makeMergedBranch()
        let model = try await launched()
        let item = try item(model)
        try git("switch", "-q", "--detach", "main")
        try git("branch", "-q", "-D", "main")
        try await assertKept(model, item)
    }

    // What the page shows next has to be the folder as it is, or the row would offer the same delete again.
    func testAFolderOutsideTheReposFoldersThatChangedIsKeptAndItsRowSaysWhy() async throws {
        try makeMergedBranch()
        let folder = try addFolder(under: "Elsewhere"), model = try await launched()
        await model.checkFolders([try item(model).id])
        let item = try item(model)
        XCTAssertEqual(item.reason, .mergedInto("main"))
        try write("draft.txt", in: folder)
        try await assertKept(model, item, folder: folder)
        XCTAssertEqual(try self.item(model).reason, .changedFiles(1))
    }

    func testACheckedFolderOutsideTheReposFoldersGoes() async throws {
        try makeMergedBranch()
        let folder = try addFolder(under: "Elsewhere"), model = try await launched()
        await model.checkFolders([try item(model).id])
        await model.cleanUp([try item(model)])?.value
        XCTAssertFalse(exists(folder))
        XCTAssertEqual(try branches(), ["main"])
    }

    func testAFolderThatWasNeverCheckedIsKeptUnread() async throws {
        try makeMergedBranch()
        let folder = try addFolder(under: "Elsewhere"), model = try await launched()
        let item = try item(model)
        XCTAssertEqual(item.reason, .folderNotChecked)
        let trace = try GitTrace(in: world.root)
        try await assertKept(model, item, folder: folder)
        XCTAssertEqual(try trace.commands().filter { $0.folder.hasPrefix(folder.path) }.map(\.arguments), [])
    }

    // MARK: Only the fresh read decides

    func testAMadeUpReasonDeletesNothing() async throws {
        try makeBranch()
        let model = try await launched()
        try await assertKept(model, forged(try item(model), reason: .mergedInto("main")))
    }

    func testABranchInUseIsKeptWhateverTheItemSays() async throws {
        try makeMergedBranch()
        let folder = try addFolder()
        try write("draft.txt", in: folder)
        let model = try await launched()
        let item = try item(model)
        XCTAssertEqual(item.reason, .changedFiles(1))
        for reason in [CleanUpReason.changedFiles(1), .mergedInto("main"), .notMerged] {
            await model.cleanUp([forged(item, reason: reason)])?.value
            XCTAssertTrue(exists(folder), "\(reason)")
            XCTAssertEqual(try branches(), [Self.branch, "main"], "\(reason)")
            XCTAssertEqual(model.actionResult, keptLine + ".")
        }
    }

    // Even if a read called a folder with changes ready, removing it would take force.
    func testAFolderWithChangesIsKeptEvenWhenTheReadCallsItReady() async throws {
        try makeMergedBranch()
        let folder = try addFolder()
        try write("draft.txt", in: folder)
        let model = try await launched()
        let wrong = forged(try item(model), reason: .mergedInto("main"))
        XCTAssertEqual(wrong.folder?.changes.count, 1)
        let result = await CleanUpRunner.run(wrong) { .item(wrong) }
        XCTAssertEqual(result, CleanUpResult(.changed))
        XCTAssertTrue(exists(folder.appendingPathComponent("draft.txt")))
        XCTAssertEqual(try branches(), [Self.branch, "main"])
        XCTAssertEqual(try hiddenRefs(), [])
    }

    func testAnotherCommitOrAnUnknownRepoDeletesNothing() async throws {
        try makeMergedBranch()
        let model = try await launched()
        let item = try item(model), elsewhere = try world.clone("acme-web", "api", into: "Elsewhere")
        try git("branch", "-q", Self.branch, item.tip, in: elsewhere)
        await model.cleanUp([forged(item, tip: try git("rev-parse", "main"))])?.value
        XCTAssertEqual(try branches(), [Self.branch, "main"])
        await model.cleanUp([forged(item, repoPath: elsewhere.path)])?.value
        XCTAssertEqual(try git("rev-parse", Self.branch, in: elsewhere), item.tip)
        XCTAssertEqual(model.lastDeleted, [])
        XCTAssertEqual(try hiddenRefs(), [])
    }

    func testNothingHappensWhileASyncOrAnotherActionRuns() async throws {
        try makeMergedBranch()
        let model = try await launched()
        let item = try item(model)
        XCTAssertNil(model.cleanUp([]))
        let syncing = model.syncNow()
        XCTAssertTrue(model.isSyncing)
        XCTAssertNil(model.cleanUp([item]))
        XCTAssertEqual(model.actionResult, ActionSummary.waitingForSync)
        await syncing?.value
        await world.settle(model)

        let acting = model.runAction { ("Something else", false) }
        XCTAssertNil(model.cleanUp([item]))
        await acting?.value
        XCTAssertEqual(try branches(), [Self.branch, "main"])
        XCTAssertEqual(try hiddenRefs(), [])
    }

    // MARK: Couldn't be deleted

    func testARepoWithWorkInsideTheFolderKeepsTheFolderAndTheBranch() async throws {
        try makeMergedBranch()
        let folder = try addFolder()
        try ".claude/\n".write(to: api.appendingPathComponent(".git/info/exclude"), atomically: true, encoding: .utf8)
        let inner = folder.appendingPathComponent(".claude/app")
        try git("clone", "-q", "https://github.com/acme-web/api.git", inner.path)
        try write("draft.txt", in: inner)
        let model = try await launched()
        let item = try item(model)
        XCTAssertEqual(item.reason.group, .ready)
        try await assertKept(
            model, item, folder: inner.appendingPathComponent("draft.txt"),
            line: "Couldn't delete fix/rate-limits in api: another repo is inside its folder, at .claude/app"
        )
    }

    // Only the search right before a delete finds an inner repo git ignores, so without this the row would be offered as finished time after time.
    func testAFolderWithWorkInsideItIsToLookAtFirstOnceADeleteFoundIt() async throws {
        try makeMergedBranch()
        let folder = try addFolder()
        try ".claude/\n".write(to: api.appendingPathComponent(".git/info/exclude"), atomically: true, encoding: .utf8)
        let inner = folder.appendingPathComponent(".claude/app"), draft = inner.appendingPathComponent("draft.txt")
        try git("clone", "-q", "https://github.com/acme-web/api.git", inner.path)
        try write("draft.txt", in: inner)
        let model = try await launched()
        var ticks = CleanUpTicks().reading(model.cleanUpItems, loaded: true)
        let watching = model.$cleanUpItems.sink { ticks = ticks.reading($0, loaded: true) }
        defer { watching.cancel() }
        func assertHeld(_ message: String, line: UInt = #line) throws {
            let held = try item(model)
            XCTAssertEqual(CleanUpCopy.reason(held.reason), "Another repo is inside its folder", message, line: line)
            XCTAssertEqual(held.reason.group, .lookFirst, message, line: line)
            XCTAssertTrue(held.canBeTicked, message, line: line)
            XCTAssertFalse(held.startsTicked, message, line: line)
            XCTAssertFalse(ticks.contains(held), message, line: line)
        }

        ticks = ticks.toggling([try item(model).id], in: model.cleanUpItems)
        await model.cleanUp([try item(model)])?.value
        try assertHeld("after the delete")
        await model.refreshRepos()
        try assertHeld("after a refresh")

        ticks = ticks.toggling([try item(model).id], in: model.cleanUpItems)
        XCTAssertTrue(ticks.contains(try item(model)), "the person may have dealt with it")
        await model.cleanUp([try item(model)])?.value
        XCTAssertTrue(exists(draft))
        try assertHeld("after it was tried again")

        try commit("later.txt", in: folder)
        await model.refreshRepos()
        XCTAssertEqual(try item(model).reason.group, .lookFirst)
        XCTAssertNotEqual(CleanUpCopy.reason(try item(model).reason), "Another repo is inside its folder", "its commit changed")
        try git("reset", "-q", "--hard", "HEAD~1", in: folder)
        await model.refreshRepos()
        XCTAssertEqual(try item(model).reason, .mergedInto("main"), "and that was forgotten for good")

        await model.cleanUp([try item(model)])?.value
        try assertHeld("found once more")
        try FileManager.default.removeItem(at: inner)
        await model.cleanUp([try item(model)])?.value
        XCTAssertFalse(exists(folder))
        XCTAssertEqual(try branches(), ["main"])
    }

    func testAFolderThatWentWhileItsBranchStayedIsSaid() async throws {
        try makeMergedBranch()
        try makeMergedBranch("chore/typos")
        let folder = try addFolder(), model = try await launched()
        try addHook(when: "prepared", "exit 1")
        await model.cleanUp([try item(model, "chore/typos"), try item(model)])?.value
        XCTAssertFalse(exists(folder))
        XCTAssertEqual(try branches(), [Self.branch, "main"])
        XCTAssertEqual(model.lastDeleted.map(\.branch), ["chore/typos"])
        XCTAssertEqual(try hiddenRefs().count, 1)
        XCTAssertEqual(
            model.actionHistory.first?.summary,
            "Removed the folder \(folder.path.abbreviatingHome) from api, but couldn't delete its branch fix/rate-limits: git couldn't delete it. The log has the details"
        )
        XCTAssertTrue(try logged(model).contains("git said: "))
        XCTAssertEqual(model.actionHistory.first?.failed, true)
        XCTAssertEqual(model.actionResult, "Deleted 1 branch. Removed the folder of fix/rate-limits, but couldn't delete the branch. See History.")
        XCTAssertTrue(model.actionResultFailed)
    }

    // git takes the folder before its own record of it, so it can fail with the folder already gone.
    func testAFolderThatWentAlthoughGitStillListsItIsSaid() async throws {
        try makeMergedBranch()
        let folder = try addFolder(), model = try await launched()
        try close(api.appendingPathComponent(".git/worktrees/\(folder.lastPathComponent)"))
        await model.cleanUp([try item(model)])?.value
        XCTAssertFalse(exists(folder))
        XCTAssertEqual(try branches(), [Self.branch, "main"])
        XCTAssertEqual(try hiddenRefs(), [])
        XCTAssertEqual(
            model.actionResult,
            "Removed the folder \(folder.path.abbreviatingHome) from api, but couldn't delete its branch fix/rate-limits: git still lists the folder."
        )
    }

    // Only an empty folder of git's own is left, so nothing is in the branch's way.
    func testAFolderAndItsRecordThatWentAlthoughGitFailedCountAsGone() async throws {
        let tip = try makeMergedBranch()
        let folder = try addFolder(), model = try await launched()
        try close(api.appendingPathComponent(".git/worktrees"))
        await model.cleanUp([try item(model)])?.value
        XCTAssertFalse(exists(folder))
        XCTAssertEqual(try branches(), ["main"])
        XCTAssertEqual(model.actionHistory.map(\.summary), [wasDeleted(tip) + " with its folder \(folder.path.abbreviatingHome)"])
    }

    // git has no record of the worktree any more, so no later try could remove what is left.
    func testAFolderThatWasOnlyPartlyDeletedIsSaidAndItsBranchStays() async throws {
        try makeMergedBranch()
        let folder = try addFolder(), inner = try addKeptFile(in: folder)
        try merge()
        let model = try await launched()
        let item = try item(model)
        try close(inner)
        await model.cleanUp([item])?.value

        XCTAssertEqual(try listedFolders(), 1)
        XCTAssertTrue(exists(inner.appendingPathComponent("kept.txt")))
        XCTAssertEqual(try branches(), [Self.branch, "main"])
        XCTAssertEqual(try hiddenRefs(), [])
        XCTAssertEqual(model.lastDeleted, [])
        let line = "Removed the folder \(folder.path.abbreviatingHome) from api, but some files are left in it, so its branch fix/rate-limits was kept"
        XCTAssertEqual(model.actionHistory.map(\.summary), [line])
        XCTAssertEqual(savedHistory().map(\.failed), [true])
        XCTAssertEqual(model.actionResult, line + ".")
        XCTAssertTrue(try logged(model).contains("Permission denied"))
    }

    func testAFolderOnNoBranchThatWasOnlyPartlyDeletedIsSaid() async throws {
        let folder = try world.folder("Code").appendingPathComponent("api-look")
        try makeBranch()
        let inner = try { try git("switch", "-q", Self.branch); return try addKeptFile(in: api) }()
        try git("switch", "-q", "main")
        try git("worktree", "add", "-q", "--detach", folder.path, Self.branch)
        let model = try await launched()
        XCTAssertFalse(exists(inner))
        let item = try item(model, nil)
        try close(folder.appendingPathComponent("inner"))
        await model.cleanUp([item])?.value
        XCTAssertEqual(try listedFolders(), 1)
        let line = "Removed the folder \(folder.path.abbreviatingHome) from api, but some files are left in it"
        XCTAssertEqual(model.actionHistory.map(\.summary), [line])
        XCTAssertEqual(model.actionHistory.map(\.failed), [true])
        XCTAssertEqual(model.actionResult, line + ".")
    }

    // The Worktrees page removes a folder the same way.
    func testTheWorktreesPageSaysWhenFilesAreLeft() async throws {
        try makeMergedBranch()
        let folder = try addFolder(), inner = try addKeptFile(in: folder), model = try await launched()
        let details = try XCTUnwrap(model.worktreeDetails.first { $0.worktree.branch == Self.branch })
        try close(inner)
        model.removeWorktree(details)
        await waitUntil("the removal to end") { !model.isActing }
        let line = "Removed the fix/rate-limits worktree from api, but some files are left in \(folder.path.abbreviatingHome)."
        XCTAssertEqual(model.actionResult, line)
        XCTAssertEqual(model.actionHistory.map(\.summary), [line])
        XCTAssertTrue(try logged(model).contains("Permission denied"))
    }

    // With git's record closed too, the worktree is still listed, and some of its files are gone.
    func testAFolderGitDidntFinishRemovingIsSaid() async throws {
        try makeMergedBranch()
        let folder = try addFolder(), inner = try addKeptFile(in: folder)
        try merge()
        let model = try await launched()
        let item = try item(model)
        try close(inner)
        try close(api.appendingPathComponent(".git/worktrees/\(folder.lastPathComponent)"))
        try await assertKept(
            model, item, folder: inner.appendingPathComponent("kept.txt"),
            line: "Couldn't delete fix/rate-limits in api: git didn't finish removing its folder, "
                + "so some files in \(folder.path.abbreviatingHome) may already be gone"
        )
    }

    // git runs a second git to look for changes before it removes a folder, and here that one always fails.
    func testAFolderGitRefusesToRemoveIsSaidPlainlyAndGitsWordsGoToTheLog() async throws {
        try makeMergedBranch()
        let folder = try addFolder(), model = try await launched()
        let item = try item(model)
        let tools = try world.folder("tools"), broken = tools.appendingPathComponent("git")
        try "#!/bin/sh\nexit 1\n".write(to: broken, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: broken.path)
        Git.environment["GIT_EXEC_PATH"] = tools.path
        try await assertKept(
            model, item, folder: folder, line: "Couldn't delete fix/rate-limits in api: git wouldn't remove its folder. The log has the details"
        )
        XCTAssertTrue(try logged(model).contains("git said: "))
    }

    func testAFolderOnNoBranchThatWentAlthoughGitFailedCountsAsGone() async throws {
        let folder = try addFolderOnNoBranch(at: "main"), model = try await launched()
        try close(api.appendingPathComponent(".git/worktrees/\(folder.lastPathComponent)"))
        await model.cleanUp([try item(model, nil)])?.value
        XCTAssertFalse(exists(folder))
        XCTAssertEqual(model.actionResult, "Removed the folder \(folder.path.abbreviatingHome) from api.")
    }

    func testNothingIsTouchedWhenTheCommitCantBeSaved() async throws {
        try makeMergedBranch()
        let folder = try addFolder(), model = try await launched()
        try Data().write(to: api.appendingPathComponent(".git/refs/repo-sync"))
        try await assertKept(
            model, try item(model), folder: folder, line: "Couldn't delete fix/rate-limits in api: its last commit couldn't be saved"
        )
    }

    // Stopped right after the branch went, git reports a failure, and the saved commit is then the only copy.
    func testABranchThatWentAlthoughGitFailedKeepsItsSavedCommit() async throws {
        let tip = try makeBranch()
        let model = try await launched()
        try addHook(when: "committed", "kill -9 $PPID")
        await model.cleanUp([try item(model)])?.value
        XCTAssertEqual(try branches(), ["main"])
        XCTAssertEqual(model.actionHistory.map(\.summary), [wasDeleted(tip)])
        XCTAssertEqual(try hiddenRefs(), model.lastDeleted.map { "\(tip) \($0.ref)" })
        XCTAssertEqual(try hiddenRefs().count, 1)
    }

    // The branch went, and git can't be asked about it, so its saved commit is offered in case.
    func testABranchThatMayBeGoneCanBePutBackFromItsHistoryLine() async throws {
        let tip = try makeBranch()
        let model = try await launched()
        let item = try item(model)
        // A branch on a commit that isn't here stops git from listing any.
        let broken = api.appendingPathComponent(".git/refs/heads/broken")
        try addHook(when: "committed", "echo \(String(repeating: "12", count: 20)) > '\(broken.path)'; kill -9 $PPID")
        await model.cleanUp([item])?.value
        try FileManager.default.removeItem(at: broken)

        XCTAssertEqual(try branches(), ["main"])
        XCTAssertEqual(model.actionHistory.map(\.summary), ["Couldn't delete fix/rate-limits in api: git couldn't say whether it's gone"])
        XCTAssertEqual(model.actionHistory.map(\.failed), [true])
        let saved = try XCTUnwrap(model.actionHistory.first?.deleted)
        XCTAssertEqual(try hiddenRefs(), ["\(tip) \(saved.ref)"])
        XCTAssertEqual(savedHistory(), model.actionHistory)
        XCTAssertEqual(model.actionHistory.first?.putBackOffer(repoKeys: [RepoPaths.key(api.path)]), PutBackOffer(branch: saved, isRepoFound: true))
        try FileManager.default.removeItem(at: api.appendingPathComponent(".git/hooks/reference-transaction"))
        await model.putBack([saved])?.value
        XCTAssertEqual(try git("rev-parse", Self.branch), tip)
        XCTAssertEqual(try hiddenRefs(), [])
    }

    func testARepoThatCantBeReadSaysWhy() async throws {
        try makeMergedBranch()
        let model = try await launched()
        let item = try item(model)
        try git("config", "core.bare", "true")
        try await assertKept(model, item, line: "Couldn't delete fix/rate-limits in api: its worktrees couldn't be listed")

        try git("config", "core.bare", "false")
        try Data("1234567890123456789012345678901234567890\n".utf8).write(to: api.appendingPathComponent(".git/refs/stash"))
        await model.cleanUp([item])?.value
        XCTAssertEqual(model.actionResult, "Couldn't delete fix/rate-limits in api: its stashes couldn't be listed.")
        XCTAssertEqual(try git("rev-parse", "refs/heads/\(Self.branch)"), item.tip)
    }

    // Without origin's main there is no telling what isn't merged.
    func testABranchWhoseCommitsCantBeCountedIsKept() async throws {
        try makeBranch()
        let model = try await launched()
        let item = try item(model)
        try git("update-ref", "-d", "refs/remotes/origin/main")
        try await assertKept(model, item, line: "Couldn't delete fix/rate-limits in api: its commits couldn't be counted")
    }

    // MARK: Several

    func testAFolderOnNoBranchIsKeptOnceTheBranchThatHeldItsCommitIsGone() async throws {
        let tip = try makeBranch(), folder = try addFolderOnNoBranch(at: tip)
        let model = try await launched()
        await model.cleanUp([try item(model), try item(model, nil)])?.value
        XCTAssertEqual(try branches(), ["main"])
        XCTAssertTrue(exists(folder))
        XCTAssertEqual(model.actionHistory.map(\.summary), [
            "Kept the folder \(folder.path.abbreviatingHome) in api: it changed since it was checked", wasDeleted(tip),
        ])
        XCTAssertEqual(model.actionResult, "Deleted 1 branch. Kept 1 that changed.")
        XCTAssertTrue(model.actionResultFailed)
    }

    func testOneFailureInTheMiddleDoesntStopTheRest() async throws {
        let names = (1...5).map { "spike/cache-\($0)" }
        for name in names { try makeMergedBranch(name) }
        let model = try await launched()
        try Data().write(to: api.appendingPathComponent(".git/refs/heads/spike/cache-3.lock"))
        await model.cleanUp(try names.map { try item(model, $0) })?.value
        XCTAssertEqual(try branches(), ["main", "spike/cache-3"])
        XCTAssertEqual(model.actionHistory.map(\.failed), [false, false, true, false, false])
        XCTAssertEqual(model.actionHistory[2].summary, "Couldn't delete spike/cache-3 in api: git couldn't delete it. The log has the details")
        let said = try logged(model).components(separatedBy: "\n").filter { $0.contains("git said: ") }
        XCTAssertEqual(said.count, 1)
        XCTAssertTrue(said.first?.contains("spike/cache-3") == true, "git's own words, which name the branch: \(said)")
        XCTAssertEqual(model.lastDeleted.map(\.branch), names.filter { $0 != "spike/cache-3" })
        XCTAssertEqual(try hiddenRefs().count, 4)
        XCTAssertEqual(model.actionResult, "Deleted 4 branches. Couldn't delete 1. See History.")
    }

    func testVoiceOverHearsHowACleanUpAndPuttingBackEndedOnceEachAndNoSteps() async throws {
        let names = (1...3).map { "spike/cache-\($0)" }
        for name in names { try makeMergedBranch(name) }
        let model = try await launched()
        var spoken: [String] = []
        model.onSpeak { spoken.append($0) }
        await model.cleanUp(try names.map { try item(model, $0) })?.value
        XCTAssertEqual(spoken, ["Deleted 3 branches."])
        await model.putBack(model.lastDeleted)?.value
        XCTAssertEqual(spoken.dropFirst().map { $0 }, [try XCTUnwrap(model.actionResult)])
    }

    func testADeleteAndAPutBackAreCountedUntilTheirResultShows() async throws {
        try makeMergedBranch()
        let model = try await launched()
        var seen: [CountedRun.Kind?] = []
        let atResult = model.$actionResult.dropFirst().sink { if $0 != nil { seen.append(model.countedRun?.kind) } }
        let atStart = model.$countedRun.dropFirst().sink { seen.append($0?.kind) }
        defer { [atResult, atStart].forEach { $0.cancel() } }
        await model.cleanUp([try item(model)])?.value
        XCTAssertEqual(seen, [.deleting, nil, nil], "it ends right before the result shows, with no moment between them")
        seen = []
        await model.putBack(model.lastDeleted)?.value
        XCTAssertEqual(seen, [.puttingBack, nil, nil])
        seen = []
        await model.syncThisRepo(path: api.path)?.value
        XCTAssertEqual(seen, [nil, nil, nil], "nothing else is counted on the page")
    }

    func testRowsLeaveTheListAsTheyGoAndAKeptOneStays() async throws {
        let names = (1...4).map { "spike/cache-\($0)" }
        for name in names { try makeMergedBranch(name) }
        let model = try await launched()
        try Data().write(to: api.appendingPathComponent(".git/refs/heads/spike/cache-2.lock"))
        var listed: [Int: [String]] = [:]
        let watching = model.$actionProgress.sink { listed[$0.done] = model.cleanUpItems.compactMap(\.branch) }
        let deleting = model.cleanUp(try names.map { try item(model, $0) })
        await deleting?.value
        watching.cancel()
        XCTAssertEqual(listed, [0: names, 1: Array(names[1...]), 2: Array(names[1...]), 3: [names[1], names[3]], 4: [names[1]]])
        XCTAssertEqual(model.cleanUpItems.compactMap(\.branch), [names[1]], "and the refresh after it says the same")
    }

    // Quitting halfway must leave no saved commit that History doesn't offer.
    func testEachLineIsSavedBeforeTheNextItemStarts() async throws {
        let names = (1...3).map { "spike/cache-\($0)" }
        for name in names { try makeMergedBranch(name) }
        let model = try await launched()
        var saved: [Int: [String]] = [:]
        let watching = model.$actionProgress.sink { [unowned self] in
            saved[$0.done] = savedHistory().compactMap(\.deleted?.branch)
        }
        await model.cleanUp(try names.map { try item(model, $0) })?.value
        watching.cancel()
        XCTAssertEqual(saved, [0: [], 1: [names[0]], 2: [names[1], names[0]], 3: [names[2], names[1], names[0]]])
    }

    // Quit lets the item being deleted finish, its line in History included, and starts no more.
    func testQuitDuringACleanUpWaitsForTheItemBeingDeletedAndStartsNoMore() async throws {
        let names = (1...3).map { "fix/cache-\($0)" }
        for name in names { try makeMergedBranch(name) }
        let model = try await launched()
        let items = try names.map { try item(model, $0) }
        let hold = world.root.appendingPathComponent("hold"), reached = world.root.appendingPathComponent("reached")
        try Data().write(to: hold)
        try addHook(when: "prepared", "touch '\(reached.path)'; while [ -e '\(hold.path)' ]; do sleep 0.02; done")
        let deleting = try XCTUnwrap(model.cleanUp(items))
        await waitUntil("the first branch to be held") { self.exists(reached) }

        var replies = 0
        var savedAtReply: [String?] = []
        let waits = model.prepareForQuit(within: 60) { [unowned self] in
            replies += 1
            savedAtReply = savedHistory().map(\.deleted?.branch)
        }
        XCTAssertTrue(waits, "Quit didn't wait for the delete")
        XCTAssertEqual(replies, 0)
        try FileManager.default.removeItem(at: hold)
        await deleting.value
        await waitUntil("Quit to get its answer") { replies > 0 }

        XCTAssertEqual(savedAtReply, [names[0]])
        XCTAssertEqual(try branches(), [names[1], names[2], "main"])
        XCTAssertEqual(model.actionHistory.count, 1)
        XCTAssertEqual(replies, 1)
        XCTAssertFalse(model.prepareForQuit {}, "Quit waits for a delete that has ended")
    }

    func testNoGitCommandIsForced() async throws {
        try makeMergedBranch()
        try makeMergedBranch("fix/dirty")
        try makeMergedBranch("fix/missing")
        let clean = try addFolder(), dirty = try addFolder("fix/dirty"), missing = try addFolder("fix/missing"), alone = try addFolderOnNoBranch(at: "main")
        try FileManager.default.removeItem(at: missing)
        let model = try await launched()
        let items = model.cleanUpItems
        XCTAssertEqual(items.count, 4)
        try write("draft.txt", in: dirty)
        let trace = try GitTrace(in: world.root)
        await model.cleanUp(items)?.value
        XCTAssertEqual([clean, dirty, alone].map(exists), [false, true, false])
        XCTAssertEqual(model.actionResult, "Deleted 2 branches and 2 folders. Kept 1 that changed.")
        let commands = try trace.commands().map(\.arguments)
        XCTAssertEqual(commands.filter { $0.starts(with: ["worktree", "remove"]) }.count, 3)
        XCTAssertEqual(commands.filter { $0.contains { $0.hasPrefix("--force") || $0 == "-f" || $0 == "-ff" || $0 == "-D" } }, [])
    }

    // Remembered dates and counts are for showing, so each is read again, and those of the branches that stay are still good after.
    func testOnlyTheBranchesThatGoAreReadAgain() async throws {
        for index in 1...5 { try makeBranch("spike/cache-\(index)") }
        let model = try await launched()
        let trace = try GitTrace(in: world.root)
        await model.cleanUp([try item(model, "spike/cache-1")])?.value
        XCTAssertEqual(model.cleanUpItems.count, 4)
        XCTAssertEqual(try trace.commands().filter { $0.arguments.first == "reflog" }.map { $0.arguments[5] }, ["refs/heads/spike/cache-1"])
        XCTAssertFalse(try trace.commands().contains { $0.arguments.first == "rev-list" && $0.arguments.contains { $0.contains("cache-2") } })
    }

    // MARK: What the result bar can put back

    func testWhatWasDeletedIsOfferedUntilTheNextMessage() async throws {
        let model = try await launched()
        func deleteAgain() async throws {
            try git("branch", "-q", "--no-track", Self.branch, "main~0")
            await model.loadLive()
            await model.cleanUp([try item(model)])?.value
            XCTAssertEqual(model.lastDeleted.map(\.branch), [Self.branch])
        }
        try await deleteAgain()
        model.dismissActionResult()
        XCTAssertEqual(model.lastDeleted, [])

        try await deleteAgain()
        await model.runAction { ("Something else", false) }?.value
        XCTAssertEqual(model.lastDeleted, [])

        try await deleteAgain()
        model.showResult("Something else", failed: false)
        XCTAssertEqual(model.lastDeleted, [])

        try await deleteAgain()
        for _ in 1...AppModel.resultMenuOpens { model.menuOpened() }
        XCTAssertNil(model.actionResult)
        XCTAssertEqual(model.lastDeleted, [])
    }

    func testWhatWasDeletedFollowsARepoThatMoves() async throws {
        try makeMergedBranch()
        let model = try await launched()
        await model.cleanUp([try item(model)])?.value
        let moved = MoveItem(repo: try XCTUnwrap(model.repos.first), worktreesInside: 0)
        model.followMove(MoveResult(item: moved, outcome: .moved(newPath: world.path("Work/api"))))
        XCTAssertEqual(model.lastDeleted.map(\.repoPath), [world.path("Work/api")])
        XCTAssertEqual(model.actionHistory.first?.deleted, model.lastDeleted.first)
    }
}
