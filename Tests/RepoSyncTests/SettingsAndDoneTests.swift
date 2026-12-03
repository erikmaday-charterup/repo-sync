import XCTest
@testable import RepoSync

final class SettingsAndDoneTests: XCTestCase {
    private typealias Rows = GitHubSettingsRows

    func testListingMarkFollowsTheRowsState() {
        func mark(_ problem: SetupItem?, checked: Bool = true, checking: Bool = false) -> Rows.Mark? {
            Rows.listingMark(setupChecked: checked, isChecking: checking, problem: problem)
        }
        XCTAssertEqual(mark(nil), .works)
        XCTAssertEqual(mark(.gitLogin), .works)
        XCTAssertEqual(mark(.gh), .broken)
        XCTAssertEqual(mark(.ghLogin), .broken)
        XCTAssertEqual(mark(.git), .unknown)
        XCTAssertNil(mark(nil, checking: true))
        XCTAssertNil(mark(.gh, checking: true))
        XCTAssertNil(mark(nil, checked: false))
    }

    func testPullingMarkFollowsTheRowsState() {
        func mark(_ access: AccessState, _ reach: Reachability = .reachable, checking: Bool = false, problem: SetupItem? = nil) -> Rows.Mark? {
            Rows.pullingMark(access: access, reachability: reach, isChecking: checking, problem: problem)
        }
        XCTAssertEqual(mark(.working), .works)
        XCTAssertEqual(mark(.unknown), .unknown)
        XCTAssertEqual(mark(.refused(detail: "x")), .broken)
        XCTAssertEqual(mark(.unreachable(detail: "x"), .offline), .unknown)
        XCTAssertEqual(mark(.unreachable(detail: "x"), .failing), .broken)
        XCTAssertEqual(mark(.working, problem: .gitLogin), .broken)
        XCTAssertEqual(mark(.working, problem: .git), .broken)
        XCTAssertEqual(mark(.working, problem: .gh), .works)
        XCTAssertNil(mark(.working, checking: true, problem: .gitLogin))
    }

    func testBothRowsDrawTheSameMarks() {
        XCTAssertEqual(Rows.Mark.works, Rows.Mark(symbol: "checkmark.circle.fill", tone: .good))
        XCTAssertEqual(Rows.Mark.broken, Rows.Mark(symbol: "xmark.circle.fill", tone: .problem))
        XCTAssertEqual(Rows.Mark.unknown, Rows.Mark(symbol: "questionmark.circle", tone: .unknown))
    }

    func testTheIncompleteListWarningIsACalloutAndTheLoadingLineStaysInTheFooter() {
        let sources = RepoSources(orgs: [], other: nil)
        let incomplete = "Couldn't get your organizations from GitHub, so some may be missing."
        XCTAssertEqual(OrganizationRows.listCallout(memberships: nil, sources: sources, isLoading: false), incomplete)
        XCTAssertNil(OrganizationRows.listFooterNote(memberships: nil, sources: sources, isLoading: false))
        XCTAssertNil(OrganizationRows.listCallout(memberships: nil, sources: sources, isLoading: true))
        XCTAssertEqual(OrganizationRows.listFooterNote(memberships: nil, sources: sources, isLoading: true), "Getting your organizations from GitHub…")
        let known = Memberships(logins: ["acme-eng"], ssoHidden: [])
        XCTAssertNil(OrganizationRows.listCallout(memberships: known, sources: sources, isLoading: false))
        XCTAssertNil(OrganizationRows.listFooterNote(memberships: known, sources: sources, isLoading: false))
    }

    func testOpenAtLoginReasonIsOneSentence() {
        XCTAssertEqual(LoginItemCopy.reason, "Starts Repo Sync when you log in, so syncing keeps going.")
    }

    func testShowInFinderOpensEveryFolder() {
        XCTAssertEqual(
            DoneResult.foldersToOpen(["/Users/jdoe/Code", "/Users/jdoe/Work"]).map(\.path),
            ["/Users/jdoe/Code", "/Users/jdoe/Work"]
        )
        XCTAssertTrue(DoneResult.foldersToOpen([]).isEmpty)
    }

    func testDoneResultLine() {
        let home = NSHomeDirectory()
        XCTAssertEqual(DoneResult.line(repoCount: 86, folders: [home + "/Code"]), "86 repos in ~/Code")
        XCTAssertEqual(DoneResult.line(repoCount: 1, folders: [home + "/Code"]), "1 repo in ~/Code")
        XCTAssertEqual(DoneResult.line(repoCount: 117, folders: [home + "/Code", home + "/Work"]), "117 repos in 2 folders")
        XCTAssertEqual(DoneResult.line(repoCount: 0, folders: [home + "/Code"]), "No repos in ~/Code yet")
        XCTAssertEqual(DoneResult.line(repoCount: 0, folders: [home + "/Code", home + "/Work"]), "No repos in 2 folders yet")
        XCTAssertEqual(DoneResult.line(repoCount: 3, folders: []), "3 repos")
        XCTAssertEqual(DoneResult.line(repoCount: 0, folders: []), "No repos yet")
    }
}
