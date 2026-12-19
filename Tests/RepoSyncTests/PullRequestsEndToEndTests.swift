import XCTest
@testable import RepoSync

// What the stand-in GitHub's GraphQL search answers with, one pull request at a time.
private struct PullAnswer {
    var id = "PR_1"
    var number = 38
    var repo = "api"
    var owner = "acme-web"
    var title = "Keep emails out of log lines"
    var author = SandboxGitHub.login
    var decision: String? = "APPROVED"
    var checks = "SUCCESS"
    var mergeable = "MERGEABLE"
    var head = "aaa"
    var opinions: [(author: String, state: String)] = [("dana", "APPROVED")]
    var reviews: [(id: String, state: String, author: String)] = []
    var requested: [String] = []

    var node: [String: Any] {
        [
            "id": id, "number": number, "title": title, "url": "https://github.com/\(owner)/\(repo)/pull/\(number)",
            "isDraft": false, "mergeable": mergeable, "reviewDecision": decision ?? NSNull(), "updatedAt": "2026-12-17T15:04:05Z",
            "headRefOid": head, "repository": ["name": repo, "owner": ["login": owner]], "author": ["login": author],
            "commits": ["nodes": [["commit": ["oid": head, "statusCheckRollup": ["state": checks], "author": ["user": ["login": author]]]]]],
            "latestOpinionatedReviews": ["nodes": opinions.map { ["state": $0.state, "author": ["login": $0.author]] }],
            "reviews": ["nodes": reviews.map { ["id": $0.id, "state": $0.state, "body": "", "author": ["login": $0.author], "comments": ["nodes": []]] }],
            "yourReviews": ["nodes": []],
            "reviewRequests": ["nodes": requested.map { ["requestedReviewer": ["login": $0]] }]
        ]
    }

    // `askedUnanswered` answers that search with null next to an error, as for an org whose single sign-on isn't approved.
    static func search(yours: [PullAnswer] = [], asked: [PullAnswer] = [], askedUnanswered: Bool = false, viewer: String = SandboxGitHub.login) -> String {
        func block(_ pulls: [PullAnswer]) -> [String: Any] {
            ["pageInfo": ["hasNextPage": false, "endCursor": NSNull()], "nodes": pulls.map(\.node)]
        }
        let askedBlock: Any = askedUnanswered ? NSNull() : block(asked)
        let data: [String: Any] = [
            "viewer": ["login": viewer], "rateLimit": ["cost": 1], "yours": block(yours), "asked": askedBlock, "reviewed": block([])
        ]
        let errors: [[String: Any]] = askedUnanswered ? [["type": "FORBIDDEN", "path": ["asked"], "message": "Resource protected by organization SAML enforcement."]] : []
        return text(["data": data, "errors": errors])
    }

    static func merged(_ id: String, by actor: String) -> String {
        let node: [String: Any] = [
            "id": id, "state": "MERGED", "mergedBy": ["login": actor, "__typename": "User"], "timelineItems": ["nodes": []]
        ]
        return text(["data": ["nodes": [node]]])
    }

    static func stillOpen(_ id: String) -> String {
        text(["data": ["nodes": [["id": id, "state": "OPEN", "mergedBy": NSNull(), "timelineItems": ["nodes": []]] as [String: Any]]]])
    }

    // Access lost or the repo deleted: GitHub answers the lookup with a null node.
    static let noNode = text(["data": ["nodes": [NSNull()]]])

    private static func text(_ object: Any) -> String {
        String(decoding: (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data(), as: UTF8.self)
    }
}

@MainActor
private final class Posted {
    var notices: [PullNotice] = []
    var summaries: [Int] = []
    var asks = 0
    var allows = true
    // Runs while macOS is asked, as gh's login might change meanwhile.
    var whileAsking: () -> Void = {}

    var notifier: Notifier {
        var notifier = Notifier(requestPermission: { self.asks += 1; self.whileAsking(); return self.allows }, post: { _ in }, postUpdate: { _ in })
        notifier.postPull = { self.notices.append($0) }
        notifier.postPullSummary = { self.summaries.append($0) }
        return notifier
    }

    var titles: [String] { notices.map(\.title) }
}

@MainActor
final class PullRequestsEndToEndTests: XCTestCase {
    private var world: SandboxWorld!
    private var posted: Posted!
    private var opened: [URL] = []

    private var ready: PullAnswer { PullAnswer() }
    private var changesRequested: PullAnswer {
        var pull = PullAnswer()
        pull.decision = "CHANGES_REQUESTED"
        pull.opinions = [("dana", "CHANGES_REQUESTED")]
        pull.reviews = [("R1", "CHANGES_REQUESTED", "dana")]
        return pull
    }

    override func setUp() async throws {
        try await super.setUp()
        world = try SandboxWorld()
        posted = Posted()
        opened = []
        try world.makeOrigin("acme-web", "api")
        try world.clone("acme-web", "api", into: "Code")
        world.save(RepoSources(orgs: [OrgFolder(owner: "acme-web", folderPath: world.path("Code"), enabled: true)], other: nil))
    }

    override func tearDown() async throws {
        await world?.cleanup()
        world = nil
        posted = nil
        try await super.tearDown()
    }

    private func launched() async throws -> AppModel {
        let model = try await world.launch(openURL: { self.opened.append($0) }, notifier: posted.notifier)
        // A relaunch right after a sync doesn't sync again, so the account is read here.
        if model.githubLogin == nil { await model.checkSetup() }
        XCTAssertEqual(model.githubLogin, SandboxGitHub.login)
        return model
    }

    private var snapshotFile: URL { world.support.appendingPathComponent(PullSnapshotStore.fileName) }

    private func savedSnapshot() -> Data? {
        FileManager.default.contents(atPath: snapshotFile.path)
    }

    private func baseline(_ pulls: [PullAnswer]) async throws -> AppModel {
        try world.setPulls(PullAnswer.search(yours: pulls))
        let model = try await launched()
        await model.checkPullsNow()
        return model
    }

    func testFirstRoundIsSilentAndFillsTheBoard() async throws {
        let model = try await baseline([ready])
        XCTAssertEqual(posted.notices, [])
        XCTAssertEqual(posted.summaries, [])
        XCTAssertEqual(model.pullBoard.count, 1)
        XCTAssertEqual(model.pullBoard.groups[.readyToMerge]?.map(\.id), ["PR_1"])
        XCTAssertNotNil(model.pullsChecked)
        XCTAssertNotNil(savedSnapshot())
    }

    func testChangeAfterBaselineNotifies() async throws {
        let model = try await baseline([ready])
        try world.setPulls(PullAnswer.search(yours: [changesRequested]))
        await model.checkPullsNow()
        XCTAssertEqual(posted.titles, ["Changes requested by dana"])
        XCTAssertEqual(posted.notices.first?.body, "api #38: Keep emails out of log lines")
        XCTAssertEqual(model.pullBoard.groups[.needsYou]?.map(\.id), ["PR_1"])
    }

    func testNotifySwitchOffKeepsBoardButPostsNothing() async throws {
        let model = try await baseline([ready])
        model.setNotifiesPullRequests(false)
        try world.setPulls(PullAnswer.search(yours: [changesRequested]))
        await model.checkPullsNow()
        XCTAssertEqual(posted.notices, [])
        XCTAssertEqual(model.pullBoard.groups[.needsYou]?.map(\.id), ["PR_1"])
        XCTAssertFalse(world.defaults.bool(forKey: AppModel.Key.notifiesPullRequests))

        await model.setNotifiesPullRequests(true)?.value
        await model.checkPullsNow()
        XCTAssertEqual(posted.notices, [], "Turning notifying on doesn't replay what changed while it was off")
    }

    func testRefusedPermissionTurnsNotifyingOff() async throws {
        posted.allows = false
        let model = try await baseline([ready])
        XCTAssertEqual(posted.asks, 0, "A silent round asks nothing")
        try world.setPulls(PullAnswer.search(yours: [changesRequested]))
        await model.checkPullsNow()
        XCTAssertEqual(posted.asks, 1)
        XCTAssertEqual(posted.notices, [])
        XCTAssertFalse(model.notifiesPullRequests)
        XCTAssertTrue(model.pullNotificationsRefused)
    }

    func testWatchOffDeletesSnapshotAndMakesNoRequests() async throws {
        let model = try await baseline([ready])
        model.showMenuTab(.pullRequests)
        XCTAssertNotNil(savedSnapshot())
        model.setWatchesPullRequests(false)
        XCTAssertNil(savedSnapshot())
        XCTAssertEqual(model.pullBoard, .empty)
        XCTAssertNil(model.pullsChecked)
        XCTAssertEqual(model.menuTab, .repos)
        XCTAssertFalse(world.defaults.bool(forKey: AppModel.Key.watchesPullRequests))

        let requests = world.graphQLQueries.count
        await model.checkPullsNow()
        model.pullsIfDue(now: Date().addingTimeInterval(3600))
        await model.pullRound?.value
        XCTAssertEqual(world.graphQLQueries.count, requests)
        XCTAssertNil(savedSnapshot())
        model.showMenuTab(.pullRequests)
        XCTAssertEqual(model.menuTab, .repos)
    }

    func testTurningBackOnStartsSilent() async throws {
        let model = try await baseline([ready])
        model.setWatchesPullRequests(false)
        try world.setPulls(PullAnswer.search(yours: [changesRequested]))
        model.setWatchesPullRequests(true)
        await model.checkPullsNow()
        XCTAssertEqual(posted.notices, [])
        XCTAssertEqual(model.pullBoard.count, 1)
        XCTAssertNotNil(savedSnapshot())
    }

    func testFailedRoundChangesNothing() async throws {
        let model = try await baseline([ready])
        let board = model.pullBoard
        let checked = model.pullsChecked
        let saved = savedSnapshot()
        try world.setPulls(PullAnswer.search())
        try world.setPullOutcomes(PullAnswer.merged("PR_1", by: "dana"))
        world.setOffline(true)
        await model.checkPullsNow()
        XCTAssertEqual(world.pullOutcomeLookups, 0)
        XCTAssertEqual(posted.notices, [])
        XCTAssertEqual(savedSnapshot(), saved)
        XCTAssertEqual(model.pullBoard, board)
        XCTAssertEqual(model.pullsChecked, checked)
    }

    func testGitHubErrorChangesNothingAndWaitsTheNormalInterval() async throws {
        let model = try await baseline([ready])
        let board = model.pullBoard
        let saved = savedSnapshot()
        try world.setPulls(PullAnswer.search())
        world.setGitHubError("500")
        let now = try XCTUnwrap(model.pullClock.next)
        model.pullsIfDue(now: now)
        await model.pullRound?.value
        XCTAssertEqual(world.pullOutcomeLookups, 0)
        XCTAssertEqual(posted.notices, [])
        XCTAssertEqual(savedSnapshot(), saved)
        XCTAssertEqual(model.pullBoard, board)
        XCTAssertEqual(model.pullClock.next, now.addingTimeInterval(PullClock.interval))
    }

    func testFailedOutcomeLookupChangesNothing() async throws {
        let model = try await baseline([ready])
        let saved = savedSnapshot()
        try world.setPulls(PullAnswer.search())
        try world.setPullOutcomes("{}")
        await model.checkPullsNow()
        XCTAssertEqual(world.pullOutcomeLookups, 1)
        XCTAssertEqual(posted.notices, [])
        XCTAssertEqual(savedSnapshot(), saved)
        XCTAssertEqual(model.pullBoard.count, 1)
    }

    func testDroppedPullMergedBySomeoneElseIsLookedUpOnce() async throws {
        let model = try await baseline([ready])
        try world.setPulls(PullAnswer.search())
        try world.setPullOutcomes(PullAnswer.merged("PR_1", by: "dana"))
        await model.checkPullsNow()
        XCTAssertEqual(world.pullOutcomeLookups, 1)
        XCTAssertEqual(posted.titles, ["Merged by dana"])
        XCTAssertEqual(model.pullBoard.count, 0)

        await model.checkPullsNow()
        XCTAssertEqual(world.pullOutcomeLookups, 1, "A merged pull request is forgotten, so it isn't looked up again")
        XCTAssertEqual(posted.notices.count, 1)
    }

    func testYourOpenPRInADisabledOrgIsGoneAtOnce() async throws {
        _ = try await baseline([ready])
        try world.makeOrigin("initech", "core-api")
        world.save(RepoSources(orgs: [
            OrgFolder(owner: "acme-web", folderPath: world.path("Code"), enabled: false),
            OrgFolder(owner: "initech", folderPath: world.path("Initech"), enabled: true)
        ], other: nil))
        let model = try await launched()
        XCTAssertFalse(model.watchedOwners.contains("acme-web"))
        try world.setPullOutcomes(PullAnswer.stillOpen("PR_1"))
        await model.checkPullsNow()
        XCTAssertEqual(world.pullOutcomeLookups, 1)
        XCTAssertNil(model.pullSnapshot?.pulls["PR_1"])
        XCTAssertEqual(model.pullBoard.count, 0)
        XCTAssertEqual(posted.notices, [])

        await model.checkPullsNow()
        XCTAssertEqual(world.pullOutcomeLookups, 1)
    }

    func testYourPRWithNoNodeIsHiddenThenForgottenAfterOneLookup() async throws {
        let model = try await baseline([ready])
        try world.setPulls(PullAnswer.search())
        try world.setPullOutcomes(PullAnswer.noNode)
        let now = Date()
        await model.checkPullsNow(now: now)
        XCTAssertEqual(world.pullOutcomeLookups, 1)
        XCTAssertEqual(model.pullBoard.count, 0)
        XCTAssertNotNil(model.pullSnapshot?.pulls["PR_1"]?.missingSince)

        await model.checkPullsNow(now: now.addingTimeInterval(PullClock.interval))
        XCTAssertEqual(world.pullOutcomeLookups, 1)
        XCTAssertNotNil(model.pullSnapshot?.pulls["PR_1"])
        await model.checkPullsNow(now: now.addingTimeInterval(PullChanges.missingGrace))
        XCTAssertNil(model.pullSnapshot?.pulls["PR_1"])
        XCTAssertEqual(world.pullOutcomeLookups, 1)
        XCTAssertEqual(posted.notices, [])
    }

    func testAnUnansweredSearchDoesNotReplayItsRequests() async throws {
        let model = try await baseline([])
        try world.setPulls(PullAnswer.search(asked: [request("PR_A1", number: 1)]))
        await model.checkPullsNow()
        XCTAssertEqual(posted.titles, ["Review requested"])

        try world.setPulls(PullAnswer.search(askedUnanswered: true))
        let now = Date()
        await model.checkPullsNow(now: now)
        await model.checkPullsNow(now: now.addingTimeInterval(PullChanges.missingGrace * 2))
        XCTAssertEqual(model.pullBoard.groups[.needsYou]?.map(\.id), ["PR_A1"])

        try world.setPulls(PullAnswer.search(asked: [request("PR_A1", number: 1)]))
        await model.checkPullsNow(now: now.addingTimeInterval(PullChanges.missingGrace * 3))
        XCTAssertEqual(posted.notices.count, 1)
    }

    func testAnotherGitHubAccountIsASilentBaseline() async throws {
        let model = try await baseline([ready])
        var theirs = request("PR_L1", number: 1)
        theirs.requested = ["lee"]
        try world.setPulls(PullAnswer.search(yours: [changesRequested], asked: [theirs], viewer: "lee"))
        await model.checkPullsNow()
        XCTAssertEqual(posted.notices, [])
        XCTAssertEqual(posted.summaries, [])
        XCTAssertEqual(model.githubLogin, "lee")
        XCTAssertEqual(model.pullSnapshot?.login, "lee")
        XCTAssertEqual(model.pullSnapshot?.pulls["PR_L1"]?.state, .reviewRequested)
        XCTAssertEqual(world.pullOutcomeLookups, 0)
    }

    func testLoginChangedWhileAskingToNotifyPostsNothing() async throws {
        let model = try await baseline([ready])
        posted.whileAsking = { model.githubRejectedLogin() }
        try world.setPulls(PullAnswer.search(yours: [changesRequested]))
        await model.checkPullsNow()
        XCTAssertEqual(posted.asks, 1)
        XCTAssertEqual(posted.notices, [])
    }

    func testRateLimitWaits() async throws {
        let model = try await baseline([ready])
        let saved = savedSnapshot()
        world.setGitHubError(SandboxGitHub.rateLimitAnswer(retryAfter: 60))
        let now = try XCTUnwrap(model.pullClock.next)
        model.pullsIfDue(now: now)
        await model.pullRound?.value
        XCTAssertEqual(model.pullClock.next, now.addingTimeInterval(60))
        XCTAssertEqual(savedSnapshot(), saved)

        world.setGitHubError(SandboxGitHub.rateLimitAnswer)
        let later = now.addingTimeInterval(60)
        model.pullsIfDue(now: later)
        await model.pullRound?.value
        XCTAssertEqual(model.pullClock.next, later.addingTimeInterval(PullClock.rateLimitWait))
    }

    func testRefusedLoginUsesTheSetupNotice() async throws {
        let model = try await baseline([ready])
        world.setGitHubError("401")
        await model.checkPullsNow()
        XCTAssertNil(model.githubLogin)
        XCTAssertEqual(model.pullBoard.count, 1)
    }

    func testRoundWaitsItsInterval() async throws {
        try world.setPulls(PullAnswer.search(yours: [ready]))
        let model = try await launched()
        let now = Date()
        model.pullsIfDue(now: now)
        await model.pullRound?.value
        XCTAssertEqual(world.graphQLQueries.count, 1)
        model.pullsIfDue(now: now.addingTimeInterval(PullClock.interval - 1))
        await model.pullRound?.value
        XCTAssertEqual(world.graphQLQueries.count, 1)
        model.pullsIfDue(now: now.addingTimeInterval(PullClock.interval))
        await model.pullRound?.value
        XCTAssertEqual(world.graphQLQueries.count, 2)
    }

    func testTimerTickChecksPulls() async throws {
        try world.setPulls(PullAnswer.search(yours: [ready]))
        let model = try await launched()
        model.timerTicked(at: Date())
        await model.pullRound?.value
        XCTAssertEqual(model.pullBoard.count, 1)
    }

    func testFiveChangesPostOneSummary() async throws {
        let model = try await baseline([])
        let requests = (1...5).map { index -> PullAnswer in
            var pull = PullAnswer()
            pull.id = "PR_\(index)"
            pull.number = index
            pull.author = "dana"
            pull.decision = "REVIEW_REQUIRED"
            pull.opinions = []
            pull.requested = [SandboxGitHub.login]
            return pull
        }
        try world.setPulls(PullAnswer.search(asked: requests))
        await model.checkPullsNow()
        XCTAssertEqual(posted.notices, [])
        XCTAssertEqual(posted.summaries, [5])
        XCTAssertEqual(model.pullBoard.count, 5)
    }

    func testPausedSyncingStillChecksPulls() async throws {
        try world.setPulls(PullAnswer.search(yours: [ready]))
        let model = try await launched()
        model.pauseSyncing(.untilResumed)
        model.pullsIfDue(now: Date())
        await model.pullRound?.value
        XCTAssertEqual(model.pullBoard.count, 1)
    }

    func testAsleepOrOfflineSkips() async throws {
        try world.setPulls(PullAnswer.search(yours: [ready]))
        let model = try await launched()
        model.macWillSleep()
        model.pullsIfDue(now: Date())
        await model.pullRound?.value
        XCTAssertEqual(world.graphQLQueries.count, 0)

        let woke = Date()
        model.macDidWake(at: woke)
        let due = woke.addingTimeInterval(SyncSchedule.wakeDelay)
        world.setOffline(true)
        model.pullsIfDue(now: due)
        await model.pullRound?.value
        XCTAssertEqual(world.graphQLQueries.count, 0)

        world.setOffline(false)
        model.pullsIfDue(now: due)
        await model.pullRound?.value
        XCTAssertEqual(world.graphQLQueries.count, 1)
    }

    func testWakeWaitsBeforeAnOverdueRound() async throws {
        try world.setPulls(PullAnswer.search(yours: [ready]))
        let model = try await launched()
        let now = Date()
        model.pullsIfDue(now: now)
        await model.pullRound?.value
        let soon = now.addingTimeInterval(10)
        model.macDidWake(at: soon)
        XCTAssertEqual(model.pullClock.next, now.addingTimeInterval(PullClock.interval), "A round not yet due keeps its time")

        let woke = now.addingTimeInterval(3600)
        model.macDidWake(at: woke)
        XCTAssertEqual(model.pullClock.next, woke.addingTimeInterval(SyncSchedule.wakeDelay))
        model.timerTicked(at: woke)
        await model.pullRound?.value
        XCTAssertEqual(world.graphQLQueries.count, 1, "The wake tick itself doesn't check")
        model.pullsIfDue(now: woke.addingTimeInterval(SyncSchedule.wakeDelay))
        await model.pullRound?.value
        XCTAssertEqual(world.graphQLQueries.count, 2)
    }

    func testNetworkReturnWaitsBeforeAnOverdueRound() async throws {
        try world.setPulls(PullAnswer.search(yours: [ready]))
        let model = try await launched()
        let now = Date()
        model.pullsIfDue(now: now)
        await model.pullRound?.value
        model.noteNetworkPath(up: true, at: now.addingTimeInterval(3600))
        XCTAssertEqual(model.pullClock.next, now.addingTimeInterval(PullClock.interval), "A path that stayed up isn't a return")

        let back = now.addingTimeInterval(3600)
        model.noteNetworkPath(up: false, at: back)
        model.noteNetworkPath(up: true, at: back)
        XCTAssertEqual(model.pullClock.next, back.addingTimeInterval(SyncSchedule.wakeDelay))
    }

    func testRateLimitWaitOutlastsAWake() async throws {
        let model = try await baseline([ready])
        world.setGitHubError(SandboxGitHub.rateLimitAnswer)
        let now = try XCTUnwrap(model.pullClock.next)
        model.pullsIfDue(now: now)
        await model.pullRound?.value
        model.macDidWake(at: now.addingTimeInterval(60))
        XCTAssertEqual(model.pullClock.next, now.addingTimeInterval(PullClock.rateLimitWait))
    }

    func testSwitchedOffBeforeTheRoundStartsSendsNothing() async throws {
        try world.setPulls(PullAnswer.search(yours: [ready]))
        let model = try await launched()
        model.pullsIfDue(now: Date())
        model.setWatchesPullRequests(false)
        await model.pullRound?.value
        XCTAssertEqual(world.graphQLQueries.count, 0)
        XCTAssertNil(savedSnapshot())
        XCTAssertEqual(model.pullBoard, .empty)
    }

    func testWatchingTurnedOffAndOnDuringARoundDropsItsResult() async throws {
        let model = try await baseline([ready])
        try world.setPulls(PullAnswer.search(yours: [changesRequested]))
        world.holdGraphQL(SandboxGitHub.heldSearch)
        model.pullsIfDue(now: try XCTUnwrap(model.pullClock.next))
        await waitUntil("the search to reach GitHub") { self.world.graphQLQueries.count == 2 }
        model.setWatchesPullRequests(false)
        model.setWatchesPullRequests(true)
        world.holdGraphQL(nil)
        await model.pullRound?.value
        XCTAssertEqual(posted.notices, [])
        XCTAssertNil(model.pullSnapshot)
        XCTAssertNil(savedSnapshot())
        XCTAssertEqual(model.pullBoard, .empty)

        await model.checkPullsNow()
        XCTAssertEqual(posted.notices, [], "The next round is a silent baseline")
        XCTAssertEqual(model.pullBoard.groups[.needsYou]?.map(\.id), ["PR_1"])
    }

    func testSetAsideDuringTheSearchIsKept() async throws {
        let model = try await baseline([ready])
        let row = try XCTUnwrap(model.pullBoard.groups[.readyToMerge]?.first)
        world.holdGraphQL(SandboxGitHub.heldSearch)
        model.pullsIfDue(now: try XCTUnwrap(model.pullClock.next))
        await waitUntil("the search to reach GitHub") { self.world.graphQLQueries.count == 2 }
        model.setAside(row)
        world.holdGraphQL(nil)
        await model.pullRound?.value
        XCTAssertEqual(model.pullBoard.groups[.setAside]?.map(\.id), ["PR_1"])
        XCTAssertEqual(model.pullSnapshot?.setAside.keys.sorted(), ["PR_1"])
    }

    func testSetAsideDuringTheOutcomeLookupIsKept() async throws {
        var dropped = PullAnswer()
        dropped.id = "PR_2"
        dropped.number = 39
        let model = try await baseline([ready, dropped])
        let row = try XCTUnwrap(model.pullBoard.groups[.readyToMerge]?.first { $0.id == "PR_1" })
        try world.setPulls(PullAnswer.search(yours: [ready]))
        try world.setPullOutcomes(PullAnswer.merged("PR_2", by: "dana"))
        world.holdGraphQL(SandboxGitHub.heldOutcomes)
        model.pullsIfDue(now: try XCTUnwrap(model.pullClock.next))
        await waitUntil("the outcome lookup to reach GitHub") { self.world.pullOutcomeLookups == 1 }
        model.setAside(row)
        world.holdGraphQL(nil)
        await model.pullRound?.value
        XCTAssertEqual(posted.titles, ["Merged by dana"])
        XCTAssertEqual(model.pullBoard.groups[.setAside]?.map(\.id), ["PR_1"])
        XCTAssertEqual(model.pullSnapshot?.setAside.keys.sorted(), ["PR_1"])
        XCTAssertNil(model.pullSnapshot?.pulls["PR_2"])
    }

    func testSetAsideIsSaved() async throws {
        var model = try await baseline([ready])
        let row = try XCTUnwrap(model.pullBoard.groups[.readyToMerge]?.first)
        model.setAside(row)
        XCTAssertEqual(model.pullBoard.groups[.setAside]?.map(\.id), ["PR_1"])
        XCTAssertEqual(model.pullBoard.count, 0)

        model = try await launched()
        await model.checkPullsNow()
        XCTAssertEqual(model.pullBoard.groups[.setAside]?.map(\.id), ["PR_1"])

        model.bringBack(row.id)
        XCTAssertEqual(model.pullBoard.groups[.readyToMerge]?.map(\.id), ["PR_1"])
        model = try await launched()
        await model.checkPullsNow()
        XCTAssertEqual(model.pullBoard.groups[.readyToMerge]?.map(\.id), ["PR_1"])
    }

    func testOpenPullOpensOnlyWebLinks() async throws {
        let model = try await baseline([ready])
        let row = try XCTUnwrap(model.pullBoard.groups[.readyToMerge]?.first)
        model.openPull(row)
        XCTAssertEqual(opened, [URL(string: "https://github.com/acme-web/api/pull/38")!])

        let file = PullRow(
            id: row.id, repo: row.repo, number: row.number, title: row.title, url: URL(fileURLWithPath: "/etc/hosts"), state: row.state,
            author: row.author, lastActivity: row.lastActivity, updated: row.updated
        )
        model.openPull(file)
        XCTAssertEqual(opened.count, 1)
    }

    func testWatchedOwnersAreSyncedOrgsAndKnownRepoOwners() async throws {
        try world.makePersonalRepo("Lee", "docs-site", in: "Other")
        world.save(RepoSources(
            orgs: [
                OrgFolder(owner: "acme-web", folderPath: world.path("Code"), enabled: true),
                OrgFolder(owner: "Paused-Org", folderPath: world.path("Paused"), enabled: false)
            ],
            other: OtherRepos(enabled: true, folderPath: world.path("Other"))
        ))
        let model = try await launched()
        XCTAssertEqual(model.watchedOwners, ["acme-web", "lee"])
    }

    func testCostIsLoggedOncePerLaunch() async throws {
        let model = try await baseline([ready])
        await model.checkPullsNow()
        let log = try String(contentsOf: model.logURL, encoding: .utf8)
        let lines = log.split(separator: "\n").filter { $0.contains("Pull requests: one check costs") }
        XCTAssertEqual(lines.count, 1)
        XCTAssertFalse(log.contains("Keep emails out of log lines"))
    }

    private func request(_ id: String, number: Int, owner: String = "acme-web", repo: String = "api") -> PullAnswer {
        var pull = PullAnswer()
        pull.id = id
        pull.number = number
        pull.owner = owner
        pull.repo = repo
        pull.author = "dana"
        pull.decision = "REVIEW_REQUIRED"
        pull.opinions = []
        pull.requested = [SandboxGitHub.login]
        return pull
    }

    func testNoChecksWhileSetupIsOpen() async throws {
        try world.setPulls(PullAnswer.search(yours: [ready]))
        let model = try await launched()
        model.setOnboardingOpen(true)
        await model.checkPullsNow()
        model.pullsIfDue(now: Date())
        await model.pullRound?.value
        XCTAssertEqual(world.graphQLQueries.count, 0)
        XCTAssertNil(savedSnapshot())
    }

    func testNoWatchedOwnersSkipsTheRoundAtTheNormalInterval() async throws {
        world.save(RepoSources(orgs: [OrgFolder(owner: "acme-web", folderPath: world.path("Code"), enabled: false)], other: nil))
        try world.setPulls(PullAnswer.search(yours: [ready]))
        let model = try await launched()
        XCTAssertEqual(model.watchedOwners, [])
        let now = Date()
        model.pullsIfDue(now: now)
        await model.pullRound?.value
        XCTAssertEqual(world.graphQLQueries.count, 0)
        XCTAssertNil(savedSnapshot())
        XCTAssertNil(model.pullSnapshot)
        XCTAssertEqual(model.pullClock.next, now.addingTimeInterval(PullClock.interval))
    }

    func testANewlyEnabledOrgIsTakenInSilently() async throws {
        _ = try await baseline([ready])
        try world.makeOrigin("initech", "core-api")
        world.save(RepoSources(orgs: [
            OrgFolder(owner: "acme-web", folderPath: world.path("Code"), enabled: true),
            OrgFolder(owner: "initech", folderPath: world.path("Initech"), enabled: true)
        ], other: nil))
        let model = try await launched()
        XCTAssertEqual(model.watchedOwners, ["acme-web", "initech"])
        let fromNewOrg = (1...4).map { request("PR_I\($0)", number: $0, owner: "initech", repo: "core-api") }
        try world.setPulls(PullAnswer.search(yours: [ready], asked: fromNewOrg))
        await model.checkPullsNow()
        XCTAssertEqual(posted.notices, [])
        XCTAssertEqual(posted.summaries, [])
        XCTAssertEqual(model.pullBoard.groups[.needsYou]?.count, 4)

        try world.setPulls(PullAnswer.search(yours: [ready], asked: fromNewOrg + [request("PR_A9", number: 9)]))
        await model.checkPullsNow()
        XCTAssertEqual(posted.titles, ["Review requested"], "A new request in an org already watched still notifies")
    }

    func testPreviewModeNeverChecks() async throws {
        let model = AppModel(mode: .preview)
        model.pullsIfDue(now: Date())
        await model.pullRound?.value
        await model.checkPullsNow()
        XCTAssertNil(model.pullsChecked)
        XCTAssertEqual(model.pullBoard, .empty)
    }
}
