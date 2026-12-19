import XCTest
@testable import RepoSync

private final class QueuedTransport {
    struct Answer {
        var status = 200
        var body: Data
        var headers: [String: String] = [:]
    }

    private var answers: [Answer]
    private(set) var requests: [URLRequest] = []

    init(_ answers: [Answer]) { self.answers = answers }

    convenience init(fixtures: [String]) throws {
        self.init(try fixtures.map { Answer(body: try Self.fixtureData($0)) })
    }

    static func fixtureData(_ name: String) throws -> Data {
        let url = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures"))
        return try Data(contentsOf: url)
    }

    var sentBodies: [[String: Any]] {
        requests.compactMap { $0.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } }
    }

    var transport: HTTPTransport {
        { [self] request in
            requests.append(request)
            guard !answers.isEmpty else { throw URLError(.cannotConnectToHost) }
            let answer = answers.removeFirst()
            let response = HTTPURLResponse(url: request.url!, statusCode: answer.status, httpVersion: nil, headerFields: answer.headers)!
            return (answer.body, response)
        }
    }
}

final class PullQueryTests: XCTestCase {
    private func queue(_ fixtures: [String]) throws -> QueuedTransport { try QueuedTransport(fixtures: fixtures) }

    private func client(_ queued: QueuedTransport) -> GitHubClient {
        GitHubClient(token: "t", transport: queued.transport)
    }

    private func read(_ fixture: String = "pulls-search", owners: Set<String> = ["acme"]) async throws -> PullRead {
        try await client(try queue([fixture])).watchedPulls(me: "you", owners: owners)
    }

    private func pull(_ repo: String, in read: PullRead) throws -> WatchedPull {
        try XCTUnwrap(read.pulls.first { $0.repo == repo })
    }

    func testReadsAndFiltersToWatchedOwners() async throws {
        let read = try await read()
        XCTAssertEqual(Set(read.pulls.map(\.repo)), ["acme-web", "core-api", "api"])
        XCTAssertEqual(read.cost, 3)
    }

    func testOwnerMatchIgnoresCase() async throws {
        let read = try await read(owners: ["ACME"])
        XCTAssertEqual(Set(read.pulls.map(\.repo)), ["acme-web", "core-api", "api"])
    }

    func testPullInTwoSearchesIsOnePullAndAskedWins() async throws {
        let read = try await read()
        let coreAPI = try pull("core-api", in: read)
        XCTAssertEqual(read.pulls.filter { $0.id == coreAPI.id }.count, 1)
        XCTAssertTrue(coreAPI.askedOfYou)
        XCTAssertTrue(coreAPI.requestedDirectly)
        XCTAssertEqual(coreAPI.requestedOthers, ["backend", "lee"])
        XCTAssertEqual(coreAPI.yourReviewCommit, "bbb")
    }

    func testAskedStaysTrueWhenTheReviewedCopyComesFirst() {
        let reviewedCopy = PullSamples.pull(askedOfYou: false)
        let askedCopy = PullSamples.pull(askedOfYou: true)
        XCTAssertTrue(PullQuery.combine([reviewedCopy], [askedCopy]).first?.askedOfYou == true)
        XCTAssertTrue(PullQuery.combine([askedCopy], [reviewedCopy]).first?.askedOfYou == true)
    }

    func testTeamOnlyRequest() async throws {
        let read = try await read()
        let api = try pull("api", in: read)
        XCTAssertTrue(api.askedOfYou)
        XCTAssertFalse(api.requestedDirectly)
        XCTAssertEqual(api.requestedOthers, ["backend"])
    }

    func testPullYouOwnIsNotAskedOfYou() async throws {
        let read = try await read()
        let mine = try XCTUnwrap(read.pulls.first { $0.number == 38 })
        XCTAssertFalse(mine.askedOfYou)
        XCTAssertEqual(mine.author, "you")
        XCTAssertEqual(mine.opinions, ["dana": .approved])
    }

    func testBotHeadAuthorIsNil() async throws {
        let read = try await read()
        let bot = try XCTUnwrap(read.pulls.first { $0.number == 41 })
        XCTAssertNil(bot.headAuthor)
        XCTAssertEqual(try XCTUnwrap(read.pulls.first { $0.number == 38 }).headAuthor, "you")
    }

    func testThreadRepliesAreNotANewReview() async throws {
        let read = try await read()
        let reviews = try XCTUnwrap(read.pulls.first { $0.number == 38 }).reviews
        XCTAssertEqual(reviews.map(\.id), ["R1", "R2", "R3"])
        XCTAssertEqual(reviews.map(\.isNewReview), [false, true, true])
    }

    func testChangesRequestedReviewIsFlagged() async throws {
        let read = try await read()
        XCTAssertEqual(try XCTUnwrap(read.pulls.first { $0.number == 38 }).reviews.map(\.requestsChanges), [false, false, false])
        let changes = try XCTUnwrap(read.pulls.first { $0.number == 12 }).reviews
        XCTAssertEqual(changes.map(\.id), ["R4"])
        XCTAssertEqual(changes.map(\.requestsChanges), [true])
        XCTAssertEqual(changes.map(\.isNewReview), [false])
    }

    func testMapsChecksMergeableAndDecision() async throws {
        let read = try await read()
        let success = try XCTUnwrap(read.pulls.first { $0.number == 38 })
        XCTAssertEqual(success.checks, .success)
        XCTAssertEqual(success.mergeable, .mergeable)
        XCTAssertEqual(success.decision, .approved)
        let failing = try pull("core-api", in: read)
        XCTAssertEqual(failing.checks, .failure)
        XCTAssertEqual(failing.mergeable, .conflicting)
        XCTAssertEqual(failing.decision, .changesRequested)
        let pending = try pull("api", in: read)
        XCTAssertEqual(pending.checks, .pending)
        XCTAssertEqual(pending.mergeable, .unknown)
        XCTAssertEqual(pending.decision, .reviewRequired)
        let bare = try XCTUnwrap(read.pulls.first { $0.number == 41 })
        XCTAssertEqual(bare.checks, WatchedPull.Checks.none)
        XCTAssertNil(bare.decision)
    }

    func testErrorAndExpectedRollupsMapToFailureAndPending() throws {
        let text = String(decoding: try QueuedTransport.fixtureData("pulls-search"), as: UTF8.self)
            .replacingOccurrences(of: "\"FAILURE\"", with: "\"ERROR\"").replacingOccurrences(of: "\"PENDING\"", with: "\"EXPECTED\"")
        let page = try PullQuery.decode(Data(text.utf8), owners: ["acme"])
        XCTAssertEqual(page.read.pulls.first { $0.repo == "core-api" }?.checks, .failure)
        XCTAssertEqual(page.read.pulls.first { $0.repo == "api" }?.checks, .pending)
    }

    func testPartialDataWithErrorsIsUsed() async throws {
        let read = try await read("pulls-search-partial")
        XCTAssertFalse(read.pulls.isEmpty)
        XCTAssertEqual(read.cost, 2)
        XCTAssertEqual(read.searched, [PullQuery.yoursAlias], "A null search isn't counted as read")
        XCTAssertEqual(read.pulls.first?.foundIn, [PullQuery.yoursAlias])
    }

    func testEverySearchAnsweredCountsAsRead() async throws {
        let read = try await read()
        XCTAssertEqual(read.searched, PullQuery.aliases)
        XCTAssertEqual(try pull("core-api", in: read).foundIn, [PullQuery.askedAlias, PullQuery.reviewedAlias])
    }

    func testReadsTheViewerLoginAndUsesItForDirectRequests() throws {
        let text = String(decoding: try QueuedTransport.fixtureData("pulls-search"), as: UTF8.self)
            .replacingOccurrences(of: "\"login\": \"you\"\n    }", with: "\"login\": \"lee\"\n    }")
        let page = try PullQuery.decode(Data(text.utf8), owners: ["acme"])
        XCTAssertEqual(page.read.login, "lee")
        XCTAssertFalse(page.read.pulls.first { $0.repo == "core-api" }?.requestedOthers.contains("lee") ?? true, "The viewer is never someone else")
    }

    func testFirstPageViewerIsTheLogin() async throws {
        let read = try await read()
        XCTAssertEqual(read.login, "you")
    }

    func testAnswerWithoutTheViewerIsMalformed() throws {
        let text = String(decoding: try QueuedTransport.fixtureData("pulls-search"), as: UTF8.self)
            .replacingOccurrences(of: "\"viewer\"", with: "\"someoneElse\"")
        XCTAssertThrowsError(try PullQuery.decode(Data(text.utf8), owners: ["acme"])) { error in
            XCTAssertEqual(error as? GitHubError, .malformed)
        }
    }

    func testQueryAsksForTheViewer() {
        XCTAssertTrue(PullQuery.searchQuery(cursors: [:]).contains("viewer { login }"))
    }

    func testNullDataWithARateLimitErrorIsARateLimit() async throws {
        let body = Data(#"{"data": null, "errors": [{"type": "RATE_LIMITED", "message": "API rate limit exceeded"}]}"#.utf8)
        let queued = QueuedTransport([.init(body: body)])
        do {
            _ = try await client(queued).watchedPulls(me: "you", owners: ["acme"])
            XCTFail("expected rate limit")
        } catch {
            XCTAssertEqual(error as? PullWatchError, .rateLimited(retryAfter: nil))
        }
    }

    func testNullDataIsMalformed() async throws {
        let body = Data(#"{"data": null, "errors": [{"type": "INTERNAL", "message": "boom"}]}"#.utf8)
        let queued = QueuedTransport([.init(body: body)])
        do {
            _ = try await client(queued).watchedPulls(me: "you", owners: ["acme"])
            XCTFail("expected malformed")
        } catch {
            XCTAssertEqual(error as? GitHubError, .malformed)
        }
    }

    func testReadsNextPage() async throws {
        let queued = try queue(["pulls-search-page1", "pulls-search-page2"])
        let read = try await client(queued).watchedPulls(me: "you", owners: ["acme"])
        XCTAssertEqual(Set(read.pulls.map(\.id)), ["PR_1", "PR_2", "PR_5"])
        XCTAssertEqual(read.cost, 3)
        let queries = queued.sentBodies.compactMap { $0[PullQuery.queryKey] as? String }
        XCTAssertEqual(queries.count, 2)
        XCTAssertTrue(queries[1].contains("after: \"CURSOR_1\""))
        XCTAssertFalse(queries[1].contains("\(PullQuery.askedAlias): search"))
        XCTAssertFalse(queries[0].contains("after:"))
    }

    func testFirstQueryRunsAllThreeSearches() {
        let query = PullQuery.searchQuery(cursors: [:])
        for alias in [PullQuery.yoursAlias, PullQuery.askedAlias, PullQuery.reviewedAlias] {
            XCTAssertTrue(query.contains("\(alias): search("))
        }
        for text in [PullQuery.yours, PullQuery.askedOfYou, PullQuery.reviewedByYou] {
            XCTAssertTrue(query.contains(text))
        }
    }

    func testSendsBearerTokenAndPost() async throws {
        let queued = try queue(["pulls-search"])
        _ = try await client(queued).watchedPulls(me: "you", owners: ["acme"])
        let request = try XCTUnwrap(queued.requests.first)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.absoluteString, PullQuery.endpoint)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer t")
        let variables = try XCTUnwrap(queued.sentBodies.first?[PullQuery.variablesKey] as? [String: String])
        XCTAssertEqual(variables, [PullQuery.meVariable: "you"])
    }

    func testRateLimitReadsRetryAfter() async throws {
        let queued = QueuedTransport([.init(status: 403, body: Data("{}".utf8), headers: ["X-RateLimit-Remaining": "0", "Retry-After": "60"])])
        do {
            _ = try await client(queued).watchedPulls(me: "you", owners: ["acme"])
            XCTFail("expected rate limit")
        } catch {
            XCTAssertEqual(error as? PullWatchError, .rateLimited(retryAfter: 60))
        }
    }

    func testRateLimitWithoutRetryAfter() async throws {
        let queued = QueuedTransport([.init(status: 429, body: Data("You have exceeded a secondary rate limit".utf8))])
        do {
            _ = try await client(queued).watchedPulls(me: "you", owners: ["acme"])
            XCTFail("expected rate limit")
        } catch {
            XCTAssertEqual(error as? PullWatchError, .rateLimited(retryAfter: nil))
        }
    }

    func testUnparsableRetryAfterIsNil() async throws {
        let queued = QueuedTransport([.init(status: 403, body: Data("{}".utf8), headers: ["Retry-After": "soon"])])
        do {
            _ = try await client(queued).pullOutcomes(ids: ["PR_1"])
            XCTFail("expected rate limit")
        } catch {
            XCTAssertEqual(error as? PullWatchError, .rateLimited(retryAfter: nil))
        }
    }

    func testSingleSignOnForbiddenIsNotARateLimit() async throws {
        let headers = ["X-GitHub-SSO": "required; url=https://github.com/orgs/acme/sso", "Retry-After": "60"]
        let queued = QueuedTransport([.init(status: 403, body: Data("{}".utf8), headers: headers)])
        do {
            _ = try await client(queued).watchedPulls(me: "you", owners: ["acme"])
            XCTFail("expected sso")
        } catch {
            XCTAssertEqual(error as? GitHubError, .ssoRequired(approvalURL: URL(string: "https://github.com/orgs/acme/sso")))
        }
    }

    func testUnauthorized() async throws {
        let queued = QueuedTransport([.init(status: 401, body: Data("{}".utf8))])
        do {
            _ = try await client(queued).watchedPulls(me: "you", owners: ["acme"])
            XCTFail("expected unauthorized")
        } catch {
            XCTAssertEqual(error as? GitHubError, .unauthorized)
        }
    }

    func testOutcomes() async throws {
        let queued = try queue(["pulls-outcomes"])
        let outcomes = try await client(queued).pullOutcomes(ids: ["PR_1", "PR_2", "PR_3", "PR_4", "PR_9"])
        XCTAssertEqual(outcomes.map(\.id), ["PR_1", "PR_2", "PR_3", "PR_4"])
        XCTAssertEqual(outcomes.map(\.state), [.merged(by: "dana"), .closed(by: "lee"), .merged(by: "merge-queue"), .open])
        XCTAssertEqual(outcomes.map(\.byBot), [false, false, true, false])
        let variables = try XCTUnwrap(queued.sentBodies.first?[PullQuery.variablesKey] as? [String: [String]])
        XCTAssertEqual(variables[PullQuery.idsVariable], ["PR_1", "PR_2", "PR_3", "PR_4", "PR_9"])
    }

    func testOutcomesWithNoIdsMakeNoRequest() async throws {
        let queued = QueuedTransport([])
        let outcomes = try await client(queued).pullOutcomes(ids: [])
        XCTAssertEqual(outcomes, [])
        XCTAssertTrue(queued.requests.isEmpty)
    }
}
