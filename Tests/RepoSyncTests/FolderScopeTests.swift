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

    func testAPathIsInScopeWhenItIsInsideAnyConfiguredFolder() {
        let folders = ["/Users/me/Code", "/Volumes/Work/repos"]
        XCTAssertTrue(FolderScope.contains(anyOf: folders, "/Users/me/Code/api"))
        XCTAssertTrue(FolderScope.contains(anyOf: folders, "/Volumes/Work/repos/infra/.claude/worktrees/fix"))
        XCTAssertFalse(FolderScope.contains(anyOf: folders, "/Users/me/Desktop/api"))
        XCTAssertFalse(FolderScope.contains(anyOf: [], "/Users/me/Code/api"))
    }
}
