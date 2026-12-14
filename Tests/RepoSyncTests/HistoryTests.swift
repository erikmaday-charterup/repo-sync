import XCTest
@testable import RepoSync

final class HistoryTests: XCTestCase {
    private func run(cloned: [String] = [], pulled: [String] = [], skipped: [String] = []) -> SyncRun {
        SyncRun(
            started: Date(timeIntervalSince1970: 1_700_000_000),
            duration: 5,
            trigger: .schedule,
            repoCount: 10,
            pulled: pulled.map { PulledRepo(name: $0, count: 1, commits: []) },
            skipped: skipped.map { SkippedRepo(name: $0, reason: "dirty", behind: 1) },
            cloned: cloned
        )
    }

    func testOldHistoryWithoutClonedDecodes() throws {
        let json = """
        [{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","started":720000000,"duration":8,"trigger":"schedule",
          "repoCount":78,"pulled":[],"skipped":[],"failed":[]}]
        """

        let runs = try JSONDecoder().decode([SyncRun].self, from: Data(json.utf8))

        XCTAssertEqual(runs.count, 1)
        XCTAssertEqual(runs[0].cloned, [])
        XCTAssertEqual(runs[0].repoCount, 78)
    }

    func testClonedSurvivesEncodeAndDecode() throws {
        let original = run(cloned: ["a", "b"])

        let decoded = try JSONDecoder().decode(SyncRun.self, from: JSONEncoder().encode(original))

        XCTAssertEqual(decoded.cloned, ["a", "b"])
        XCTAssertEqual(decoded.id, original.id)
    }

    func testSummaryIncludesCloned() {
        XCTAssertEqual(run(cloned: ["a", "b"], pulled: ["c"]).summary, "2 cloned, 1 pulled")
    }

    func testClonedRunIsNotable() {
        XCTAssertTrue(run(cloned: ["a"]).isNotable(after: nil))
        XCTAssertFalse(run().isNotable(after: nil))
    }

    func testOldHistoryWithoutNotesDecodesWithNone() throws {
        let json = """
        [{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","started":720000000,"duration":8,"trigger":"schedule",
          "repoCount":78,"pulled":[],"skipped":[],"failed":[],"cloned":[],"clonedPaths":[]}]
        """

        let runs = try JSONDecoder().decode([SyncRun].self, from: Data(json.utf8))

        XCTAssertEqual(runs.first?.notes, [])
    }

    func testARunWithNotesIsNotableAndKeepsThem() throws {
        var noted = run(cloned: [])
        noted.notes = [GitHubChangeCopy.archivedNote("api")]

        XCTAssertTrue(noted.isNotable(after: run(cloned: [])))
        XCTAssertEqual(try JSONDecoder().decode(SyncRun.self, from: JSONEncoder().encode(noted)).notes, ["api was archived on GitHub."])
        XCTAssertEqual(HistoryRunMark.symbol(for: noted), HistoryRunMark.symbol(for: run(cloned: [])))
    }

    func testARunListsThePathsOfTheReposItNames() {
        let run = SyncRun(
            started: Date(timeIntervalSince1970: 1_700_000_000), duration: 5, trigger: .schedule, repoCount: 3,
            pulled: [PulledRepo(name: "docs", count: 1, commits: [], path: "/Code/docs")],
            skipped: [SkippedRepo(name: "docs", reason: "dirty", behind: 1, path: "/Code/revops/docs")],
            failed: [FailedRepo(name: "acme", reason: "Couldn't list repos")],
            cloned: ["web"], clonedPaths: ["/Code/infra/web"]
        )

        XCTAssertEqual(run.listedPaths, ["/Code/infra/web", "/Code/docs", "/Code/revops/docs"])
        XCTAssertEqual(run.clonedRepos, [NamedRepo(name: "web", path: "/Code/infra/web")])
    }

    func testPathsSurviveEncodeAndDecode() throws {
        let original = SyncRun(
            started: Date(timeIntervalSince1970: 1_700_000_000), duration: 5, trigger: .schedule, repoCount: 1,
            pulled: [PulledRepo(name: "docs", count: 1, commits: [], path: "/Code/docs")],
            failed: [FailedRepo(name: "api", reason: "Timed out", path: "/Code/api")],
            cloned: ["web"], clonedPaths: ["/Code/web"]
        )

        let decoded = try JSONDecoder().decode(SyncRun.self, from: JSONEncoder().encode(original))

        XCTAssertEqual(decoded.pulled.first?.path, "/Code/docs")
        XCTAssertEqual(decoded.failed.first?.path, "/Code/api")
        XCTAssertEqual(decoded.clonedPaths, ["/Code/web"])
    }

    func testOldRunsWithoutPathsListClonedReposByName() throws {
        let json = """
        [{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","started":720000000,"duration":8,"trigger":"schedule","repoCount":78,
          "pulled":[{"name":"docs","count":1,"commits":[]}],"skipped":[{"name":"api","reason":"dirty","behind":0}],"failed":[],"cloned":["web"]}]
        """

        let run = try XCTUnwrap(try JSONDecoder().decode([SyncRun].self, from: Data(json.utf8)).first)

        XCTAssertNil(run.pulled.first?.path)
        XCTAssertNil(run.skipped.first?.path)
        XCTAssertEqual(run.listedPaths, [])
        XCTAssertEqual(run.clonedRepos, [NamedRepo(name: "web", path: nil)])
    }

    func testASameNamedRepoSkippedInAnotherFolderIsNotable() {
        func skipping(_ paths: [String]) -> SyncRun {
            SyncRun(
                started: Date(timeIntervalSince1970: 1_700_000_000), duration: 5, trigger: .schedule, repoCount: 2,
                skipped: paths.map { SkippedRepo(name: "docs", reason: "dirty", behind: 1, path: $0) }
            )
        }

        XCTAssertTrue(skipping(["/Code/docs", "/Code/revops/docs"]).isNotable(after: skipping(["/Code/docs"])))
        XCTAssertFalse(skipping(["/Code/docs"]).isNotable(after: skipping(["/Code/docs"])))
        XCTAssertFalse(run(skipped: ["docs"]).isNotable(after: run(skipped: ["docs"])))
    }

    private func failing(_ failures: [FailedRepo]) -> SyncRun {
        SyncRun(started: Date(timeIntervalSince1970: 1_700_000_000), duration: 5, trigger: .schedule, repoCount: 3, failed: failures)
    }

    func testTheSameFailuresAsTheRunBeforeAreNotNotable() {
        let clash = FailedRepo(name: ".github", reason: ".github from acme-sales wasn't cloned")
        let pull = FailedRepo(name: "api", reason: "Timed out", path: "/Code/api")

        XCTAssertFalse(failing([clash, pull]).isNotable(after: failing([pull, clash])))
        XCTAssertTrue(failing([clash]).isNotable(after: nil))
    }

    func testANewFailureIsNotable() {
        let clash = FailedRepo(name: ".github", reason: ".github from acme-sales wasn't cloned")
        let pull = FailedRepo(name: "api", reason: "Timed out", path: "/Code/api")

        XCTAssertTrue(failing([clash, pull]).isNotable(after: failing([clash])))
        XCTAssertTrue(failing([clash]).isNotable(after: run()))
    }

    func testAClearedFailureIsNotable() {
        let clash = FailedRepo(name: ".github", reason: ".github from acme-sales wasn't cloned")
        let pull = FailedRepo(name: "api", reason: "Timed out", path: "/Code/api")

        XCTAssertTrue(failing([clash]).isNotable(after: failing([clash, pull])))
        XCTAssertTrue(failing([]).isNotable(after: failing([clash])))
    }

    func testAFailureWithADifferentReasonOrFolderIsNotable() {
        XCTAssertTrue(
            failing([FailedRepo(name: "api", reason: "Timed out", path: "/Code/api")])
                .isNotable(after: failing([FailedRepo(name: "api", reason: "GitHub refused access", path: "/Code/api")]))
        )
        XCTAssertTrue(
            failing([FailedRepo(name: "api", reason: "Timed out", path: "/Code/infra/api")])
                .isNotable(after: failing([FailedRepo(name: "api", reason: "Timed out", path: "/Code/api")]))
        )
    }

    func testAHourlyRepeatedFailureIsListedOnceInADay() {
        let clash = FailedRepo(name: ".github", reason: ".github from acme-sales wasn't cloned")
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let runs = (0..<4).reversed().map { hour in
            SyncRun(started: start.addingTimeInterval(TimeInterval(hour * 3600)), duration: 5, trigger: .schedule, repoCount: 3, failed: [clash])
        }

        let days = HistoryDay.group(sync: runs, actions: [], title: { _ in "Today" })

        XCTAssertEqual(days.map(\.notable.count), [1])
        XCTAssertEqual(days.map(\.quiet), [3])
    }

    func testSameNamedFailuresInTwoFoldersHaveDifferentIDs() {
        XCTAssertNotEqual(
            FailedRepo(name: "docs", reason: "Timed out", path: "/Code/docs").id,
            FailedRepo(name: "docs", reason: "Timed out", path: "/Code/revops/docs").id
        )
    }

    func testFailedReposWithOneNameButDifferentReasonsHaveDifferentIDs() {
        let clash = FailedRepo(name: "docs", reason: "docs from revops wasn't cloned: ~/Code/docs is a different repo with the same name. Give one of them its own folder in Settings.")
        let pull = FailedRepo(name: "docs", reason: "Timed out")

        XCTAssertNotEqual(clash.id, pull.id)
        XCTAssertEqual(clash.id, FailedRepo(name: "docs", reason: clash.reason).id)
    }

    // 1.0.1 saved runs without folders, and its reasons were worded differently.
    private func since101(skipped: [SkippedRepo] = [], failed: [FailedRepo] = []) -> SyncRun {
        SyncRun(started: Date(timeIntervalSince1970: 1_700_000_000), duration: 5, trigger: .schedule, repoCount: 3, skipped: skipped, failed: failed)
    }

    private func savedBy101(skipped: [SkippedRepo] = [], failed: [FailedRepo] = []) throws -> SyncRun {
        let run = since101(skipped: skipped, failed: failed)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(run)) as? [String: Any])
        object["clonedPaths"] = nil
        object["skipped"] = skipped.map { ["name": $0.name, "reason": $0.reason, "behind": $0.behind] }
        object["failed"] = failed.map { ["name": $0.name, "reason": $0.reason] }
        return try JSONDecoder().decode(SyncRun.self, from: JSONSerialization.data(withJSONObject: object))
    }

    func testTheFirstRunAfterTheUpdateRepeatingWhat101ListedIsNotNotable() throws {
        let before = try savedBy101(
            skipped: [SkippedRepo(name: "docs", reason: "Uncommitted changes", behind: 2)],
            failed: [FailedRepo(name: "api", reason: "The repos folder is missing")]
        )
        let after = since101(
            skipped: [SkippedRepo(name: "docs", reason: "Uncommitted changes", behind: 2, path: "/Code/docs")],
            failed: [FailedRepo(name: "api", reason: "Its folder is missing", path: "/Code/api")]
        )

        XCTAssertFalse(after.isNotable(after: before))
    }

    func testAfterTheUpdateARepoThat101DidntListIsStillNotable() throws {
        let before = try savedBy101(skipped: [SkippedRepo(name: "docs", reason: "Uncommitted changes", behind: 2)])

        XCTAssertTrue(since101(skipped: [
            SkippedRepo(name: "docs", reason: "Uncommitted changes", behind: 2, path: "/Code/docs"),
            SkippedRepo(name: "web", reason: "Uncommitted changes", behind: 1, path: "/Code/web")
        ]).isNotable(after: before))
        XCTAssertTrue(since101(failed: [FailedRepo(name: "api", reason: "Timed out", path: "/Code/api")]).isNotable(after: before))
        XCTAssertTrue(since101().isNotable(after: before))
    }

    // This version names some failures without a folder; a repo failing after them is new, even with the same name.
    func testARepoFailingAfterAPathlessFailureWithItsNameIsNotable() {
        let refused = since101(failed: [FailedRepo(name: "acme-web", reason: "GitHub refused access to acme-web")])
        let pull = since101(failed: [FailedRepo(name: "acme-web", reason: "Timed out", path: "/Code/acme-web")])
        let clash = since101(failed: [FailedRepo(name: "docs", reason: ClonePlanner.clashReason(name: "docs", org: "acme-web", folder: "/Code"))])
        let docs = since101(failed: [FailedRepo(name: "docs", reason: "Timed out", path: "/Code/docs")])

        XCTAssertTrue(pull.isNotable(after: refused))
        XCTAssertTrue(docs.isNotable(after: clash))
    }

    func testOnlyARunSavedBy101IsMatchedByName() throws {
        let saved101 = #"{"id":"00000000-0000-0000-0000-000000000001","started":0,"duration":5,"trigger":"schedule","repoCount":3,"pulled":[],"skipped":[],"failed":[{"name":"api","reason":"The repos folder is missing"}],"cloned":[]}"#
        let older = try JSONDecoder().decode(SyncRun.self, from: Data(saved101.utf8))
        let current = try JSONDecoder().decode(SyncRun.self, from: JSONEncoder().encode(since101(failed: [FailedRepo(name: "api", reason: "Refused")])))
        let after = since101(failed: [FailedRepo(name: "api", reason: "Its folder is missing", path: "/Code/api")])

        XCTAssertTrue(older.savedBy101)
        XCTAssertFalse(current.savedBy101)
        XCTAssertFalse(after.isNotable(after: older))
        XCTAssertTrue(after.isNotable(after: current))
    }

    // The whole history is written again after every run, so 1.0.1's run must still read as 1.0.1's after the next launch.
    func testARunSavedBy101StaysSoWhenTheHistoryIsSavedAgain() throws {
        let before = try savedBy101(failed: [FailedRepo(name: "api", reason: "The repos folder is missing")])
        let after = since101(failed: [FailedRepo(name: "api", reason: "Its folder is missing", path: "/Code/api")])

        let resaved = try JSONDecoder().decode([SyncRun].self, from: JSONEncoder().encode([after, before]))

        XCTAssertTrue(resaved[1].savedBy101)
        XCTAssertFalse(resaved[0].savedBy101)
        XCTAssertFalse(resaved[0].isNotable(after: resaved[1]))
        XCTAssertEqual(resaved[1].failed.map(\.name), ["api"])
    }
}
