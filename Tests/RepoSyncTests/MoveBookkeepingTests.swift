import XCTest
@testable import RepoSync

final class MoveBookkeepingTests: XCTestCase {
    private let home = FileManager.default.homeDirectoryForCurrentUser.path
    private var code: String { home + "/Code" }
    private var infra: String { home + "/Code/infra" }
    private var work: String { home + "/Work" }

    private func repo(_ name: String, in folder: String? = nil) -> RepoRef {
        let folder = folder ?? code
        return RepoRef(name: name, url: URL(fileURLWithPath: folder + "/" + name, isDirectory: true), owner: "infra-org", folder: folder)
    }

    private func item(_ name: String, in folder: String? = nil, worktrees: Int = 0) -> MoveItem {
        MoveItem(repo: repo(name, in: folder), worktreesInside: worktrees)
    }

    private func status(_ name: String, in folder: String? = nil) -> RepoStatus {
        RepoStatus(name: name, path: (folder ?? code) + "/" + name, outcome: .current, lastPulled: Date(timeIntervalSince1970: 1_700_000_000))
    }

    private var state: MovePathState {
        MovePathState(
            statuses: [status("deploy"), status("shared-ci"), status("broken"), status("web")],
            knownPaths: [code + "/deploy", code + "/broken", code + "/web", code + "/gone"],
            pendingDeletionPaths: [code + "/gone"],
            exclusions: [code + "/Deploy/"],
            resolvedOwners: [code + "/deploy": ResolvedOwner(owner: "infra-org"), code + "/web": ResolvedOwner(owner: "infra-org")],
            githubNames: [:],
            archivedPaths: []
        )
    }

    // MARK: Per-path state

    func testMovedReposTakeTheirStateToTheNewPathAndFailedOnesKeepIt() {
        let results = [
            MoveResult(item: item("deploy"), outcome: .moved(newPath: infra + "/deploy")),
            MoveResult(item: item("web"), outcome: .movedWithoutRepair(newPath: infra + "/web", reason: "Timed out")),
            MoveResult(item: item("broken"), outcome: .failed(reason: "Permission denied"))
        ]

        let updated = MoveBookkeeping.applying(results, to: state)

        XCTAssertEqual(updated.statuses.map(\.path), [infra + "/deploy", code + "/shared-ci", code + "/broken", infra + "/web"])
        XCTAssertEqual(updated.statuses[0].lastPulled, state.statuses[0].lastPulled)
        XCTAssertEqual(updated.knownPaths, [infra + "/deploy", code + "/broken", infra + "/web", code + "/gone"])
        XCTAssertEqual(updated.pendingDeletionPaths, [code + "/gone"])
        XCTAssertEqual(updated.exclusions, [infra + "/deploy"])
        XCTAssertEqual(updated.resolvedOwners.mapValues(\.owner), [infra + "/deploy": "infra-org", infra + "/web": "infra-org"])
    }

    func testAMovedRepoTakesItsGitHubNameToTheNewPathAndOneThatDidntMoveKeepsIt() {
        let before = MovePathState(
            statuses: [], knownPaths: ["/old/backend", "/old/web"], pendingDeletionPaths: [], exclusions: [], resolvedOwners: [:],
            githubNames: ["/old/backend": "core-api", "/old/web": "web-app"], archivedPaths: []
        )
        let backend = RepoRef(name: "backend", url: URL(fileURLWithPath: "/old/backend", isDirectory: true), owner: "acme-web", folder: "/old")
        let moved = MoveItem(repo: backend, worktreesInside: 0)

        let updated = MoveBookkeeping.applying([MoveResult(item: moved, outcome: .moved(newPath: "/new/backend"))], to: before)

        XCTAssertEqual(updated.githubNames, ["/new/backend": "core-api", "/old/web": "web-app"])
    }

    func testDeletedBranchesFollowTheirRepoAndOneThatDidntMoveStays() {
        func run(_ path: String) -> ActionRun {
            ActionRun(started: Date(timeIntervalSince1970: 1_797_000_000), summary: path, deleted: DeletedBranch(
                repoPath: path, repoName: "deploy", branch: "fix/rate-limits", tip: "abc", ref: "refs/repo-sync/deleted/1797000000-abcd/fix/rate-limits",
                remote: "origin", merge: nil, deleted: Date(timeIntervalSince1970: 1_797_000_000)
            ))
        }
        let plain = ActionRun(started: Date(timeIntervalSince1970: 1), summary: "Plain")
        let before = [run(code + "/deploy"), plain, run(code + "/Deploy"), run(code + "/web"), run(work + "/deploy")]
        func paths(_ outcome: MoveOutcome) -> [String?] {
            MoveBookkeeping.following(MoveResult(item: item("deploy"), outcome: outcome), in: before).map { $0.deleted?.repoPath }
        }
        let moved = [infra + "/deploy", nil, infra + "/deploy", code + "/web", work + "/deploy"]
        XCTAssertEqual(paths(.moved(newPath: infra + "/deploy")), moved)
        XCTAssertEqual(paths(.movedWithoutRepair(newPath: infra + "/deploy", reason: "Timed out")), moved)
        XCTAssertEqual(paths(.failed(reason: "Permission denied")), before.map { $0.deleted?.repoPath })
    }

    func testAMovedRepoTakesItsArchivedMarkToTheNewPath() {
        let before = MovePathState(
            statuses: [], knownPaths: nil, pendingDeletionPaths: [], exclusions: [], resolvedOwners: [:], githubNames: [:],
            archivedPaths: [RepoPaths.key(code + "/Deploy"), RepoPaths.key(code + "/web")]
        )

        let updated = MoveBookkeeping.applying([MoveResult(item: item("deploy"), outcome: .moved(newPath: infra + "/deploy"))], to: before)

        XCTAssertEqual(updated.archivedPaths, [RepoPaths.key(infra + "/deploy"), RepoPaths.key(code + "/web")])
    }

    func testNothingKnownStaysNothingKnown() {
        var unknown = state
        unknown.knownPaths = nil

        let updated = MoveBookkeeping.applying([MoveResult(item: item("deploy"), outcome: .moved(newPath: infra + "/deploy"))], to: unknown)

        XCTAssertNil(updated.knownPaths)
    }

    // MARK: Result line

    func testResultSaysWhatMovedAndWhatStayed() {
        let moving = (1...13).map { item("repo-\($0)") }
        let plan = MovePlan(
            org: "infra-org", from: [code], to: infra, moving: moving, staying: [(name: "shared-ci", reason: "Name taken in ~/Code/infra")]
        )
        let results = moving.map { MoveResult(item: $0, outcome: .moved(newPath: infra + "/" + $0.repo.name)) }

        let summary = MoveSummary.text(plan: plan, results: results)

        XCTAssertEqual(summary.text, "Moved 13 repos to ~/Code/infra. shared-ci stayed in ~/Code.")
        XCTAssertFalse(summary.failed)
    }

    func testOneRepoMovedByNameAndSeveralStayedByName() {
        let plan = MovePlan(
            org: "infra-org", from: [code], to: infra, moving: [item("deploy")],
            staying: [(name: "a", reason: "Another drive"), (name: "b", reason: "Another drive")]
        )

        let summary = MoveSummary.text(plan: plan, results: [MoveResult(item: item("deploy"), outcome: .moved(newPath: infra + "/deploy"))])

        XCTAssertEqual(summary.text, "Moved deploy to ~/Code/infra. a and b stayed in ~/Code.")
    }

    func testFailuresStayAndSayWhyAndAMoveWithoutRepairSaysSo() {
        let plan = MovePlan(org: "infra-org", from: [code], to: infra, moving: [item("deploy"), item("web"), item("broken")], staying: [])
        let results = [
            MoveResult(item: item("deploy"), outcome: .moved(newPath: infra + "/deploy")),
            MoveResult(item: item("web"), outcome: .movedWithoutRepair(newPath: infra + "/web", reason: "fatal: bad worktree")),
            MoveResult(item: item("broken"), outcome: .failed(reason: "Permission denied"))
        ]

        let summary = MoveSummary.text(plan: plan, results: results)

        XCTAssertEqual(
            summary.text,
            "Moved 2 repos to ~/Code/infra. broken stayed in ~/Code. broken couldn't move: Permission denied. "
                + "web: Moved to ~/Code/infra/web, but couldn't repair its worktrees: fatal: bad worktree."
        )
        XCTAssertTrue(summary.failed)
    }

    func testManyStayingAreCountedAndSeveralOldFoldersAreNamed() {
        let plan = MovePlan(
            org: "infra-org", from: [code, work], to: infra, moving: [],
            staying: ["a", "b", "c", "d"].map { (name: $0, reason: "Another drive") }
        )

        XCTAssertEqual(MoveSummary.text(plan: plan, results: []).text, "4 repos stayed in ~/Code and ~/Work.")
    }

    func testStayedNamesOnlyTheFoldersTheStayingAndFailedReposAreIn() {
        let plan = MovePlan(
            org: "infra-org", from: [code, work], to: infra, moving: [item("deploy"), item("broken")],
            staying: [(name: "archive", reason: "Another drive")], stayingFrom: [work]
        )
        let results = [
            MoveResult(item: item("deploy"), outcome: .moved(newPath: infra + "/deploy")),
            MoveResult(item: item("broken"), outcome: .failed(reason: "Permission denied"))
        ]

        XCTAssertEqual(MovePaneCopy.stayingTitle(plan), "Staying in ~/Work")
        XCTAssertEqual(
            MoveSummary.text(plan: plan, results: results).text,
            "Moved deploy to ~/Code/infra. archive and broken stayed in ~/Work and ~/Code. broken couldn't move: Permission denied."
        )
    }

    // MARK: Pane copy

    func testLeaveSaysTheReposKeepSyncingAndTheFolderStillChanges() {
        let plan = MovePlan(org: "infra-org", from: [code], to: infra, moving: [item("deploy")], staying: [])

        XCTAssertEqual(MovePaneCopy.leaveNote(plan).plain, "If you leave them, they keep syncing where they are, and infra-org's folder still changes to ~/Code/infra.")
    }

    // Moving repos left behind earlier changes no folder, so leaving them again only keeps them where they are.
    func testLeavingReposLeftBehindEarlierChangesNoFolder() {
        let plan = MovePlan(org: "infra-org", from: [code], to: infra, moving: [item("deploy")], staying: [])

        XCTAssertEqual(MovePaneCopy.leaveNote(plan, changesFolder: false).plain, "If you leave them, they keep syncing where they are.")
    }

    func testLeadCountsEveryRepoOfTheOrgOutsideTheNewFolder() {
        let plan = MovePlan(
            org: "infra-org", from: [code], to: infra, moving: (1...13).map { item("repo-\($0)") },
            staying: [(name: "shared-ci", reason: "Name taken in ~/Code/infra")]
        )

        XCTAssertEqual(MovePaneCopy.lead(plan).plain, "14 infra-org repos are in ~/Code. Move them to ~/Code/infra?")
        XCTAssertEqual(MovePaneCopy.movingTitle(plan), "Moving 13")
        XCTAssertEqual(MovePaneCopy.stayingTitle(plan), "Staying in ~/Code")
        XCTAssertEqual(MovePaneCopy.moveButton(count: 13), "Move 13 repos")
        XCTAssertEqual(MovePaneCopy.moveButton(count: 1), "Move 1 repo")
        XCTAssertEqual(MovePaneCopy.hint(isSyncing: true), "A sync is running. You can move these when it finishes.")
        XCTAssertEqual(MovePaneCopy.hint(isSyncing: false), MovePaneCopy.note)
    }

    func testWhenNothingCanMoveTheLeadSaysSoInsteadOfAsking() {
        let plan = MovePlan(
            org: "infra-org", from: [code], to: infra, moving: [],
            staying: [(name: "a", reason: "Another drive"), (name: "b", reason: "Another drive")]
        )
        let one = MovePlan(org: "infra-org", from: [code], to: infra, moving: [], staying: [(name: "a", reason: "Another drive")])

        XCTAssertEqual(MovePaneCopy.lead(plan).plain, "None of the 2 infra-org repos in ~/Code can move to ~/Code/infra. The reasons are below.")
        XCTAssertEqual(MovePaneCopy.lead(one).plain, "The infra-org repo in ~/Code can't move to ~/Code/infra. The reason is below.")
    }

    func testLongListsShowTwoNamesAndCountTheRest() {
        XCTAssertEqual(MovePaneCopy.shownCount(total: 13, expanded: false), 2)
        XCTAssertEqual(MovePaneCopy.shownCount(total: 13, expanded: true), 13)
        XCTAssertEqual(MovePaneCopy.shownCount(total: 3, expanded: false), 3)
        XCTAssertEqual(MovePaneCopy.more(11), "and 11 more")
    }

    func testWorktreesThatGoAlongAreNoted() {
        XCTAssertNil(MovePaneCopy.worktrees(0))
        XCTAssertEqual(MovePaneCopy.worktrees(1), "and 1 worktree")
        XCTAssertEqual(MovePaneCopy.worktrees(2), "and 2 worktrees")
    }
}
