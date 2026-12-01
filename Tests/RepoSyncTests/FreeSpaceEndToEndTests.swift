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
        var asked: [String] = []
        var available: Int64 = 200_000

        let onboarding = OnboardingModel.live(settings: model, start: .repos, freeSpace: { folder in
            asked.append(folder)
            return VolumeSpace(volume: "/Volumes/Work", availableBytes: available)
        })
        onboarding.begin()
        let loaded = await SlowClones.wait {
            !onboarding.orgRepos.isEmpty && !onboarding.orgRepos.contains { $0.state == .loading }
        }
        XCTAssertTrue(loaded)

        XCTAssertEqual(ChooseRepos.summary(onboarding.orgRepos), "2 of 2 ticked · about 262 KB")
        XCTAssertEqual(onboarding.freeSpaceWarning, "Only 200 KB free on this Mac.")
        XCTAssertEqual(Set(asked), [world.path("Code")])
        XCTAssertTrue(onboarding.canFinishRepos)

        onboarding.setSelected(false, repo: "web", in: "acme-web")
        XCTAssertNil(onboarding.freeSpaceWarning)

        onboarding.setSelected(true, repo: "web", in: "acme-web")
        available = 10_000_000_000
        XCTAssertNil(onboarding.freeSpaceWarning)
        onboarding.close()
    }
}
