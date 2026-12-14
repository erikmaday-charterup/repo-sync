import XCTest
@testable import RepoSync

// A saved owner as 1.1.2 reads it: owner, origin and checked, and nothing else.
private struct OwnerAsOneOneTwoReadsIt: Decodable {
    let owner: String
    let origin: String?
    let checked: [String]

    private enum CodingKeys: String, CodingKey {
        case owner, origin, checked
    }

    init(from decoder: Decoder) throws {
        if let owner = try? decoder.singleValueContainer().decode(String.self) {
            self.owner = owner
            origin = nil
            checked = []
            return
        }
        let container = try decoder.container(keyedBy: CodingKeys.self)
        owner = try container.decode(String.self, forKey: .owner)
        origin = try container.decodeIfPresent(String.self, forKey: .origin)
        checked = try container.decodeIfPresent([String].self, forKey: .checked) ?? []
    }

    func applies(to originOwner: String) -> Bool {
        origin.map { $0.caseInsensitiveCompare(originOwner) == .orderedSame } ?? true
    }
}

private struct LossyOwner: Decodable {
    let value: OwnerAsOneOneTwoReadsIt?

    init(from decoder: Decoder) throws {
        value = try? OwnerAsOneOneTwoReadsIt(from: decoder)
    }
}

private struct StateAsOneOneTwoReadsIt: Decodable {
    let resolvedOwners: [String: LossyOwner]?
}

@MainActor
final class OwnerDowngradeTests: XCTestCase {
    private var world: SandboxWorld!

    override func setUp() async throws {
        try await super.setUp()
        world = try SandboxWorld()
    }

    override func tearDown() async throws {
        await world?.cleanup()
        world = nil
        try await super.tearDown()
    }

    // 1.1.2's SyncEngine.applying: the saved owner replaces the origin's whenever the entry applies.
    private func ownersAsOneOneTwoApplies(_ saved: [String: OwnerAsOneOneTwoReadsIt], to repos: [RepoRef]) -> [String] {
        let byKey = RepoPaths.keyed(saved)
        return repos.map { repo in
            byKey[RepoPaths.key(repo.url.path)].flatMap { $0.applies(to: repo.owner) ? $0.owner : nil } ?? repo.owner
        }
    }

    // acme-web/api cloned in Code and synced once, then moved to other-org, which isn't in the sources
    func testARepoMovedToAnOrgThatIsNotConfiguredStillSyncsAfterGoingBackToOneOneTwo() async throws {
        try world.makeOrigin("acme-web", "api")
        try world.clone("acme-web", "api", into: "Code")
        let sources = RepoSources(orgs: [OrgFolder(owner: "acme-web", folderPath: world.path("Code"), enabled: true)], other: nil)
        world.save(sources)
        let model = try await world.launch()
        try world.moveOrigin("acme-web", "api", to: "other-org")
        await model.syncNow()?.value
        await world.settle(model)
        XCTAssertEqual(model.repos.map(\.movedTo), ["other-org"])

        let file = try Data(contentsOf: world.support.appendingPathComponent("state.json"))
        let state = try JSONDecoder().decode(StateAsOneOneTwoReadsIt.self, from: file)
        let saved = (state.resolvedOwners ?? [:]).compactMapValues(\.value)
        XCTAssertFalse(saved.isEmpty)
        let scanned = await SyncEngine.scan(folders: sources.folders)
        let owners = ownersAsOneOneTwoApplies(saved, to: scanned)
        XCTAssertEqual(owners, ["acme-web"])
        XCTAssertEqual(zip(scanned, owners).filter { sources.syncs(owner: $1, inFolder: $0.folder) }.map(\.0.name), ["api"])
    }
}
