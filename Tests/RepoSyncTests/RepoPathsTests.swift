import XCTest
@testable import RepoSync

final class RepoPathsUnderPrivateTests: XCTestCase {
    func testAPathUnderPrivateKeysTheSameWhetherOrNotItExists() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let spelled = "/private" + RepoPaths.normalized(folder.path)
        let whileThere = RepoPaths.key(spelled)

        try FileManager.default.removeItem(at: folder)

        XCTAssertEqual(RepoPaths.key(spelled), whileThere)
        XCTAssertEqual(RepoPaths.key(folder.path), whileThere)
    }

    func testTheShortSpellingIsUsedForAMissingPathUnderPrivate() {
        let missing = "never-made-\(UUID().uuidString)"

        XCTAssertEqual(RepoPaths.normalized("/private/tmp/\(missing)/repo"), "/tmp/\(missing)/repo")
    }

    func testOnlyTheFoldersMacOSKeepsUnderPrivateAreShortened() {
        XCTAssertEqual(RepoPaths.normalized("/private/var/x"), "/var/x")
        XCTAssertEqual(RepoPaths.normalized("/private/etc/x"), "/etc/x")
        XCTAssertEqual(RepoPaths.normalized("/private/tmp"), "/tmp")
        XCTAssertEqual(RepoPaths.normalized("/private/Users/x"), "/private/Users/x")
        XCTAssertEqual(RepoPaths.normalized("/privateer/tmp/x"), "/privateer/tmp/x")
        XCTAssertEqual(RepoPaths.normalized("/Volumes/Drive/private/tmp/x"), "/Volumes/Drive/private/tmp/x")
    }

    func testRepeatedSlashesCollapse() {
        XCTAssertEqual(RepoPaths.key("/Users/x//Code///api"), RepoPaths.key("/Users/x/Code/api"))
        XCTAssertEqual(RepoPaths.normalized("//Users/x"), "/Users/x")
    }

    func testDotsAndTrailingSlashesStillGo() {
        XCTAssertEqual(RepoPaths.normalized("/Users/me/Code/./a/../b/"), "/Users/me/Code/b")
    }
}
