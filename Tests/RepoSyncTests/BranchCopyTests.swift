import XCTest
@testable import RepoSync

final class BranchCopyTests: XCTestCase {
    func testCountsReadNaturally() {
        XCTAssertEqual(BranchCopy.deleteAll(3), "Delete 3 merged")
        XCTAssertEqual(BranchCopy.confirmTitle(3), "Delete 3 merged branches?")
        XCTAssertEqual(BranchCopy.confirmDelete(3), "Delete 3 branches")
        XCTAssertEqual(BranchCopy.confirmDelete(1), "Delete 1 branch")
        XCTAssertEqual(BranchCopy.deleteAll(1), "Delete 1 merged")
        XCTAssertEqual(BranchCopy.confirmTitle(1), "Delete 1 merged branch?")
        XCTAssertEqual(BranchCopy.menuRow(3), "3 merged branches to clean up")
        XCTAssertEqual(BranchCopy.menuRow(1), "1 merged branch to clean up")
        XCTAssertNil(BranchCopy.menuRow(0))
    }

    func testEachDeleteButtonNamesItsBranchForVoiceOver() {
        XCTAssertEqual(BranchCopy.deleteLabel("feature/login-form", repo: "api"), "Delete feature/login-form in api")
    }

    func testTheFilterMatchesRepoAndBranchNames() {
        let branch = LeftoverBranch(repoName: "acme-web", repoPath: "/Code/acme-web", name: "fix/rate-limits", upstream: "origin/fix/rate-limits", tip: "a1b2c3d", verdict: .notMerged)
        XCTAssertTrue(BranchesPage.matches(branch, query: ""))
        XCTAssertTrue(BranchesPage.matches(branch, query: " ACME "))
        XCTAssertTrue(BranchesPage.matches(branch, query: "rate"))
        XCTAssertFalse(BranchesPage.matches(branch, query: "typos"))
    }

    func testTheBranchesScopeHasItsOwnEmptyMessages() {
        XCTAssertEqual(RepoTable.emptyMessage(scope: .branches, query: "", shown: 0)?.title, BranchCopy.emptyTitle)
        XCTAssertEqual(RepoTable.emptyMessage(scope: .branches, query: "zzz", shown: 0)?.title, "No branches match \"zzz\"")
    }
}
