import XCTest
@testable import RepoSync

// A state file that can't be read loses the record of deleted repos, so cloning waits until the person chooses repos again.
@MainActor
final class CloneHoldEndToEndTests: XCTestCase {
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

    private var stateURL: URL { world.support.appendingPathComponent("state.json") }

    private func org(_ owner: String, _ folder: String) -> OrgFolder {
        OrgFolder(owner: owner, folderPath: world.path(folder), enabled: true)
    }

    private func keptCopies() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: world.support.path).filter { $0.hasPrefix("state.json.unreadable-") }
    }

    private func githubRepos(_ owner: String) async throws -> [GitHubRepo] {
        try await GitHubClient(token: SandboxGitHub.token, transport: SandboxGitHub.transport(root: world.root)).repos(org: owner)
    }

    // Repo Sync cloned storefront, api and gone-repo; old-site was cloned by hand, so no history names it. Then gone-repo and old-site
    // were deleted, new-tool appeared on GitHub, api moved on, and state.json became unreadable.
    private func launchAfterLosingTheState(_ broken: Data = Data("not json at all".utf8)) async throws -> AppModel {
        for name in ["storefront", "api", "gone-repo", "old-site"] { try world.makeOrigin("acme-web", name) }
        try world.clone("acme-web", "old-site", into: "Code")
        world.save(RepoSources(orgs: [org("acme-web", "Code")], other: nil))
        // As the app writes them for 1.0.1 whenever the sources are saved.
        world.defaults.set(world.path("Code"), forKey: AppModel.Key.folderPath)
        world.defaults.set(["acme-web"], forKey: AppModel.Key.cloneOrgs)
        let first = try await world.launch()
        XCTAssertEqual(try XCTUnwrap(first.history.first).cloned.sorted(), ["api", "gone-repo", "storefront"])
        XCTAssertFalse(first.cloneHeld)

        try FileManager.default.removeItem(atPath: world.path("Code/gone-repo"))
        try FileManager.default.removeItem(atPath: world.path("Code/old-site"))
        try world.makeOrigin("acme-web", "new-tool")
        try world.advanceOrigin("acme-web", "api")
        try broken.write(to: stateURL)
        return try await world.launch()
    }

    private func settingsSnapshot() -> [String: Any] {
        let keys = [
            AppModel.Key.repoSources, AppModel.Key.pathExclusions, AppModel.Key.exclusions, AppModel.Key.folderPath, AppModel.Key.cloneOrgs,
            AppModel.Key.intervalMinutes
        ]
        return Dictionary(uniqueKeysWithValues: keys.compactMap { key in world.defaults.object(forKey: key).map { (key, $0) } })
    }

    private func assert101ClonesNothing(file: StaticString = #filePath, line: UInt = #line) async throws {
        let folder = try XCTUnwrap(world.defaults.string(forKey: AppModel.Key.folderPath), file: file, line: line)
        let cloneOrgs = world.defaults.stringArray(forKey: AppModel.Key.cloneOrgs) ?? []
        let excluded = Set(world.defaults.stringArray(forKey: AppModel.Key.exclusions) ?? [])
        let state = try JSONDecoder().decode(LegacyPersistedState.self, from: Data(contentsOf: stateURL))
        var orgRepos: [GitHubRepo] = []
        for owner in cloneOrgs { orgRepos += try await githubRepos(owner) }
        let present = Set((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? [])

        let plan = LegacyClonePlanner.plan(orgRepos: orgRepos, present: present, known: state.knownRepos, excluded: excluded)

        XCTAssertEqual(plan.toClone.map(\.name), [], "1.0.1 reads \(folder) cloning \(cloneOrgs)", file: file, line: line)
    }

    private func chooseRepos(_ model: AppModel) async throws -> OnboardingModel {
        let onboarding = OnboardingModel.live(
            settings: model, start: .repos, choosing: model.sources.cloneTargets().map(\.owner), freeSpace: { _ in nil }
        )
        onboarding.begin()
        for _ in 0..<400 where onboarding.orgRepos.isEmpty || onboarding.orgRepos.contains(where: { $0.state == .loading }) {
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        return onboarding
    }

    // MARK: Held

    func testAfterAnUnreadableStateFileASyncPullsButClonesNothingAndShowsTheNote() async throws {
        let model = try await launchAfterLosingTheState()

        XCTAssertTrue(model.cloneHeld)
        XCTAssertTrue(model.showsCloneHoldNote)
        let run = try XCTUnwrap(model.history.first)
        XCTAssertNil(run.stopped)
        XCTAssertEqual(run.cloned, [])
        XCTAssertEqual(run.pulled.map(\.name), ["api"])
        XCTAssertEqual(world.entries(in: "Code"), ["storefront", "api"])
        // history.json named gone-repo as cloned, so it's known and asked about; nothing names old-site.
        XCTAssertEqual(model.pendingDeletionPaths, [world.path("Code/gone-repo")])
        XCTAssertEqual(try keptCopies().count, 1)
        XCTAssertTrue(try String(contentsOf: model.logURL, encoding: .utf8).contains("Didn't clone 2 new repos"))
    }

    func testTheHoldChangesNoSetting() async throws {
        for name in ["storefront", "api"] { try world.makeOrigin("acme-web", name) }
        try world.clone("acme-web", "storefront", into: "Code")
        world.save(RepoSources(orgs: [org("acme-web", "Code")], other: nil))
        SourcesStorage.saveExclusions([world.path("Code/api")], defaults: world.defaults)
        world.defaults.set(world.path("Code"), forKey: AppModel.Key.folderPath)
        world.defaults.set(["acme-web"], forKey: AppModel.Key.cloneOrgs)
        try FileManager.default.createDirectory(at: world.support, withIntermediateDirectories: true)
        try Data("{".utf8).write(to: stateURL)
        let before = settingsSnapshot()

        let model = try await world.launch()

        XCTAssertTrue(model.cloneHeld)
        XCTAssertEqual(NSDictionary(dictionary: settingsSnapshot()), NSDictionary(dictionary: before))
    }

    func testClonesFinishingChooseReposTickedAreTheOnlyOnesTheNextSyncClones() async throws {
        let model = try await launchAfterLosingTheState()
        try world.makeOrigin("acme-web", "extra-tool")

        let onboarding = try await chooseRepos(model)
        let choices = try XCTUnwrap(onboarding.orgRepos.first).choices
        let selected = Dictionary(uniqueKeysWithValues: choices.map { ($0.repo.name, $0.selected) })
        // Known from history and gone, so unticked; nothing says whether the rest were deleted, so they wait to be ticked.
        XCTAssertEqual(selected, [
            "api": true, "extra-tool": false, "gone-repo": false, "new-tool": false, "old-site": false, "storefront": true
        ])
        XCTAssertEqual(Set(choices.filter(\.inDoubt).map(\.repo.name)), ["extra-tool", "new-tool", "old-site"])
        onboarding.setSelected(true, repo: "new-tool", in: "acme-web")
        XCTAssertTrue(model.cloneHeld)
        onboarding.finishRepos()

        XCTAssertFalse(model.cloneHeld)
        XCTAssertFalse(model.showsCloneHoldNote)
        XCTAssertNil(try JSONDecoder().decode(PersistedState.self, from: Data(contentsOf: stateURL)).cloneHold)
        await world.settle(model)
        onboarding.close()

        XCTAssertEqual(try XCTUnwrap(model.history.first).cloned, ["new-tool"])
        XCTAssertEqual(world.entries(in: "Code"), ["storefront", "api", "new-tool"])
        XCTAssertEqual(model.pendingDeletionPaths, [])
        XCTAssertEqual(model.exclusions, [world.path("Code/gone-repo"), world.path("Code/old-site"), world.path("Code/extra-tool")])

        model.syncNow()
        await world.settle(model)
        XCTAssertEqual(try XCTUnwrap(model.history.first).cloned, [])
    }

    func testCloseWithoutFinishingKeepsTheHold() async throws {
        let model = try await launchAfterLosingTheState()

        let onboarding = try await chooseRepos(model)
        onboarding.windowClosed()
        model.syncNow()
        await world.settle(model)

        XCTAssertTrue(model.cloneHeld)
        XCTAssertEqual(world.entries(in: "Code"), ["storefront", "api"])
    }

    func testTheHoldSurvivesARelaunch() async throws {
        _ = try await launchAfterLosingTheState()

        let relaunched = try await world.launch()
        relaunched.syncNow()
        await world.settle(relaunched)

        XCTAssertTrue(relaunched.cloneHeld)
        XCTAssertTrue(relaunched.showsCloneHoldNote)
        XCTAssertEqual(try XCTUnwrap(relaunched.history.first).cloned, [])
        XCTAssertEqual(world.entries(in: "Code"), ["storefront", "api"])
        XCTAssertEqual(relaunched.pendingDeletionPaths, [world.path("Code/gone-repo")])
        XCTAssertEqual(try keptCopies().count, 1)
    }

    func testWhileHeld101ClonesNothingAfterADowngrade() async throws {
        let model = try await launchAfterLosingTheState()
        XCTAssertTrue(model.cloneHeld)

        try await assert101ClonesNothing()
    }

    // The file is JSON, but its clone records aren't readable; what it still names is recovered from it and its kept copy.
    func testCloneRecordsThatDontDecodeHoldCloningAndWhatTheFileStillNamesIsKnown() async throws {
        for name in ["storefront", "api", "gone-repo"] { try world.makeOrigin("acme-web", name) }
        try world.clone("acme-web", "storefront", into: "Code")
        world.save(RepoSources(orgs: [org("acme-web", "Code")], other: nil))
        let gone = world.path("Code/gone-repo")
        let json = """
        {"knownPaths":17,"statuses":[{"name":"gone-repo","path":"\(gone)","outcome":{"current":{}}}],"access":{"working":{}}}
        """
        try FileManager.default.createDirectory(at: world.support, withIntermediateDirectories: true)
        try Data(json.utf8).write(to: stateURL)

        let model = try await world.launch()

        XCTAssertTrue(model.cloneHeld)
        XCTAssertEqual(try keptCopies().count, 1)
        XCTAssertEqual(world.entries(in: "Code"), ["storefront"])
        XCTAssertEqual(model.pendingDeletionPaths, [gone])
        let onboarding = try await chooseRepos(model)
        let choices = try XCTUnwrap(onboarding.orgRepos.first).choices
        XCTAssertEqual(choices.first { $0.repo.name == "gone-repo" }?.removedBefore, true)
        XCTAssertEqual(choices.first { $0.repo.name == "gone-repo" }?.selected, false)
        onboarding.close()
    }

    func testChoosingOneHeldOrgReleasesOnlyThatOrgAndStoppingTheOtherEndsItsHold() async throws {
        try world.makeOrigin("acme-web", "storefront")
        try world.makeOrigin("acme-data", "billing")
        world.save(RepoSources(orgs: [org("acme-web", "Code"), org("acme-data", "Data")], other: nil))
        _ = try world.folder("Code")
        _ = try world.folder("Data")
        _ = try await world.launch()
        try world.makeOrigin("acme-web", "new-tool")
        try world.makeOrigin("acme-data", "etl")
        try Data("not json at all".utf8).write(to: stateURL)
        let model = try await world.launch()
        XCTAssertEqual(model.heldCloneOwners, ["acme-web", "acme-data"])

        let onboarding = OnboardingModel.live(settings: model, start: .repos, choosing: ["acme-web"], freeSpace: { _ in nil })
        onboarding.begin()
        for _ in 0..<400 where onboarding.orgRepos.isEmpty || onboarding.orgRepos.contains(where: { $0.state == .loading }) {
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        onboarding.setSelected(true, repo: "new-tool", in: "acme-web")
        XCTAssertEqual(onboarding.cloneCount, 1)
        onboarding.finishRepos()
        await world.settle(model)
        onboarding.close()

        XCTAssertEqual(model.heldCloneOwners, ["acme-data"])
        XCTAssertEqual(onboarding.stillHeld, ["acme-data"])
        XCTAssertEqual(try XCTUnwrap(model.history.first).cloned, ["new-tool"])
        XCTAssertEqual(world.entries(in: "Code"), ["storefront", "new-tool"])
        XCTAssertEqual(world.entries(in: "Data"), ["billing"])
        XCTAssertTrue(model.showsCloneHoldNote)

        model.stopCloning("acme-data")

        XCTAssertFalse(model.cloneHeld)
        XCTAssertFalse(model.showsCloneHoldNote)
        XCTAssertNil(try JSONDecoder().decode(PersistedState.self, from: Data(contentsOf: stateURL)).cloneHold)
    }

    func testCloneAgainWhileHeldClonesThatRepoOnly() async throws {
        let model = try await launchAfterLosingTheState()
        XCTAssertEqual(model.pendingDeletionPaths, [world.path("Code/gone-repo")])

        model.recloneDeleted(path: world.path("Code/gone-repo"))
        await world.settle(model)

        XCTAssertTrue(model.cloneHeld)
        XCTAssertEqual(try XCTUnwrap(model.history.first).cloned, ["gone-repo"])
        XCTAssertEqual(world.entries(in: "Code"), ["storefront", "api", "gone-repo"])
    }

    // 1.0.1 rewrites state.json in its own shape, without the hold or paths; the names it keeps still make nothing deleted clone.
    func testADowngradeAndUpgradeWhileHeldClonesNothingDeleted() async throws {
        _ = try await launchAfterLosingTheState()
        let read = try JSONDecoder().decode(LegacyPersistedState.self, from: Data(contentsOf: stateURL))
        let rewritten: [String: Any] = [
            "statuses": [], "access": ["working": [String: String]()], "knownRepos": (read.knownRepos ?? []).sorted(),
            "pendingDeletions": read.pendingDeletions
        ]
        try JSONSerialization.data(withJSONObject: rewritten).write(to: stateURL)

        let upgraded = try await world.launch()
        upgraded.syncNow()
        await world.settle(upgraded)

        XCTAssertFalse(upgraded.cloneHeld)
        XCTAssertEqual(try XCTUnwrap(upgraded.history.first).cloned, [])
        XCTAssertEqual(world.entries(in: "Code"), ["storefront", "api"])
    }

    func testA101ShapedFileWhoseNamesDontDecodeHolds() async throws {
        for name in ["storefront", "gone-repo"] { try world.makeOrigin("acme-web", name) }
        try world.clone("acme-web", "storefront", into: "Code")
        world.defaults.set(world.path("Code"), forKey: AppModel.Key.folderPath)
        world.defaults.set(RepoFilter.organizations.rawValue, forKey: AppModel.Key.filter)
        world.defaults.set("acme-web", forKey: AppModel.Key.organizations)
        world.defaults.set(["acme-web"], forKey: AppModel.Key.cloneOrgs)
        try FileManager.default.createDirectory(at: world.support, withIntermediateDirectories: true)
        try Data(#"{"statuses":[],"access":{"working":{}},"knownRepos":"broken","pendingDeletions":[]}"#.utf8).write(to: stateURL)

        let model = try await world.launch()

        XCTAssertTrue(model.cloneHeld)
        XCTAssertEqual(world.entries(in: "Code"), ["storefront"])
    }

    // MARK: Not held

    func testAReadableStateFileHasNoHold() async throws {
        for name in ["storefront", "api"] { try world.makeOrigin("acme-web", name) }
        world.save(RepoSources(orgs: [org("acme-web", "Code")], other: nil))
        _ = try world.folder("Code")
        _ = try await world.launch()
        try world.makeOrigin("acme-web", "new-tool")

        let relaunched = try await world.launch()
        relaunched.syncNow()
        await world.settle(relaunched)

        XCTAssertFalse(relaunched.cloneHeld)
        XCTAssertEqual(try XCTUnwrap(relaunched.history.first).cloned, ["new-tool"])
    }
}
