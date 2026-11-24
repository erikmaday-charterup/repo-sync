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
            resolvedOwners: [code + "/deploy": "infra-org", code + "/web": "infra-org"]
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
        XCTAssertEqual(updated.resolvedOwners, [infra + "/deploy": "infra-org", infra + "/web": "infra-org"])
    }

    func testNothingKnownStaysNothingKnown() {
        var unknown = state
        unknown.knownPaths = nil

        let updated = MoveBookkeeping.applying([MoveResult(item: item("deploy"), outcome: .moved(newPath: infra + "/deploy"))], to: unknown)

        XCTAssertNil(updated.knownPaths)
    }

    // MARK: Folders left behind

    func testLeavingThemLeavesEveryOldFolder() {
        let plan = MovePlan(org: "infra-org", from: [code, work], to: infra, moving: [item("deploy"), item("api", in: work)], staying: [])

        XCTAssertEqual(MoveBookkeeping.foldersLeft(leaving: plan), [code, work])
    }

    func testAfterMovingOnlyFoldersStillHoldingReposAreLeft() {
        let repos = [repo("deploy"), repo("shared-ci"), repo("api", in: work), repo("docs", in: home + "/Docs")]
        let plan = MovePlan(
            org: "infra-org", from: [code, work, home + "/Docs"], to: infra,
            moving: [item("deploy"), item("api", in: work), item("docs", in: home + "/Docs")],
            staying: [(name: "shared-ci", reason: "Name taken in ~/Code/infra")]
        )
        let results = [
            MoveResult(item: item("deploy"), outcome: .moved(newPath: infra + "/deploy")),
            MoveResult(item: item("api", in: work), outcome: .failed(reason: "Permission denied")),
            MoveResult(item: item("docs", in: home + "/Docs"), outcome: .movedWithoutRepair(newPath: infra + "/docs", reason: "Timed out"))
        ]

        XCTAssertEqual(MoveBookkeeping.foldersLeft(after: results, plan: plan, repos: repos), [code, work])
    }

    func testAfterMovingEverythingNoFolderIsLeft() {
        let plan = MovePlan(org: "infra-org", from: [code], to: infra, moving: [item("deploy")], staying: [])

        let left = MoveBookkeeping.foldersLeft(
            after: [MoveResult(item: item("deploy"), outcome: .moved(newPath: infra + "/deploy"))], plan: plan, repos: [repo("deploy")]
        )

        XCTAssertEqual(left, [])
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

    // MARK: Pane copy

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
