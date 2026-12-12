import XCTest
@testable import RepoSync

final class PersistedStateTests: XCTestCase {
    private let folder = "/Users/me/Code"

    private func legacy(known: Set<String>?, pending: [String]) -> LegacyMirror {
        LegacyMirror.of(
            sources: RepoSources(orgs: [], other: OtherRepos(enabled: true, folderPath: folder)), lastFolder: nil, exclusions: [],
            knownPaths: known, pendingDeletionPaths: pending, syncedPaths: []
        )
    }

    func testOldStateWithoutCloneFieldsDecodes() throws {
        let json = """
        {"statuses":[],"access":{"working":{}}}
        """

        let state = try JSONDecoder().decode(PersistedState.self, from: Data(json.utf8))

        XCTAssertNil(state.knownRepos)
        XCTAssertEqual(state.pendingDeletions, [])
        XCTAssertNil(state.knownPaths)
        XCTAssertEqual(state.pendingDeletionPaths, [])
        XCTAssertEqual(state.resolvedOwners, [:])
    }

    func testCloneFieldsSurviveEncodeAndDecode() throws {
        let state = PersistedState(
            lastSync: nil, statuses: [], access: .working, accessChecked: nil,
            knownRepos: ["a", "b"], pendingDeletions: ["b"]
        )

        let decoded = try JSONDecoder().decode(PersistedState.self, from: JSONEncoder().encode(state))

        XCTAssertEqual(decoded.knownRepos, ["a", "b"])
        XCTAssertEqual(decoded.pendingDeletions, ["b"])
    }

    func testSavingWritesTheNamesOfEveryFoldersReposAlongsideThePaths() throws {
        let known: Set<String> = ["/Users/me/Code/api", "/Users/me/Code/web", "/Users/me/Ops/ops"]
        let pending = ["/Users/me/Code/web", "/Users/me/Ops/gone"]
        let state = PersistedState.saving(
            lastSync: nil, statuses: [], access: .working, accessChecked: nil,
            knownPaths: known, pendingDeletionPaths: pending, legacy: legacy(known: known, pending: pending),
            resolvedOwners: ["/Users/me/Code/api": ResolvedOwner(owner: "infra", origin: "eng")]
        )

        let decoded = try JSONDecoder().decode(PersistedState.self, from: JSONEncoder().encode(state))

        XCTAssertEqual(decoded.knownRepos, ["api", "web", "ops"])
        XCTAssertEqual(decoded.pendingDeletions, ["web"])
        XCTAssertEqual(decoded.knownPaths, ["/Users/me/Code/api", "/Users/me/Code/web", "/Users/me/Ops/ops"])
        XCTAssertEqual(decoded.pendingDeletionPaths, ["/Users/me/Code/web", "/Users/me/Ops/gone"])
        XCTAssertEqual(decoded.resolvedOwners, ["/Users/me/Code/api": ResolvedOwner(owner: "infra", origin: "eng")])
    }

    func testGitHubNamesSurviveARoundTripAndOldFilesLoadWithNone() throws {
        let known: Set<String> = ["/Users/me/Code/backend"]
        let saved = PersistedState.saving(
            lastSync: nil, statuses: [], access: .working, accessChecked: nil,
            knownPaths: known, pendingDeletionPaths: [], legacy: legacy(known: known, pending: []), resolvedOwners: [:],
            githubNames: ["/Users/me/Code/backend": "core-api"]
        )

        let loaded = try JSONDecoder().decode(PersistedState.self, from: JSONEncoder().encode(saved))
        XCTAssertEqual(loaded.githubNames, ["/Users/me/Code/backend": "core-api"])

        let old = try JSONDecoder().decode(PersistedState.self, from: Data(#"{"statuses":[],"access":{"working":{}}}"#.utf8))
        XCTAssertEqual(old.githubNames, [:])
    }

    func testArchivedPathsSurviveARoundTripAndOldFilesLoadWithNone() throws {
        let saved = PersistedState.saving(
            lastSync: nil, statuses: [], access: .working, accessChecked: nil,
            knownPaths: [], pendingDeletionPaths: [], legacy: legacy(known: [], pending: []), resolvedOwners: [:],
            archivedPaths: ["/users/me/code/api"]
        )

        let loaded = try JSONDecoder().decode(PersistedState.self, from: JSONEncoder().encode(saved))
        XCTAssertEqual(loaded.archivedPaths, ["/users/me/code/api"])

        let old = try JSONDecoder().decode(PersistedState.self, from: Data(#"{"statuses":[],"access":{"working":{}}}"#.utf8))
        XCTAssertEqual(old.archivedPaths, [])
    }

    func testOldDecoderReadsNewState() throws {
        let pulled = Date(timeIntervalSince1970: 1_700_000_000)
        let state = PersistedState.saving(
            lastSync: pulled,
            statuses: [RepoStatus(name: "api", path: "/Users/me/Code/api", outcome: .pulled(commits: 2), lastPulled: pulled)],
            access: .working, accessChecked: pulled,
            knownPaths: ["/Users/me/Code/api", "/Users/me/Code/gone"], pendingDeletionPaths: ["/Users/me/Code/gone"],
            legacy: legacy(known: ["/Users/me/Code/api", "/Users/me/Code/gone"], pending: ["/Users/me/Code/gone"]),
            resolvedOwners: ["/Users/me/Code/api": ResolvedOwner(owner: "infra", origin: "eng")]
        )

        let legacy = try JSONDecoder().decode(LegacyPersistedState.self, from: JSONEncoder().encode(state))

        XCTAssertEqual(legacy.knownRepos, ["api", "gone"])
        XCTAssertEqual(legacy.pendingDeletions, ["gone"])
        XCTAssertEqual(legacy.lastSync, pulled)
        XCTAssertEqual(legacy.accessChecked, pulled)
        XCTAssertEqual(legacy.access, .working)
        XCTAssertEqual(legacy.statuses.map(\.name), ["api"])
        XCTAssertEqual(legacy.statuses.first?.path, "/Users/me/Code/api")
        XCTAssertEqual(legacy.statuses.first?.outcome, .pulled(commits: 2))
        XCTAssertEqual(legacy.statuses.first?.lastPulled, pulled)
    }

    func testKnownReposLoadFromThePathFieldsWhenTheyArePresent() throws {
        let json = """
        {"statuses":[],"access":{"working":{}},"knownRepos":["api"],"pendingDeletions":[],
         "knownPaths":["/Users/me/Code/api","/Users/me/Ops/ops"],"pendingDeletionPaths":["/Users/me/Ops/gone"]}
        """

        let state = try JSONDecoder().decode(PersistedState.self, from: Data(json.utf8))
        let records = state.cloneRecords(folders: [folder])

        XCTAssertEqual(records.known, ["/Users/me/Code/api", "/Users/me/Ops/ops"])
        XCTAssertEqual(records.pending, ["/Users/me/Ops/gone"])
    }

    func testKnownReposFallBackToNamesInEveryFolderWhenAnOlderVersionDroppedThePaths() throws {
        let json = """
        {"statuses":[],"access":{"working":{}},"knownRepos":["api","gone"],"pendingDeletions":["gone"]}
        """

        let state = try JSONDecoder().decode(PersistedState.self, from: Data(json.utf8))
        let records = state.cloneRecords(folders: [folder, "/Users/me/Ops"])

        XCTAssertEqual(records.known, ["/Users/me/Code/api", "/Users/me/Code/gone", "/Users/me/Ops/api", "/Users/me/Ops/gone"])
        XCTAssertEqual(records.pending, ["/Users/me/Code/gone"])
    }

    func testNothingKnownStaysNothingKnown() throws {
        let state = try JSONDecoder().decode(PersistedState.self, from: Data(#"{"statuses":[],"access":{"working":{}}}"#.utf8))

        XCTAssertNil(state.cloneRecords(folders: [folder]).known)
        XCTAssertNil(state.cloneRecords(folders: []).known)
    }

    func testStatusesStillDecodeInOldShape() throws {
        let json = """
        {"name":"api","path":"/Users/me/Code/api","outcome":{"skipped":{"reason":"Local changes","behind":3}},"lastPulled":700000000}
        """

        let status = try JSONDecoder().decode(RepoStatus.self, from: Data(json.utf8))
        let encoded = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(status)) as? [String: Any])

        XCTAssertEqual(status.name, "api")
        XCTAssertEqual(status.path, "/Users/me/Code/api")
        XCTAssertEqual(status.outcome, .skipped(reason: "Local changes", behind: 3))
        XCTAssertEqual(status.lastPulled, Date(timeIntervalSinceReferenceDate: 700_000_000))
        XCTAssertEqual(Set(encoded.keys), ["name", "path", "outcome", "lastPulled"])
    }

    // MARK: One bad field never takes the others down

    private func stateJSON(resolvedOwners: String, lastSeen: String = "[]", statuses: String = "[]") -> Data {
        Data("""
        {"statuses":\(statuses),"access":{"working":{}},"knownRepos":["api","gone"],"pendingDeletions":["gone"],
        "knownPaths":["/Users/me/Code/api","/Users/me/Code/gone"],"pendingDeletionPaths":["/Users/me/Code/gone"],
        "resolvedOwners":\(resolvedOwners),"lastSeen":\(lastSeen)}
        """.utf8)
    }

    private func assertCloneRecordsKept(_ state: PersistedState, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(state.knownPaths, ["/Users/me/Code/api", "/Users/me/Code/gone"], file: file, line: line)
        XCTAssertEqual(state.pendingDeletionPaths, ["/Users/me/Code/gone"], file: file, line: line)
        XCTAssertEqual(state.knownRepos, ["api", "gone"], file: file, line: line)
        XCTAssertEqual(state.pendingDeletions, ["gone"], file: file, line: line)
    }

    func testAMalformedResolvedOwnerIsSkippedAndTheRestLoads() throws {
        let data = stateJSON(
            resolvedOwners: #"{"/Users/me/Code/api":{"origin":"eng"},"/Users/me/Code/web":{"owner":"infra","origin":"eng"}}"#,
            lastSeen: #"{"unexpected":true}"#, statuses: #"[{"name":"api"}]"#
        )

        let state = try JSONDecoder().decode(PersistedState.self, from: data)

        assertCloneRecordsKept(state)
        XCTAssertEqual(state.resolvedOwners, ["/Users/me/Code/web": ResolvedOwner(owner: "infra", origin: "eng")])
        XCTAssertEqual(state.lastSeen, [])
        XCTAssertEqual(state.statuses, [])
        XCTAssertEqual(state.access, .working)
    }

    func testResolvedOwnersSavedAsPlainNamesStillLoad() throws {
        let state = try JSONDecoder().decode(PersistedState.self, from: stateJSON(resolvedOwners: #"{"/Users/me/Code/api":"infra","/x":7}"#))

        assertCloneRecordsKept(state)
        XCTAssertEqual(state.resolvedOwners, ["/Users/me/Code/api": ResolvedOwner(owner: "infra")])
    }

    func testABadAccessOrStatusFieldKeepsTheCloneRecords() throws {
        let json = """
        {"statuses":"broken","access":"broken","knownRepos":["api","gone"],"pendingDeletions":["gone"],
        "knownPaths":["/Users/me/Code/api","/Users/me/Code/gone"],"pendingDeletionPaths":["/Users/me/Code/gone"]}
        """

        let state = try JSONDecoder().decode(PersistedState.self, from: Data(json.utf8))

        assertCloneRecordsKept(state)
        XCTAssertEqual(state.access, .unknown)
    }
}
