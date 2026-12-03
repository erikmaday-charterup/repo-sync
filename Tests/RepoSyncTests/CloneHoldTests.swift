import XCTest
@testable import RepoSync

final class CloneHoldTests: XCTestCase {
    private let code = "/Users/jdoe/Code"
    private let work = "/Users/jdoe/Work"

    private func decode(_ json: String) throws -> PersistedState {
        try JSONDecoder().decode(PersistedState.self, from: Data(json.utf8))
    }

    // MARK: Telling a lost record from one never written

    func testCloneRecordsThatDontDecodeAreSaidToBeLost() throws {
        XCTAssertTrue(try decode(#"{"statuses":[],"knownPaths":5}"#).cloneRecordsLost)
        XCTAssertTrue(try decode(#"{"statuses":[],"knownPaths":["/Users/jdoe/Code/api",7]}"#).cloneRecordsLost)
        XCTAssertTrue(try decode(#"{"statuses":[],"knownRepos":{"api":1}}"#).cloneRecordsLost)
    }

    func testMissingCloneRecordsAreNotLost() throws {
        XCTAssertFalse(try decode(#"{"statuses":[],"access":{"working":{}}}"#).cloneRecordsLost)
        XCTAssertFalse(try decode(#"{"knownPaths":["/Users/jdoe/Code/api"],"knownRepos":"bad"}"#).cloneRecordsLost)
        XCTAssertFalse(try decode(#"{"knownRepos":["api"]}"#).cloneRecordsLost)
    }

    func testTheHoldAndItsNamesSurviveSaving() throws {
        let state = PersistedState.saving(
            lastSync: nil, statuses: [], access: .working, accessChecked: nil, knownPaths: [code + "/api"], pendingDeletionPaths: [],
            legacy: LegacyMirror.of(
                sources: RepoSources(orgs: [], other: nil), lastFolder: code, exclusions: [], knownPaths: [code + "/api"], pendingDeletionPaths: [],
                syncedPaths: []
            ),
            resolvedOwners: [:], cloneHold: CloneHold(listedNames: ["api", "web"])
        )

        let data = try JSONEncoder().encode(state)

        XCTAssertEqual(try JSONDecoder().decode(PersistedState.self, from: data).cloneHold, CloneHold(listedNames: ["api", "web"]))
        XCTAssertNil(try decode(#"{"statuses":[]}"#).cloneHold)
        XCTAssertNoThrow(try JSONDecoder().decode(LegacyPersistedState.self, from: data))
    }

    // A hold that can't be read is still a hold, since dropping it could clone what the person deleted.
    func testAHoldThatDoesntDecodeStillHolds() throws {
        XCTAssertEqual(try decode(#"{"statuses":[],"cloneHold":"yes"}"#).cloneHold, CloneHold())
    }

    // MARK: What can be recovered

    func testEveryPathAStateFileStillNamesIsRecoveredOneByOne() {
        let json = """
        {"knownPaths":["/Users/jdoe/Code/api",3,"/Users/jdoe/Code/web"],"pendingDeletionPaths":["/Users/jdoe/Code/gone"],
         "lastSeen":["/Users/jdoe/Work/tools"],"knownRepos":["docs",false],"pendingDeletions":["old"],
         "statuses":[{"name":"billing","path":"/Users/jdoe/Code/billing","outcome":"nonsense"},{"name":"broken"}],"access":12}
        """

        let paths = CloneRecovery.paths(inState: Data(json.utf8), folders: [code, work])

        XCTAssertEqual(paths, [
            code + "/api", code + "/web", code + "/gone", work + "/tools", code + "/billing",
            code + "/docs", work + "/docs", code + "/old", work + "/old"
        ])
    }

    func testNothingIsRecoveredFromAFileThatIsntJSON() {
        XCTAssertEqual(CloneRecovery.paths(inState: Data("not json at all".utf8), folders: [code]), [])
        XCTAssertEqual(CloneRecovery.paths(inState: Data(#"["/Users/jdoe/Code/api"]"#.utf8), folders: [code]), [])
    }

    func testHistoryGivesBackWhatWasClonedPulledOrSkippedButNotWhatFailed() throws {
        var run = SyncRun(started: Date(), duration: 1, trigger: .manual, repoCount: 3)
        run.cloned = ["api"]
        run.clonedPaths = [code + "/api"]
        run.pulled = [PulledRepo(name: "web", count: 1, commits: [], path: code + "/web")]
        run.skipped = [SkippedRepo(name: "docs", reason: "Uncommitted changes on main", behind: 1, path: work + "/docs")]
        run.failed = [FailedRepo(name: "never-cloned", reason: "Clone failed", path: code + "/never-cloned")]
        let old = try JSONDecoder().decode(SyncRun.self, from: Data("""
        {"id":"\(UUID().uuidString)","started":0,"duration":1,"trigger":"manual","repoCount":1,"pulled":[{"name":"etl","count":1,"commits":[]}],
         "skipped":[],"failed":[],"cloned":["billing"]}
        """.utf8))

        let paths = CloneRecovery.paths(in: [run, old], folders: [code, work])

        XCTAssertEqual(paths, [code + "/api", code + "/web", work + "/docs", code + "/billing", work + "/billing", code + "/etl", work + "/etl"])
    }

    // MARK: 1.0.1 while held

    func testWhileHeldTheNamesTheOrgsListedAreKnownTo101() {
        let sources = RepoSources(orgs: [OrgFolder(owner: "acme-web", folderPath: code, enabled: true)], other: nil)

        let held = LegacyMirror.of(
            sources: sources, lastFolder: nil, exclusions: [], knownPaths: [code + "/api"], pendingDeletionPaths: [], syncedPaths: [code + "/web"],
            heldNames: ["new-tool", "gone"]
        )
        let heldBeforeAnyRecord = LegacyMirror.of(
            sources: sources, lastFolder: nil, exclusions: [], knownPaths: nil, pendingDeletionPaths: [], syncedPaths: [], heldNames: []
        )
        let notHeld = LegacyMirror.of(
            sources: sources, lastFolder: nil, exclusions: [], knownPaths: nil, pendingDeletionPaths: [], syncedPaths: [code + "/web"]
        )

        XCTAssertEqual(held.knownRepos, ["api", "web", "new-tool", "gone"])
        XCTAssertEqual(heldBeforeAnyRecord.knownRepos, [])
        XCTAssertNil(notHeld.knownRepos)
    }

    // MARK: Held per organization

    func testAHoldSavedBeforeOwnersWereKeptHoldsEveryOrg() throws {
        let old = try decode(#"{"statuses":[],"cloneHold":{"listedNames":["api"]}}"#).cloneHold
        let current = try decode(#"{"statuses":[],"cloneHold":{"heldOwners":["Acme-Web"],"allowedPaths":["/Users/jdoe/Code/gone"]}}"#).cloneHold

        XCTAssertEqual(old?.heldOwners, nil)
        XCTAssertEqual(old?.holds("acme-data"), true)
        XCTAssertEqual(current?.holds("acme-web"), true)
        XCTAssertEqual(current?.holds("acme-data"), false)
        XCTAssertEqual(current?.allowedPaths, ["/Users/jdoe/Code/gone"])
    }

    func testTheMenuNoteNamesTheOrgsStillHeld() {
        XCTAssertEqual(
            CloneHoldCopy.note(owners: ["acme-web"]),
            "Repo Sync lost its record of which repos you deleted, so it isn't cloning new repos for acme-web until you look through Choose repos."
        )
        XCTAssertEqual(
            CloneHoldCopy.note(owners: ["acme-web", "acme-data"]),
            "Repo Sync lost its record of which repos you deleted, so it isn't cloning new repos for acme-web and acme-data until you look through Choose repos."
        )
        XCTAssertEqual(
            CloneHoldCopy.note(owners: ["a", "b", "c", "d"]),
            "Repo Sync lost its record of which repos you deleted, so it isn't cloning new repos for 4 organizations until you look through Choose repos."
        )
    }

    func testAHeldOrgsSettingsRowSaysHowToEndTheHold() throws {
        let sources = RepoSources(
            orgs: [OrgFolder(owner: "acme-web", folderPath: code, enabled: true), OrgFolder(owner: "acme-data", folderPath: code, enabled: true)],
            other: nil
        )
        let memberships = Memberships(logins: ["acme-web", "acme-data"], ssoHidden: [])

        let rows = OrganizationRows.rows(sources: sources, memberships: memberships, defaultFolder: code, heldOwners: ["acme-web"])

        let held = try XCTUnwrap(rows.first { $0.owner == "acme-web" })
        let free = try XCTUnwrap(rows.first { $0.owner == "acme-data" })
        XCTAssertEqual(held.subtitle, OrganizationRows.cloneHeldNote)
        XCTAssertTrue(held.offersChoosingRepos)
        XCTAssertTrue(held.offersStoppingCloning)
        XCTAssertNil(free.subtitle)
        XCTAssertFalse(free.offersChoosingRepos)
        XCTAssertFalse(free.offersStoppingCloning)
    }

    // MARK: Pruning

    // Unticking an org stops it cloning for now, but it still clones when ticked again, so its hold stays.
    @MainActor
    func testUntickingAHeldOrgThatStillClonesKeepsItsHold() {
        let model = AppModel(mode: .preview)
        let folder = model.onboardingHome.appendingPathComponent("Code").path
        model.sources = RepoSources(orgs: [OrgFolder(owner: "Acme", folderPath: folder, enabled: false)], other: nil)
        model.showPreviewCloneHold(true, owners: ["acme"])

        model.pruneCloneHold()

        XCTAssertEqual(model.cloneHold?.heldOwners, ["acme"])
    }
}
