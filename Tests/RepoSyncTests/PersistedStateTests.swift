import XCTest
@testable import RepoSync

// How 1.0.1 decodes state.json, kept here so a new state file is checked against the decoder an older version runs.
private struct LegacyPersistedState: Decodable {
    var lastSync: Date?
    var statuses: [RepoStatus]
    var access: AccessState
    var accessChecked: Date?
    var knownRepos: Set<String>?
    var pendingDeletions: [String] = []

    private enum CodingKeys: String, CodingKey {
        case lastSync, statuses, access, accessChecked, knownRepos, pendingDeletions
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        lastSync = try container.decodeIfPresent(Date.self, forKey: .lastSync)
        statuses = try container.decode([RepoStatus].self, forKey: .statuses)
        access = try container.decode(AccessState.self, forKey: .access)
        accessChecked = try container.decodeIfPresent(Date.self, forKey: .accessChecked)
        knownRepos = try container.decodeIfPresent(Set<String>.self, forKey: .knownRepos)
        pendingDeletions = try container.decodeIfPresent([String].self, forKey: .pendingDeletions) ?? []
    }
}

final class PersistedStateTests: XCTestCase {
    private let folder = "/Users/me/Code"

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

    func testSavingWritesNameFieldsAlongsidePathFields() throws {
        let state = PersistedState.saving(
            lastSync: nil, statuses: [], access: .working, accessChecked: nil,
            knownPaths: ["/Users/me/Code/api", "/Users/me/Code/web", "/Users/me/Ops/ops"],
            pendingDeletionPaths: ["/Users/me/Code/web", "/Users/me/Ops/gone"], firstFolder: folder,
            resolvedOwners: ["/Users/me/Code/api": "infra"]
        )

        let decoded = try JSONDecoder().decode(PersistedState.self, from: JSONEncoder().encode(state))

        XCTAssertEqual(decoded.knownRepos, ["api", "web"])
        XCTAssertEqual(decoded.pendingDeletions, ["web"])
        XCTAssertEqual(decoded.knownPaths, ["/Users/me/Code/api", "/Users/me/Code/web", "/Users/me/Ops/ops"])
        XCTAssertEqual(decoded.pendingDeletionPaths, ["/Users/me/Code/web", "/Users/me/Ops/gone"])
        XCTAssertEqual(decoded.resolvedOwners, ["/Users/me/Code/api": "infra"])
    }

    func testOldDecoderReadsNewState() throws {
        let pulled = Date(timeIntervalSince1970: 1_700_000_000)
        let state = PersistedState.saving(
            lastSync: pulled,
            statuses: [RepoStatus(name: "api", path: "/Users/me/Code/api", outcome: .pulled(commits: 2), lastPulled: pulled)],
            access: .working, accessChecked: pulled,
            knownPaths: ["/Users/me/Code/api", "/Users/me/Code/gone"], pendingDeletionPaths: ["/Users/me/Code/gone"], firstFolder: folder,
            resolvedOwners: ["/Users/me/Code/api": "infra"]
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
        let records = state.cloneRecords(firstFolder: folder)

        XCTAssertEqual(records.known, ["/Users/me/Code/api", "/Users/me/Ops/ops"])
        XCTAssertEqual(records.pending, ["/Users/me/Ops/gone"])
    }

    func testKnownReposFallBackToNamesInTheFirstFolderWhenAnOlderVersionDroppedThePaths() throws {
        let json = """
        {"statuses":[],"access":{"working":{}},"knownRepos":["api","gone"],"pendingDeletions":["gone"]}
        """

        let state = try JSONDecoder().decode(PersistedState.self, from: Data(json.utf8))
        let records = state.cloneRecords(firstFolder: folder)

        XCTAssertEqual(records.known, ["/Users/me/Code/api", "/Users/me/Code/gone"])
        XCTAssertEqual(records.pending, ["/Users/me/Code/gone"])
    }

    func testNothingKnownStaysNothingKnown() throws {
        let state = try JSONDecoder().decode(PersistedState.self, from: Data(#"{"statuses":[],"access":{"working":{}}}"#.utf8))

        XCTAssertNil(state.cloneRecords(firstFolder: folder).known)
        XCTAssertNil(state.cloneRecords(firstFolder: nil).known)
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
}
