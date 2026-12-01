import XCTest
@testable import RepoSync

// A crash or force quit mid-clone leaves a hidden partial folder, which the next launch removes before it syncs.
@MainActor
final class PartialCloneSweepEndToEndTests: XCTestCase {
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

    private func org(_ owner: String, _ folder: String) -> OrgFolder {
        OrgFolder(owner: owner, folderPath: world.path(folder), enabled: true)
    }

    func testLaunchRemovesOnlyRepoSyncsPartialClonesInSyncFoldersBeforeTheFirstSync() async throws {
        try world.makeOrigin("acme-web", "storefront")
        world.save(RepoSources(orgs: [org("acme-web", "Code")], other: nil))
        for partial in ["Code/.stale.reposync-cloning", "Code/stale.reposync-cloning", "Code/.stale.reposync-cloning-old",
                        "Code/nested/.deep.reposync-cloning", "Elsewhere/.stray.reposync-cloning", "Outside/target"] {
            let url = try world.folder(partial)
            FileManager.default.createFile(atPath: url.appendingPathComponent("HEAD").path, contents: Data("ref: refs/heads/main\n".utf8))
        }
        try FileManager.default.createSymbolicLink(
            atPath: world.path("Code/.link.reposync-cloning"), withDestinationPath: world.path("Outside/target")
        )
        let firstClone = FirstLook()
        let model = try await world.launch(cloneRepo: { repo, folder in
            firstClone.note(FileManager.default.fileExists(atPath: folder.appendingPathComponent(".stale.reposync-cloning").path))
            return await Cloner.clone(repo, into: folder)
        })

        XCTAssertEqual(firstClone.seen, false)
        XCTAssertEqual(try XCTUnwrap(model.history.first).cloned, ["storefront"])
        XCTAssertEqual(world.entries(in: "Code"), [
            "storefront", "stale.reposync-cloning", ".stale.reposync-cloning-old", "nested", ".link.reposync-cloning"
        ])
        XCTAssertTrue(world.exists("Code/nested/.deep.reposync-cloning"))
        XCTAssertTrue(world.exists("Elsewhere/.stray.reposync-cloning"))
        XCTAssertTrue(world.exists("Outside/target/HEAD"))
        let log = try String(contentsOf: model.logURL, encoding: .utf8)
        XCTAssertTrue(log.contains("Removed a partial clone left from an earlier run: \(world.path("Code/.stale.reposync-cloning"))"))
        XCTAssertEqual(log.components(separatedBy: "Removed a partial clone").count, 2)
    }
}

// What the first clone saw, kept across the clone tasks' threads.
private final class FirstLook: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Bool?

    var seen: Bool? { lock.withLock { value } }

    func note(_ seen: Bool) {
        lock.withLock { if value == nil { value = seen } }
    }
}
