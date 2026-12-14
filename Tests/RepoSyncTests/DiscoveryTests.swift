import XCTest
@testable import RepoSync

final class DiscoveryTests: XCTestCase {
    private var sandbox: TestRepos!
    private var second: URL!

    override func setUpWithError() throws {
        sandbox = try TestRepos.makeSandbox()
        second = sandbox.root.appendingPathComponent("work")
        try FileManager.default.createDirectory(at: second, withIntermediateDirectories: true)
    }

    override func tearDown() {
        sandbox.cleanup()
    }

    @discardableResult
    private func makeRepo(_ name: String, owner: String, in folder: URL) throws -> URL {
        let repo = folder.appendingPathComponent(name)
        try sandbox.git(["init", "-q", repo.path], in: sandbox.root)
        try sandbox.git(["remote", "add", "origin", "https://github.com/\(owner)/\(name).git"], in: repo)
        return repo
    }

    private func orgs(_ pairs: [(String, URL)]) -> [OrgFolder] {
        pairs.map { OrgFolder(owner: $0.0, folderPath: $0.1.path, enabled: true) }
    }

    func testEachFolderYieldsOnlyItsOwnersAndTheFolderIsRecorded() async throws {
        try makeRepo("api", owner: "eng", in: sandbox.folder)
        try makeRepo("site", owner: "ops", in: second)
        try makeRepo("mine", owner: "someone", in: second)
        let sources = RepoSources(orgs: orgs([("eng", sandbox.folder), ("ops", second)]), other: nil)

        let found = await SyncEngine.discover(sources: sources, resolvedOwners: [:], excluded: [])

        XCTAssertEqual(found.map(\.name), ["api", "site"])
        XCTAssertEqual(found.map(\.folder), [RepoPaths.normalized(sandbox.folder.path), RepoPaths.normalized(second.path)])
        XCTAssertEqual(found.map(\.owner), ["eng", "ops"])
    }

    func testScanReturnsEveryRepoWithItsOriginOwnerWhetherOrNotItSyncs() async throws {
        try makeRepo("api", owner: "eng", in: sandbox.folder)
        try makeRepo("moved", owner: "old-org", in: second)

        let found = await SyncEngine.scan(folders: [sandbox.folder.path, second.path, sandbox.folder.path])

        XCTAssertEqual(found.map(\.name), ["api", "moved"])
        XCTAssertEqual(found.map(\.owner), ["eng", "old-org"])
    }

    func testOtherReposOnlyCountInTheirOwnFolder() async throws {
        try makeRepo("api", owner: "eng", in: sandbox.folder)
        try makeRepo("elsewhere", owner: "someone", in: sandbox.folder)
        try makeRepo("mine", owner: "someone", in: second)
        let sources = RepoSources(
            orgs: orgs([("eng", sandbox.folder)]),
            other: OtherRepos(enabled: true, folderPath: second.path)
        )

        let found = await SyncEngine.discover(sources: sources, resolvedOwners: [:], excluded: [])

        XCTAssertEqual(found.map(\.name), ["api", "mine"])
    }

    func testALinkedWorktreeInAFolderIsNotARepo() async throws {
        try sandbox.makeRemote("app", commits: 1)
        let repo = try sandbox.clone("app")
        try sandbox.git(["worktree", "add", "-q", "-b", "feature", sandbox.folder.appendingPathComponent("app-feature").path], in: repo)
        let sources = RepoSources(orgs: [], other: OtherRepos(enabled: true, folderPath: sandbox.folder.path))

        let found = await SyncEngine.discover(sources: sources, resolvedOwners: [:], excluded: [])

        XCTAssertEqual(found.map(\.name), ["app"])
    }

    func testARepoWhoseGitDirectoryLivesElsewhereIsStillARepo() async throws {
        let repo = sandbox.folder.appendingPathComponent("split")
        let gitDirectory = sandbox.root.appendingPathComponent("git-dirs/split.git")
        try FileManager.default.createDirectory(at: gitDirectory.deletingLastPathComponent(), withIntermediateDirectories: true)
        try sandbox.git(["init", "-q", "--separate-git-dir", gitDirectory.path, repo.path], in: sandbox.root)
        try sandbox.git(["remote", "add", "origin", "https://github.com/eng/split.git"], in: repo)
        let sources = RepoSources(orgs: orgs([("eng", sandbox.folder)]), other: nil)

        let found = await SyncEngine.discover(sources: sources, resolvedOwners: [:], excluded: [])

        XCTAssertEqual(found.map(\.name), ["split"])
    }

    func testOnlyAGitFilePointingIntoAWorktreesFolderMarksALinkedWorktree() {
        XCTAssertTrue(SyncEngine.isLinkedWorktree(gitFile: "gitdir: /Users/me/Code/app/.git/worktrees/app-feature\n"))
        XCTAssertTrue(SyncEngine.isLinkedWorktree(gitFile: "gitdir: ../app/.git/worktrees/feature"))
        XCTAssertFalse(SyncEngine.isLinkedWorktree(gitFile: "gitdir: /Users/me/git-dirs/split.git\n"))
        XCTAssertFalse(SyncEngine.isLinkedWorktree(gitFile: "gitdir: ../.git/modules/lib"))
        XCTAssertFalse(SyncEngine.isLinkedWorktree(gitFile: "not a git file"))
    }

    func testAFolderListedTwiceDoesNotDuplicateRepos() async throws {
        try makeRepo("api", owner: "eng", in: sandbox.folder)
        let sources = RepoSources(
            orgs: orgs([("eng", sandbox.folder)]),
            other: OtherRepos(enabled: true, folderPath: sandbox.folder.path + "/")
        )

        let found = await SyncEngine.discover(sources: sources, resolvedOwners: [:], excluded: [])

        XCTAssertEqual(found.map(\.name), ["api"])
    }

    func testOtherReposMatchTheirFolderWhenItIsSpelledDifferently() async throws {
        try makeRepo("mine", owner: "someone", in: sandbox.folder)
        let sources = RepoSources(
            orgs: orgs([("eng", sandbox.folder)]),
            other: OtherRepos(enabled: true, folderPath: sandbox.folder.path.uppercased() + "/")
        )

        let found = await SyncEngine.discover(sources: sources, resolvedOwners: [:], excluded: [])

        XCTAssertEqual(found.map(\.name), ["mine"])
    }

    func testACachedResolvedOwnerOverridesTheOrigin() async throws {
        let repo = try makeRepo("renamed", owner: "old-name", in: sandbox.folder)
        let sources = RepoSources(orgs: orgs([("new-name", sandbox.folder)]), other: nil)

        let withoutCache = await SyncEngine.discover(sources: sources, resolvedOwners: [:], excluded: [])
        let withCache = await SyncEngine.discover(
            sources: sources, resolvedOwners: [RepoPaths.normalized(repo.path): ResolvedOwner(owner: "new-name")], excluded: []
        )

        XCTAssertEqual(withoutCache.map(\.name), [])
        XCTAssertEqual(withCache.map(\.owner), ["new-name"])
    }

    func testExclusionsArePathsAndMatchWithoutCase() async throws {
        try makeRepo("left-alone", owner: "eng", in: sandbox.folder)
        try makeRepo("included", owner: "eng", in: sandbox.folder)
        try makeRepo("left-alone", owner: "eng", in: second)
        let sources = RepoSources(orgs: orgs([("eng", sandbox.folder)]), other: nil)
        let excluded: Set<String> = [RepoPaths.path(of: "LEFT-ALONE", in: sandbox.folder.path), second.appendingPathComponent("included").path]

        let found = await SyncEngine.discover(sources: sources, resolvedOwners: [:], excluded: excluded)

        XCTAssertEqual(found.map(\.name), ["included", "left-alone"])
        XCTAssertEqual(found.map(\.excluded), [false, true])
    }

    func testUpdatingWithAllGitHubReposStillSyncsEveryGitHubRepoInTheFolder() async throws {
        try makeRepo("a", owner: "eng", in: sandbox.folder)
        try makeRepo("b", owner: "someone", in: sandbox.folder)
        let sources = SourcesMigration.migrate(
            LegacySettings(folderPath: sandbox.folder.path, filter: .allGitHub, organizations: "", cloneOrgs: [])
        )!

        let found = await SyncEngine.discover(sources: sources, resolvedOwners: [:], excluded: [])

        XCTAssertEqual(found.map(\.name), ["a", "b"])
    }

    func testUpdatingWithSomeOrganizationsSyncsListedAndClonedOwners() async throws {
        try makeRepo("listed", owner: "eng", in: sandbox.folder)
        try makeRepo("cloned", owner: "infra", in: sandbox.folder)
        try makeRepo("other", owner: "someone", in: sandbox.folder)
        let sources = SourcesMigration.migrate(
            LegacySettings(folderPath: sandbox.folder.path, filter: .organizations, organizations: "eng", cloneOrgs: ["infra"])
        )!

        let found = await SyncEngine.discover(sources: sources, resolvedOwners: [:], excluded: [])

        XCTAssertEqual(found.map(\.name), ["cloned", "listed"])
    }

    func testAMoveToAnOwnerThatIsNotConfiguredKeepsTheRepoUnderItsOwnOwner() {
        let repo = RepoRef(name: "api", url: URL(fileURLWithPath: "/code/api"), owner: "acme-web", folder: "/code", originName: "api")
        let resolved = ["/code/api": ResolvedOwner(owner: "other-org", origin: "acme-web", name: "core-api")]
        let kept = SyncEngine.applying(resolved, to: [repo], configured: ["acme-web"])[0]
        XCTAssertEqual(kept.owner, "acme-web")
        XCTAssertEqual(kept.movedTo, "other-org")
        XCTAssertEqual(kept.renamedTo, "core-api")
        let followed = SyncEngine.applying(resolved, to: [repo], configured: ["acme-web", "Other-Org"])[0]
        XCTAssertEqual(followed.owner, "other-org")
        XCTAssertNil(followed.movedTo)
    }
}

@MainActor
final class RepoGitHubNameTests: XCTestCase {
    private var world: SandboxWorld!

    override func setUp() async throws {
        try await super.setUp()
        world = try SandboxWorld()
        try world.makeOrigin("acme-web", "core-api")
        let clone = try world.clone("acme-web", "core-api", into: "Code")
        try FileManager.default.moveItem(at: clone, to: clone.deletingLastPathComponent().appendingPathComponent("backend"))
    }

    override func tearDown() async throws {
        await world?.cleanup()
        world = nil
        try await super.tearDown()
    }

    func testARepoKeepsItsGitHubNameWhenItsFolderIsNamedSomethingElse() async throws {
        let repos = await SyncEngine.scan(folders: [world.path("Code")])
        XCTAssertEqual(repos.map(\.name), ["backend"])
        XCTAssertEqual(repos.map(\.githubName), ["core-api"])
        let applied = SyncEngine.applying(["\(world.path("Code"))/backend": ResolvedOwner(owner: "other-org", origin: "acme-web")], to: repos)
        XCTAssertEqual(applied.map(\.githubName), ["core-api"])
    }

    func testARepoWhoseOriginNameCannotBeReadFallsBackToItsFolderName() async throws {
        let backend = try world.folder("Code").appendingPathComponent("backend")
        _ = try world.git(["remote", "set-url", "origin", "https://github.com/acme-web/api/extra"], in: backend)
        let repos = await SyncEngine.scan(folders: [world.path("Code")])
        XCTAssertEqual(repos.map(\.owner), ["acme-web"])
        XCTAssertNil(repos[0].originName)
        XCTAssertEqual(repos[0].githubName, "backend")
    }
}
