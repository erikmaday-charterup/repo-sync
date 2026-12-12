import XCTest
@testable import RepoSync

final class CloneBookkeepingTests: XCTestCase {
    private let folder = "/Users/someone/Code"

    private func path(_ name: String) -> String {
        "\(folder)/\(name)"
    }

    private func paths(_ names: String...) -> Set<String> {
        Set(names.map(path))
    }

    private func result(clonedPaths: [String] = [], deleted: Set<String> = [], listed: Bool = true) -> CloneStepResult {
        CloneStepResult(
            cloned: clonedPaths.map { URL(fileURLWithPath: $0).lastPathComponent }, clonedPaths: clonedPaths,
            failed: [], deleted: deleted, tokenRevoked: false, listed: listed
        )
    }

    private func knownNames(_ update: CloneBookkeeping) -> Set<String>? {
        update.knownPaths.map { Set(RepoPaths.names(in: folder, of: $0)) }
    }

    func testDeletedRepoIsReportedAndStaysKnown() {
        let update = CloneBookkeeping.apply(
            result: result(deleted: paths("gone")), present: paths("here"), known: paths("gone", "here"), exclusions: [], pending: []
        )

        XCTAssertEqual(update.pendingDeletionPaths, [path("gone")])
        XCTAssertEqual(update.knownPaths, paths("gone", "here"))
    }

    func testKnownIsAUnionSoDeletedRepoIsNotRecloned() {
        let first = CloneBookkeeping.apply(
            result: result(deleted: paths("gone")), present: paths("here"), known: paths("gone", "here"), exclusions: [], pending: []
        )
        let second = ClonePlanner.plan(
            orgRepos: [repo("gone"), repo("here")], present: ["here"], occupiedBy: [:], known: knownNames(first), excluded: []
        )

        XCTAssertEqual(second.toClone, [])
        XCTAssertEqual(second.deleted, ["gone"])
    }

    func testRepoExcludedDuringRunStaysDismissed() {
        let update = CloneBookkeeping.apply(
            result: result(deleted: paths("gone")), present: [], known: paths("gone"), exclusions: paths("gone"), pending: []
        )

        XCTAssertEqual(update.pendingDeletionPaths, [])
    }

    func testRepoRecloneRequestedDuringRunStaysDismissedAndUnknown() {
        let update = CloneBookkeeping.apply(
            result: result(deleted: paths("gone")), present: paths("here"), known: paths("here"), exclusions: [], pending: []
        )

        XCTAssertEqual(update.pendingDeletionPaths, [])
        XCTAssertEqual(update.knownPaths, paths("here"))
        let next = ClonePlanner.plan(orgRepos: [repo("gone"), repo("here")], present: ["here"], occupiedBy: [:], known: knownNames(update), excluded: [])
        XCTAssertEqual(next.toClone.map(\.name), ["gone"])
    }

    func testFirstListedRunInitialisesKnown() {
        let update = CloneBookkeeping.apply(
            result: result(clonedPaths: [path("new")]), present: paths("here"), known: nil, exclusions: [], pending: []
        )

        XCTAssertEqual(update.knownPaths, paths("here", "new"))
    }

    func testUnlistedRunLeavesStateAlone() {
        let nothingKnown = CloneBookkeeping.apply(
            result: result(listed: false), present: paths("here"), known: nil, exclusions: [], pending: [path("x")]
        )
        XCTAssertNil(nothingKnown.knownPaths)
        XCTAssertEqual(nothingKnown.pendingDeletionPaths, [path("x")])

        let known = CloneBookkeeping.apply(
            result: result(listed: false), present: paths("here"), known: paths("old"), exclusions: [], pending: [path("x")]
        )
        XCTAssertEqual(known.knownPaths, paths("old", "here"))
        XCTAssertEqual(known.pendingDeletionPaths, [path("x")])
    }

    func testDeletionStaysPendingWhenKnownDiffersOnlyInCase() {
        let update = CloneBookkeeping.apply(
            result: result(deleted: paths("foo")), present: [], known: paths("Foo"), exclusions: [], pending: []
        )

        XCTAssertEqual(update.pendingDeletionPaths, [path("foo")])
    }

    func testExclusionDifferingOnlyInCaseDismissesTheDeletion() {
        let update = CloneBookkeeping.apply(
            result: result(deleted: paths("foo")), present: [], known: paths("foo"), exclusions: paths("FOO"), pending: []
        )

        XCTAssertEqual(update.pendingDeletionPaths, [])
    }

    func testKnownKeepsOneSpellingPerRepo() {
        let update = CloneBookkeeping.apply(
            result: result(clonedPaths: [path("Foo")]), present: paths("foo", "bar"), known: paths("foo"), exclusions: [], pending: []
        )

        XCTAssertEqual(update.knownPaths, paths("foo", "bar"))
    }

    func testPendingDeletionsOfAnOrgNothingListedThisRunAreKept() {
        let update = CloneBookkeeping.apply(
            result: result(deleted: paths("gone")), present: paths("here"), known: paths("gone", "here").union(["/work/revops/old", "/work/revops/back", "/work/revops/dismissed"]),
            exclusions: ["/work/revops/dismissed"],
            pending: [path("stale"), "/work/revops/old", "/work/revops/back", "/work/revops/dismissed", "/work/other/old"],
            unlistedFolders: ["/work/revops"]
        )

        XCTAssertEqual(update.pendingDeletionPaths, [path("gone"), "/work/revops/back", "/work/revops/old"])
    }

    func testAPendingDeletionThatCameBackIsNoLongerKept() {
        let update = CloneBookkeeping.apply(
            result: result(), present: ["/work/revops/back"], known: ["/work/revops/back"], exclusions: [],
            pending: ["/work/revops/back"], unlistedFolders: ["/work/REVOPS/"]
        )

        XCTAssertEqual(update.pendingDeletionPaths, [])
    }

    func testKnownPathsInOtherFoldersAreKept() {
        let update = CloneBookkeeping.apply(
            result: result(clonedPaths: ["/work/revops/ops"]), present: paths("here"), known: ["/work/eng/api"], exclusions: [], pending: []
        )

        XCTAssertEqual(update.knownPaths, ["/work/eng/api", path("here"), "/work/revops/ops"])
    }

    func testADeletionFoundUnderItsGitHubNameMovesTheKnownRecordToThatPath() {
        let update = CloneBookkeeping.apply(
            result: result(deleted: paths("core-api")), present: paths("here"), known: paths("backend", "here"), exclusions: [], pending: [],
            aliases: [path("core-api"): path("backend")]
        )

        XCTAssertEqual(update.pendingDeletionPaths, [path("core-api")])
        XCTAssertEqual(update.knownPaths, paths("core-api", "here"))
    }

    func testADeletionUnderTheGitHubNameOfAnExcludedRepoIsNotAskedAbout() {
        let update = CloneBookkeeping.apply(
            result: result(deleted: paths("core-api")), present: [], known: paths("backend"), exclusions: paths("backend"), pending: [],
            aliases: [path("core-api"): path("backend")]
        )

        XCTAssertEqual(update.pendingDeletionPaths, [])
        XCTAssertEqual(update.knownPaths, paths("backend"))
    }

    func testGitHubNamesHoldOnlyFoldersWithAnotherName() {
        let repos = [localRepo("backend", originName: "core-api"), localRepo("api", originName: "api"), localRepo("web", originName: nil)]

        let kept = GitHubNames.kept([:], repos: repos, known: paths("backend", "api", "web"), pending: [])

        XCTAssertEqual(kept, [path("backend"): "core-api"])
    }

    func testGitHubNamesKeepGoneReposAndDropOnesNoLongerKnownOrPending() {
        let previous = [path("backend"): "core-api", path("old"): "old-api", path("waiting"): "waiting-api"]

        let kept = GitHubNames.kept(previous, repos: [], known: paths("backend"), pending: [path("waiting")])

        XCTAssertEqual(kept, [path("backend"): "core-api", path("waiting"): "waiting-api"])
    }

    func testAKnownRepoStillOnDiskGetsNoAlias() {
        let names = [path("backend"): "core-api", path("gone"): "gone-api"]

        let aliases = GitHubNames.aliases(names, known: paths("backend", "gone"), present: paths("backend"))

        XCTAssertEqual(aliases, [path("gone-api"): path("gone")])
    }

    func testFollowUpSyncRunsAfterCurrentOneWhenRequestedMidSync() {
        var followUp = FollowUpSync()

        XCTAssertFalse(followUp.request(whileSyncing: true))
        XCTAssertEqual(followUp.finishSync(), .sync(clonesAfterStop: false))
        XCTAssertEqual(followUp.finishSync(), .none)
    }

    func testRequestWhileIdleStartsImmediately() {
        var followUp = FollowUpSync()

        XCTAssertTrue(followUp.request(whileSyncing: false))
        XCTAssertEqual(followUp.finishSync(), .none)
    }

    // Choose repos asking for clones wins over any other request made during the same sync, and lasts for that one follow-up.
    func testAFollowUpClonesAfterAStopWhenAnyRequestAskedForIt() {
        var followUp = FollowUpSync()

        XCTAssertFalse(followUp.request(whileSyncing: true, clonesAfterStop: true))
        XCTAssertFalse(followUp.request(whileSyncing: true))
        XCTAssertEqual(followUp.finishSync(), .sync(clonesAfterStop: true))
        XCTAssertFalse(followUp.request(whileSyncing: true))
        XCTAssertEqual(followUp.finishSync(), .sync(clonesAfterStop: false))
    }

    private func localRepo(_ name: String, originName: String?) -> RepoRef {
        RepoRef(name: name, url: URL(fileURLWithPath: path(name)), owner: "test-org", folder: folder, originName: originName)
    }

    private func repo(_ name: String) -> GitHubRepo {
        GitHubRepo(name: name, cloneURL: URL(string: "https://github.com/test-org/\(name).git")!, sizeKB: 1, archived: false, owner: "test-org")
    }
}
