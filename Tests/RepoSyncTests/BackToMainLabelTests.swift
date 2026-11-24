import XCTest
@testable import RepoSync

final class BackToMainLabelTests: XCTestCase {
    func testRowNamesTheRealDefaultBranch() {
        XCTAssertEqual(BackToMainLabel.row(defaultBranch: "main"), "Back to main")
        XCTAssertEqual(BackToMainLabel.row(defaultBranch: "master"), "Back to master")
    }

    func testAllCountsReposAndNamesTheSharedBranch() {
        XCTAssertEqual(BackToMainLabel.all(count: 2, defaultBranches: ["main", "main"]), "All 2 back to main")
        XCTAssertEqual(BackToMainLabel.all(count: 2, defaultBranches: ["master", "master"]), "All 2 back to master")
    }

    func testAllFallsBackToDefaultBranchWhenBranchesDiffer() {
        XCTAssertEqual(BackToMainLabel.all(count: 2, defaultBranches: ["main", "master"]), "All 2 back to the default branch")
    }

    func testPaneTitle() {
        XCTAssertEqual(BackToMainLabel.paneTitle(defaultBranches: ["main"]), "All back to main")
        XCTAssertEqual(BackToMainLabel.paneTitle(defaultBranches: ["main", "master"]), "All back to the default branch")
    }

    func testAllLinkNeedsAtLeastTwoRepos() {
        XCTAssertFalse(BackToMainLabel.showsAll(count: 0))
        XCTAssertFalse(BackToMainLabel.showsAll(count: 1))
        XCTAssertTrue(BackToMainLabel.showsAll(count: 2))
    }
}
