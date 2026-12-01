import XCTest
@testable import RepoSync

// Choose repos' free-space line, through a real AppModel on the stand-in GitHub with the free space injected.
@MainActor
final class FreeSpaceEndToEndTests: XCTestCase {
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

    private func org(_ owner: String, _ folder: String, clones: Bool = true) -> OrgFolder {
        OrgFolder(owner: owner, folderPath: world.path(folder), enabled: true, clones: clones)
    }

    func testChooseReposSaysWhenTheTickedReposWontFitInTheFreeSpace() async throws {
        for name in ["api", "web"] { try world.makeOrigin("acme-web", name) }
        _ = try world.folder("Code")
        world.save(RepoSources(orgs: [org("acme-web", "Code", clones: false)], other: nil))
        let model = try await world.launch()
        await model.loadMemberships()
        let reads = SpaceReads(availableBytes: 409_600)

        let onboarding = OnboardingModel.live(settings: model, start: .repos, freeSpace: reads.read)
        onboarding.begin()
        let warned = await SlowClones.wait { onboarding.freeSpaceWarning != nil }
        XCTAssertTrue(warned)

        XCTAssertEqual(ChooseRepos.summary(onboarding.orgRepos), "2 of 2 ticked · about 262 KB")
        XCTAssertEqual(onboarding.freeSpaceWarning, "Only 410 KB free on this Mac. Checked out, these may need about 524 KB.")
        XCTAssertEqual(reads.folders, [world.path("Code")])
        XCTAssertFalse(reads.onMainThread, "free space was read on the main thread")
        XCTAssertTrue(onboarding.canFinishRepos)

        // Drawing the step and ticking only read what's stored, never the disk.
        for _ in 0..<5 { _ = onboarding.freeSpaceWarning }
        onboarding.setSelected(false, repo: "web", in: "acme-web")
        XCTAssertNil(onboarding.freeSpaceWarning)
        onboarding.setSelected(true, repo: "web", in: "acme-web")
        XCTAssertNotNil(onboarding.freeSpaceWarning)
        XCTAssertEqual(reads.folders.count, 1)

        reads.availableBytes = 10_000_000_000
        await onboarding.refreshFreeSpace()
        XCTAssertNil(onboarding.freeSpaceWarning)
        XCTAssertEqual(reads.folders.count, 2)

        // A folder that can't be read for a moment keeps its last reading rather than losing the line.
        reads.availableBytes = 409_600
        await onboarding.refreshFreeSpace()
        XCTAssertNotNil(onboarding.freeSpaceWarning)
        reads.unreadable = true
        await onboarding.refreshFreeSpace()
        XCTAssertNotNil(onboarding.freeSpaceWarning)
        onboarding.close()
    }
}

// Stands in for the disk: records which folders were read and whether any read ran on the main thread.
private final class SpaceReads: @unchecked Sendable {
    private let lock = NSLock()
    private var available: Int64
    private var asked: [String] = []
    private var main = false
    private var cantRead = false

    init(availableBytes: Int64) {
        available = availableBytes
    }

    var availableBytes: Int64 {
        get { lock.lock(); defer { lock.unlock() }; return available }
        set { lock.lock(); available = newValue; lock.unlock() }
    }

    var unreadable: Bool {
        get { lock.lock(); defer { lock.unlock() }; return cantRead }
        set { lock.lock(); cantRead = newValue; lock.unlock() }
    }

    var folders: [String] {
        lock.lock()
        defer { lock.unlock() }
        return asked
    }

    var onMainThread: Bool {
        lock.lock()
        defer { lock.unlock() }
        return main
    }

    func read(_ folder: String) -> VolumeSpace? {
        lock.lock()
        defer { lock.unlock() }
        asked.append(folder)
        if Thread.isMainThread { main = true }
        if cantRead { return nil }
        return VolumeSpace(volume: "/", availableBytes: available)
    }
}
