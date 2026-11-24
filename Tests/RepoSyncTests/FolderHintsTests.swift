import XCTest
@testable import RepoSync

final class FolderHintsTests: XCTestCase {
    private let code = "/Users/someone/Code"
    private let revops = "/Users/someone/Code/revops"
    private let infra = "/Users/someone/Work/infra"

    func testReposSharingANameShowTheirFolder() {
        let hints = FolderHints(paths: [code + "/docs", revops + "/docs", code + "/api"])

        XCTAssertEqual(hints.hint(for: code + "/docs"), "Code")
        XCTAssertEqual(hints.hint(for: revops + "/docs"), "revops")
        XCTAssertNil(hints.hint(for: code + "/api"))
    }

    func testNamesRepeatWithoutRegardToCase() {
        let hints = FolderHints(paths: [revops + "/Docs", infra + "/docs"])

        XCTAssertEqual(hints.hint(for: revops + "/Docs"), "revops")
        XCTAssertEqual(hints.hint(for: infra + "/docs"), "infra")
    }

    func testOneRepoListedTwiceIsNotARepeat() {
        let hints = FolderHints(paths: [code + "/docs", code + "/docs/", code.uppercased() + "/DOCS"])

        XCTAssertNil(hints.hint(for: code + "/docs"))
    }

    func testNothingRepeatsInAnEmptyList() {
        XCTAssertNil(FolderHints(paths: []).hint(for: code + "/docs"))
    }

    func testExcludedReposUseTheSameRule() {
        let rows = ExcludedRepos.rows([code + "/docs", infra + "/docs", code + "/web"])

        XCTAssertEqual(rows.map(\.folderHint), ["Code", "infra", nil])
    }
}
