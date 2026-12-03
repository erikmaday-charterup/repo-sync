import XCTest
@testable import RepoSync

final class ClonerTests: XCTestCase {
    private var sandbox: TestRepos!

    override func setUpWithError() throws {
        sandbox = try TestRepos.makeSandbox()
    }

    override func tearDown() {
        sandbox.cleanup()
    }

    private func repo(_ name: String) -> GitHubRepo {
        GitHubRepo(
            name: name,
            cloneURL: URL(string: "https://github.com/test-org/\(name).git")!,
            sizeKB: 1,
            archived: false,
            owner: "test-org"
        )
    }

    private func partialCloneFolder(_ name: String) -> URL {
        sandbox.folder.appendingPathComponent(".\(name).reposync-cloning")
    }

    func testClonesIntoEmptyFolder() async throws {
        try sandbox.makeRemote("x", commits: 2)

        let outcome = await Cloner.clone(repo("x"), into: sandbox.folder)

        XCTAssertEqual(outcome, .cloned)
        let cloned = sandbox.folder.appendingPathComponent("x")
        XCTAssertEqual(try sandbox.git(["config", "--get", "remote.origin.url"], in: cloned), "https://github.com/test-org/x.git")
        XCTAssertEqual(try sandbox.git(["branch", "--show-current"], in: cloned), "main")
        XCTAssertFalse(FileManager.default.fileExists(atPath: partialCloneFolder("x").path))
    }

    func testASuccessfulCloneIsKeptWhenAStrayHookChildHoldsItsOutput() async throws {
        try sandbox.makeRemote("x", commits: 2)
        let pidFile = sandbox.root.appendingPathComponent("hook-stray-pid")
        addTeardownBlock {
            if let text = try? String(contentsOf: pidFile, encoding: .utf8), let pid = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)) {
                kill(pid, SIGKILL)
            }
        }
        let template = sandbox.root.appendingPathComponent("stray-template", isDirectory: true)
        let hooks = template.appendingPathComponent("hooks", isDirectory: true)
        try FileManager.default.createDirectory(at: hooks, withIntermediateDirectories: true)
        let hook = hooks.appendingPathComponent("post-checkout")
        try ("#!/bin/sh\n" + GitEnvironmentTests.strayChildScript(pidFile: pidFile) + "\nexit 0\n").write(to: hook, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook.path)
        let previous = Git.environment
        Git.environment = SlowClones.environment(previous, template: template)
        defer { Git.environment = previous }

        let outcome = await Cloner.clone(repo("x"), into: sandbox.folder)

        XCTAssertEqual(outcome, .cloned)
        XCTAssertTrue(FileManager.default.fileExists(atPath: sandbox.folder.appendingPathComponent("x/.git").path))
    }

    func testExistingGitRepoIsLeftAlone() async throws {
        try sandbox.makeRemote("x", commits: 1)
        let existing = try sandbox.clone("x")
        let headBefore = try sandbox.git(["rev-parse", "HEAD"], in: existing)
        try sandbox.advance("x", by: 2)

        let outcome = await Cloner.clone(repo("x"), into: sandbox.folder)

        XCTAssertEqual(outcome, .alreadyExists)
        XCTAssertEqual(try sandbox.git(["rev-parse", "HEAD"], in: existing), headBefore)
    }

    func testExistingNonGitFolderIsLeftAlone() async throws {
        try sandbox.makeRemote("x", commits: 1)
        let existing = sandbox.folder.appendingPathComponent("x")
        try FileManager.default.createDirectory(at: existing, withIntermediateDirectories: true)
        try "mine".write(to: existing.appendingPathComponent("notes.txt"), atomically: true, encoding: .utf8)

        let outcome = await Cloner.clone(repo("x"), into: sandbox.folder)

        XCTAssertEqual(outcome, .alreadyExists)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: existing.path), ["notes.txt"])
    }

    func testExistingFileWithTheNameIsLeftAlone() async throws {
        try sandbox.makeRemote("x", commits: 1)
        let existing = sandbox.folder.appendingPathComponent("x")
        try "mine".write(to: existing, atomically: true, encoding: .utf8)

        let outcome = await Cloner.clone(repo("x"), into: sandbox.folder)

        XCTAssertEqual(outcome, .alreadyExists)
        XCTAssertEqual(try String(contentsOf: existing, encoding: .utf8), "mine")
    }

    func testLeftoverPartialCloneIsReplaced() async throws {
        try sandbox.makeRemote("x", commits: 1)
        let leftover = partialCloneFolder("x")
        try FileManager.default.createDirectory(at: leftover, withIntermediateDirectories: true)
        try "junk".write(to: leftover.appendingPathComponent("junk"), atomically: true, encoding: .utf8)

        let outcome = await Cloner.clone(repo("x"), into: sandbox.folder)

        XCTAssertEqual(outcome, .cloned)
        XCTAssertFalse(FileManager.default.fileExists(atPath: leftover.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: sandbox.folder.appendingPathComponent("x/.git").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: sandbox.folder.appendingPathComponent("x/junk").path))
    }

    func testFailedCloneLeavesNothing() async throws {
        let outcome = await Cloner.clone(repo("missing"), into: sandbox.folder)

        guard case .failed(let reason) = outcome else { return XCTFail("expected failure, got \(outcome)") }
        XCTAssertTrue(reason.contains("missing.git"), reason)
        XCTAssertFalse(FileManager.default.fileExists(atPath: sandbox.folder.appendingPathComponent("missing").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: partialCloneFolder("missing").path))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: sandbox.folder.path), [])
    }

    // A real clone held in its post-checkout hook, so the folder is fully written when Stop kills git.
    func testAStoppedCloneKillsOnlyItsGitAndLeavesNoFolder() async throws {
        try sandbox.makeRemote("slow-x", commits: 3)
        let template = try SlowClones.makeTemplate(in: sandbox.root, marker: "slow-")
        Git.environment = SlowClones.environment(Git.environment, template: template)
        let partial = partialCloneFolder("slow-x")
        let started = partial.appendingPathComponent(SlowClones.startedMarker)

        let clone = Task { await Cloner.clone(repo("slow-x"), into: sandbox.folder) }
        await waitUntil("the clone to reach its hook") { FileManager.default.fileExists(atPath: started.path) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: partial.appendingPathComponent(".git").path))
        let pids = SlowClones.pids(in: partial)
        XCTAssertEqual(pids.count, 2)
        clone.cancel()
        let outcome = await clone.value

        XCTAssertEqual(outcome, .stopped)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: sandbox.folder.path), [])
        // Nothing git started is left to write into the folder after it's gone.
        await waitUntil("the hook and its sleep to end after the stop") { pids.allSatisfy(SlowClones.isGone) }
    }

    // A hook that ignores SIGTERM would otherwise hold the stop for its whole sleep.
    func testAStopEndsAHookThatIgnoresTermWithinAFewSeconds() async throws {
        try sandbox.makeRemote("slow-x", commits: 1)
        let template = try SlowClones.makeTemplate(in: sandbox.root, marker: "slow-", ignoringTerm: true, sleepSeconds: 300)
        Git.environment = SlowClones.environment(Git.environment, template: template)
        let partial = partialCloneFolder("slow-x")
        let started = partial.appendingPathComponent(SlowClones.startedMarker)

        let clone = Task { await Cloner.clone(repo("slow-x"), into: sandbox.folder) }
        await waitUntil("the clone to reach its hook") { FileManager.default.fileExists(atPath: started.path) }
        let pids = SlowClones.pids(in: partial)
        let stoppedAt = Date()
        clone.cancel()
        let outcome = await clone.value

        XCTAssertEqual(outcome, .stopped)
        // The hook would sleep 300 s; a SIGKILL after the grace period ends it long before.
        XCTAssertLessThan(Date().timeIntervalSince(stoppedAt), 60)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: sandbox.folder.path), [])
        await waitUntil("the hook and its sleep to end after the stop") { pids.allSatisfy(SlowClones.isGone) }
    }

    func testAGitRunStoppedBeforeItStartsRunsNothing() async {
        let run = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await Git.run(["--version"], in: sandbox.root, stopsWhenCancelled: true)
        }
        let result = await run.value

        XCTAssertTrue(result.stopped)
        XCTAssertFalse(result.ok)
        XCTAssertEqual(result.stdout, "")
    }

    func testAStopAfterTheProcessExitedSignalsNothing() throws {
        let signals = SignalLog()
        let command = RunningCommand(grace: 0.05, signal: signals.record)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/true")
        let exited = DispatchSemaphore(value: 0)
        try command.launch(process) { exited.signal() }
        exited.wait()

        command.stop()
        Thread.sleep(forTimeInterval: 0.2)

        XCTAssertEqual(signals.sent, [])
        XCTAssertTrue(command.isStopped)
    }

    @MainActor
    func testAStopSignalsTheProcessThenKillsItsGroupIfItLingers() async throws {
        let signals = SignalLog()
        let command = RunningCommand(grace: 0.05, signal: signals.record)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sleep")
        process.arguments = ["5"]
        try command.launch(process) {}
        defer { process.terminate() }
        let pid = process.processIdentifier

        command.stop()
        await waitUntil("the SIGKILL after the grace period") { signals.sent.count >= 2 }

        XCTAssertEqual(signals.sent, [SignalLog.Sent(pid: -pid, signal: SIGTERM), SignalLog.Sent(pid: -pid, signal: SIGKILL)])
    }

    func testACloneStoppedBeforeItStartsTouchesNothing() async throws {
        try sandbox.makeRemote("x", commits: 1)
        let leftover = partialCloneFolder("x")
        try FileManager.default.createDirectory(at: leftover, withIntermediateDirectories: true)

        let clone = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await Cloner.clone(repo("x"), into: sandbox.folder)
        }
        let outcome = await clone.value

        XCTAssertEqual(outcome, .stopped)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: sandbox.folder.path), [leftover.lastPathComponent])
    }

    func testAStoppedRunKillsOnlyItsOwnGit() async throws {
        try sandbox.makeRemote("slow-x", commits: 1)
        try sandbox.makeRemote("slow-y", commits: 1)
        let template = try SlowClones.makeTemplate(in: sandbox.root, marker: "slow-")
        Git.environment = SlowClones.environment(Git.environment, template: template)
        let startedX = partialCloneFolder("slow-x").appendingPathComponent(SlowClones.startedMarker)
        let startedY = partialCloneFolder("slow-y").appendingPathComponent(SlowClones.startedMarker)

        let stopped = Task { await Cloner.clone(repo("slow-x"), into: sandbox.folder) }
        let kept = Task { await Cloner.clone(repo("slow-y"), into: sandbox.folder) }
        await waitUntil("the clones to reach their hooks") {
            FileManager.default.fileExists(atPath: startedX.path) && FileManager.default.fileExists(atPath: startedY.path)
        }
        stopped.cancel()
        let stoppedOutcome = await stopped.value
        XCTAssertEqual(stoppedOutcome, .stopped)

        XCTAssertTrue(FileManager.default.fileExists(atPath: startedY.path), "the other clone was touched")
        kept.cancel()
        let keptOutcome = await kept.value
        XCTAssertEqual(keptOutcome, .stopped)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: sandbox.folder.path), [])
    }

    func testMissingDestinationFolderIsNotCreated() async throws {
        try sandbox.makeRemote("x", commits: 1)
        let missing = sandbox.folder.appendingPathComponent("moved-away")

        let outcome = await Cloner.clone(repo("x"), into: missing)

        guard case .failed = outcome else { return XCTFail("expected failure, got \(outcome)") }
        XCTAssertFalse(FileManager.default.fileExists(atPath: missing.path))
    }

    func testDiscoverIgnoresInProgressClones() async throws {
        try sandbox.makeRemote("done", commits: 1)
        try sandbox.makeRemote("busy", commits: 1)
        try sandbox.clone("done")
        let inProgress = partialCloneFolder("busy")
        try sandbox.git(["clone", "-q", "\(TestRepos.remoteURLPrefix)busy.git", inProgress.path], in: sandbox.root)

        let found = await SyncEngine.discover(
            sources: RepoSources(orgs: [], other: OtherRepos(enabled: true, folderPath: sandbox.folder.path)),
            resolvedOwners: [:], excluded: []
        )

        XCTAssertEqual(found.map(\.name), ["done"])
    }

    func testParsesLastReceivingPercentFromCarriageReturnedProgress() {
        let stderr = "Cloning into 'x'...\rReceiving objects:   3% (1/30)\rReceiving objects:  57% (17/30)\rReceiving objects: 100% (30/30), done.\nResolving deltas: 100% (4/4), done.\n"

        XCTAssertEqual(Cloner.lastReceivingPercent(in: stderr), 100)
        XCTAssertNil(Cloner.lastReceivingPercent(in: "fatal: nope"))
    }
}

// Records the signals a RunningCommand sends instead of sending them.
private final class SignalLog: @unchecked Sendable {
    struct Sent: Equatable {
        let pid: pid_t
        let signal: Int32
    }

    private let lock = NSLock()
    private var log: [Sent] = []

    var sent: [Sent] {
        lock.lock()
        defer { lock.unlock() }
        return log
    }

    func record(_ pid: pid_t, _ signal: Int32) -> Int32 {
        lock.lock()
        log.append(Sent(pid: pid, signal: signal))
        lock.unlock()
        return 0
    }
}
