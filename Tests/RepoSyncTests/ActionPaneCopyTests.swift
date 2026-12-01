import XCTest
@testable import RepoSync

final class ActionPaneCopyTests: XCTestCase {
    private let stash = RepoSyncStash(
        repoName: "web-app", repoPath: "/tmp/web-app", hash: "abc", base: "def",
        branch: "feature/login-form", created: Date(), files: [ChangedFile(status: "M", path: "a.swift"), ChangedFile(status: "A", path: "b.swift")]
    )

    func testCountsAreSingularAware() {
        XCTAssertEqual(ActionPaneCopy.fileCount(1), "1 file")
        XCTAssertEqual(ActionPaneCopy.fileCount(3), "3 files")
        XCTAssertEqual(ActionPaneCopy.moveButton(count: 1), "Move 1 repo back")
        XCTAssertEqual(ActionPaneCopy.moveButton(count: 3), "Move 3 repos back")
        XCTAssertEqual(ActionPaneCopy.moving(done: 2, total: 3), "Moving 2 of 3")
        XCTAssertEqual(ActionPaneCopy.moreFiles(4), "and 4 more")
    }

    func testBackToMainLeadMarksTheBranchAsCode() {
        let lead = ActionPaneCopy.backToMainLead(repo: "web-app", branch: "fix/date-parsing")
        XCTAssertEqual(lead.plain, "web-app has uncommitted changes on fix/date-parsing.")
        XCTAssertTrue(lead.parts.contains(.code("fix/date-parsing")))
        XCTAssertEqual(
            ActionPaneCopy.backToMainHint(branch: "fix/date-parsing").plain,
            "Stashing keeps them in the Stashed list. Restore puts them back on fix/date-parsing."
        )
        XCTAssertEqual(ActionPaneCopy.keepButton, "Stay on this branch")
    }

    func testRestoreLeads() {
        XCTAssertEqual(
            ActionPaneCopy.restoreLead(.usual(branch: "feature/login-form"), stash: stash).plain,
            "Switch web-app to feature/login-form and put back 2 changed files."
        )
        XCTAssertEqual(
            ActionPaneCopy.restoreLead(.newBranch(suggested: "x", reason: .moved(commits: 2)), stash: stash).plain,
            "feature/login-form has 2 new commits since you stashed. Restoring on a new branch from the commit you stashed on puts the changes back cleanly."
        )
        XCTAssertEqual(
            ActionPaneCopy.restoreLead(.newBranch(suggested: "x", reason: .moved(commits: 1)), stash: stash).plain,
            "feature/login-form has 1 new commit since you stashed. Restoring on a new branch from the commit you stashed on puts the changes back cleanly."
        )
        XCTAssertEqual(
            ActionPaneCopy.restoreLead(.newBranch(suggested: "x", reason: .moved(commits: 0)), stash: stash).plain,
            "feature/login-form has moved since you stashed. Restoring on a new branch from the commit you stashed on puts the changes back cleanly."
        )
        XCTAssertEqual(
            ActionPaneCopy.restoreLead(.newBranch(suggested: "x", reason: .deleted), stash: stash).plain,
            "feature/login-form no longer exists."
        )
        XCTAssertEqual(
            ActionPaneCopy.restoreLead(.newBranch(suggested: "x", reason: .detached), stash: stash).plain,
            "This was stashed from a detached commit, so it goes back on a new branch."
        )
        XCTAssertEqual(
            ActionPaneCopy.restoreLead(.inWorktree(branch: "feature/login-form", path: "/tmp/wt"), stash: stash).plain,
            "feature/login-form is open in a worktree, so the 2 changed files go back in that folder."
        )
        XCTAssertEqual(
            ActionPaneCopy.restoreLead(.waiting(folder: "web-app"), stash: stash).plain,
            "web-app has uncommitted changes, so these can't go back yet. Commit or stash them, then restore."
        )
    }

    func testRestoreLeadWhenTheWorktreeFolderIsGone() {
        XCTAssertEqual(
            ActionPaneCopy.restoreLeadFolderGone(branch: "feature/search").plain,
            "This was stashed from feature/search, which is checked out in a worktree folder that no longer exists."
        )
    }

    func testRestoreWhenTheWorktreeIsAwaySaysWhyAndWhatToDo() {
        XCTAssertEqual(
            ActionPaneCopy.restoreLead(branch: "feature/search", absence: .folderGone).plain,
            "This was stashed from feature/search, which is checked out in a worktree folder that no longer exists."
        )
        XCTAssertEqual(ActionPaneCopy.restoreNextStep(.folderGone), "Clear the entry in All repos > Worktrees, then restore here.")
        XCTAssertEqual(
            ActionPaneCopy.restoreLead(branch: "old/experiment", absence: .driveNotConnected(drive: "Backup")).plain,
            "This was stashed from old/experiment, which is checked out in a worktree on Backup. That drive isn't connected."
        )
        XCTAssertEqual(
            ActionPaneCopy.restoreLead(branch: "old/experiment", absence: .driveNotConnected(drive: nil)).plain,
            "This was stashed from old/experiment, which is checked out in a worktree on a drive that isn't connected."
        )
        XCTAssertEqual(ActionPaneCopy.restoreNextStep(.driveNotConnected(drive: "Backup")), "Connect the drive, then restore here.")
        XCTAssertEqual(
            ActionPaneCopy.restoreLead(branch: "feature/shared", absence: .cantTell).plain,
            "This was stashed from feature/shared, which is checked out in a worktree folder Repo Sync can't find."
        )
        XCTAssertEqual(ActionPaneCopy.restoreNextStep(.cantTell), "If it's on a drive or share, connect it, then restore here.")
    }

    func testRemoveWorktreeNamesTheWorktreeAndWhatStays() {
        XCTAssertEqual(
            ActionPaneCopy.absentWorktree(.folderGone, branch: "feature/search", repo: "docs-site").plain,
            "This folder is gone or was moved. If you moved it, run git worktree repair in its new place instead. "
                + "Clearing the entry removes it from the list; the branch feature/search stays in docs-site."
        )
        XCTAssertEqual(
            ActionPaneCopy.absentWorktree(.folderGone, branch: "detached", repo: "infra").plain,
            "This folder is gone or was moved. If you moved it, run git worktree repair in its new place instead. "
                + "Clearing the entry removes it from the list; its commits stay in infra."
        )
        XCTAssertEqual(
            ActionPaneCopy.absentWorktree(.driveNotConnected(drive: "Backup"), branch: "old/experiment", repo: "api").plain,
            "The old/experiment worktree in api is on Backup, which isn't connected. Connect the drive to remove it."
        )
        XCTAssertEqual(
            ActionPaneCopy.absentWorktree(.driveNotConnected(drive: "Backup"), branch: "old/experiment", repo: "api", locked: true).plain,
            "The old/experiment worktree in api is on Backup, which isn't connected, and it's locked. Connect the drive and unlock it to remove it."
        )
        XCTAssertEqual(
            ActionPaneCopy.absentWorktree(.driveNotConnected(drive: nil), branch: "detached", repo: "api").plain,
            "This detached worktree in api is on a drive that isn't connected. Connect the drive to remove it."
        )
        XCTAssertEqual(
            ActionPaneCopy.absentWorktree(.cantTell, branch: "demo/q3-review", repo: "web-app").plain,
            "Repo Sync can't tell if this folder is gone or on a drive or share that isn't connected, so it leaves the entry alone."
        )
    }

    func testRemoveWorktreeWhenTheFolderIsAway() {
        XCTAssertEqual(ActionPaneCopy.clearEntry, "Clear entry")
        XCTAssertEqual(WorktreeListing.cantTellHelp, ActionPaneCopy.cantTell)
        XCTAssertEqual(
            ActionPaneCopy.unkeptCommits(head: "c3d9e04b2a", repo: "docs-site").plain,
            "This folder is gone, but its last commits are on no branch, so clearing the entry would lose them. Keep them with git branch <name> c3d9e04 in docs-site first."
        )
    }

    func testLineBreaksKeepShortNamesWholeAndLetLongOnesBreak() {
        let joiner = "\u{2060}"
        XCTAssertEqual(LineBreaks.keepingNamesWhole("Stashed mobile-app."), "Stashed mobile-\(joiner)app.")
        XCTAssertEqual(LineBreaks.keepingNamesWhole("fix/date-parsing"), "fix/\(joiner)date-\(joiner)parsing")
        let long = "feature/ABC-1234-add-saved-payment-methods-to-checkout"
        XCTAssertEqual(LineBreaks.keepingNamesWhole(long), long)
    }

    func testRestoreButtons() {
        XCTAssertEqual(ActionPaneCopy.restoreButton(.usual(branch: "b")), "Restore")
        XCTAssertEqual(ActionPaneCopy.restoreButton(.waiting(folder: "r")), "Restore")
        XCTAssertEqual(ActionPaneCopy.restoreButton(.newBranch(suggested: "x", reason: .deleted)), "Restore on new branch")
        XCTAssertEqual(ActionPaneCopy.restoreButton(.inWorktree(branch: "b", path: "/p")), "Restore in its worktree folder")
    }

    func testDeleteStashQuestion() {
        XCTAssertEqual(
            ActionPaneCopy.deleteStashQuestion(stash).plain,
            "Delete the stash of 2 files from feature/login-form in web-app? The changes are gone for good."
        )
        let detached = RepoSyncStash(
            repoName: "api", repoPath: "/tmp/api", hash: "h", base: "b", branch: nil, created: Date(),
            files: [ChangedFile(status: "M", path: "a")]
        )
        XCTAssertEqual(
            ActionPaneCopy.deleteStashQuestion(detached).plain,
            "Delete the stash of 1 file from a detached commit in api? The changes are gone for good."
        )
    }

    func testRemoveWorktreeCopy() {
        XCTAssertEqual(
            ActionPaneCopy.removeLead(branch: "fix/totals", repo: "billing-service").plain,
            "Deletes the folder below. The branch fix/totals stays in billing-service."
        )
        XCTAssertEqual(
            ActionPaneCopy.removeLead(branch: "detached", repo: "billing-service").plain,
            "Deletes the folder below. Its commits stay in billing-service."
        )
        XCTAssertEqual(ActionPaneCopy.uncommittedWarning(2), "This folder has 2 uncommitted files. Removing it deletes them for good.")
        XCTAssertEqual(ActionPaneCopy.uncommittedWarning(1), "This folder has 1 uncommitted file. Removing it deletes it for good.")
        XCTAssertEqual(ActionPaneCopy.ignoredLine(count: 1, first: ".env"), "Also deletes 1 ignored item, like .env.")
        XCTAssertEqual(ActionPaneCopy.ignoredLine(count: 3, first: ".env"), "Also deletes 3 ignored items, like .env.")
        XCTAssertEqual(ActionPaneCopy.ignoredLine(count: 3, first: nil), "Also deletes 3 ignored items.")
    }

    func testBulkLeadNamesTheSharedBranch() {
        XCTAssertEqual(
            BackToMainLabel.lead(defaultBranches: ["main"]),
            "Each repo's folder goes back to main and gets pulled. Worktrees stay as they are."
        )
        XCTAssertEqual(
            BackToMainLabel.lead(defaultBranches: ["main", "master"]),
            "Each repo's folder goes back to the default branch and gets pulled. Worktrees stay as they are."
        )
    }
}
