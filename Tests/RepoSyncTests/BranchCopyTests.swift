import XCTest
@testable import RepoSync

final class BranchCopyTests: XCTestCase {
    func testCountsReadNaturally() {
        XCTAssertEqual(BranchCopy.scope(5), "Branches 5")
        XCTAssertEqual(BranchCopy.deleteAll(3), "Delete 3 merged branches")
        XCTAssertEqual(BranchCopy.deleteAll(1), "Delete 1 merged branch")
        XCTAssertEqual(BranchCopy.menuRow(3), "3 merged branches to clean up")
        XCTAssertEqual(BranchCopy.menuRow(1), "1 merged branch to clean up")
        XCTAssertNil(BranchCopy.menuRow(0))
    }

    func testEachDeleteButtonNamesItsBranchForVoiceOver() {
        XCTAssertEqual(BranchCopy.deleteLabel("feature/login-form", repo: "api"), "Delete feature/login-form in api")
    }

    func testTheFooterCountsWhatIsShown() {
        XCTAssertEqual(BranchCopy.footer(shown: 5, total: 5), "5 branches")
        XCTAssertEqual(BranchCopy.footer(shown: 1, total: 1), "1 branch")
        XCTAssertEqual(BranchCopy.footer(shown: 2, total: 5), "Showing 2 of 5 branches")
    }

    func testTheFilterMatchesRepoAndBranchNames() {
        let branch = LeftoverBranch(repoName: "acme-web", repoPath: "/Code/acme-web", name: "fix/rate-limits", upstream: "origin/fix/rate-limits", tip: "a1b2c3d", verdict: .notMerged)
        XCTAssertTrue(BranchesTab.matches(branch, query: ""))
        XCTAssertTrue(BranchesTab.matches(branch, query: " ACME "))
        XCTAssertTrue(BranchesTab.matches(branch, query: "rate"))
        XCTAssertFalse(BranchesTab.matches(branch, query: "typos"))
    }

    func testTheBranchesScopeHasItsOwnEmptyMessages() {
        XCTAssertEqual(RepoTable.emptyMessage(scope: .branches, query: "", shown: 0), "No leftover branches")
        XCTAssertEqual(RepoTable.emptyMessage(scope: .branches, query: "zzz", shown: 0), "No branches match \"zzz\".")
    }
}
