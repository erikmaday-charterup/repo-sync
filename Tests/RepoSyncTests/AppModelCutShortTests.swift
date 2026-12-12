import XCTest
@testable import RepoSync

// A sync that loses GitHub partway, or that the Mac sleeps through, says nothing about the repos it couldn't reach.
@MainActor
final class AppModelCutShortTests: XCTestCase {
    private var world: SandboxWorld!
    private let script = SyncScript()

    override func setUp() async throws {
        try await super.setUp()
        world = try SandboxWorld()
    }

    override func tearDown() async throws {
        await world?.cleanup()
        world = nil
        try await super.tearDown()
    }

    private func launched(
        repos count: Int = 12, notifier: Notifier = .silent, isDisplayAwake: @escaping () -> Bool = { true }
    ) async throws -> AppModel {
        for index in 0..<count {
            try world.makeOrigin("acme-web", "repo-\(index)")
            try world.clone("acme-web", "repo-\(index)", into: "Code")
        }
        world.save(RepoSources(orgs: [OrgFolder(owner: "acme-web", folderPath: world.path("Code"), enabled: true)], other: nil))
        let script = script
        let model = try await world.launch(
            syncRepo: { await script.result(for: $0) }, probeAccess: { _ in script.probe() }, awakeTime: { script.awakeTime() },
            isDisplayAwake: isDisplayAwake, notifier: notifier
        )
        XCTAssertEqual(model.statuses.count, count)
        XCTAssertFalse(model.hasFailure)
        return model
    }

    private func sync(_ model: AppModel) async {
        model.syncNow(trigger: .schedule)
        await world.settle(model)
    }

    func testLosingGitHubPartwayIsQuietAndKeepsWhatTheLastSyncSaid() async throws {
        let model = try await launched(repos: 20)
        let synced = model.lastSync
        script.set { _ in .failed(reason: SyncEngine.unreachableReason) }
        script.gitHubAnswers(false)

        await sync(model)

        XCTAssertFalse(model.statuses.contains { $0.outcome.isFailed })
        XCTAssertEqual(model.statuses.count, 20)
        XCTAssertEqual(model.access, .unreachable(detail: SyncEngine.unreachableReason))
        XCTAssertEqual(model.lastSync, synced)
        XCTAssertEqual(model.history.first?.stopped, AppModel.StopReason.unreachable)
        XCTAssertEqual(model.schedule.lastOutcome, .unreachable)
        XCTAssertNil(model.menuBadge)
        // The repos left when the connection was found lost were never started.
        XCTAssertLessThan(script.calls, 20)
    }

    func testReposCheckedBeforeTheConnectionDroppedAreKeptAndItIsNotAFailureToReachGitHub() async throws {
        let model = try await launched()
        script.set { $0.name == "repo-0" ? .pulled(commits: 2) : .failed(reason: SyncEngine.unreachableReason) }
        script.gitHubAnswers(false)

        await sync(model)

        XCTAssertEqual(model.statuses.first { $0.name == "repo-0" }?.outcome, .pulled(commits: 2))
        XCTAssertFalse(model.statuses.contains { $0.outcome.isFailed })
        XCTAssertEqual(model.history.first?.pulled.map(\.name), ["repo-0"])
        XCTAssertEqual(model.history.first?.failed, [])
        XCTAssertEqual(model.access, .working)
        XCTAssertEqual(model.schedule.lastOutcome, .offline)
        XCTAssertFalse(model.schedule.reachFailing)
    }

    // On their own a few dead remotes look like a lost connection; asking GitHub about a repo that works tells them apart.
    func testReposWithADeadRemoteAreListedWhileGitHubAnswers() async throws {
        let model = try await launched()
        let dead: Set<String> = ["repo-0", "repo-1", "repo-10", "repo-11", "repo-2", "repo-3"]
        script.set { dead.contains($0.name) ? .failed(reason: SyncEngine.unreachableReason) : .current }

        await sync(model)
        await sync(model)

        XCTAssertEqual(Set(model.needsAttention.map(\.name)), dead)
        XCTAssertEqual(model.access, .working)
        XCTAssertEqual(model.schedule.lastOutcome, .reached)
        XCTAssertGreaterThan(script.probes, 0)
    }

    func testReposASyncNeverGotToGoFirstInTheNext() async throws {
        let model = try await launched(repos: 20)
        script.set { ["repo-0", "repo-1"].contains($0.name) ? .current : .failed(reason: SyncEngine.unreachableReason) }
        script.gitHubAnswers(false)
        await sync(model)
        let unjudged = model.unjudgedPaths
        XCTAssertFalse(unjudged.isEmpty)

        script.set { _ in .current }
        script.gitHubAnswers(true)
        await sync(model)

        XCTAssertTrue(unjudged.contains(RepoPaths.key(try XCTUnwrap(script.order.first).url.path)))
        XCTAssertEqual(model.unjudgedPaths, [])
    }

    func testAFailureFirstSeenInARunThatWasCutShortIsAnnounced() async throws {
        var posted: [FailureNotice] = []
        let model = try await launched(notifier: Notifier(requestPermission: { true }, post: { posted.append($0) }, postUpdate: { _ in }))
        await model.setNotifiesFailures(true)?.value
        script.set { repo in
            switch repo.name {
            case "repo-0": return .current
            case "repo-1": return .failed(reason: "Couldn't compare main with GitHub")
            default: return .failed(reason: SyncEngine.unreachableReason)
            }
        }
        script.gitHubAnswers(false)

        await sync(model)

        XCTAssertEqual(posted.map(\.body), ["repo-1 stopped syncing: Couldn't compare main with GitHub"])
    }

    func testASyncTheMacSleptThroughIsQuietAndTriesAgain() async throws {
        let model = try await launched()
        script.set { ["repo-3", "repo-7"].contains($0.name) ? .failed(reason: SyncEngine.unreachableReason) : .current }
        script.sleepsDuringNextRun()

        await sync(model)

        XCTAssertFalse(model.statuses.contains { $0.outcome.isFailed })
        XCTAssertEqual(model.access, .working)
        // History has only the ten repos it got to.
        XCTAssertEqual(model.history.first?.repoCount, 10)
        XCTAssertEqual(model.history.first?.failed, [])
        XCTAssertNil(model.history.first?.stopped)
        XCTAssertEqual(model.schedule.lastOutcome, .offline)
        XCTAssertNil(model.menuBadge)
    }

    func testARepoThatCouldNotReachGitHubGetsOneMoreTry() async throws {
        let model = try await launched()
        script.set { repo in repo.name == "repo-5" && self.script.calls(for: repo) == 1 ? .failed(reason: SyncEngine.unreachableReason) : .current }

        await sync(model)

        XCTAssertFalse(model.hasFailure)
        XCTAssertEqual(script.calls(for: "repo-5"), 2)
        XCTAssertEqual(model.schedule.lastOutcome, .reached)
    }

    func testARepoThatStillCannotReachGitHubIsListed() async throws {
        let model = try await launched()
        script.set { $0.name == "repo-5" ? .failed(reason: SyncEngine.unreachableReason) : .current }

        await sync(model)

        XCTAssertEqual(model.needsAttention.map(\.name), ["repo-5"])
        XCTAssertEqual(model.access, .working)
    }

    func testAFailureKeepsTheDayItBeganUntilItClears() async throws {
        let model = try await launched()
        script.set { $0.name == "repo-2" ? .failed(reason: "Couldn't compare main with GitHub") : .current }

        await sync(model)
        let began = try XCTUnwrap(model.statuses.first { $0.name == "repo-2" }?.failingSince)
        await sync(model)

        XCTAssertEqual(model.statuses.first { $0.name == "repo-2" }?.failingSince, began)
        XCTAssertNil(model.statuses.first { $0.name == "repo-1" }?.failingSince)

        script.set { _ in .current }
        await sync(model)
        XCTAssertNil(model.statuses.first { $0.name == "repo-2" }?.failingSince)
    }

    func testANewFailureIsAnnouncedOnceAndOnlyWhenAskedFor() async throws {
        var posted: [FailureNotice] = []
        let model = try await launched(notifier: Notifier(requestPermission: { true }, post: { posted.append($0) }, postUpdate: { _ in }))
        script.set { $0.name == "repo-2" ? .failed(reason: "Couldn't compare main with GitHub") : .current }

        await sync(model)
        XCTAssertEqual(posted, [])

        script.set { _ in .current }
        await sync(model)
        await model.setNotifiesFailures(true)?.value
        script.set { $0.name == "repo-2" ? .failed(reason: "Couldn't compare main with GitHub") : .current }
        await sync(model)
        await sync(model)

        XCTAssertEqual(posted.map(\.body), ["repo-2 stopped syncing: Couldn't compare main with GitHub"])
    }

    func testNotificationsTurnBackOffWhenMacOSRefuses() async throws {
        let model = try await launched(repos: 1, notifier: Notifier(requestPermission: { false }, post: { _ in }, postUpdate: { _ in }))

        await model.setNotifiesFailures(true)?.value

        XCTAssertFalse(model.notifiesFailures)
        XCTAssertTrue(model.notificationsRefused)
    }

    // A dark wake runs timers for a few seconds with the display off; a sync started then is cut off by the sleep that follows.
    func testADarkWakeDoesNotStartASync() async throws {
        var displayAwake = false
        let model = try await launched(repos: 1, isDisplayAwake: { displayAwake })
        let due = try XCTUnwrap(model.nextSync).addingTimeInterval(60)

        model.timerTicked(at: due.addingTimeInterval(-10 * 60))
        model.timerTicked(at: due)
        XCTAssertTrue(model.schedule.isAsleep)
        model.timerTicked(at: due.addingTimeInterval(30))
        XCTAssertFalse(model.isSyncing)

        displayAwake = true
        let woke = due.addingTimeInterval(20 * 60)
        model.timerTicked(at: woke)
        XCTAssertFalse(model.schedule.isAsleep)
        model.timerTicked(at: woke.addingTimeInterval(SyncSchedule.wakeDelay))
        XCTAssertTrue(model.isSyncing)
        await world.settle(model)
    }

    // A Mac kept awake with its display off still syncs.
    func testAwakeWithTheDisplayOffHoldsSyncsOnlySoLong() async throws {
        let model = try await launched(repos: 1, isDisplayAwake: { false })
        let woke = try XCTUnwrap(model.nextSync).addingTimeInterval(60)

        model.timerTicked(at: woke.addingTimeInterval(-10 * 60))
        model.timerTicked(at: woke)
        var now = woke
        while now.timeIntervalSince(woke) < AppModel.darkWakeLimit - AppModel.tickInterval {
            now = now.addingTimeInterval(AppModel.tickInterval)
            model.timerTicked(at: now)
            XCTAssertTrue(model.schedule.isAsleep)
        }
        model.timerTicked(at: now.addingTimeInterval(AppModel.tickInterval))
        XCTAssertFalse(model.schedule.isAsleep)
        await world.settle(model)
    }

    func testASyncCutShortBySleepStillWaitsForTheNetworkAfterTheWake() async throws {
        let model = try await launched()
        script.set { ["repo-3", "repo-7"].contains($0.name) ? .failed(reason: SyncEngine.unreachableReason) : .current }
        script.sleepsDuringNextRun()

        await sync(model)

        let now = Date()
        XCTAssertGreaterThan(model.schedule.next(lastSync: model.lastSync, interval: 3_600, now: now), now)
    }

    func testATickBetweenTheSleepNoticeAndTheSleepIsNotAWake() async throws {
        let model = try await launched(repos: 1)
        let start = Date()

        model.timerTicked(at: start)
        model.macWillSleep(at: start.addingTimeInterval(10))
        model.timerTicked(at: start.addingTimeInterval(30))
        XCTAssertTrue(model.schedule.isAsleep)

        // Still awake long after the notice, so the sleep never happened.
        model.timerTicked(at: start.addingTimeInterval(60))
        model.timerTicked(at: start.addingTimeInterval(90))
        model.timerTicked(at: start.addingTimeInterval(120))
        XCTAssertFalse(model.schedule.isAsleep)
        await world.settle(model)
    }

    func testGoingToSleepEndsThePullsInFlight() async throws {
        let model = try await launched()
        let gate = Gate()
        script.set { _ in .current }
        script.hold(gate)

        model.syncNow(trigger: .schedule)
        await script.waitForCalls(1)
        model.macWillSleep()
        gate.open()
        await world.settle(model)

        // Only the pulls already started ran; the four left never did.
        XCTAssertEqual(script.calls, Puller.concurrency)
        XCTAssertEqual(model.schedule.lastOutcome, .offline)
        XCTAssertFalse(model.hasFailure)
    }
}

// What each repo's sync answers, and how many times it was asked. The launch's own sync finds every repo current.
final class SyncScript: @unchecked Sendable {
    private let lock = NSLock()
    private var outcome: (RepoRef) -> RepoOutcome = { _ in .current }
    private var counts: [String: Int] = [:]
    private var awakeReadings = 0
    private var sleeps = false
    private var gate: Gate?
    private var answers = true
    private var probed = 0
    private var asked: [RepoRef] = []

    var calls: Int { lock.withLock { counts.values.reduce(0, +) } }
    var probes: Int { lock.withLock { probed } }
    // The repos in the order their syncs started.
    var order: [RepoRef] { lock.withLock { asked } }

    func gitHubAnswers(_ answers: Bool) {
        lock.withLock { self.answers = answers }
    }

    func probe() -> AccessState {
        lock.withLock {
            probed += 1
            return answers ? .working : .unreachable(detail: SyncEngine.unreachableReason)
        }
    }

    func calls(for repo: RepoRef) -> Int { calls(for: repo.name) }
    func calls(for name: String) -> Int { lock.withLock { counts[name] ?? 0 } }

    // Counts start again, so a test reads only what its own syncs asked.
    func set(_ outcome: @escaping (RepoRef) -> RepoOutcome) {
        lock.withLock {
            self.outcome = outcome
            counts = [:]
            asked = []
        }
    }

    func hold(_ gate: Gate) {
        lock.withLock { self.gate = gate }
    }

    // The awake clock stands still for the next run while the wall clock doesn't, as it does across a sleep.
    func sleepsDuringNextRun() {
        lock.withLock {
            sleeps = true
            awakeReadings = 0
        }
    }

    func awakeTime() -> TimeInterval {
        lock.withLock {
            guard sleeps else { return ProcessInfo.processInfo.systemUptime }
            awakeReadings += 1
            // The second reading of a run is its end: an hour behind the wall clock.
            return awakeReadings == 1 ? 10_000 : 10_000 - 3_600
        }
    }

    func result(for repo: RepoRef) async -> SyncResult {
        let (answer, gate) = lock.withLock { () -> ((RepoRef) -> RepoOutcome, Gate?) in
            counts[repo.name, default: 0] += 1
            asked.append(repo)
            return (outcome, self.gate)
        }
        await gate?.wait()
        if Task.isCancelled { return SyncResult(outcome: .failed(reason: SyncEngine.unreachableReason), commits: []) }
        return SyncResult(outcome: answer(repo), commits: [])
    }

    func waitForCalls(_ count: Int) async {
        while calls < count { await Task.yield() }
    }
}

// Holds every sync that reaches it until opened.
final class Gate: @unchecked Sendable {
    private let lock = NSLock()
    private var isOpen = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        await withCheckedContinuation { continuation in
            let resume = lock.withLock { () -> Bool in
                if isOpen { return true }
                waiting.append(continuation)
                return false
            }
            if resume { continuation.resume() }
        }
    }

    func open() {
        let resumed = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            isOpen = true
            defer { waiting = [] }
            return waiting
        }
        resumed.forEach { $0.resume() }
    }
}
