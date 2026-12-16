import XCTest
@testable import RepoSync

final class LocalWorkCopyTests: XCTestCase {
    private func item(_ kind: LocalWorkKind, branch: String? = "feature/login-form", worktree: String? = nil) -> LocalWorkItem {
        LocalWorkItem(repoName: "api", repoPath: "/code/api", folder: "/code/api", branch: branch, worktreeName: worktree, kind: kind, lastTouched: nil)
    }

    private func failure(_ part: LocalWorkPart, reason: String = "Timed out") -> LocalWorkFailure {
        LocalWorkFailure(name: "api", path: "/code/api", part: part, reason: reason)
    }

    func testEveryKindReadsInTheSingularAndPlural() {
        XCTAssertEqual(LocalWorkCopy.what(.commits(1)), "1 commit not on GitHub")
        XCTAssertEqual(LocalWorkCopy.what(.commits(3)), "3 commits not on GitHub")
        XCTAssertEqual(LocalWorkCopy.what(.neverPushed(1)), "Never pushed, 1 commit")
        XCTAssertEqual(LocalWorkCopy.what(.neverPushed(5)), "Never pushed, 5 commits")
        XCTAssertEqual(LocalWorkCopy.what(.goneOnGitHub(3)), "3 commits not on GitHub. Its GitHub branch is gone.")
        XCTAssertEqual(LocalWorkCopy.what(.detached(1)), "Detached, 1 commit no branch or tag keeps")
        XCTAssertEqual(LocalWorkCopy.what(.detached(2)), "Detached, 2 commits no branch or tag keeps")
        XCTAssertEqual(LocalWorkCopy.what(.uncommitted(1)), "1 uncommitted file")
        XCTAssertEqual(LocalWorkCopy.what(.uncommitted(2)), "2 uncommitted files")
        XCTAssertEqual(LocalWorkCopy.what(.stashes(1)), "1 stash")
        XCTAssertEqual(LocalWorkCopy.what(.stashes(2)), "2 stashes")
    }

    func testTheWhereColumnNamesTheBranchTheWorktreeTheStashesOrTheDetachedHead() {
        XCTAssertEqual(LocalWorkCopy.place(item(.commits(2))), "feature/login-form")
        XCTAssertEqual(LocalWorkCopy.place(item(.uncommitted(2))), "feature/login-form")
        XCTAssertEqual(LocalWorkCopy.place(item(.uncommitted(2), worktree: "api-login")), "feature/login-form (api-login)")
        XCTAssertEqual(LocalWorkCopy.place(item(.stashes(2), branch: nil)), "Stashes")
        XCTAssertEqual(LocalWorkCopy.place(item(.detached(1), branch: nil)), BackToMainItem.detachedLabel)
    }

    func testAFailureNamesWhatCouldNotBeChecked() {
        XCTAssertEqual(LocalWorkCopy.couldNotCheck(failure(.folder, reason: LocalWorkCopy.folderMissing)), "Couldn't check: The folder isn't there")
        XCTAssertEqual(LocalWorkCopy.couldNotCheck(failure(.branches)), "Couldn't check branches: Timed out")
        XCTAssertEqual(LocalWorkCopy.couldNotCheck(failure(.uncommittedFiles)), "Couldn't check uncommitted files: Timed out")
        XCTAssertEqual(LocalWorkCopy.couldNotCheck(failure(.stashes)), "Couldn't check stashes: Timed out")
        XCTAssertEqual(LocalWorkCopy.couldNotCheck(failure(.worktrees)), "Couldn't check worktrees: Timed out")
    }

    func testAgesReadInDaysWeeksMonthsAndYears() {
        let now = Date(timeIntervalSince1970: 1_797_000_000), day: TimeInterval = 86_400
        let age = { (days: Double) in LocalWorkCopy.age(now.addingTimeInterval(-days * day), now: now) }
        XCTAssertEqual([0.5, 1, 12, 13.9, 14, 21, 59, 60, 400, 729, 730].map(age),
                       ["today", "1 day", "12 days", "13 days", "2 weeks", "3 weeks", "8 weeks", "2 months", "13 months", "24 months", "2 years"])
        XCTAssertEqual(age(-3), "today")
        XCTAssertEqual(LocalWorkCopy.age(nil, now: now), "")
    }

    func testAgesHaveAShortFormForANarrowColumn() {
        let now = Date(timeIntervalSince1970: 1_797_000_000), day: TimeInterval = 86_400
        let age = { (days: Double) in LocalWorkCopy.shortAge(now.addingTimeInterval(-days * day), now: now) }
        XCTAssertEqual([0.5, 1, 13, 21, 120, 400, 730].map(age), ["today", "1 d", "13 d", "3 wk", "4 mo", "13 mo", "2 y"])
        XCTAssertEqual(LocalWorkCopy.shortAge(nil, now: now), "")
    }

    func testTheMenuRowReadsInSingularAndPlural() {
        XCTAssertNil(LocalWorkCopy.menuRow(0))
        XCTAssertEqual(LocalWorkCopy.menuRow(1), "1 branch has had work off GitHub for over a week")
        XCTAssertEqual(LocalWorkCopy.menuRow(3), "3 branches have had work off GitHub for over a week")
    }
}
