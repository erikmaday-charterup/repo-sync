import XCTest
@testable import RepoSync

@MainActor
final class SandboxGitHubTests: XCTestCase {
    private var root: URL!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("sandbox-github-\(UUID().uuidString)", isDirectory: true)
        for (org, name) in [("org-a", "one"), ("org-a", "two"), ("org-b", "three")] {
            let bare = SandboxGitHub.origins(in: root).appendingPathComponent(org).appendingPathComponent("\(name).git")
            try FileManager.default.createDirectory(at: bare, withIntermediateDirectories: true)
            let result = await Subprocess.run(Git.executable, ["init", "-q", "--bare", "-b", "main", bare.path], environment: Git.environment, timeout: 30)
            XCTAssertTrue(result.ok, result.stderr)
        }
        let archived = SandboxGitHub.origins(in: root).appendingPathComponent("org-a/two.git").appendingPathComponent(SandboxGitHub.archivedMarker)
        FileManager.default.createFile(atPath: archived.path, contents: nil)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func client() -> GitHubClient {
        GitHubClient(token: SandboxGitHub.token, transport: SandboxGitHub.transport(root: root))
    }

    func testARecordedPullRequestIsAnsweredForItsBranchOnly() async throws {
        let world = try SandboxWorld()
        addTeardownBlock { await world.cleanup() }
        try world.makeOrigin("acme-web", "api")
        try world.recordPullRequest("acme-web", "api", number: 88, head: "feature/login-form", headSHA: String(repeating: "1", count: 40), state: .merged)
        let client = GitHubClient(token: SandboxGitHub.token, transport: SandboxGitHub.transport(root: world.root))
        let found = try await client.pullRequests(owner: "acme-web", repo: "api", head: "feature/login-form")
        XCTAssertEqual(found, [PullRequestRef(number: 88, headSHA: String(repeating: "1", count: 40), state: .merged, base: "main")])
        let other = try await client.pullRequests(owner: "acme-web", repo: "api", head: "feature/other")
        XCTAssertEqual(other, [])
        let anotherOwner = try await client.pullRequests(owner: "other-org", repo: "api", head: "feature/login-form")
        XCTAssertEqual(anotherOwner, [])
    }

    func testAnOpenPullRequestAndItsBaseAreAnswered() async throws {
        let world = try SandboxWorld()
        addTeardownBlock { await world.cleanup() }
        try world.makeOrigin("acme-web", "api")
        try world.recordPullRequest("acme-web", "api", number: 90, head: "fix/rate-limits", headSHA: String(repeating: "2", count: 40), state: .open, base: "release/2.4")
        let client = GitHubClient(token: SandboxGitHub.token, transport: SandboxGitHub.transport(root: world.root))
        let found = try await client.pullRequests(owner: "acme-web", repo: "api", head: "fix/rate-limits")
        XCTAssertEqual(found, [PullRequestRef(number: 90, headSHA: String(repeating: "2", count: 40), state: .open, base: "release/2.4")])
    }

    func testARenamedRepoAnswersItsPullRequestsUnderTheOldName() async throws {
        let world = try SandboxWorld()
        addTeardownBlock { await world.cleanup() }
        try world.makeOrigin("acme-web", "api")
        try world.recordPullRequest("acme-web", "api", number: 88, head: "feature/login-form", headSHA: String(repeating: "1", count: 40), state: .merged)
        try world.renameOrigin("acme-web", "api", to: "core-api")
        let client = GitHubClient(token: SandboxGitHub.token, transport: SandboxGitHub.transport(root: world.root))
        let found = try await client.pullRequests(owner: "acme-web", repo: "api", head: "feature/login-form")
        XCTAssertEqual(found.map(\.number), [88])
    }

    func testThePullRequestLookupFailsWhileLookupsAreDown() async throws {
        let world = try SandboxWorld()
        addTeardownBlock { await world.cleanup() }
        try world.makeOrigin("acme-web", "api")
        world.setLookupDown(true)
        let client = GitHubClient(token: SandboxGitHub.token, transport: SandboxGitHub.transport(root: world.root))
        do {
            _ = try await client.pullRequests(owner: "acme-web", repo: "api", head: "feature/login-form")
            XCTFail("lookups are down, so the request must fail")
        } catch {
            XCTAssertEqual(error as? GitHubError, .http(500))
        }
    }

    func testUserIsTheSandboxLogin() async throws {
        let user = try await client().user()
        XCTAssertEqual(user.login, "sandbox-user")
    }

    func testOrganizationsAreTheOriginsFolders() async throws {
        let orgs = try await client().organizations()
        XCTAssertEqual(orgs.logins, ["org-a", "org-b"])
        XCTAssertEqual(orgs.ssoHiddenIDs, [])
    }

    func testOrganizationLookupByIDNamesTheSandboxOrgsOnly() async throws {
        let first = try await client().organization(id: 1)
        let second = try await client().organization(id: 2)
        XCTAssertEqual([first, second], ["org-a", "org-b"])
        do {
            _ = try await client().organization(id: 3)
            XCTFail("expected notFound")
        } catch {
            XCTAssertEqual(error as? GitHubError, .notFound)
        }
    }

    func testReposListTheBareReposWithGitHubCloneURLs() async throws {
        let repos = try await client().repos(org: "org-a")
        XCTAssertEqual(repos.map(\.name), ["one", "two"])
        XCTAssertEqual(repos.map(\.cloneURL.absoluteString), ["https://github.com/org-a/one.git", "https://github.com/org-a/two.git"])
        XCTAssertEqual(repos.map(\.archived), [false, true])
        XCTAssertEqual(Set(repos.map(\.owner)), ["org-a"])
    }

    func testRepoLookupAnswersFullNameWhenTheRepoExists() async throws {
        let name = try await client().fullName(owner: "org-a", name: "two")
        XCTAssertEqual(name, "org-a/two")
    }

    func testRepoLookupFindsARepoUnderItsCurrentOrgFromAnOldOwner() async throws {
        let name = try await client().fullName(owner: "old-owner", name: "three")
        XCTAssertEqual(name, "org-b/three")
    }

    func testRepoLookupIsNotFoundWhenNoOriginHasTheRepo() async {
        do {
            _ = try await client().fullName(owner: "org-a", name: "missing")
            XCTFail("expected notFound")
        } catch {
            XCTAssertEqual(error as? GitHubError, .notFound)
        }
    }

    func testUnknownOrgAndOtherHostsAreNotFound() async {
        do {
            _ = try await client().repos(org: "real-company")
            XCTFail("expected notFound")
        } catch {
            XCTAssertEqual(error as? GitHubError, .notFound)
        }
        XCTAssertEqual(SandboxGitHub.response(for: URL(string: "https://example.com/user")!, root: root).status, 404)
        XCTAssertEqual(SandboxGitHub.response(for: URL(string: "https://api.github.com/repos/o/r/releases/latest")!, root: root).status, 404)
    }

    func testGitEnvironmentSendsGitHubURLsToTheOriginsFolder() async throws {
        var base = Git.environment
        base["GIT_CONFIG_GLOBAL"] = "/dev/null"
        base["GIT_CONFIG_NOSYSTEM"] = "1"
        // A URL the sandbox missed would fail here instead of reaching GitHub over SSH.
        base["GIT_SSH_COMMAND"] = "/usr/bin/false"
        let environment = SandboxGitHub.gitEnvironment(base, root: root)
        let urls = ["https://github.com/org-b/three.git", "git@github.com:org-b/three.git", "ssh://git@github.com/org-b/three.git"]
        for (index, url) in urls.enumerated() {
            let destination = root.appendingPathComponent("clone-\(index)")
            let result = await Subprocess.run(Git.executable, ["clone", "-q", url, destination.path], environment: environment, timeout: 30)
            XCTAssertTrue(result.ok, url)
            XCTAssertTrue(FileManager.default.fileExists(atPath: destination.appendingPathComponent(".git").path), url)
        }
    }

    func testThePersonsOwnInsteadOfRulesCannotSendSandboxURLsOutOverSSH() async throws {
        let personal = root.appendingPathComponent("personal-gitconfig")
        try "[url \"git@github.com:\"]\n\tinsteadOf = https://github.com/\n".write(to: personal, atomically: true, encoding: .utf8)
        var base = Git.environment
        base["GIT_CONFIG_GLOBAL"] = personal.path
        base["GIT_SSH_COMMAND"] = "/usr/bin/false"
        let environment = SandboxGitHub.gitEnvironment(base, root: root)
        let destination = root.appendingPathComponent("clone-personal")
        let cloned = await Subprocess.run(
            Git.executable, ["clone", "-q", "https://github.com/org-b/three.git", destination.path], environment: environment, timeout: 30
        )
        XCTAssertTrue(cloned.ok, cloned.stderr)

        try "work\n".write(to: destination.appendingPathComponent("notes.txt"), atomically: true, encoding: .utf8)
        let added = await Subprocess.run(Git.executable, ["-C", destination.path, "add", "notes.txt"], environment: environment, timeout: 30)
        XCTAssertTrue(added.ok, added.stderr)
        let committed = await Subprocess.run(Git.executable, ["-C", destination.path, "commit", "-q", "-m", "Notes"], environment: environment, timeout: 30)
        XCTAssertTrue(committed.ok, committed.stderr)
        try "more\n".write(to: destination.appendingPathComponent("notes.txt"), atomically: true, encoding: .utf8)
        let stashed = await Subprocess.run(Git.executable, ["-C", destination.path, "stash", "push", "-m", "repo-sync: from main"], environment: environment, timeout: 30)
        XCTAssertTrue(stashed.ok, stashed.stderr)
    }

    func testSandboxGhReportsSignedInWithTheSandboxToken() async {
        let status = SandboxGitHub.ghStatus(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        let token = await status.token()
        XCTAssertEqual(token, "sandbox-token")
        let version = await status.runGh(["--version"])
        XCTAssertTrue(version.ok)
    }
}

@MainActor
final class SandboxGitHubRenameTests: XCTestCase {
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

    func testARenamedRepoListsOnceAndItsOldNameAnswersWithTheNewOne() async throws {
        try world.makeOrigin("acme-web", "api")
        try world.renameOrigin("acme-web", "api", to: "core-api")
        let client = GitHubClient(token: SandboxGitHub.token, transport: SandboxGitHub.transport(root: world.root))
        let names = try await client.repos(org: "acme-web").map(\.name)
        XCTAssertEqual(names, ["core-api"])
        let fullName = try await client.fullName(owner: "acme-web", name: "api")
        XCTAssertEqual(fullName, "acme-web/core-api")
    }
}
