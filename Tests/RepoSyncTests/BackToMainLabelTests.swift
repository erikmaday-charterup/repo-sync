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

    // The section's link is the visible way in, so one repo off main gets its own.
    func testTheSectionLinkShowsFromOneRepo() throws {
        func item(_ name: String, _ status: BackToMainStatus = .ready) -> BackToMainItem {
            BackToMainItem(name: name, path: "/Users/jdoe/Code/\(name)", branch: "feature/\(name)", defaultBranch: "main", status: status)
        }
        XCTAssertNil(BackToMainLabel.sectionLink(BackToMainPlan(ready: [], needsChoice: [], blocked: [item("api", .blocked(reason: "Merging"))])))

        let one = try XCTUnwrap(BackToMainLabel.sectionLink(BackToMainPlan(ready: [item("api")], needsChoice: [], blocked: [])))
        XCTAssertEqual(one.title, "api back to main")
        XCTAssertEqual(one.onlyPath, "/Users/jdoe/Code/api")

        let two = try XCTUnwrap(BackToMainLabel.sectionLink(BackToMainPlan(
            ready: [item("api")], needsChoice: [item("web", .needsChoice(files: []))], blocked: []
        )))
        XCTAssertEqual(two.title, "All 2 back to main")
        XCTAssertNil(two.onlyPath)
    }

    func testTheUnpushedNoteCountsBranchesWithWork() {
        XCTAssertNil(BackToMainLabel.unpushedNote(0))
        XCTAssertEqual(BackToMainLabel.unpushedNote(1), "1 of these branches has commits that aren't on GitHub. They stay on that branch.")
        XCTAssertEqual(BackToMainLabel.unpushedNote(3), "3 of these branches have commits that aren't on GitHub. They stay on those branches.")
    }
}
