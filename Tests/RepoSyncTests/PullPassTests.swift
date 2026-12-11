import XCTest
@testable import RepoSync

@MainActor
final class PullPassTests: XCTestCase {
    private func repos(_ count: Int) -> [RepoRef] {
        (0..<count).map { RepoRef(name: "repo-\($0)", url: URL(fileURLWithPath: "/code/repo-\($0)"), owner: "acme-web", folder: "/code") }
    }

    private let unreachable = SyncResult(outcome: .failed(reason: SyncEngine.unreachableReason), commits: [])
    private let current = SyncResult(outcome: .current, commits: [])

    func testEveryRepoIsTriedWhileGitHubAnswers() async {
        let pass = await Puller.run(repos(20), sync: { _ in SyncResult(outcome: .current, commits: []) }, networkUp: { true }, connectionLost: { _ in true })

        XCTAssertEqual(pass.results.count, 20)
        XCTAssertFalse(pass.isCutShort)
    }

    func testStopsTryingOnceGitHubStopsAnswering() async {
        let targets = repos(40)
        let unreachable = unreachable
        let pass = await Puller.run(targets, sync: { _ in unreachable }, networkUp: { true }, connectionLost: { _ in true })

        XCTAssertTrue(pass.lostConnection)
        // The first wave was already in flight; nothing after the limit was started.
        XCTAssertLessThanOrEqual(pass.results.count, Puller.unreachableLimit + Puller.concurrency)
        XCTAssertLessThan(pass.results.count, targets.count)
    }

    // A few repos with a dead remote fail the same way a lost connection does.
    func testReposUnreachableOnTheirOwnDoNotStopThePass() async {
        let targets = repos(40)
        let dead = Set(targets.prefix(7))
        let unreachable = unreachable
        let current = current
        var checks = 0
        let pass = await Puller.run(
            targets, sync: { dead.contains($0) ? unreachable : current }, networkUp: { true },
            connectionLost: { _ in checks += 1; return false }
        )

        XCTAssertFalse(pass.lostConnection)
        XCTAssertEqual(pass.results.count, targets.count)
        XCTAssertEqual(checks, 1)
        XCTAssertNotNil(pass.lastReached)
    }

    func testANetworkThatIsDownStopsAtTheFirstUnreachableRepo() async {
        let unreachable = unreachable
        let pass = await Puller.run(repos(40), sync: { _ in unreachable }, networkUp: { false }, connectionLost: { _ in false })

        XCTAssertTrue(pass.lostConnection)
        XCTAssertLessThanOrEqual(pass.results.count, Puller.concurrency)
    }

    func testScatteredUnreachableReposDoNotStopThePass() async {
        let targets = repos(40)
        let flaky = Set(targets.enumerated().filter { $0.offset % 4 == 0 }.map(\.element))
        let unreachable = unreachable
        let current = current
        let pass = await Puller.run(targets, sync: { flaky.contains($0) ? unreachable : current }, networkUp: { true }, connectionLost: { _ in true })

        XCTAssertFalse(pass.lostConnection)
        XCTAssertEqual(pass.results.count, targets.count)
    }

    func testACutShortRunDropsWhatCouldNotReachGitHub() {
        let targets = repos(3)
        var pass = PullPass()
        pass.results = [
            (targets[0], current), (targets[1], unreachable), (targets[2], SyncResult(outcome: .failed(reason: "Couldn't read main"), commits: []))
        ]
        pass.lostConnection = true

        let verdict = PullVerdict.make(pass, of: 10, slept: false)

        XCTAssertEqual(verdict.counted.map(\.repo), [targets[0], targets[2]])
        XCTAssertTrue(verdict.lostConnection)
        XCTAssertFalse(verdict.slept)
    }

    func testAFullRunCountsEveryResult() {
        let targets = repos(2)
        var pass = PullPass()
        pass.results = [(targets[0], current), (targets[1], unreachable)]

        let verdict = PullVerdict.make(pass, of: 2, slept: false)

        XCTAssertEqual(verdict.counted.count, 2)
        XCTAssertFalse(verdict.isCutShort)
    }

    func testSleepIsTheReasonWhenTheMacSlept() {
        var pass = PullPass()
        pass.results = [(repos(1)[0], unreachable)]
        pass.lostConnection = true

        let verdict = PullVerdict.make(pass, of: 1, slept: true)

        XCTAssertTrue(verdict.slept)
        XCTAssertFalse(verdict.lostConnection)
        XCTAssertTrue(verdict.counted.isEmpty)
    }

    func testASleepThatCostNothingLeavesAFullRun() {
        let targets = repos(2)
        var pass = PullPass()
        pass.results = [(targets[0], current), (targets[1], current)]
        pass.cancelled = true

        let verdict = PullVerdict.make(pass, of: 2, slept: true)

        XCTAssertFalse(verdict.isCutShort)
        XCTAssertEqual(verdict.counted.count, 2)
        XCTAssertTrue(PullVerdict.make(pass, of: 3, slept: true).slept)
    }

    func testAwakeClockTellsASleepFromASlowRun() {
        let started = Date(timeIntervalSince1970: 1_000_000)
        let clock = AwakeClock(started: started, startedAwake: 500)

        XCTAssertFalse(clock.slept(now: started.addingTimeInterval(600), awake: 1_100))
        XCTAssertFalse(clock.slept(now: started.addingTimeInterval(600), awake: 1_096))
        XCTAssertTrue(clock.slept(now: started.addingTimeInterval(600), awake: 520))
    }

    func testGitWordingForADroppedConnectionIsANetworkFailure() {
        let dropped = [
            "fatal: unable to access 'https://github.com/acme-web/api.git/': SSL connection timeout",
            "fatal: unable to access 'https://github.com/acme-web/api.git/': Resolving timed out after 300000 milliseconds",
            "fatal: unable to access 'https://github.com/acme-web/api.git/': Error in the HTTP2 framing layer",
            "fatal: unable to access 'https://github.com/acme-web/api.git/': Recv failure: Can't assign requested address",
            "fatal: unable to access 'https://github.com/acme-web/api.git/': Send failure: Broken pipe",
            "error: RPC failed; curl 92 HTTP/2 stream 5 was not closed cleanly: CANCEL (err 8)",
            "error: RPC failed; curl 56 Recv failure: Can't assign requested address",
            "fatal: unable to access 'https://github.com/acme-web/api.git/': Could not resolve host: github.com"
        ]
        for stderr in dropped {
            let result = CommandResult(status: 128, stdout: "", stderr: stderr, timedOut: false)
            XCTAssertEqual(SyncEngine.classify(result), .network, stderr)
        }
    }

    func testARefusalIsStillARefusal() {
        let refused = [
            "remote: Repository not found.\nfatal: repository 'https://github.com/acme-web/api.git/' not found",
            "fatal: could not read Username for 'https://github.com': terminal prompts disabled",
            "error: RPC failed; HTTP 403 curl 22 The requested URL returned error: 403"
        ]
        for stderr in refused {
            let result = CommandResult(status: 128, stdout: "", stderr: stderr, timedOut: false)
            XCTAssertEqual(SyncEngine.classify(result), .auth, stderr)
        }
        let other = CommandResult(status: 128, stdout: "", stderr: "fatal: cannot lock ref 'refs/remotes/origin/main'", timedOut: false)
        XCTAssertEqual(SyncEngine.classify(other), .other)
    }

    func testAStoppedFetchCountsAsNotReachingGitHub() {
        let stopped = CommandResult(status: 15, stdout: "", stderr: "", timedOut: false, stopped: true)
        XCTAssertEqual(SyncEngine.classify(stopped), .network)
    }
}
