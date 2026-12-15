import XCTest
@testable import RepoSync

private final class StubTransport {
    struct Stub {
        var status: Int = 200
        var body: Data
        var headers: [String: String] = [:]
    }

    private var stubs: [String: Stub] = [:]
    private(set) var requests: [URLRequest] = []

    func stub(_ url: String, fixture: String, status: Int = 200, headers: [String: String] = [:]) throws {
        stubs[url] = Stub(status: status, body: try Self.fixtureData(fixture), headers: headers)
    }

    func stub(_ url: String, body: Data, status: Int = 200, headers: [String: String] = [:]) {
        stubs[url] = Stub(status: status, body: body, headers: headers)
    }

    static func fixtureData(_ name: String) throws -> Data {
        let url = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures"))
        return try Data(contentsOf: url)
    }

    var transport: HTTPTransport {
        { [self] request in
            requests.append(request)
            let key = request.url?.absoluteString ?? ""
            guard let stub = stubs[key] else { throw URLError(.unsupportedURL) }
            let response = HTTPURLResponse(url: request.url!, statusCode: stub.status, httpVersion: nil, headerFields: stub.headers)!
            return (stub.body, response)
        }
    }
}

final class GitHubClientTests: XCTestCase {
    private let reposURL = "https://api.github.com/orgs/test-org/repos?per_page=100&type=all"
    private let membershipsURL = "https://api.github.com/user/memberships/orgs?state=active&per_page=100"
    private let reposPage2URL = "https://api.github.com/organizations/1/repos?per_page=100&type=all&page=2"

    private var stub: StubTransport!
    private var destination: URL!

    override func setUp() {
        stub = StubTransport()
        destination = FileManager.default.temporaryDirectory.appendingPathComponent("GitHubClientTests-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: destination)
    }

    private func client(token: String? = "gho_test") -> GitHubClient {
        GitHubClient(token: token, transport: stub.transport)
    }

    private func pullsURL(_ head: String) -> String { "https://api.github.com/repos/acme-web/api/pulls?state=all&head=\(head)&per_page=100" }

    func testASquashMergedPullRequestGivesTheBranchsOwnLastCommit() async throws {
        try stub.stub(pullsURL("acme-web:feature/login-form"), fixture: "pulls_squash_merged")
        let pulls = try await client().pullRequests(owner: "acme-web", repo: "api", head: "feature/login-form")
        XCTAssertEqual(pulls, [PullRequestRef(number: 88, headSHA: String(repeating: "1", count: 40), state: .merged, base: "main")])
    }

    func testAClosedPullRequestThatWasNotMergedSaysSo() async throws {
        try stub.stub(pullsURL("acme-web:spike/new-cache"), fixture: "pulls_closed_unmerged")
        let pulls = try await client().pullRequests(owner: "acme-web", repo: "api", head: "spike/new-cache")
        XCTAssertEqual(pulls.map(\.state), [.closed])
    }

    func testOpenMergedAndClosedPullRequestsComeBackWithTheirBase() async throws {
        try stub.stub(pullsURL("acme-web:feature/login-form"), fixture: "pulls_all_states")
        let pulls = try await client().pullRequests(owner: "acme-web", repo: "api", head: "feature/login-form")
        let sha = { (character: String) in String(repeating: character, count: 40) }
        XCTAssertEqual(pulls, [
            PullRequestRef(number: 61, headSHA: sha("c"), state: .open, base: "main"),
            PullRequestRef(number: 57, headSHA: sha("b"), state: .merged, base: "release/2.4"),
            PullRequestRef(number: 40, headSHA: sha("a"), state: .closed, base: "main"),
        ])
    }

    func testTwoMergedPullRequestsForOneBranchBothComeBack() async throws {
        try stub.stub(pullsURL("acme-web:feature/login-form"), fixture: "pulls_two_merged")
        let pulls = try await client().pullRequests(owner: "acme-web", repo: "api", head: "feature/login-form")
        XCTAssertEqual(Set(pulls.map(\.number)), [40, 57])
    }

    func testAFailedPullRequestLookupThrowsInsteadOfAnsweringNone() async throws {
        stub.stub(pullsURL("acme-web:feature/login-form"), body: Data("{}".utf8), status: 500)
        do {
            _ = try await client().pullRequests(owner: "acme-web", repo: "api", head: "feature/login-form")
            XCTFail("a failed request must throw")
        } catch {
            XCTAssertEqual(error as? GitHubError, .http(500))
        }
    }

    func testBranchNamesWithUrlCharactersAreEncoded() async throws {
        for (branch, encoded) in [("fix/a+b", "fix/a%2Bb"), ("feat/50%", "feat/50%25"), ("fix&go", "fix%26go"), ("a#b", "a%23b")] {
            stub.stub(pullsURL("acme-web:\(encoded)"), body: Data("[]".utf8))
            let pulls = try await client().pullRequests(owner: "acme-web", repo: "api", head: branch)
            XCTAssertEqual(pulls, [], branch)
        }
    }

    private func repoPageOneJSON() throws -> Data {
        let repos: [[String: Any]] = (1...100).map { index in
            ["name": "repo-\(index)", "clone_url": "https://github.com/test-org/repo-\(index).git",
             "size": index, "archived": false, "owner": ["login": "test-org"]]
        }
        return try JSONSerialization.data(withJSONObject: repos)
    }

    private func stubRepoPages() throws {
        stub.stub(reposURL, body: try repoPageOneJSON(), headers: ["Link": "<\(reposPage2URL)>; rel=\"next\", <\(reposPage2URL)>; rel=\"last\""])
        try stub.stub(reposPage2URL, fixture: "repos_page2")
    }

    func testUserParsesLogin() async throws {
        try stub.stub("https://api.github.com/user", fixture: "user")
        let user = try await client().user()
        XCTAssertEqual(user.login, "octocat")
    }

    func testOrganizationsReadsMembershipLogins() async throws {
        try stub.stub(membershipsURL, fixture: "memberships")
        let organizations = try await client().organizations()
        XCTAssertEqual(organizations.logins, ["example-org", "another-org"])
        XCTAssertEqual(organizations.ssoHiddenIDs, [])
    }

    // An org on a later page must count as yours, or its row would say you're not in it and its cloning would stop.
    func testOrganizationsFollowEveryPageOfMemberships() async throws {
        let page2 = "https://api.github.com/user/memberships/orgs?state=active&per_page=100&page=2"
        try stub.stub(
            membershipsURL, fixture: "memberships",
            headers: ["Link": "<\(page2)>; rel=\"next\", <\(page2)>; rel=\"last\"", "X-GitHub-SSO": "partial-results; organizations=21955855"]
        )
        stub.stub(
            page2, body: Data(#"[{"state":"active","organization":{"login":"later-org","id":3}}]"#.utf8),
            headers: ["X-GitHub-SSO": "partial-results; organizations=21955855,20582480"]
        )

        let organizations = try await client().organizations()

        XCTAssertEqual(organizations.logins, ["example-org", "another-org", "later-org"])
        XCTAssertEqual(organizations.ssoHiddenIDs, [21955855, 20582480])
        XCTAssertEqual(stub.requests.map { $0.url?.absoluteString }, [membershipsURL, page2])
    }

    func testOnePageOfMembershipsIsOneRequest() async throws {
        try stub.stub(membershipsURL, fixture: "memberships")

        _ = try await client().organizations()

        XCTAssertEqual(stub.requests.map { $0.url?.absoluteString }, [membershipsURL])
    }

    // A next link that points back at a page already read, or away from GitHub's API, ends the listing as incomplete.
    func testMembershipsStopAtARepeatedOrForeignNextLink() async throws {
        try stub.stub(membershipsURL, fixture: "memberships", headers: ["Link": "<\(membershipsURL)>; rel=\"next\""])
        let repeated = try await client().organizations()
        XCTAssertEqual(repeated.logins, ["example-org", "another-org"])
        XCTAssertFalse(repeated.complete)
        XCTAssertEqual(stub.requests.count, 1)

        try stub.stub(membershipsURL, fixture: "memberships", headers: ["Link": "<https://example.com/orgs?page=2>; rel=\"next\""])
        let foreign = try await client().organizations()
        XCTAssertFalse(foreign.complete)
        XCTAssertEqual(stub.requests.count, 2)

        try stub.stub(membershipsURL, fixture: "memberships")
        let single = try await client().organizations()
        XCTAssertTrue(single.complete)
    }

    // MARK: Single sign-on

    func testMembershipsWithPartialResultsReportTheOrgsSingleSignOnHid() async throws {
        // Documented shape (GitHub REST docs, "Personal access tokens and SAML SSO"), not captured.
        try stub.stub(membershipsURL, fixture: "memberships_partial", headers: ["X-GitHub-SSO": "partial-results; organizations=21955855,20582480"])
        let organizations = try await client().organizations()
        XCTAssertEqual(organizations.logins, ["example-org"])
        XCTAssertEqual(organizations.ssoHiddenIDs, [21955855, 20582480])
    }

    func testOrganizationByIDReturnsItsLogin() async throws {
        try stub.stub("https://api.github.com/organizations/21955855", fixture: "organization")
        let login = try await client().organization(id: 21955855)
        XCTAssertEqual(login, "other-org")
    }

    func testHiddenOrgsAreNamedAndOnesThatCantBeNamedAreSkipped() async throws {
        // Documented shape (GitHub REST docs, "Personal access tokens and SAML SSO"), not captured.
        try stub.stub(membershipsURL, fixture: "memberships_partial", headers: ["X-GitHub-SSO": "partial-results; organizations=21955855,20582480"])
        try stub.stub("https://api.github.com/organizations/21955855", fixture: "organization")
        stub.stub("https://api.github.com/organizations/20582480", body: Data("{}".utf8), status: 404)

        let organizations = try await client().organizationsNamingHidden()

        XCTAssertEqual(organizations.logins, ["example-org"])
        XCTAssertEqual(organizations.ssoHidden, ["other-org"])
        XCTAssertEqual(organizations.unnamedHidden, 1)
    }

    func test403WithTheSingleSignOnHeaderNeedsApprovalAtItsURL() async throws {
        // Documented shape (GitHub REST docs, "Personal access tokens and SAML SSO"), not captured.
        let header = "required; url=https://github.com/orgs/example-org/sso?authorization_request=EXAMPLE"
        try stub.stub(reposURL, fixture: "sso_required", status: 403, headers: ["X-GitHub-SSO": header])
        await assertThrows(.ssoRequired(approvalURL: URL(string: "https://github.com/orgs/example-org/sso?authorization_request=EXAMPLE"))) {
            _ = try await self.client().repos(org: "test-org")
        }
    }

    func testTheApprovalURLIsReadWhereverItSitsInTheHeader() async throws {
        // Documented shape (GitHub REST docs, "Personal access tokens and SAML SSO"), not captured.
        let header = "url=https://github.com/orgs/other-org/sso?authorization_request=OTHER; required"
        try stub.stub(reposURL, fixture: "sso_required", status: 403, headers: ["X-GitHub-SSO": header])
        await assertThrows(.ssoRequired(approvalURL: URL(string: "https://github.com/orgs/other-org/sso?authorization_request=OTHER"))) {
            _ = try await self.client().repos(org: "test-org")
        }
    }

    func test403WithTheHeaderButNoUsableURLStillNeedsSingleSignOn() async throws {
        // Documented shape (GitHub REST docs, "Personal access tokens and SAML SSO"), not captured.
        for header in ["required", "required; url=", "required; url=http://example.com/sso", "required; url=not a url"] {
            try stub.stub(reposURL, fixture: "sso_required", status: 403, headers: ["X-GitHub-SSO": header])
            await assertThrows(.ssoRequired(approvalURL: nil)) { _ = try await self.client().repos(org: "test-org") }
        }
    }

    func test403WithoutTheHeaderIsNotSingleSignOn() async throws {
        stub.stub(reposURL, body: Data(#"{"message":"Forbidden"}"#.utf8), status: 403)
        await assertThrows(.http(403)) { _ = try await self.client().repos(org: "test-org") }
    }

    func testA403Or429ThatAsksForFewerRequestsIsARateLimit() async throws {
        let plain = Data(#"{"message":"Forbidden"}"#.utf8)
        let secondary = Data(#"{"message":"You have exceeded a secondary rate limit. Please wait a few minutes."}"#.utf8)
        for status in [403, 429] {
            stub.stub(reposURL, body: plain, status: status, headers: ["X-RateLimit-Remaining": "0"])
            await assertThrows(.rateLimited(status)) { _ = try await self.client().repos(org: "test-org") }
            stub.stub(reposURL, body: plain, status: status, headers: ["Retry-After": "60"])
            await assertThrows(.rateLimited(status)) { _ = try await self.client().repos(org: "test-org") }
            stub.stub(reposURL, body: secondary, status: status)
            await assertThrows(.rateLimited(status)) { _ = try await self.client().repos(org: "test-org") }
            stub.stub(reposURL, body: plain, status: status, headers: ["X-RateLimit-Remaining": "41"])
            await assertThrows(.http(status)) { _ = try await self.client().repos(org: "test-org") }
        }
    }

    func testReposFollowsPagination() async throws {
        try stubRepoPages()
        let repos = try await client().repos(org: "test-org")
        XCTAssertEqual(repos.count, 103)
        XCTAssertEqual(stub.requests.map { $0.url?.absoluteString }, [reposURL, reposPage2URL])
    }

    func testReposMapsArchivedAndSize() async throws {
        try stubRepoPages()
        let repos = try await client().repos(org: "test-org")
        let legacy = try XCTUnwrap(repos.first { $0.name == "legacy" })
        XCTAssertTrue(legacy.archived)
        XCTAssertEqual(legacy.cloneURL, URL(string: "https://github.com/test-org/legacy.git"))
        XCTAssertEqual(legacy.owner, "test-org")
        let beta = try XCTUnwrap(repos.first { $0.name == "beta" })
        XCTAssertFalse(beta.archived)
        XCTAssertEqual(beta.sizeKB, 512000)
    }

    func testFullNameReturnsTheCurrentOwnerAndName() async throws {
        stub.stub("https://api.github.com/repos/old-org/deploy-tools", body: Data(#"{"full_name":"new-org/deploy-tools"}"#.utf8))
        let name = try await client().fullName(owner: "old-org", name: "deploy-tools")
        XCTAssertEqual(name, "new-org/deploy-tools")
    }

    func testFullNameThrowsNotFoundWhenTheRepoIsGone() async {
        stub.stub("https://api.github.com/repos/old-org/gone", body: Data("{}".utf8), status: 404)
        do {
            _ = try await client().fullName(owner: "old-org", name: "gone")
            XCTFail("expected notFound")
        } catch {
            XCTAssertEqual(error as? GitHubError, .notFound)
        }
    }

    func test401MapsToUnauthorized() async throws {
        let bad = Data(#"{"message":"Bad credentials"}"#.utf8)
        let urls = [
            "https://api.github.com/user",
            "https://api.github.com/user/memberships/orgs?state=active&per_page=100",
            reposURL,
            "https://api.github.com/repos/o/r/releases/latest",
            "https://api.github.com/repos/o/r/releases/assets/7",
        ]
        for url in urls { stub.stub(url, body: bad, status: 401) }
        let client = client()
        await assertUnauthorized { _ = try await client.user() }
        await assertUnauthorized { _ = try await client.organizations() }
        await assertUnauthorized { _ = try await client.repos(org: "test-org") }
        await assertUnauthorized { _ = try await client.latestRelease(owner: "o", repo: "r") }
        await assertUnauthorized { try await client.downloadAsset(owner: "o", repo: "r", id: 7, to: self.destination) }
    }

    func testOtherStatusesMapToNotFoundAndHTTP() async throws {
        stub.stub("https://api.github.com/user", body: Data(), status: 500)
        stub.stub("https://api.github.com/repos/o/r/releases/latest", body: Data(), status: 404)
        do {
            _ = try await client().user()
            XCTFail("expected http error")
        } catch let error as GitHubError {
            XCTAssertEqual(error, .http(500))
        }
        do {
            _ = try await client().latestRelease(owner: "o", repo: "r")
            XCTFail("expected not found")
        } catch let error as GitHubError {
            XCTAssertEqual(error, .notFound)
        }
    }

    func testLatestReleasePicksZipAsset() async throws {
        try stub.stub("https://api.github.com/repos/erikmaday-charterup/repo-sync/releases/latest", fixture: "latest_release")
        let release = try await client().latestRelease(owner: "erikmaday-charterup", repo: "repo-sync")
        XCTAssertEqual(release.tag, "v1.2.0")
        XCTAssertEqual(release.htmlURL, URL(string: "https://github.com/erikmaday-charterup/repo-sync/releases/tag/v1.2.0"))
        XCTAssertEqual(release.zipAssetID, 202)
    }

    func testLatestReleaseWithoutZipHasNoAssetID() async throws {
        stub.stub("https://api.github.com/repos/o/r/releases/latest",
                  body: Data(#"{"tag_name":"v1","html_url":"https://github.com/o/r/releases/tag/v1","assets":[{"id":1,"name":"a.dmg"}]}"#.utf8))
        let release = try await client().latestRelease(owner: "o", repo: "r")
        XCTAssertNil(release.zipAssetID)
    }

    func testDownloadAssetWritesBodyWithOctetStreamAccept() async throws {
        let payload = Data([0x50, 0x4B, 0x03, 0x04, 0x01, 0x02])
        stub.stub("https://api.github.com/repos/o/r/releases/assets/202", body: payload)
        try await client().downloadAsset(owner: "o", repo: "r", id: 202, to: destination)
        XCTAssertEqual(try Data(contentsOf: destination), payload)
        let request = try XCTUnwrap(stub.requests.first)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "application/octet-stream")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer gho_test")
    }

    func testRequestsCarryBearerToken() async throws {
        try stub.stub("https://api.github.com/user", fixture: "user")
        _ = try await client(token: "gho_secret").user()
        let request = try XCTUnwrap(stub.requests.first)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer gho_secret")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-GitHub-Api-Version"), "2022-11-28")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "application/vnd.github+json")
    }

    func testRequestsWithoutTokenOmitAuthorization() async throws {
        try stub.stub("https://api.github.com/user", fixture: "user")
        _ = try await client(token: nil).user()
        XCTAssertNil(stub.requests.first?.value(forHTTPHeaderField: "Authorization"))
    }

    private func assertThrows(
        _ expected: GitHubError, _ call: () async throws -> Void, file: StaticString = #filePath, line: UInt = #line
    ) async {
        do {
            try await call()
            XCTFail("expected \(expected)", file: file, line: line)
        } catch {
            XCTAssertEqual(error as? GitHubError, expected, file: file, line: line)
        }
    }

    private func assertUnauthorized(_ call: () async throws -> Void, file: StaticString = #filePath, line: UInt = #line) async {
        do {
            try await call()
            XCTFail("expected unauthorized", file: file, line: line)
        } catch let error as GitHubError {
            XCTAssertEqual(error, .unauthorized, file: file, line: line)
        } catch {
            XCTFail("unexpected error \(error)", file: file, line: line)
        }
    }

    func testRedirectToAnotherHostDropsTheAuthorizationHeader() throws {
        let original = try XCTUnwrap(URL(string: "https://api.github.com/repos/o/r/releases/assets/1"))
        var redirect = URLRequest(url: try XCTUnwrap(URL(string: "https://objects.githubusercontent.com/signed?sig=abc")))
        redirect.setValue("Bearer gho_test", forHTTPHeaderField: "Authorization")
        redirect.setValue("application/octet-stream", forHTTPHeaderField: "Accept")

        let followed = RedirectPolicy.request(redirect, redirectedFrom: original)

        XCTAssertNil(followed.value(forHTTPHeaderField: "Authorization"))
        XCTAssertEqual(followed.value(forHTTPHeaderField: "Accept"), "application/octet-stream")
    }

    func testRedirectOnTheSameHostKeepsTheAuthorizationHeader() throws {
        let original = try XCTUnwrap(URL(string: "https://api.github.com/orgs/old-name/repos"))
        var redirect = URLRequest(url: try XCTUnwrap(URL(string: "https://API.github.com/organizations/1/repos")))
        redirect.setValue("Bearer gho_test", forHTTPHeaderField: "Authorization")

        let followed = RedirectPolicy.request(redirect, redirectedFrom: original)

        XCTAssertEqual(followed.value(forHTTPHeaderField: "Authorization"), "Bearer gho_test")
    }

    // GitHub's organization repo listing answers 404 for a user account.
    func testAnOwnerIsAnOrganizationWhenItsRepoListingAnswers() async throws {
        stub.stub("https://api.github.com/orgs/acme/repos?per_page=1", body: Data("[]".utf8))
        stub.stub("https://api.github.com/orgs/pat/repos?per_page=1", body: Data("{}".utf8), status: 404)
        stub.stub("https://api.github.com/orgs/down/repos?per_page=1", body: Data("{}".utf8), status: 503)
        let client = GitHubClient(token: "t", transport: stub.transport)

        let acme = try await client.isOrganization("acme")
        let pat = try await client.isOrganization("pat")

        XCTAssertTrue(acme)
        XCTAssertFalse(pat)
        do {
            _ = try await client.isOrganization("down")
            XCTFail("a server error says nothing either way")
        } catch {
            XCTAssertEqual(error as? GitHubError, .http(503))
        }
    }
}
