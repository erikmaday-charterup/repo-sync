import XCTest
@testable import RepoSync

final class FolderScopeTests: XCTestCase {
    func testInsideAndTheFolderItself() {
        XCTAssertTrue(FolderScope.contains("/Users/me/Code", "/Users/me/Code/api"))
        XCTAssertTrue(FolderScope.contains("/Users/me/Code", "/Users/me/Code/.claude/worktrees/api-fix"))
        XCTAssertTrue(FolderScope.contains("/Users/me/Code", "/Users/me/Code"))
    }

    func testOutsideIncludingLookalikeSiblingsAndParentHops() {
        XCTAssertFalse(FolderScope.contains("/Users/me/Code", "/Users/me/Desktop/Code/.scratch/worktrees/api-fix"))
        XCTAssertFalse(FolderScope.contains("/Users/me/Code", "/Users/me/Code-old/api"))
        XCTAssertFalse(FolderScope.contains("/Users/me/Code", "/Users/me/Code/../Desktop/api"))
    }

    func testSymlinkedPathsCompareByTheirRealLocation() {
        XCTAssertTrue(FolderScope.contains("/tmp", "/private/tmp/worktree"))
    }
}
