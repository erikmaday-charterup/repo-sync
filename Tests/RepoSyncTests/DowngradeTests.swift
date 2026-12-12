import XCTest
@testable import RepoSync

// Each test builds this version's state, writes it the way AppModel does, and reads it back the way 1.0.1 would after a downgrade.
final class DowngradeTests: XCTestCase {
    private let code = "/Users/me/Code"
    private let infraFolder = "/Users/me/Code/infra"
    private let work = "/Users/me/Work"
    private var suite: TestDefaults!
    private var defaults: UserDefaults { suite.defaults }

    override func setUp() {
        super.setUp()
        suite = TestDefaults("DowngradeTests")
        defaults.set(code, forKey: "folderPath")
        defaults.set(["acme-engineering", "acme-infrastructure"], forKey: "cloneOrgs")
    }

    override func tearDown() {
        suite.remove()
        suite = nil
        super.tearDown()
    }

    private func org(_ owner: String, _ folder: String, enabled: Bool = true, clones: Bool = true, leftIn: [String] = []) -> OrgFolder {
        OrgFolder(owner: owner, folderPath: folder, enabled: enabled, clones: clones, leftIn: leftIn)
    }

    private func gh(_ name: String, owner: String) -> GitHubRepo {
        GitHubRepo(name: name, cloneURL: URL(string: "https://github.com/\(owner)/\(name).git")!, sizeKB: 1, archived: false, owner: owner)
    }

    private func local(_ name: String, owner: String, in folder: String) -> RepoRef {
        RepoRef(name: name, url: URL(fileURLWithPath: folder + "/" + name), owner: owner, folder: folder)
    }

    private func state(known: Set<String>, pending: [String] = [], exclusions: Set<String> = []) -> MovePathState {
        MovePathState(statuses: [], knownPaths: known, pendingDeletionPaths: pending, exclusions: exclusions, resolvedOwners: [:], githubNames: [:], archivedPaths: [])
    }

    // What 1.0.1 would plan after reading the old keys and state.json this version wrote.
    private func planAfterDowngrade(
        sources: RepoSources, state: MovePathState, disk: [String: Set<String>], github: [String: [String]], synced: [String] = []
    ) throws -> LegacyClonePlan {
        let legacy = LegacyMirror.of(
            sources: sources, lastFolder: nil, exclusions: state.exclusions, knownPaths: state.knownPaths,
            pendingDeletionPaths: state.pendingDeletionPaths, syncedPaths: synced
        )
        SourcesStorage.save(sources, legacy: legacy, exclusions: nil, defaults: defaults)
        SourcesStorage.saveExclusions(state.exclusions, defaults: defaults)
        let saved = PersistedState.saving(
            lastSync: nil, statuses: [], access: .working, accessChecked: nil, knownPaths: state.knownPaths,
            pendingDeletionPaths: state.pendingDeletionPaths, legacy: legacy, resolvedOwners: [:]
        )
        let read = try JSONDecoder().decode(LegacyPersistedState.self, from: JSONEncoder().encode(saved))

        let folder = try XCTUnwrap(defaults.string(forKey: "folderPath"))
        let cloneOrgs = defaults.stringArray(forKey: "cloneOrgs") ?? []
        return LegacyClonePlanner.plan(
            orgRepos: cloneOrgs.flatMap { owner in (github[owner] ?? []).map { gh($0, owner: owner) } },
            present: disk[folder] ?? [],
            known: read.knownRepos,
            excluded: Set(defaults.stringArray(forKey: "exclusions") ?? [])
        )
    }

    func testAnOrgMovedToItsOwnFolderIsNotClonedBackIntoTheFirstFolder() throws {
        let before = RepoSources(orgs: [org("acme-engineering", code), org("acme-infrastructure", code)], other: nil)
        let moved = MoveBookkeeping.applying(
            ["vpc", "dns"].map { name in
                MoveResult(
                    item: MoveItem(repo: local(name, owner: "acme-infrastructure", in: code), worktreesInside: 0),
                    outcome: .moved(newPath: infraFolder + "/" + name)
                )
            },
            to: state(known: [code + "/api", code + "/vpc", code + "/dns"], exclusions: [code + "/legacy-vpn"])
        )
        let carried = FolderChange.carrying(
            from: OrganizationRows.oldFolders(of: "acme-infrastructure", in: before), to: infraFolder, state: moved,
            entries: { $0 == self.code ? ["api", "infra"] : ["vpc", "dns"] },
            sharedFolders: OrganizationRows.foldersUsed(byOthersThan: "acme-infrastructure", in: before)
        )
        let sources = OrganizationRows.changingFolder(of: "acme-infrastructure", to: infraFolder, in: before)

        let plan = try planAfterDowngrade(
            sources: sources, state: carried, disk: [code: ["api", "infra"], infraFolder: ["vpc", "dns"]],
            github: ["acme-engineering": ["api"], "acme-infrastructure": ["vpc", "dns", "legacy-vpn"]]
        )

        XCTAssertEqual(plan.toClone, [])
        XCTAssertEqual(plan.deleted, [])
        XCTAssertEqual(defaults.string(forKey: "folderPath"), code)
        XCTAssertEqual(defaults.stringArray(forKey: "cloneOrgs"), ["acme-engineering"])
    }

    func testUntickingTheFirstOrgDoesNotCloneItIntoTheNextFolder() throws {
        let sources = OrganizationRows.unticking(
            "acme-engineering", in: RepoSources(orgs: [org("acme-engineering", code), org("acme-infrastructure", infraFolder)], other: nil)
        )

        let plan = try planAfterDowngrade(
            sources: sources, state: state(known: [code + "/api", infraFolder + "/vpc"]),
            disk: [code: ["api"], infraFolder: ["vpc"]], github: ["acme-engineering": ["api"], "acme-infrastructure": ["vpc"]]
        )

        XCTAssertEqual(defaults.string(forKey: "folderPath"), infraFolder)
        XCTAssertEqual(defaults.stringArray(forKey: "cloneOrgs"), ["acme-infrastructure"])
        XCTAssertEqual(plan.toClone, [])
    }

    func testMovingTheFirstOrgOutDoesNotCloneTheOthersIntoItsNewFolder() throws {
        let before = RepoSources(orgs: [org("acme-engineering", code), org("acme-infrastructure", code)], other: nil)
        let moved = MoveBookkeeping.applying(
            [MoveResult(
                item: MoveItem(repo: local("api", owner: "acme-engineering", in: code), worktreesInside: 0),
                outcome: .moved(newPath: work + "/api")
            )],
            to: state(known: [code + "/api", code + "/vpc"])
        )
        let sources = OrganizationRows.changingFolder(of: "acme-engineering", to: work, in: before)

        let plan = try planAfterDowngrade(
            sources: sources, state: moved, disk: [work: ["api"], code: ["vpc"]],
            github: ["acme-engineering": ["api"], "acme-infrastructure": ["vpc"]]
        )

        XCTAssertEqual(defaults.string(forKey: "folderPath"), work)
        XCTAssertEqual(defaults.stringArray(forKey: "cloneOrgs"), ["acme-engineering"])
        XCTAssertEqual(plan.toClone, [])
    }

    func testReposLeftInTheOldFolderAreAskedAboutNotClonedAgain() throws {
        defaults.set(["acme-engineering"], forKey: "cloneOrgs")
        let before = RepoSources(orgs: [org("acme-engineering", code)], other: nil)
        let left = OrganizationRows.keepingLeft([code], of: "acme-engineering", in: OrganizationRows.changingFolder(of: "acme-engineering", to: work, in: before))

        let plan = try planAfterDowngrade(
            sources: left, state: state(known: [code + "/api", work + "/web"]), disk: [work: ["web"], code: ["api"]],
            github: ["acme-engineering": ["api", "web"]]
        )

        XCTAssertEqual(defaults.string(forKey: "folderPath"), work)
        XCTAssertEqual(plan.toClone, [])
        XCTAssertEqual(plan.deleted, ["api"])
    }

    func testNewClonesOfAnOrgThatLeftTheFirstFolderStayOutOfIt() throws {
        let before = RepoSources(orgs: [org("acme-engineering", code), org("acme-infrastructure", code)], other: nil)
        let left = OrganizationRows.keepingLeft(
            [code], of: "acme-infrastructure", in: OrganizationRows.changingFolder(of: "acme-infrastructure", to: infraFolder, in: before)
        )

        let plan = try planAfterDowngrade(
            sources: left, state: state(known: [code + "/api", code + "/vpc", infraFolder + "/dns"]),
            disk: [code: ["api", "vpc"], infraFolder: ["dns"]], github: ["acme-engineering": ["api"], "acme-infrastructure": ["vpc", "dns"]]
        )

        XCTAssertEqual(defaults.stringArray(forKey: "cloneOrgs"), ["acme-engineering"])
        XCTAssertEqual(plan.toClone, [])
    }

    func testARepoExcludedOutsideTheFirstFolderStaysExcluded() throws {
        defaults.set(["acme-engineering"], forKey: "cloneOrgs")
        let sources = RepoSources(orgs: [org("acme-engineering", work, leftIn: [code])], other: nil)

        let plan = try planAfterDowngrade(
            sources: sources, state: state(known: [work + "/api"], exclusions: [code + "/secrets"]),
            disk: [work: ["api"], code: ["secrets"]], github: ["acme-engineering": ["api", "secrets"]]
        )

        XCTAssertEqual(defaults.stringArray(forKey: "exclusions"), ["secrets"])
        XCTAssertEqual(plan.toClone, [])
        XCTAssertEqual(plan.deleted, [])
    }

    func testACloningOrgsRepoKeptInTheOtherReposFolderIsNotClonedIntoTheFirstFolder() throws {
        defaults.set(["acme-engineering"], forKey: "cloneOrgs")
        let sources = RepoSources(orgs: [org("acme-engineering", code)], other: OtherRepos(enabled: true, folderPath: work))

        let plan = try planAfterDowngrade(
            sources: sources, state: state(known: [code + "/api"]), disk: [code: ["api"], work: ["tools", "dotfiles"]],
            github: ["acme-engineering": ["api", "tools"]], synced: [code + "/api", work + "/tools", work + "/dotfiles"]
        )

        XCTAssertEqual(defaults.stringArray(forKey: "cloneOrgs"), ["acme-engineering"])
        XCTAssertEqual(plan.toClone, [])
        XCTAssertEqual(plan.deleted, ["tools"])
    }

    // The Other folder is on a drive that isn't plugged in, so its repos aren't found; what synced from it last is remembered.
    func testACloningOrgsRepoInAnOtherReposFolderThatIsMissingIsNotClonedIntoTheFirstFolder() throws {
        defaults.set(["acme-engineering"], forKey: "cloneOrgs")
        let sources = RepoSources(orgs: [org("acme-engineering", code)], other: OtherRepos(enabled: true, folderPath: work))
        let lastSeen = LastSeen.kept([], synced: [code + "/api", work + "/tools"], missing: [RepoPaths.key(work)])

        let plan = try planAfterDowngrade(
            sources: sources, state: state(known: [code + "/api"]), disk: [code: ["api"]],
            github: ["acme-engineering": ["api", "tools"]], synced: [code + "/api"] + lastSeen.sorted()
        )

        XCTAssertEqual(plan.toClone, [])
    }

    func testACloningOrgsRepoKeptInTheFolderOfAnOrgThatOnlySyncsIsNotClonedIntoTheFirstFolder() throws {
        defaults.set(["acme-engineering"], forKey: "cloneOrgs")
        let sources = RepoSources(orgs: [org("acme-engineering", code), org("acme-sales", work, clones: false)], other: nil)

        let plan = try planAfterDowngrade(
            sources: sources, state: state(known: [code + "/api"]), disk: [code: ["api"], work: ["tools", "crm"]],
            github: ["acme-engineering": ["api", "tools"]], synced: [code + "/api", work + "/tools", work + "/crm"]
        )

        XCTAssertEqual(defaults.stringArray(forKey: "cloneOrgs"), ["acme-engineering"])
        XCTAssertEqual(plan.toClone, [])
        XCTAssertEqual(plan.deleted, ["tools"])
    }

    func testAfterARoundTripThroughTheOlderVersionAGoneRepoInASecondFolderIsAskedAboutNotCloned() throws {
        let json = """
        {"statuses":[],"access":{"working":{}},"knownRepos":["api","vpc","dns"],"pendingDeletions":[]}
        """
        let roundTripped = try JSONDecoder().decode(PersistedState.self, from: Data(json.utf8))
        let infra = org("acme-infrastructure", infraFolder)
        let sources = RepoSources(orgs: [org("acme-engineering", code), infra], other: nil)

        let records = roundTripped.cloneRecords(folders: sources.folders)
        let plan = ClonePlanner.plan(
            listings: [(target: infra, repos: [gh("vpc", owner: "acme-infrastructure"), gh("dns", owner: "acme-infrastructure")])],
            disk: CloneDisk(entries: [infraFolder: ["vpc"]], repos: [local("vpc", owner: "acme-infrastructure", in: infraFolder)]),
            known: records.known, excluded: []
        )

        XCTAssertEqual(plan.jobs, [])
        XCTAssertEqual(plan.deleted, [infraFolder + "/dns"])
    }
}

final class LegacyMirrorTests: XCTestCase {
    private let code = "/Users/me/Code"
    private let work = "/Users/me/Work"

    func testNamesComeFromEveryFolderAndCloneOrgsOnlyFromTheFirst() {
        let sources = RepoSources(
            orgs: [
                OrgFolder(owner: "acme-engineering", folderPath: code + "/", enabled: true),
                OrgFolder(owner: "acme-sales", folderPath: code, enabled: true, clones: false),
                OrgFolder(owner: "acme-infrastructure", folderPath: work, enabled: true),
                OrgFolder(owner: "jdoe", folderPath: code, enabled: false)
            ],
            other: nil
        )

        let legacy = LegacyMirror.of(
            sources: sources, lastFolder: nil, exclusions: [code + "/skip", work + "/vpn"], knownPaths: [code + "/api", work + "/vpc"],
            pendingDeletionPaths: [code + "/gone", work + "/dns"], syncedPaths: [work + "/tools", code + "/api"]
        )

        XCTAssertEqual(legacy.folderPath, code)
        XCTAssertEqual(legacy.cloneOrgs, ["acme-engineering"])
        XCTAssertEqual(legacy.exclusions, ["skip", "vpn"])
        XCTAssertEqual(legacy.knownRepos, ["api", "vpc", "tools"])
        XCTAssertEqual(legacy.pendingDeletions, ["gone"])
    }

    func testWithNothingTickedTheLastFolderStaysAndNoOrgClones() {
        let sources = RepoSources(orgs: [OrgFolder(owner: "acme-engineering", folderPath: code, enabled: false)], other: nil)

        let legacy = LegacyMirror.of(
            sources: sources, lastFolder: code, exclusions: [], knownPaths: nil, pendingDeletionPaths: [], syncedPaths: [code + "/api"]
        )

        XCTAssertEqual(legacy.folderPath, code)
        XCTAssertEqual(legacy.cloneOrgs, [])
        XCTAssertNil(legacy.knownRepos)
    }

    func testSyncedReposAloneDontMakeAnythingKnownBeforeTheFirstListing() {
        let sources = RepoSources(orgs: [], other: OtherRepos(enabled: true, folderPath: code))

        let legacy = LegacyMirror.of(
            sources: sources, lastFolder: nil, exclusions: [], knownPaths: nil, pendingDeletionPaths: [], syncedPaths: [code + "/api"]
        )

        XCTAssertNil(legacy.knownRepos)
        XCTAssertEqual(legacy.cloneOrgs, [])
    }

    func testNothingEverConfiguredHasNoFolder() {
        let legacy = LegacyMirror.of(
            sources: RepoSources(orgs: [], other: nil), lastFolder: nil, exclusions: [], knownPaths: nil, pendingDeletionPaths: [], syncedPaths: []
        )

        XCTAssertNil(legacy.folderPath)
    }
}
