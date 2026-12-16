import XCTest
@testable import RepoSync

final class BackToMainPlannerTests: XCTestCase {
    private func checkout(
        path: String = "/repos/app",
        branch: String? = "feature",
        defaultBranch: String = "main",
        operation: InProgressOperation? = nil,
        defaultBranchWorktree: String? = nil,
        headIsKept: Bool = true,
        untrackedCollisions: [String] = [],
        submoduleChanged: Bool = false,
        changedFiles: [ChangedFile] = [],
        inspectionError: String? = nil
    ) -> RepoCheckout {
        RepoCheckout(
            path: path,
            branch: branch,
            head: "abc1234",
            defaultBranch: defaultBranch,
            operation: operation,
            defaultBranchWorktree: defaultBranchWorktree,
            headIsKept: headIsKept,
            untrackedCollisions: untrackedCollisions,
            submoduleChanged: submoduleChanged,
            changedFiles: changedFiles,
            inspectionError: inspectionError
        )
    }

    private let edited = [ChangedFile(status: "M", path: "a.txt")]

    func testInProgressOperationsBlock() {
        let expected: [(InProgressOperation, String)] = [
            (.rebase, "Rebase in progress"),
            (.am, "git am in progress"),
            (.merge, "Merge in progress"),
            (.cherryPick, "Cherry-pick in progress"),
            (.revert, "Revert in progress"),
            (.bisect, "Bisect in progress"),
        ]
        for (operation, reason) in expected {
            XCTAssertEqual(BackToMainPlanner.status(of: checkout(operation: operation)), .blocked(reason: reason))
        }
    }

    func testInspectionErrorBlocks() {
        XCTAssertEqual(
            BackToMainPlanner.status(of: checkout(inspectionError: "fatal: bad object")),
            .blocked(reason: "Couldn't read this repo: fatal: bad object")
        )
    }

    func testInspectionErrorWinsOverInProgressOperation() {
        XCTAssertEqual(
            BackToMainPlanner.status(of: checkout(operation: .rebase, inspectionError: "fatal: oops")),
            .blocked(reason: "Couldn't read this repo: fatal: oops")
        )
    }

    func testOperationWinsOverEverythingElse() {
        let state = checkout(operation: .merge, defaultBranchWorktree: "/w", headIsKept: false, untrackedCollisions: ["x"], submoduleChanged: true)
        XCTAssertEqual(BackToMainPlanner.status(of: state), .blocked(reason: "Merge in progress"))
    }

    func testDefaultBranchOpenInWorktreeBlocks() {
        XCTAssertEqual(
            BackToMainPlanner.status(of: checkout(defaultBranchWorktree: "/other"), folderExists: { _ in true }),
            .blocked(reason: "main is open in a worktree")
        )
    }

    func testDefaultBranchWorktreeWithMissingFolderPointsToTheWorktreesTab() {
        XCTAssertEqual(
            BackToMainPlanner.status(of: checkout(defaultBranchWorktree: "/gone"), folderExists: { _ in false }),
            .blocked(reason: "main is open in a worktree. See Worktrees in the Repo Sync window.")
        )
    }

    func testDetachedOnUnkeptCommitsBlocks() {
        XCTAssertEqual(
            BackToMainPlanner.status(of: checkout(branch: nil, headIsKept: false)),
            .blocked(reason: "Detached on commits no branch keeps")
        )
    }

    func testDetachedOnKeptCommitsIsReady() {
        XCTAssertEqual(BackToMainPlanner.status(of: checkout(branch: nil, headIsKept: true)), .ready)
    }

    func testCollisionsBlock() {
        XCTAssertEqual(
            BackToMainPlanner.status(of: checkout(untrackedCollisions: ["x.txt"])),
            .blocked(reason: "Untracked files would be overwritten by main")
        )
    }

    func testSubmoduleChangesBlock() {
        XCTAssertEqual(
            BackToMainPlanner.status(of: checkout(submoduleChanged: true)),
            .blocked(reason: "A submodule has changes")
        )
    }

    func testSubmoduleBlocksEvenWhenItsPathIsAlsoChanged() {
        let state = checkout(submoduleChanged: true, changedFiles: [ChangedFile(status: "M", path: "vendor/lib")])
        XCTAssertEqual(BackToMainPlanner.status(of: state), .blocked(reason: "A submodule has changes"))
    }

    func testMasterDefaultUsesItsName() {
        XCTAssertEqual(
            BackToMainPlanner.status(of: checkout(defaultBranch: "master", untrackedCollisions: ["x"])),
            .blocked(reason: "Untracked files would be overwritten by master")
        )
        XCTAssertEqual(
            BackToMainPlanner.status(of: checkout(defaultBranch: "master", defaultBranchWorktree: "/w"), folderExists: { _ in true }),
            .blocked(reason: "master is open in a worktree")
        )
    }

    func testChangedFilesNeedChoice() {
        XCTAssertEqual(BackToMainPlanner.status(of: checkout(changedFiles: edited)), .needsChoice(files: edited))
    }

    func testCleanIsReady() {
        XCTAssertEqual(BackToMainPlanner.status(of: checkout()), .ready)
    }

    func testOnDefaultIsLeftOut() {
        XCTAssertEqual(BackToMainPlanner.status(of: checkout(branch: "main")), .onDefault)
        let plan = BackToMainPlanner.plan([(name: "app", checkout: checkout(branch: "main"))], excludedPaths: [])
        XCTAssertTrue(plan.ready.isEmpty && plan.needsChoice.isEmpty && plan.blocked.isEmpty)
    }

    func testOnDefaultWinsOverBlockedReasons() {
        let state = checkout(branch: "main", operation: .rebase, inspectionError: "fatal: oops")
        XCTAssertEqual(BackToMainPlanner.status(of: state), .onDefault)
        let plan = BackToMainPlanner.plan([(name: "app", checkout: state)], excludedPaths: [])
        XCTAssertTrue(plan.ready.isEmpty && plan.needsChoice.isEmpty && plan.blocked.isEmpty)
    }

    func testDetachedIsNeverOnDefault() {
        XCTAssertNotEqual(BackToMainPlanner.status(of: checkout(branch: nil)), .onDefault)
    }

    func testExcludedReposLeftOut() {
        let plan = BackToMainPlanner.plan(
            [(name: "a", checkout: checkout(path: "/code/a")), (name: "b", checkout: checkout(path: "/code/b"))],
            excludedPaths: ["/code/a"]
        )
        XCTAssertEqual(plan.ready.map(\.name), ["b"])
        XCTAssertEqual(plan.eligibleCount, 1)
    }

    func testExclusionIsByPathSoASameNamedRepoElsewhereStays() {
        let plan = BackToMainPlanner.plan(
            [(name: "docs", checkout: checkout(path: "/code/docs")), (name: "docs", checkout: checkout(path: "/work/docs"))],
            excludedPaths: ["/Code/docs/"]
        )
        XCTAssertEqual(plan.ready.map(\.path), ["/work/docs"])
    }

    func testListsAreSortedByNameCaseInsensitively() {
        let plan = BackToMainPlanner.plan(
            [(name: "beta", checkout: checkout(path: "/b")), (name: "Alpha", checkout: checkout(path: "/a")), (name: "gamma", checkout: checkout(path: "/g"))],
            excludedPaths: []
        )
        XCTAssertEqual(plan.ready.map(\.name), ["Alpha", "beta", "gamma"])
    }

    func testDetachedItemHasNoBranchAndShowsDetached() {
        let plan = BackToMainPlanner.plan([(name: "a", checkout: checkout(path: "/a", branch: nil))], excludedPaths: [])
        guard let item = plan.ready.first else { return XCTFail("expected a ready item") }
        XCTAssertNil(item.branch)
        XCTAssertEqual(item.branchLabel, "detached")
    }

    func testABranchNamedDetachedStaysABranch() {
        let plan = BackToMainPlanner.plan([(name: "a", checkout: checkout(path: "/a", branch: "detached"))], excludedPaths: [])
        XCTAssertEqual(plan.ready.first?.branch, "detached")
    }

    func testCounts() {
        let plan = BackToMainPlanner.plan([
            (name: "r1", checkout: checkout(path: "/r1")),
            (name: "r2", checkout: checkout(path: "/r2")),
            (name: "c1", checkout: checkout(path: "/c1", changedFiles: edited)),
            (name: "c2", checkout: checkout(path: "/c2", changedFiles: edited)),
            (name: "b1", checkout: checkout(path: "/b1", operation: .rebase)),
        ], excludedPaths: [])
        XCTAssertEqual(plan.eligibleCount, 4)
        XCTAssertEqual(plan.moveCount(stashing: ["/c1"]), 3)
        XCTAssertEqual(plan.moveCount(stashing: ["/b1", "/nope"]), 2)
    }

    func testReplacingMovesAnItemToItsNewListInNameOrder() {
        let plan = BackToMainPlanner.plan([
            (name: "a", checkout: checkout(path: "/a")),
            (name: "b", checkout: checkout(path: "/b")),
            (name: "c", checkout: checkout(path: "/c", changedFiles: edited)),
        ], excludedPaths: [])
        let fresh = BackToMainItem(name: "b", path: "/b", branch: "feature", defaultBranch: "main", status: .needsChoice(files: edited))

        let replaced = plan.replacing(fresh)

        XCTAssertEqual(replaced.ready.map(\.path), ["/a"])
        XCTAssertEqual(replaced.needsChoice, [fresh, plan.needsChoice[0]])
        XCTAssertEqual(plan.ready.map(\.path), ["/a", "/b"])
    }

    func testReplacingWithOnDefaultDropsTheItem() {
        let plan = BackToMainPlanner.plan([(name: "a", checkout: checkout(path: "/a"))], excludedPaths: [])
        let back = BackToMainItem(name: "a", path: "/a", branch: "main", defaultBranch: "main", status: .onDefault)
        XCTAssertEqual(plan.replacing(back).eligibleCount, 0)
    }

    func testOnlyReposOffTheirDefaultBranchAreInspected() {
        let live = [
            RepoLive(name: "on-main", path: "/on-main", branch: "main", defaultBranch: "main", worktrees: []),
            RepoLive(name: "worktree-only", path: "/worktree-only", branch: "master", defaultBranch: "master",
                     worktrees: [Worktree(path: "/worktree-only-fix", branch: "fix")]),
            RepoLive(name: "feature", path: "/feature", branch: "feature", defaultBranch: "main", worktrees: []),
            RepoLive(name: "detached", path: "/detached", branch: "detached", defaultBranch: "main", worktrees: [])
        ]
        XCTAssertEqual(BackToMainPlanner.inspectionPaths(live), ["/feature", "/detached"])
    }

    private func item(_ name: String, _ status: BackToMainStatus) -> BackToMainItem {
        BackToMainItem(name: name, path: "/\(name)", branch: "feature", defaultBranch: "main", status: status)
    }

    func testRunListHonorsSkipForARepoThatBecameClean() {
        let shown = BackToMainPlan(ready: [item("a", .ready)], needsChoice: [item("b", .needsChoice(files: edited)), item("c", .needsChoice(files: edited))], blocked: [])
        let fresh = BackToMainPlan(ready: [item("a", .ready), item("b", .ready), item("c", .ready)], needsChoice: [], blocked: [])

        let list = BackToMainPlanner.runList(shown: shown, fresh: fresh, stashing: ["/c"])

        XCTAssertEqual(list.moves.map(\.item.name), ["a", "c"])
        XCTAssertEqual(list.moves.map(\.stash), [false, false])
        XCTAssertEqual(list.skipped, ["b"])
        XCTAssertEqual(list.blocked, [])
    }

    func testRunListLeavesOutReposThePaneDidNotShow() {
        let shown = BackToMainPlan(ready: [item("a", .ready)], needsChoice: [], blocked: [item("z", .blocked(reason: "Rebase in progress"))])
        let fresh = BackToMainPlan(ready: [item("a", .ready), item("new", .ready), item("z", .ready)], needsChoice: [item("late", .needsChoice(files: edited))], blocked: [])

        let list = BackToMainPlanner.runList(shown: shown, fresh: fresh, stashing: ["/late"])

        XCTAssertEqual(list.moves.map(\.item.name), ["a"])
        XCTAssertEqual(list.skipped, [])
    }

    func testRunListStashesChosenReposAndSkipsReadyOnesThatGotChanges() {
        let shown = BackToMainPlan(ready: [item("a", .ready)], needsChoice: [item("b", .needsChoice(files: edited))], blocked: [])
        let fresh = BackToMainPlan(ready: [], needsChoice: [item("a", .needsChoice(files: edited)), item("b", .needsChoice(files: edited))], blocked: [])

        let list = BackToMainPlanner.runList(shown: shown, fresh: fresh, stashing: ["/b"])

        XCTAssertEqual(list.moves.map(\.item.name), ["b"])
        XCTAssertEqual(list.moves.map(\.stash), [true])
        XCTAssertEqual(list.skipped, ["a"])
    }

    func testRunListReportsAConfirmedRepoThatIsNowBlocked() {
        let shown = BackToMainPlan(ready: [item("a", .ready)], needsChoice: [item("b", .needsChoice(files: edited))], blocked: [])
        let blockedA = item("a", .blocked(reason: "Merge in progress"))
        let fresh = BackToMainPlan(ready: [], needsChoice: [], blocked: [blockedA, item("b", .blocked(reason: "Rebase in progress"))])

        let list = BackToMainPlanner.runList(shown: shown, fresh: fresh, stashing: [])

        XCTAssertTrue(list.moves.isEmpty)
        XCTAssertEqual(list.blocked, [blockedA])
        XCTAssertEqual(list.skipped, ["b"])
    }

    func testThePlanCarriesEachCheckoutsUnpushedCount() {
        let plan = BackToMainPlanner.plan([("api", checkout(path: "/code/api", branch: "feature/login-form")),
                                           ("web-app", checkout(path: "/code/web-app", branch: "spike/new-cache"))],
                                          excludedPaths: [], unpushed: ["/code/api": 3])
        XCTAssertEqual(plan.ready.map(\.unpushedCommits), [3, 0])
    }
}
