import Combine
import XCTest
@testable import RepoSync

// Drives a real AppModel in sandbox mode: its own settings suite and folder, and git and the GitHub API answered by the stand-in GitHub.
@MainActor
final class AppModelEndToEndTests: XCTestCase {
    private var world: SandboxWorld!

    override func setUp() async throws {
        try await super.setUp()
        world = try SandboxWorld()
    }

    // Also runs when setUp threw, so the world may not exist.
    override func tearDown() async throws {
        await world?.cleanup()
        world = nil
        try await super.tearDown()
    }

    // How 1.0.1 wrote state.json.
    private struct Legacy101State: Encodable {
        let lastSync: Date?
        let statuses: [RepoStatus]
        let access: AccessState
        let knownRepos: Set<String>?
        let pendingDeletions: [String]
    }

    private func org(_ owner: String, _ folder: String, clones: Bool = true) -> OrgFolder {
        OrgFolder(owner: owner, folderPath: world.path(folder), enabled: true, clones: clones)
    }

    private func names(_ statuses: [RepoStatus]) -> [String] {
        statuses.map(\.name).sorted()
    }

    private func outcomes(_ model: AppModel) -> [String: RepoOutcome] {
        Dictionary(model.statuses.map { ($0.path, $0.outcome) }, uniquingKeysWith: { first, _ in first })
    }

    private func githubRepos(_ owner: String) async throws -> [GitHubRepo] {
        try await GitHubClient(token: SandboxGitHub.token, transport: SandboxGitHub.transport(root: world.root)).repos(org: owner)
    }

    // MARK: Sandbox folders

    func testSandboxRefusesFoldersOutsideItsFolder() async throws {
        try world.makeOrigin("acme-web", "api")
        world.save(RepoSources(orgs: [org("acme-web", "Code")], other: nil))
        let model = try await world.launch()
        let sources = model.sources
        let outside = "/Users/Shared/RepoSyncOutsideSandbox"

        XCTAssertNil(model.changeFolder(of: "acme-web", to: outside + "/changed"))
        XCTAssertEqual(model.sources, sources)
        model.setFolder(of: "acme-web", to: outside + "/set")
        XCTAssertEqual(model.sources, sources)
        XCTAssertNil(model.pickedFolder(URL(fileURLWithPath: outside + "/picked", isDirectory: true)))
        XCTAssertEqual(model.pickedFolder(URL(fileURLWithPath: world.path("Work"), isDirectory: true)), world.path("Work"))

        let log = try String(contentsOf: model.logURL, encoding: .utf8)
        for path in ["/changed", "/set", "/picked"].map({ outside + $0 }) {
            XCTAssertTrue(log.contains("Sandbox: refused \(path), which is outside the sandbox folder"), path)
        }
    }

    // MARK: Update from 1.0.1

    func testUpdateFrom101ClonesOnlyWhat101WouldAndOffersWhatsNew() async throws {
        for name in ["storefront", "api", "new-tool", "gone-repo", "skip-me"] { try world.makeOrigin("acme-web", name) }
        try world.makeOrigin("acme-web", "old-site", archived: true)
        for name in ["billing", "etl"] { try world.makeOrigin("acme-data", name) }
        for name in ["storefront", "api"] { try world.clone("acme-web", name, into: "Code") }
        try world.clone("acme-data", "billing", into: "Code")
        try world.makePersonalRepo("jdoe", "dotfiles", in: "Code")
        try world.advanceOrigin("acme-web", "api")

        world.defaults.set(world.path("Code"), forKey: AppModel.Key.folderPath)
        world.defaults.set(RepoFilter.organizations.rawValue, forKey: AppModel.Key.filter)
        world.defaults.set("acme-web, acme-data", forKey: AppModel.Key.organizations)
        world.defaults.set(["acme-web"], forKey: AppModel.Key.cloneOrgs)
        world.defaults.set(["skip-me"], forKey: AppModel.Key.exclusions)
        let known: Set<String> = ["storefront", "api", "billing", "gone-repo"]
        try FileManager.default.createDirectory(at: world.support, withIntermediateDirectories: true)
        try JSONEncoder().encode(Legacy101State(
            lastSync: Date().addingTimeInterval(-2 * 60 * 60), statuses: [], access: .working, knownRepos: known, pendingDeletions: []
        )).write(to: world.support.appendingPathComponent("state.json"))
        let present = world.entries(in: "Code")
        let legacyPlan = LegacyClonePlanner.plan(
            orgRepos: try await githubRepos("acme-web"), present: present, known: known, excluded: ["skip-me"]
        )

        let model = try await world.launch()

        XCTAssertEqual(model.sources, RepoSources(orgs: [org("acme-web", "Code"), org("acme-data", "Code", clones: false)], other: nil))
        let run = try XCTUnwrap(model.history.first)
        XCTAssertNil(run.stopped)
        XCTAssertEqual(run.trigger, .schedule)
        XCTAssertEqual(run.cloned.sorted(), legacyPlan.toClone.map(\.name).sorted())
        XCTAssertEqual(run.cloned, ["new-tool"])
        XCTAssertEqual(run.pulled.map(\.name), ["api"])
        XCTAssertEqual(run.failed.map(\.name), [])
        XCTAssertEqual(world.entries(in: "Code"), present.union(["new-tool"]))
        XCTAssertEqual(model.pendingDeletionPaths, [world.path("Code/gone-repo")])
        XCTAssertEqual(names(model.statuses), ["api", "billing", "new-tool", "storefront"])
        XCTAssertEqual(outcomes(model)[world.path("Code/api")], .pulled(commits: 1))

        XCTAssertEqual(world.defaults.string(forKey: AppModel.Key.folderPath), world.path("Code"))
        XCTAssertEqual(world.defaults.stringArray(forKey: AppModel.Key.cloneOrgs), ["acme-web"])
        XCTAssertEqual(world.defaults.stringArray(forKey: AppModel.Key.exclusions), ["skip-me"])

        XCTAssertFalse(model.whatsNewShown)
        await model.loadMemberships()
        XCTAssertEqual(model.memberships?.all.sorted(), ["acme-data", "acme-web"])
        XCTAssertTrue(WhatsNew.shouldShow(shown: model.whatsNewShown, hasSources: model.hasSources, memberships: model.memberships?.all))
    }

    // A state file that can't be read at all is kept beside it before anything overwrites it, and 1.0.1's settings stay as they were.
    func testAnUnreadableStateFileIsKeptAsideAndLogged() async throws {
        try world.makeOrigin("acme-web", "storefront")
        try world.clone("acme-web", "storefront", into: "Code")
        world.defaults.set(world.path("Code"), forKey: AppModel.Key.folderPath)
        world.defaults.set(RepoFilter.organizations.rawValue, forKey: AppModel.Key.filter)
        world.defaults.set("acme-web", forKey: AppModel.Key.organizations)
        world.defaults.set(["acme-web"], forKey: AppModel.Key.cloneOrgs)
        try FileManager.default.createDirectory(at: world.support, withIntermediateDirectories: true)
        let garbage = Data("not json at all".utf8)
        try garbage.write(to: world.support.appendingPathComponent("state.json"))

        let model = try await world.launch()

        let kept = try FileManager.default.contentsOfDirectory(atPath: world.support.path).filter { $0.hasPrefix("state.json.unreadable-") }
        XCTAssertEqual(kept.count, 1)
        let name = try XCTUnwrap(kept.first)
        XCTAssertEqual(try Data(contentsOf: world.support.appendingPathComponent(name)), garbage)
        XCTAssertTrue(try String(contentsOf: model.logURL, encoding: .utf8).contains(name))
        XCTAssertEqual(world.defaults.string(forKey: AppModel.Key.folderPath), world.path("Code"))
        XCTAssertEqual(world.defaults.stringArray(forKey: AppModel.Key.cloneOrgs), ["acme-web"])
    }

    // MARK: Two orgs, two folders

    func testTwoOrgsInTwoFoldersCloneAndPullInTheirOwnFolders() async throws {
        for name in ["storefront", "api"] { try world.makeOrigin("acme-web", name) }
        for name in ["billing", "etl"] { try world.makeOrigin("acme-data", name) }
        try world.clone("acme-web", "storefront", into: "Code")
        _ = try world.folder("Data")
        world.save(RepoSources(orgs: [org("acme-web", "Code"), org("acme-data", "Data")], other: nil))

        let model = try await world.launch()

        XCTAssertEqual(world.entries(in: "Code"), ["storefront", "api"])
        XCTAssertEqual(world.entries(in: "Data"), ["billing", "etl"])
        let first = try XCTUnwrap(model.history.first)
        XCTAssertEqual(first.clonedPaths.sorted(), [world.path("Code/api"), world.path("Data/billing"), world.path("Data/etl")])
        XCTAssertEqual(Set(model.statuses.map(\.path)), [
            world.path("Code/storefront"), world.path("Code/api"), world.path("Data/billing"), world.path("Data/etl")
        ])
        XCTAssertTrue(model.statuses.allSatisfy { $0.outcome == .current })

        try world.advanceOrigin("acme-web", "storefront")
        try world.advanceOrigin("acme-data", "billing")
        model.syncNow()
        await world.settle(model)

        let second = try XCTUnwrap(model.history.first)
        XCTAssertEqual(second.cloned, [])
        XCTAssertEqual(second.pulled.map(\.name), ["billing", "storefront"])
        XCTAssertEqual(second.pulled.compactMap(\.path).sorted(), [world.path("Code/storefront"), world.path("Data/billing")])
        XCTAssertEqual(world.entries(in: "Code"), ["storefront", "api"])
        XCTAssertEqual(world.entries(in: "Data"), ["billing", "etl"])
    }

    // MARK: A folder named differently from its repo

    func testARepoInAFolderWithAnotherNameIsNotClonedAgain() async throws {
        try world.makeOrigin("acme-web", "core-api")
        let clone = try world.clone("acme-web", "core-api", into: "Code")
        try FileManager.default.moveItem(at: clone, to: clone.deletingLastPathComponent().appendingPathComponent("backend"))
        world.save(RepoSources(orgs: [org("acme-web", "Code")], other: nil))

        let model = try await world.launch()
        await model.syncNow()?.value
        await world.settle(model)

        XCTAssertEqual(world.entries(in: "Code"), ["backend"])
        XCTAssertEqual(names(model.statuses), ["backend"])
    }

    func testADeletedRepoWhoseFolderHadAnotherNameIsAskedAboutNotCloned() async throws {
        try world.makeOrigin("acme-web", "core-api")
        let clone = try world.clone("acme-web", "core-api", into: "Code")
        try FileManager.default.moveItem(at: clone, to: clone.deletingLastPathComponent().appendingPathComponent("backend"))
        world.save(RepoSources(orgs: [org("acme-web", "Code")], other: nil))
        let model = try await world.launch()
        await model.syncNow()?.value
        await world.settle(model)
        XCTAssertEqual(model.githubNames.map { RepoPaths.key($0.key) }, [RepoPaths.key(world.path("Code/backend"))])
        XCTAssertEqual(Array(model.githubNames.values), ["core-api"])

        try FileManager.default.removeItem(at: try world.folder("Code").appendingPathComponent("backend"))
        await model.syncNow()?.value
        await world.settle(model)
        XCTAssertEqual(world.entries(in: "Code"), [])
        XCTAssertEqual(model.pendingDeletionPaths.map { URL(fileURLWithPath: $0).lastPathComponent }, ["core-api"])

        model.recloneDeleted(path: model.pendingDeletionPaths[0])
        await model.syncNow()?.value
        await world.settle(model)
        XCTAssertEqual(world.entries(in: "Code"), ["core-api"])
        XCTAssertEqual(model.pendingDeletionPaths, [])
        XCTAssertEqual(model.githubNames, [:])
    }

    // MARK: Moving an org to its own folder

    private static let webRepos = ["storefront", "api"]
    private static let dataRepos = ["billing", "etl", "reports", "secrets"]

    // Both orgs clone into Code, as after an update from 1.0.1; then one org's repo is excluded, another deleted, and the org moved.
    private func moveToOwnFolder(_ owner: String, to destination: String) async throws -> AppModel {
        for name in Self.webRepos { try world.makeOrigin("acme-web", name) }
        for name in Self.dataRepos { try world.makeOrigin("acme-data", name) }
        _ = try world.folder("Code")
        world.save(RepoSources(orgs: [org("acme-web", "Code"), org("acme-data", "Code")], other: nil))
        let model = try await world.launch()
        XCTAssertEqual(world.entries(in: "Code"), Set(Self.webRepos + Self.dataRepos))

        let excluded = owner == "acme-web" ? "api" : "secrets"
        let deleted = owner == "acme-web" ? "storefront" : "reports"
        model.exclude(path: world.path("Code/\(excluded)"))
        try FileManager.default.removeItem(atPath: world.path("Code/\(deleted)"))
        model.syncNow()
        await world.settle(model)
        XCTAssertEqual(model.pendingDeletionPaths.map(RepoPaths.key), [RepoPaths.key(world.path("Code/\(deleted)"))])
        XCTAssertFalse(world.exists("Code/\(deleted)"))

        await model.changeFolder(of: owner, to: world.path(destination))?.value
        let plan = try XCTUnwrap(model.pendingMove?.plan)
        let staying = (owner == "acme-web" ? Self.webRepos : Self.dataRepos).filter { $0 != deleted }
        XCTAssertEqual(plan.moving.map(\.repo.name).sorted(), staying.sorted())
        XCTAssertTrue(plan.staying.isEmpty)
        await model.moveRepos()?.value
        await world.settle(model)
        return model
    }

    func testMovingAnOrgKeepsExclusionsAndClonesNothingExcludedOrDeleted() async throws {
        let model = try await moveToOwnFolder("acme-data", to: "Work/data")

        XCTAssertEqual(world.entries(in: "Work/data"), ["billing", "etl", "secrets"])
        XCTAssertEqual(world.entries(in: "Code"), ["storefront", "api"])
        var data = org("acme-data", "Work/data")
        // Code, shared with acme-web, keeps the known record of the deleted reports, so acme-data stays left there until it's answered.
        data.leftIn = [world.path("Code")]
        XCTAssertEqual(model.sources, RepoSources(orgs: [org("acme-web", "Code"), data], other: nil))
        XCTAssertEqual(model.exclusions, [world.path("Work/data/secrets")])
        XCTAssertEqual(model.pendingDeletionPaths, [world.path("Work/data/reports")])
        let afterMove = try XCTUnwrap(model.history.first)
        XCTAssertEqual(afterMove.trigger, .manual)
        XCTAssertEqual(afterMove.cloned, [])
        XCTAssertEqual(afterMove.failed.map(\.name), [])
        XCTAssertEqual(Set(model.statuses.map(\.path)), [
            world.path("Code/storefront"), world.path("Code/api"), world.path("Work/data/billing"), world.path("Work/data/etl")
        ])

        model.exclude(path: world.path("Work/data/reports"))
        model.syncNow()
        await world.settle(model)

        XCTAssertEqual(try XCTUnwrap(model.history.first).cloned, [])
        XCTAssertEqual(model.pendingDeletionPaths, [])
        XCTAssertEqual(model.exclusions, [world.path("Work/data/secrets"), world.path("Work/data/reports")])
        // Answering the deletion also forgets the record Code kept for it, so acme-data no longer counts as left there.
        XCTAssertEqual(model.sources, RepoSources(orgs: [org("acme-web", "Code"), org("acme-data", "Work/data")], other: nil))
        XCTAssertEqual(world.entries(in: "Work/data"), ["billing", "etl", "secrets"])
        XCTAssertEqual(world.entries(in: "Code"), ["storefront", "api"])
        try await assert101ClonesNothing()
    }

    // The temp folder's real path is under /private, which Foundation used to spell differently once a moved repo's old path was gone.
    func testMovingAnOrgInTheTempFolderKeepsItsExclusionsAndDeletions() async throws {
        await world.cleanup()
        world = try SandboxWorld(inTemporaryFolder: true)
        XCTAssertTrue(world.root.path.hasPrefix("/private/"))

        let model = try await moveToOwnFolder("acme-data", to: "Work/data")

        XCTAssertEqual(world.entries(in: "Work/data"), ["billing", "etl", "secrets"])
        XCTAssertEqual(model.exclusions.map(RepoPaths.key), [RepoPaths.key(world.path("Work/data/secrets"))])
        XCTAssertEqual(model.pendingDeletionPaths.map(RepoPaths.key), [RepoPaths.key(world.path("Work/data/reports"))])
        XCTAssertEqual(try XCTUnwrap(model.history.first).cloned, [])
    }

    // Onboarding's Move step waits for the move's task, so the sync after the move mustn't hold it.
    func testAMovesTaskEndsBeforeTheSyncItStarts() async throws {
        for name in Self.webRepos { try world.makeOrigin("acme-web", name) }
        _ = try world.folder("Code")
        world.save(RepoSources(orgs: [org("acme-web", "Code")], other: nil))
        let model = try await world.launch()
        let runs = model.history.count

        await model.changeFolder(of: "acme-web", to: world.path("Work/web"))?.value
        await model.moveRepos()?.value

        XCTAssertEqual(world.entries(in: "Work/web"), Set(Self.webRepos))
        XCTAssertFalse(model.isActing)
        XCTAssertTrue(model.isSyncing)
        XCTAssertEqual(model.history.count, runs)
        await world.settle(model)
        XCTAssertFalse(model.isSyncing)
        XCTAssertEqual(model.history.count, runs + 1)
        XCTAssertEqual(try XCTUnwrap(model.history.first).cloned, [])
    }

    // MARK: Quit during a move

    private func launchHoldingTheFirstMove(_ gate: MoveGate) async throws -> AppModel {
        for name in Self.webRepos { try world.makeOrigin("acme-web", name) }
        _ = try world.folder("Code")
        world.save(RepoSources(orgs: [org("acme-web", "Code")], other: nil))
        let model = try await world.launch(moveRepo: { item, folder in
            let outcome = await RepoMover.move(item, to: folder)
            await gate.pass(item.repo.name)
            return outcome
        })
        await model.changeFolder(of: "acme-web", to: world.path("Work/web"))?.value
        return model
    }

    // Quit lets the repo being moved finish and starts no more; the rest stay in Code, left there to move later.
    func testQuitDuringAMoveWaitsForTheRepoBeingMovedAndStartsNoMore() async throws {
        let gate = MoveGate()
        let model = try await launchHoldingTheFirstMove(gate)
        let move = try XCTUnwrap(model.moveRepos())
        await waitUntil("the first repo to be moved and held") { gate.holding != nil }
        let first = try XCTUnwrap(gate.holding)

        var replies = 0
        var repliedWhileHolding = false
        let waits = model.prepareForQuit(within: 60) {
            replies += 1
            repliedWhileHolding = gate.holding != nil
        }
        XCTAssertTrue(waits, "Quit didn't wait for the move")
        gate.release()
        await waitUntil("Quit to get its answer") { replies > 0 }

        XCTAssertFalse(repliedWhileHolding, "Quit answered before the repo being moved was done")
        XCTAssertEqual(world.entries(in: "Work/web"), [first])
        XCTAssertEqual(world.entries(in: "Code"), Set(Self.webRepos).subtracting([first]))
        var web = org("acme-web", "Work/web")
        web.leftIn = [world.path("Code")]
        XCTAssertEqual(model.sources, RepoSources(orgs: [web], other: nil))
        await move.value
        await world.settle(model)
        XCTAssertEqual(replies, 1)
    }

    // A move that won't end can't hold Quit past its limit, and Quit is answered once.
    func testQuitDuringAMoveIsAnsweredOnceWithinItsLimit() async throws {
        let gate = MoveGate()
        let model = try await launchHoldingTheFirstMove(gate)
        let move = try XCTUnwrap(model.moveRepos())
        await waitUntil("the first repo to be moved and held") { gate.holding != nil }

        var replies = 0
        XCTAssertTrue(model.prepareForQuit(within: 0.5) { replies += 1 })
        await waitUntil("Quit to get its answer") { replies > 0 }

        XCTAssertNotNil(gate.holding, "Quit waited for the move instead of its limit")
        gate.release()
        await move.value
        await world.settle(model)
        XCTAssertEqual(replies, 1)
    }

    func testQuitWithNothingInFlightGoesAheadAtOnce() async throws {
        try world.makeOrigin("acme-web", "api")
        world.save(RepoSources(orgs: [org("acme-web", "Code")], other: nil))
        let model = try await world.launch()

        var replies = 0
        XCTAssertFalse(model.prepareForQuit { replies += 1 })
        XCTAssertEqual(replies, 0)
    }

    // MARK: Downgrade after a move

    private func assert101ClonesNothing(file: StaticString = #filePath, line: UInt = #line) async throws {
        let folder = try XCTUnwrap(world.defaults.string(forKey: AppModel.Key.folderPath), file: file, line: line)
        let cloneOrgs = world.defaults.stringArray(forKey: AppModel.Key.cloneOrgs) ?? []
        let excluded = Set(world.defaults.stringArray(forKey: AppModel.Key.exclusions) ?? [])
        let data = try Data(contentsOf: world.support.appendingPathComponent("state.json"))
        let state = try JSONDecoder().decode(LegacyPersistedState.self, from: data)
        var orgRepos: [GitHubRepo] = []
        for owner in cloneOrgs { orgRepos += try await githubRepos(owner) }
        let present = Set((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? [])

        let plan = LegacyClonePlanner.plan(orgRepos: orgRepos, present: present, known: state.knownRepos, excluded: excluded)

        XCTAssertEqual(plan.toClone.map(\.name), [], "1.0.1 reads \(folder) cloning \(cloneOrgs)", file: file, line: line)
    }

    func testAfterMovingTheSecondOrg101ClonesNothing() async throws {
        _ = try await moveToOwnFolder("acme-data", to: "Work/data")

        XCTAssertEqual(world.defaults.string(forKey: AppModel.Key.folderPath), world.path("Code"))
        XCTAssertEqual(world.defaults.stringArray(forKey: AppModel.Key.cloneOrgs), ["acme-web"])
        try await assert101ClonesNothing()
    }

    func testARefreshListsEachReposStashesOnce() async throws {
        try world.makeOrigin("acme-web", "api")
        try world.clone("acme-web", "api", into: "Code")
        world.save(RepoSources(orgs: [OrgFolder(owner: "acme-web", folderPath: world.path("Code"), enabled: true)], other: nil))
        let model = try await world.launch()
        let trace = try GitTrace(in: world.root)
        await model.loadLive()
        XCTAssertEqual(try trace.count(of: "stash"), 1)
    }

    func testAfterMovingTheFirstOrg101ClonesNothing() async throws {
        _ = try await moveToOwnFolder("acme-web", to: "Work/web")

        XCTAssertEqual(world.defaults.string(forKey: AppModel.Key.folderPath), world.path("Work/web"))
        XCTAssertEqual(world.defaults.stringArray(forKey: AppModel.Key.cloneOrgs), ["acme-web"])
        try await assert101ClonesNothing()
    }

    // MARK: A folder on a drive that isn't plugged in

    func testAnOrgsRepoInAnOtherReposFolderThatGoesMissingIsNeverClonedAgain() async throws {
        for name in ["storefront", "tools"] { try world.makeOrigin("acme-web", name) }
        try world.clone("acme-web", "storefront", into: "Code")
        try world.clone("acme-web", "tools", into: "Personal")
        world.save(RepoSources(orgs: [org("acme-web", "Code")], other: OtherRepos(enabled: true, folderPath: world.path("Personal"))))
        // As the app writes them for 1.0.1 whenever the sources are saved.
        world.defaults.set(world.path("Code"), forKey: AppModel.Key.folderPath)
        world.defaults.set(["acme-web"], forKey: AppModel.Key.cloneOrgs)
        let model = try await world.launch()
        XCTAssertEqual(try XCTUnwrap(model.history.first).cloned, [])
        XCTAssertEqual(names(model.statuses), ["storefront", "tools"])

        try FileManager.default.moveItem(atPath: world.path("Personal"), toPath: world.path("Unplugged"))
        model.syncNow()
        await world.settle(model)

        XCTAssertEqual(try XCTUnwrap(model.history.first).cloned, [])
        XCTAssertFalse(world.exists("Code/tools"))
        try await assert101ClonesNothing()

        let relaunched = try await world.launch()
        relaunched.syncNow()
        await world.settle(relaunched)

        XCTAssertFalse(world.exists("Code/tools"))
        try await assert101ClonesNothing()
    }

    // macOS can refuse a folder that's there (Files and Folders in Privacy & Security), which is treated like one that's missing.
    func testAnOrgsRepoInAnOtherReposFolderThatCantBeReadIsNeverClonedAgain() async throws {
        for name in ["storefront", "tools"] { try world.makeOrigin("acme-web", name) }
        try world.clone("acme-web", "storefront", into: "Code")
        try world.clone("acme-web", "tools", into: "Personal")
        world.save(RepoSources(orgs: [org("acme-web", "Code")], other: OtherRepos(enabled: true, folderPath: world.path("Personal"))))
        let model = try await world.launch()
        XCTAssertEqual(names(model.statuses), ["storefront", "tools"])

        let personal = world.path("Personal")
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: personal)
        addTeardownBlock { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: personal) }
        model.syncNow()
        await world.settle(model)

        XCTAssertEqual(try XCTUnwrap(model.history.first).cloned, [])
        XCTAssertFalse(world.exists("Code/tools"))
        XCTAssertEqual(model.pendingDeletionPaths, [])
        XCTAssertEqual(model.unreadableFolders, [RepoPaths.key(personal)])
        XCTAssertEqual(model.missingFolderPaths, [personal])
        XCTAssertEqual(
            AccessGuidance.notices(troubledOrgs: [], missingFolders: model.missingFolderPaths, unreadable: model.unreadableFolderPaths),
            [OrganizationRows.unreadableFolder(personal)]
        )
    }

    // The likeliest real case: one folder under Desktop or Documents, and Don't Allow was answered.
    func testWhenTheOnlyFolderCantBeReadTheMenuAndHistorySayHowToAllowIt() async throws {
        try world.makeOrigin("acme-web", "storefront")
        try world.clone("acme-web", "storefront", into: "Code")
        world.save(RepoSources(orgs: [org("acme-web", "Code")], other: nil))
        let model = try await world.launch()
        let code = world.path("Code")
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: code)
        addTeardownBlock { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: code) }

        model.syncNow()
        await world.settle(model)

        let expected = OrganizationRows.unreadableFolder(code)
        XCTAssertTrue(model.folderMissing)
        XCTAssertEqual(model.allUnreadableFolders, [code])
        XCTAssertEqual(
            AccessGuidance.make(
                folderMissing: model.folderMissing, folderCount: model.sources.distinctFolderCount, unreadable: model.allUnreadableFolders,
                access: model.access, problem: model.setupProblem, overHTTPS: true
            )?.message,
            expected
        )
        XCTAssertEqual(try XCTUnwrap(model.history.first).stopped, expected)
    }

    // An organization you're in that only syncs, renamed on GitHub, gets the rename hint too.
    func testARenamedOrganizationThatOnlySyncsIsMentioned() async throws {
        try world.makeOrigin("acme-web", "storefront")
        let old = SandboxGitHub.origins(in: world.root).appendingPathComponent("acme-old", isDirectory: true)
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        _ = try world.folder("Code")
        world.save(RepoSources(orgs: [org("acme-web", "Code"), org("acme-old", "Code", clones: false)], other: nil))
        let model = try await world.launch()
        await model.loadMemberships()
        XCTAssertTrue(model.listedOwners.contains("acme-old"))

        try FileManager.default.removeItem(at: old)
        await model.loadMemberships()

        XCTAssertEqual(model.goneOrganizations, ["acme-old"])
    }

    // Code is also acme-data's folder, so only acme-web's own names follow it into its new folder.
    func testForgettingAMissingLeftFolderCarriesOnlyTheOrgsOwnNames() async throws {
        for name in Self.webRepos { try world.makeOrigin("acme-web", name) }
        try world.makeOrigin("acme-data", "billing")
        _ = try world.folder("Code")
        world.save(RepoSources(orgs: [org("acme-web", "Code"), org("acme-data", "Code")], other: nil))
        let model = try await world.launch()
        await model.changeFolder(of: "acme-web", to: world.path("Work/web"))?.value
        model.leaveRepos()
        XCTAssertEqual(model.sources.orgs[0].leftIn, [world.path("Code")])

        try FileManager.default.moveItem(atPath: world.path("Code"), toPath: world.path("Unplugged"))
        await model.forgetLeftFolder(world.path("Code"), of: "acme-web").value

        XCTAssertEqual(model.sources.orgs[0].leftIn, [])
        let known = Set((model.knownPaths ?? []).map(RepoPaths.key))
        XCTAssertTrue(known.isSuperset(of: Self.webRepos.map { RepoPaths.key(world.path("Work/web/\($0)")) }))
        XCTAssertFalse(known.contains(RepoPaths.key(world.path("Work/web/billing"))))
        XCTAssertTrue(known.contains(RepoPaths.key(world.path("Code/billing"))))
    }

    // MARK: Exclusions

    func testAnExcludedRepoIsNeverClonedOrPulled() async throws {
        for name in ["storefront", "api", "new-tool"] { try world.makeOrigin("acme-web", name) }
        for name in ["storefront", "api"] { try world.clone("acme-web", name, into: "Code") }
        world.save(RepoSources(orgs: [org("acme-web", "Code")], other: nil))
        SourcesStorage.saveExclusions([world.path("Code/new-tool")], defaults: world.defaults)

        let model = try await world.launch()

        XCTAssertEqual(try XCTUnwrap(model.history.first).cloned, [])
        XCTAssertFalse(world.exists("Code/new-tool"))
        XCTAssertEqual(names(model.statuses), ["api", "storefront"])

        let api = URL(fileURLWithPath: world.path("Code/api"))
        model.exclude(path: api.path)
        let head = try world.git(["rev-parse", "HEAD"], in: api)
        let tracking = try world.git(["rev-parse", "origin/main"], in: api)
        try world.advanceOrigin("acme-web", "api")
        try world.advanceOrigin("acme-web", "storefront")
        model.syncNow()
        await world.settle(model)

        let run = try XCTUnwrap(model.history.first)
        XCTAssertEqual(run.cloned, [])
        XCTAssertEqual(run.pulled.map(\.name), ["storefront"])
        XCTAssertEqual(names(model.statuses), ["storefront"])
        XCTAssertEqual(try world.git(["rev-parse", "HEAD"], in: api), head)
        XCTAssertEqual(try world.git(["rev-parse", "origin/main"], in: api), tracking)
        XCTAssertFalse(world.exists("Code/new-tool"))
        XCTAssertEqual(world.defaults.stringArray(forKey: AppModel.Key.pathExclusions), [api.path, world.path("Code/new-tool")].sorted())
    }

    // MARK: Deleted repos

    // The clone targets changed while new-tool cloned, so that run's bookkeeping waited; new-tool is still known, so deleting it before
    // the next sync asks about it instead of cloning it again.
    func testARepoClonedWhileTheTargetsChangedAndDeletedBeforeTheNextSyncIsntClonedAgain() async throws {
        try world.makeOrigin("acme-web", "api")
        try world.makeOrigin("acme-data", "billing")
        try world.clone("acme-data", "billing", into: "Data")
        _ = try world.folder("Code")
        world.save(RepoSources(orgs: [org("acme-web", "Code"), org("acme-data", "Data", clones: false)], other: nil))
        let afterClone = AfterClone()
        let model = try await world.launch(cloneRepo: { repo, folder in
            let outcome = await Cloner.clone(repo, into: folder)
            afterClone.run(repo.name)
            return outcome
        })
        XCTAssertEqual(world.entries(in: "Code"), ["api"])
        try world.makeOrigin("acme-web", "new-tool")
        afterClone.actions["new-tool"] = {
            model.sources = RepoSources(orgs: [self.org("acme-web", "Code"), self.org("acme-data", "Data")], other: nil)
        }

        model.syncNow()
        await world.settle(model)
        XCTAssertEqual(try XCTUnwrap(model.history.first).cloned, ["new-tool"])
        try FileManager.default.removeItem(atPath: world.path("Code/new-tool"))
        model.syncNow()
        await world.settle(model)

        XCTAssertEqual(world.entries(in: "Code"), ["api"])
        XCTAssertEqual(try XCTUnwrap(model.history.first).cloned, [])
        XCTAssertEqual(model.pendingDeletionPaths, [world.path("Code/new-tool")])
    }

    // MARK: Organizations you've left

    private func row(_ owner: String, in model: AppModel) throws -> OrgRow {
        let rows = OrganizationRows.rows(
            sources: model.sources, memberships: model.memberships, defaultFolder: world.path("Code"), judging: model.judgesMemberships,
            login: model.githubLogin, notOrganizations: model.notOrganizations, listedOwners: model.listedOwners
        )
        return try XCTUnwrap(rows.first { $0.owner == owner })
    }

    // Memberships only ever show on the row; cloning stops only when you press Stop cloning.
    func testAnOrgYouLeftKeepsCloningUntilYouStopIt() async throws {
        try world.makeOrigin("acme-web", "storefront")
        try world.makeOrigin("acme-old", "legacy")
        try world.clone("acme-old", "legacy", into: "Code")
        world.save(RepoSources(orgs: [org("acme-web", "Code"), org("acme-old", "Code")], other: nil))
        world.leaveOrg("acme-old")
        let model = try await world.launch()
        let saved = model.sources

        await model.loadMemberships()

        XCTAssertEqual(model.sources, saved)
        XCTAssertEqual(SourcesStorage.load(defaults: world.defaults), saved)
        XCTAssertEqual(try row("acme-old", in: model).subtitle, OrganizationRows.notMemberCloningNote)
        XCTAssertTrue(try row("acme-old", in: model).offersStoppingCloning)

        model.stopCloning("acme-old")
        try world.makeOrigin("acme-old", "new-tool")
        model.syncNow()
        await world.settle(model)

        XCTAssertEqual(model.sources.orgs.map(\.clones), [true, false])
        XCTAssertFalse(world.exists("Code/new-tool"))
        XCTAssertEqual(names(model.statuses), ["legacy", "storefront"])
        XCTAssertEqual(try row("acme-old", in: model).subtitle, OrganizationRows.notMemberSubtitle)
        XCTAssertTrue(try row("acme-old", in: model).offersChoosingRepos)
    }

    // An org in 1.0.1's clone list that you're not a member of, like one you're an outside collaborator in, keeps everything as it was.
    func testUpdateFrom101ChangesNothingForAnOrgYoureNotInBeforeWhatsNew() async throws {
        try world.makeOrigin("acme-web", "storefront")
        try world.makeOrigin("acme-data", "billing")
        try world.makeOrigin("acme-partner", "shared")
        world.leaveOrg("acme-partner")
        _ = try world.folder("Code")
        world.defaults.set(world.path("Code"), forKey: AppModel.Key.folderPath)
        world.defaults.set(RepoFilter.organizations.rawValue, forKey: AppModel.Key.filter)
        world.defaults.set("acme-web, acme-data, acme-partner", forKey: AppModel.Key.organizations)
        world.defaults.set(["acme-web", "acme-partner"], forKey: AppModel.Key.cloneOrgs)
        let model = try await world.launch()
        let migrated = model.sources
        let mirror = world.defaults.stringArray(forKey: AppModel.Key.cloneOrgs)

        await model.loadMemberships()

        XCTAssertTrue(WhatsNew.shouldShow(shown: model.whatsNewShown, hasSources: model.hasSources, memberships: model.memberships?.all))
        XCTAssertFalse(model.judgesMemberships)
        XCTAssertEqual(model.sources, migrated)
        XCTAssertEqual(model.sources.cloneTargets().map(\.owner), ["acme-web", "acme-partner"])
        XCTAssertEqual(world.defaults.stringArray(forKey: AppModel.Key.cloneOrgs), mirror)
        XCTAssertEqual(mirror, ["acme-web", "acme-partner"])
        XCTAssertNil(try row("acme-partner", in: model).subtitle)
        XCTAssertTrue(world.exists("Code/shared"))
    }

    // An open Settings pane redraws when What's new is decided, so its rows can start saying who you're not a member of.
    func testDecidingWhatsNewRedrawsWhatJudgesMemberships() async throws {
        try world.makeOrigin("acme-web", "storefront")
        try world.makeOrigin("acme-data", "billing")
        _ = try world.folder("Code")
        world.save(RepoSources(orgs: [org("acme-web", "Code")], other: nil))
        let model = try await world.launch()
        await model.loadMemberships()
        XCTAssertFalse(model.judgesMemberships)
        var changes = 0
        let watching = model.objectWillChange.sink { changes += 1 }

        model.whatsNewShown = true

        XCTAssertGreaterThan(changes, 0)
        XCTAssertTrue(model.judgesMemberships)
        XCTAssertTrue(world.defaults.bool(forKey: AppModel.Key.whatsNewShown))
        watching.cancel()
    }

    // An organization that listed before and answers 404 now was likely renamed or deleted, which the menu and its row say, quietly.
    func testAnOrganizationThatDisappearsFromGitHubIsMentionedNotFailed() async throws {
        try world.makeOrigin("acme-web", "storefront")
        // With no repo of it here, its listing stands in for git's access check, as for a renamed org whose repos redirect.
        let old = SandboxGitHub.origins(in: world.root).appendingPathComponent("acme-old", isDirectory: true)
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        _ = try world.folder("Code")
        world.save(RepoSources(orgs: [org("acme-web", "Code"), org("acme-old", "Code"), org("pat", "Code")], other: nil))
        let model = try await world.launch()
        XCTAssertEqual(model.listedOwners, ["acme-web", "acme-old"])
        XCTAssertEqual(model.goneOrganizations, [])

        try FileManager.default.removeItem(at: old)
        model.syncNow()
        await world.settle(model)

        XCTAssertEqual(model.goneOrganizations, ["acme-old"])
        XCTAssertFalse(try XCTUnwrap(model.history.first).failed.contains { $0.name == "acme-old" })
        XCTAssertEqual(try row("acme-old", in: model).subtitle, OrganizationRows.goneOrganization("acme-old"))
        XCTAssertEqual(try row("pat", in: model).subtitle, OrganizationRows.notOrganizationNote)
        let relaunched = try await world.launch()
        XCTAssertEqual(relaunched.listedOwners, ["acme-web", "acme-old"])
    }

    // Looking for repos to move can take a while on a big folder, and the folder menus wait for it, so it can be cancelled.
    func testAFolderChangeCanBeCancelledWhileItsMoveIsWorkedOut() async throws {
        for name in Self.webRepos { try world.makeOrigin("acme-web", name) }
        _ = try world.folder("Code")
        world.save(RepoSources(orgs: [org("acme-web", "Code")], other: nil))
        let model = try await world.launch()
        let saved = model.sources

        let planning = model.changeFolder(of: "acme-web", to: world.path("Work/web"))
        XCTAssertNotNil(model.planningMove)
        model.cancelPlanning()
        await planning?.value

        XCTAssertNil(model.planningMove)
        XCTAssertNil(model.pendingMove)
        XCTAssertEqual(model.pane, .main)
        XCTAssertEqual(model.sources, saved)
        XCTAssertEqual(world.entries(in: "Code"), Set(Self.webRepos))
    }

    // MARK: Owners that aren't organizations

    // 1.0.1 took any name in its list; a user account there has no organization repos, cloning or not.
    func testUserAccountsIn101sListAreSaidNotToBeOrganizationsAndNeverFail() async throws {
        try world.makeOrigin("acme-web", "storefront")
        _ = try world.folder("Code")
        world.defaults.set(world.path("Code"), forKey: AppModel.Key.folderPath)
        world.defaults.set(RepoFilter.organizations.rawValue, forKey: AppModel.Key.filter)
        world.defaults.set("acme-web, pat, sam", forKey: AppModel.Key.organizations)
        world.defaults.set(["acme-web", "pat"], forKey: AppModel.Key.cloneOrgs)
        let model = try await world.launch()
        let migrated = model.sources

        XCTAssertEqual(try XCTUnwrap(model.history.first).failed, [])
        XCTAssertEqual(model.notOrganizations, ["pat"])
        XCTAssertNil(model.orgProblems["pat"])

        await model.loadMemberships()
        model.whatsNewShown = true

        XCTAssertEqual(model.notOrganizations, ["pat", "sam"])
        XCTAssertEqual(model.sources, migrated)
        for owner in ["pat", "sam"] {
            let row = try row(owner, in: model)
            XCTAssertEqual(row.subtitle, OrganizationRows.notOrganizationNote)
            XCTAssertFalse(row.offersStoppingCloning)
            XCTAssertFalse(row.offersChoosingRepos)
        }

        let onboarding = OnboardingModel.live(settings: model, start: .repos, freeSpace: { _ in nil })
        onboarding.begin()
        await waitUntil("Choose repos to list every org") {
            !onboarding.orgRepos.isEmpty && !onboarding.orgRepos.contains(where: { $0.state == .loading })
        }
        XCTAssertEqual(onboarding.orgRepos.map(\.org), ["acme-web"])
        onboarding.close()
    }

    // MARK: Repos left in an older folder

    func testReposLeftInAnOlderFolderCanBeMovedLater() async throws {
        for name in Self.webRepos + ["fork"] { try world.makeOrigin("acme-web", name) }
        _ = try world.folder("Code")
        _ = try world.folder("Personal")
        world.save(RepoSources(orgs: [org("acme-web", "Code")], other: OtherRepos(enabled: true, folderPath: world.path("Personal"))))
        SourcesStorage.saveExclusions([world.path("Code/fork")], defaults: world.defaults)
        let model = try await world.launch()

        let planning = model.changeFolder(of: "acme-web", to: world.path("Work/web"))
        XCTAssertEqual(model.planningMove, MovePlanning(owner: "acme-web", folder: world.path("Work/web")))
        await planning?.value
        XCTAssertNil(model.planningMove)
        model.leaveRepos()
        // A repo of the org outside the folders it left is neither counted nor moved.
        try world.clone("acme-web", "fork", into: "Personal")
        model.syncNow()
        await world.settle(model)
        XCTAssertEqual(model.reposLeft(of: "acme-web"), LeftRepos(folders: [world.path("Code")], count: 2, movable: 2))

        let again = model.moveLeftRepos(of: "acme-web")
        XCTAssertEqual(model.planningMove, MovePlanning(owner: "acme-web", folder: world.path("Work/web")))
        await again?.value
        let move = try XCTUnwrap(model.pendingMove)
        XCTAssertFalse(move.changesFolder)
        XCTAssertEqual(move.plan.moving.map(\.repo.name).sorted(), Self.webRepos.sorted())
        XCTAssertEqual(model.pane, .moveRepos(org: "acme-web"))
        await model.moveRepos()?.value
        await world.settle(model)

        XCTAssertEqual(world.entries(in: "Work/web"), Set(Self.webRepos))
        XCTAssertEqual(world.entries(in: "Code"), [])
        XCTAssertEqual(world.entries(in: "Personal"), ["fork"])
        XCTAssertNil(model.reposLeft(of: "acme-web"))
        XCTAssertEqual(model.sources.orgs, [org("acme-web", "Work/web")])
        XCTAssertEqual(try XCTUnwrap(model.history.first).cloned, [])
    }

    // MARK: Back to main from the Repos window

    func testBackToMainFromTheWindowBringsUpThePanelOnTheChoice() async throws {
        try world.makeOrigin("acme-web", "api")
        let repo = try world.clone("acme-web", "api", into: "Code")
        world.save(RepoSources(orgs: [org("acme-web", "Code")], other: nil))
        let model = try await world.launch()
        try world.git(["checkout", "-q", "-b", "feature/x"], in: repo)
        try "one".write(to: repo.appendingPathComponent("notes.txt"), atomically: true, encoding: .utf8)
        try world.git(["add", "notes.txt"], in: repo)
        try world.git(["-c", "user.name=jdoe", "-c", "user.email=jdoe@example.com", "commit", "-q", "-m", "Add notes"], in: repo)
        try "two".write(to: repo.appendingPathComponent("notes.txt"), atomically: true, encoding: .utf8)
        var reveals = 0
        model.onRevealPanel { reveals += 1 }

        model.backToMain(path: repo.path, revealingPanel: true)
        await waitUntil("the Back to main choice to show") { model.pane == .backToMainOne(path: repo.path) }
        await waitUntil("the panel to come up") { reveals > 0 }

        XCTAssertEqual(reveals, 1)
        XCTAssertEqual(model.pane, .backToMainOne(path: repo.path))
    }

    func testBackToMainFromTheMenuDoesNotRevealAnything() async throws {
        try world.makeOrigin("acme-web", "api")
        let repo = try world.clone("acme-web", "api", into: "Code")
        world.save(RepoSources(orgs: [org("acme-web", "Code")], other: nil))
        let model = try await world.launch()
        try world.git(["checkout", "-q", "-b", "feature/x"], in: repo)
        try "one".write(to: repo.appendingPathComponent("notes.txt"), atomically: true, encoding: .utf8)
        try world.git(["add", "notes.txt"], in: repo)
        try world.git(["-c", "user.name=jdoe", "-c", "user.email=jdoe@example.com", "commit", "-q", "-m", "Add notes"], in: repo)
        try "two".write(to: repo.appendingPathComponent("notes.txt"), atomically: true, encoding: .utf8)
        var reveals = 0
        model.onRevealPanel { reveals += 1 }

        model.backToMain(path: repo.path)
        await waitUntil("the Back to main choice to show") { model.pane == .backToMainOne(path: repo.path) }

        XCTAssertEqual(reveals, 0)
    }

    // MARK: Restore from the menu

    // api on feature/x with one changed file, moved back to main with the change stashed.
    private func stashedOnFeature() async throws -> (model: AppModel, repo: URL, hash: String) {
        try world.makeOrigin("acme-web", "api")
        let repo = try world.clone("acme-web", "api", into: "Code")
        world.save(RepoSources(orgs: [org("acme-web", "Code")], other: nil))
        let model = try await world.launch()
        try world.git(["checkout", "-q", "-b", "feature/x"], in: repo)
        try "one".write(to: repo.appendingPathComponent("notes.txt"), atomically: true, encoding: .utf8)
        try world.git(["add", "notes.txt"], in: repo)
        try world.git(["-c", "user.name=jdoe", "-c", "user.email=jdoe@example.com", "commit", "-q", "-m", "Add notes"], in: repo)
        try "two".write(to: repo.appendingPathComponent("notes.txt"), atomically: true, encoding: .utf8)
        model.backToMain(path: repo.path, stash: true)
        await waitUntil("the stash to be listed") { !model.isActing && model.stashes.count == 1 }
        return (model, repo, try XCTUnwrap(model.stashes.first).hash)
    }

    func testRestoreOnTheBranchAlreadyOutHoldsTheCheckUntilTheListHasReloaded() async throws {
        let (model, repo, hash) = try await stashedOnFeature()
        try world.git(["switch", "-q", "feature/x"], in: repo)
        // The second is over before the list reloads, as on a slow reload.
        let clock = SettleClock(firesAtOnce: true)
        model.useStashSettler(StashSettler(schedule: clock.schedule))
        var seen: [(settling: String?, listed: Bool)] = []
        let watch = model.$settlingStash.dropFirst().sink { seen.append(($0?.stash.hash, model.stashes.contains { $0.hash == hash })) }
        defer { watch.cancel() }

        model.restore(hash: hash)
        await waitUntil("the restore to finish") { !model.isActing }

        XCTAssertEqual(seen.map(\.settling), [hash, nil])
        XCTAssertEqual(seen.map(\.listed), [true, false])
        XCTAssertNil(model.actionResult)
        XCTAssertEqual(try String(contentsOf: repo.appendingPathComponent("notes.txt"), encoding: .utf8), "two")
    }

    func testAQuickReloadKeepsTheRestoredRowUntilTheSecondIsUp() async throws {
        let (model, repo, hash) = try await stashedOnFeature()
        try world.git(["switch", "-q", "feature/x"], in: repo)
        let clock = SettleClock(firesAtOnce: false)
        model.useStashSettler(StashSettler(schedule: clock.schedule))

        model.restore(hash: hash)
        await waitUntil("the restore to finish") { !model.isActing }

        XCTAssertEqual(model.settlingStash?.stash.hash, hash)
        XCTAssertTrue(model.stashes.isEmpty)
        XCTAssertEqual(model.shownStashes.map(\.hash), [hash])
        clock.fireAll()
        XCTAssertNil(model.settlingStash)
        XCTAssertTrue(model.shownStashes.isEmpty)
    }

    // A restored row says so in its own place, and everything else on the result line.
    func testEachActionIsSpokenOnce() async throws {
        let (model, repo, hash) = try await stashedOnFeature()
        let clock = SettleClock(firesAtOnce: true)
        model.useStashSettler(StashSettler(schedule: clock.schedule))
        var spoken: [String] = []
        model.onSpeak { spoken.append($0) }

        try world.git(["switch", "-q", "feature/x"], in: repo)
        model.restore(hash: hash)
        await waitUntil("the restore to finish") { !model.isActing }
        XCTAssertEqual(spoken, ["Put 1 file back on feature/x in api."])

        spoken = []
        model.backToMain(path: repo.path, stash: true)
        await waitUntil("the move to finish") { !model.isActing && model.stashes.count == 1 }
        XCTAssertEqual(spoken, [try XCTUnwrap(model.actionResult)])

        spoken = []
        await model.syncThisRepo(path: repo.path)?.value
        XCTAssertEqual(spoken, [try XCTUnwrap(model.actionResult)])

        spoken = []
        await model.copyDiagnostics { _ in }.value
        XCTAssertEqual(spoken, [Diagnostics.copied])
    }

    func testRestoreThatSwitchesBranchKeepsTheBanner() async throws {
        let (model, repo, hash) = try await stashedOnFeature()
        let clock = SettleClock(firesAtOnce: false)
        model.useStashSettler(StashSettler(schedule: clock.schedule))

        model.restore(hash: hash)
        await waitUntil("the restore to finish") { !model.isActing }

        XCTAssertEqual(model.actionResult, "Switched api to feature/x and put 1 file back.")
        XCTAssertFalse(model.actionResultFailed)
        XCTAssertNil(model.settlingStash)
        XCTAssertEqual(clock.scheduled, 0)
        XCTAssertEqual(try world.git(["rev-parse", "--abbrev-ref", "HEAD"], in: repo), "feature/x")
    }

    // MARK: Repos archived on GitHub

    // acme-web/api (archived on GitHub) is cloned in Code; acme-infrastructure/infra (archived) is cloned in Infra and only syncs
    func testArchivedReposAreMarkedOnceAndTheMarkSurvivesARelaunch() async throws {
        try world.makeOrigin("acme-web", "api")
        try world.makeOrigin("acme-infrastructure", "infra")
        try world.makeOrigin("acme-infrastructure", "core-api")
        try world.clone("acme-web", "api", into: "Code")
        try world.clone("acme-infrastructure", "infra", into: "Infra")
        world.save(RepoSources(orgs: [org("acme-web", "Code"), org("acme-infrastructure", "Infra", clones: false)], other: nil))
        let model = try await world.launch()
        XCTAssertEqual(model.archivedPaths, [])
        // Archived after the launch's first sync, so the next sync is the one that sees it.
        world.archive("acme-web", "api")
        world.archive("acme-infrastructure", "infra")
        await model.syncNow()?.value
        await world.settle(model)
        XCTAssertEqual(model.archivedPaths.count, 2)
        XCTAssertEqual(model.history.first?.notes.sorted(), ["api was archived on GitHub.", "infra was archived on GitHub."])
        XCTAssertNil(model.menuBadge)
        XCTAssertEqual(world.entries(in: "Infra"), ["infra"])

        await model.syncNow()?.value
        await world.settle(model)
        XCTAssertEqual(model.history.first?.notes, [])

        world.setGitHubDown(true)
        let relaunched = try await world.launch()
        XCTAssertEqual(relaunched.archivedPaths.count, 2)
    }

    // acme-web/api is cloned in Code; acme-infrastructure/infra, archived after the first sync, is cloned in Infra and only syncs
    func testAFailedListingOfAnOrgThatOnlySyncsChangesNoMarkHistoryOrMenu() async throws {
        try world.makeOrigin("acme-web", "api")
        try world.makeOrigin("acme-infrastructure", "infra")
        try world.clone("acme-web", "api", into: "Code")
        try world.clone("acme-infrastructure", "infra", into: "Infra")
        world.save(RepoSources(orgs: [org("acme-web", "Code"), org("acme-infrastructure", "Infra", clones: false)], other: nil))
        let model = try await world.launch()
        world.archive("acme-infrastructure", "infra")
        await model.syncNow()?.value
        await world.settle(model)
        let marks = model.archivedPaths
        let problems = model.orgProblems
        XCTAssertEqual(marks.count, 1)

        world.setListingDown("acme-infrastructure", true)
        await model.syncNow()?.value
        await world.settle(model)
        let run = try XCTUnwrap(model.history.first)
        XCTAssertNil(run.stopped)
        XCTAssertEqual(run.failed.map(\.name), [])
        XCTAssertEqual(run.notes, [])
        XCTAssertEqual(model.archivedPaths, marks)
        XCTAssertEqual(model.orgProblems, problems)
        XCTAssertNil(model.menuBadge)
        XCTAssertEqual(outcomes(model).values.filter(\.needsAttention).count, 0)
    }

    // MARK: Repos renamed or moved on GitHub

    private func launchWithAPICloned() async throws -> AppModel {
        try world.makeOrigin("acme-web", "api")
        try world.clone("acme-web", "api", into: "Code")
        world.save(RepoSources(orgs: [org("acme-web", "Code")], other: nil))
        return try await world.launch()
    }

    // acme-web/api cloned in Code and synced once
    func testARenamedRepoIsFollowedAndNotClonedASecondTime() async throws {
        let model = try await launchWithAPICloned()
        try world.renameOrigin("acme-web", "api", to: "core-api")
        await model.syncNow()?.value
        await world.settle(model)
        XCTAssertEqual(world.entries(in: "Code"), ["api"])
        XCTAssertEqual(model.repos.map(\.renamedTo), ["core-api"])
        XCTAssertEqual(model.history.first?.notes, ["api was renamed to core-api on GitHub."])
        XCTAssertEqual(outcomes(model).values.filter(\.needsAttention).count, 0)

        await model.syncNow()?.value
        await world.settle(model)
        XCTAssertEqual(model.history.first?.notes, [])
        XCTAssertEqual(world.entries(in: "Code"), ["api"])
    }

    // acme-web/api cloned in Code and synced once, then renamed to core-api and synced again
    func testUsingTheNewAddressPointsTheRepoAtItsNewNameAndClearsTheMark() async throws {
        let model = try await launchWithAPICloned()
        try world.renameOrigin("acme-web", "api", to: "core-api")
        await model.syncNow()?.value
        await world.settle(model)
        let path = try XCTUnwrap(model.repos.first).url.path
        await model.useNewAddress(path: path)?.value
        await world.settle(model)
        let origin = try world.git(["config", "--get", "remote.origin.url"], in: URL(fileURLWithPath: path))
        XCTAssertTrue(origin.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("acme-web/core-api.git"))
        XCTAssertEqual(model.repos.map(\.renamedTo), [nil])
        XCTAssertTrue(model.actionHistory.map(\.summary).contains("Pointed api at core-api on GitHub"))
        XCTAssertEqual(world.entries(in: "Code"), ["api"])

        await model.syncNow()?.value
        await world.settle(model)
        XCTAssertEqual(world.entries(in: "Code"), ["api"])
        XCTAssertEqual(outcomes(model).values.filter(\.needsAttention).count, 0)
        XCTAssertEqual(model.githubChanges, [:])
    }

    // acme-web/api cloned in Code and synced once; other-org is not in the sources
    func testARepoMovedToAnOrgThatIsNotConfiguredKeepsSyncing() async throws {
        let model = try await launchWithAPICloned()
        try world.moveOrigin("acme-web", "api", to: "other-org")
        await model.syncNow()?.value
        await world.settle(model)
        XCTAssertEqual(names(model.statuses), ["api"])
        XCTAssertEqual(model.repos.map(\.movedTo), ["other-org"])
        XCTAssertEqual(model.history.first?.notes, ["api moved to other-org on GitHub."])
        XCTAssertEqual(outcomes(model).values.filter(\.needsAttention).count, 0)
        XCTAssertEqual(outcomes(model).values.map(\.reachedGitHub), [true])
    }

    // acme-web/api cloned in Code and synced once, moved to other-org (not in the sources), then pushed to
    func testARepoMovedToAnOrgThatIsNotConfiguredKeepsPullingAndShowsTheMoveQuietly() async throws {
        let model = try await launchWithAPICloned()
        try world.moveOrigin("acme-web", "api", to: "other-org")
        await model.syncNow()?.value
        await world.settle(model)
        try world.advanceOrigin("acme-web", "api")
        await model.syncNow()?.value
        await world.settle(model)
        XCTAssertEqual(model.history.first?.pulled.map(\.name), ["api"])
        XCTAssertEqual(model.githubChanges.values.map(\.status), ["Moved to other-org on GitHub"])
        let rows = RepoTable.rows(live: model.live, statuses: model.statuses, exclusions: model.exclusions, changes: model.githubChanges)
        XCTAssertEqual(rows.map(\.status), ["Moved to other-org on GitHub"])
        XCTAssertEqual(rows.map(\.statusRank), [0])
        XCTAssertNil(model.menuBadge)
        XCTAssertEqual(model.resolvedOwners.values.map(\.owner), ["acme-web"])
        XCTAssertEqual(model.resolvedOwners.values.map(\.movedOwner), ["other-org"])
    }

    // acme-web/api cloned in Code and synced once, moved to other-org (not in the sources), then moved back to acme-web
    func testARepoMovedToAnOrgThatIsNotConfiguredAndBackSyncsAsBeforeTheMove() async throws {
        let model = try await launchWithAPICloned()
        try world.moveOrigin("acme-web", "api", to: "other-org")
        await model.syncNow()?.value
        await world.settle(model)
        XCTAssertEqual(model.repos.map(\.movedTo), ["other-org"])

        try world.moveOrigin("other-org", "api", to: "acme-web")
        await model.syncNow()?.value
        await world.settle(model)
        XCTAssertEqual(try XCTUnwrap(model.history.first).failed, [])
        XCTAssertEqual(model.repos.map(\.owner), ["acme-web"])
        XCTAssertEqual(model.repos.map(\.movedTo), [nil])
        XCTAssertEqual(model.githubChanges, [:])
        let rows = RepoTable.rows(live: model.live, statuses: model.statuses, exclusions: model.exclusions, changes: model.githubChanges)
        XCTAssertFalse(rows.map(\.status).contains(GitHubChangeCopy.movedStatus(to: "other-org")))
        XCTAssertNil(model.menuBadge)
        XCTAssertEqual(model.resolvedOwners.values.map(\.owner), ["acme-web"])
        XCTAssertEqual(model.resolvedOwners.values.map(\.movedOwner), [nil])
        XCTAssertEqual(world.entries(in: "Code"), ["api"])

        try world.advanceOrigin("acme-web", "api")
        await model.syncNow()?.value
        await world.settle(model)
        XCTAssertEqual(model.history.first?.pulled.map(\.name), ["api"])
        XCTAssertEqual(try XCTUnwrap(model.history.first).failed, [])
        XCTAssertNil(model.menuBadge)
        XCTAssertEqual(world.entries(in: "Code"), ["api"])
    }

    // acme-web/api cloned in Code and synced once, moved to other-org (not in the sources), then moved back while acme-web's listing and then the lookup fail
    func testAMoveBackSeenWhileGitHubFailsClonesNothingAndIsFollowedOnceItAnswers() async throws {
        let model = try await launchWithAPICloned()
        try world.moveOrigin("acme-web", "api", to: "other-org")
        await model.syncNow()?.value
        await world.settle(model)
        try world.moveOrigin("other-org", "api", to: "acme-web")

        world.setListingDown("acme-web", true)
        await model.syncNow()?.value
        await world.settle(model)
        world.setListingDown("acme-web", false)
        XCTAssertEqual(world.entries(in: "Code"), ["api"])
        XCTAssertEqual(model.repos.map(\.movedTo), ["other-org"])

        world.setLookupDown(true)
        await model.syncNow()?.value
        await world.settle(model)
        world.setLookupDown(false)
        XCTAssertEqual(world.entries(in: "Code"), ["api"])
        XCTAssertEqual(try XCTUnwrap(model.history.first).failed, [])
        XCTAssertEqual(model.repos.map(\.movedTo), ["other-org"])

        await model.syncNow()?.value
        await world.settle(model)
        XCTAssertEqual(world.entries(in: "Code"), ["api"])
        XCTAssertEqual(try XCTUnwrap(model.history.first).failed, [])
        XCTAssertEqual(model.repos.map(\.movedTo), [nil])
        XCTAssertEqual(model.githubChanges, [:])
        XCTAssertEqual(model.resolvedOwners.values.map(\.movedOwner), [nil])
        XCTAssertNil(model.menuBadge)
    }

    // acme-web/api cloned in Code and synced once, moved to other-org, then other-org is added cloning into Other
    func testAddingTheOrgARepoMovedToFollowsTheMoveWithoutASecondClone() async throws {
        let model = try await launchWithAPICloned()
        try world.moveOrigin("acme-web", "api", to: "other-org")
        await model.syncNow()?.value
        await world.settle(model)
        XCTAssertEqual(model.repos.map(\.movedTo), ["other-org"])

        _ = try world.folder("Other")
        world.save(RepoSources(orgs: [org("acme-web", "Code"), org("other-org", "Other")], other: nil))
        let reopened = try await world.launch()
        await reopened.syncNow()?.value
        await world.settle(reopened)
        XCTAssertEqual(world.entries(in: "Code"), ["api"])
        XCTAssertEqual(world.entries(in: "Other"), [])
        XCTAssertEqual(reopened.repos.map(\.owner), ["other-org"])
        XCTAssertEqual(reopened.repos.map(\.movedTo), [nil])
        XCTAssertEqual(reopened.githubChanges, [:])
        XCTAssertEqual(reopened.resolvedOwners.values.map(\.owner), ["other-org"])
        XCTAssertEqual(reopened.resolvedOwners.values.map(\.movedOwner), [nil])
        XCTAssertNil(reopened.menuBadge)
    }

    // acme-web/api cloned in Code, transferred to other-org (which clones into Other), then renamed to core-api
    func testUsingTheNewAddressAfterATransferAndARenamePointsAtTheCurrentOwner() async throws {
        try world.makeOrigin("acme-web", "api")
        try world.clone("acme-web", "api", into: "Code")
        _ = try world.folder("Other")
        world.save(RepoSources(orgs: [org("acme-web", "Code"), org("other-org", "Other")], other: nil))
        let model = try await world.launch()
        try world.moveOrigin("acme-web", "api", to: "other-org")
        try world.renameOrigin("other-org", "api", to: "core-api")
        await model.syncNow()?.value
        await world.settle(model)
        let path = try XCTUnwrap(model.repos.first).url.path
        await model.useNewAddress(path: path)?.value
        let origin = try world.git(["config", "--get", "remote.origin.url"], in: URL(fileURLWithPath: path))
        XCTAssertTrue(origin.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("other-org/core-api.git"))
        XCTAssertEqual(world.entries(in: "Code"), ["api"])
    }

    // acme-web/api cloned in Code and synced once, then moved to other-org, which is not in the sources
    func testUsingTheNewAddressDoesNothingForARepoMovedToAnOrgThatIsNotConfigured() async throws {
        let model = try await launchWithAPICloned()
        try world.moveOrigin("acme-web", "api", to: "other-org")
        await model.syncNow()?.value
        await world.settle(model)
        let path = try XCTUnwrap(model.repos.first).url.path
        XCTAssertNil(model.useNewAddress(path: path))
    }

    // acme-web/api cloned in Code and synced once; other-org clones into Other
    func testARepoTransferredAndThenRenamedIsNotClonedASecondTime() async throws {
        try world.makeOrigin("acme-web", "api")
        try world.clone("acme-web", "api", into: "Code")
        _ = try world.folder("Other")
        world.save(RepoSources(orgs: [org("acme-web", "Code"), org("other-org", "Other")], other: nil))
        let model = try await world.launch()
        try world.moveOrigin("acme-web", "api", to: "other-org")
        await model.syncNow()?.value
        await world.settle(model)
        XCTAssertEqual(model.repos.map(\.owner), ["other-org"])

        try world.renameOrigin("other-org", "api", to: "core-api")
        await model.syncNow()?.value
        await world.settle(model)
        XCTAssertEqual(world.entries(in: "Code"), ["api"])
        XCTAssertEqual(world.entries(in: "Other"), [])
        XCTAssertEqual(model.repos.map(\.renamedTo), ["core-api"])
    }

    // acme-web/api cloned and synced once, then renamed to core-api, then acme-web/web-app is created on GitHub
    func testNothingIsClonedFromAnOwnerWhileARenameLookupIsFailing() async throws {
        let model = try await launchWithAPICloned()
        try world.renameOrigin("acme-web", "api", to: "core-api")
        try world.makeOrigin("acme-web", "web-app")
        world.setLookupDown(true)
        await model.syncNow()?.value
        await world.settle(model)
        XCTAssertEqual(world.entries(in: "Code"), ["api"])

        world.setLookupDown(false)
        await model.syncNow()?.value
        await world.settle(model)
        XCTAssertEqual(world.entries(in: "Code"), ["api", "web-app"])
        XCTAssertEqual(model.repos.first { $0.name == "api" }?.renamedTo, "core-api")
    }
}

// What a test does right after a named repo clones, while the clone step is still running.
@MainActor
private final class AfterClone {
    var actions: [String: () -> Void] = [:]

    func run(_ name: String) {
        actions.removeValue(forKey: name)?()
    }
}

// Holds the first repo moved, after its move and before the next starts, until the test releases it.
@MainActor
private final class MoveGate {
    private(set) var holding: String?
    private var used = false
    private var waiting: CheckedContinuation<Void, Never>?

    func pass(_ name: String) async {
        guard !used else { return }
        used = true
        holding = name
        await withCheckedContinuation { waiting = $0 }
        holding = nil
    }

    func release() {
        waiting?.resume()
        waiting = nil
    }
}

// Stands in for the restored row's one second hold; firing at once plays a list reload that takes longer than the hold.
@MainActor
private final class SettleClock {
    private let firesAtOnce: Bool
    private var pending: [@MainActor () -> Void] = []
    private(set) var scheduled = 0

    init(firesAtOnce: Bool) {
        self.firesAtOnce = firesAtOnce
    }

    func schedule(_ delay: TimeInterval, _ action: @escaping @MainActor () -> Void) -> () -> Void {
        scheduled += 1
        if firesAtOnce { action() } else { pending.append(action) }
        return {}
    }

    func fireAll() {
        let due = pending
        pending = []
        due.forEach { $0() }
    }
}
