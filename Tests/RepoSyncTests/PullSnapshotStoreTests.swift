import XCTest
@testable import RepoSync

final class PullSnapshotStoreTests: XCTestCase {
    private var directory: URL!
    private var store: PullSnapshotStore!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("pull-store-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        store = PullSnapshotStore(url: directory.appendingPathComponent(PullSnapshotStore.fileName))
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func snapshot(version: Int = PullSnapshot.version) -> PullSnapshot {
        let pull = PullSamples.pull()
        let memory = PullMemory(
            pull: pull, state: .waiting, checks: .success, mergeable: .mergeable, notified: [.waiting], head: "aaa",
            headSeen: Date(timeIntervalSince1970: 1_800_000_000), commitsNotified: true, seenReviews: ["r1"], updated: nil, missingSince: nil
        )
        return PullSnapshot(version: version, login: "you", owners: ["acme"], pulls: [pull.id: memory], setAside: ["PR_1": SetAside(state: .waiting, head: "aaa")])
    }

    func testRoundTrip() {
        store.save(snapshot())
        XCTAssertEqual(store.load(), snapshot())
    }

    func testMissingFileIsNil() {
        XCTAssertNil(store.load())
    }

    func testGarbageIsNil() throws {
        try Data("not json".utf8).write(to: store.url)
        XCTAssertNil(store.load())
    }

    func testOtherVersionIsNil() {
        store.save(snapshot(version: PullSnapshot.version + 1))
        XCTAssertNil(store.load())
    }

    func testDeleteRemovesTheFile() {
        store.save(snapshot())
        store.delete()
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.url.path))
        store.delete()
    }
}
