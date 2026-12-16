import Foundation

struct CommandResult {
    let status: Int32
    let stdout: String
    let stderr: String
    let timedOut: Bool
    var stopped = false

    var ok: Bool { status == 0 && !timedOut && !stopped }
    var trimmed: String { stdout.trimmingCharacters(in: .whitespacesAndNewlines) }
}

enum Git {
    // Tests point this at the git behind it.
    static var executable = URL(fileURLWithPath: "/usr/bin/git")

    // Background runs must never block on a credential or host-key prompt.
    static var environment: [String: String] = {
        var env = ProcessInfo.processInfo.environment
        let extraPaths = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"]
        let existing = env["PATH"].map { [$0] } ?? []
        env["PATH"] = (extraPaths + existing).joined(separator: ":")
        env["GIT_TERMINAL_PROMPT"] = "0"
        env["GCM_INTERACTIVE"] = "never"
        env["GIT_ASKPASS"] = "/usr/bin/true"
        env["SSH_ASKPASS"] = "/usr/bin/true"
        env["GIT_SSH_COMMAND"] = "ssh -o BatchMode=yes -o ConnectTimeout=15"
        env["LC_ALL"] = "C"
        // A background status must not hold index.lock while a sync, an action or the person's own git command needs it.
        env["GIT_OPTIONAL_LOCKS"] = "0"
        return env
    }()

    // With `stopsWhenCancelled`, cancelling the calling task terminates this git and waits for it and its own children to exit.
    static func run(
        _ args: [String], in directory: URL, timeout: TimeInterval = 120, input: String? = nil, stopsWhenCancelled: Bool = false
    ) async -> CommandResult {
        let command = RunningCommand()
        let run = {
            await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .utility).async {
                    continuation.resume(returning: runBlocking(args, in: directory, timeout: timeout, input: input, command: command))
                }
            }
        }
        guard stopsWhenCancelled else { return await run() }
        return await withTaskCancellationHandler(operation: run, onCancel: command.stop)
    }

    private static func runBlocking(
        _ args: [String], in directory: URL, timeout: TimeInterval, input: String?, command: RunningCommand
    ) -> CommandResult {
        let process = Process()
        process.executableURL = executable
        process.arguments = ["-C", directory.path] + args
        process.environment = environment
        let inPipe = input == nil ? nil : Pipe()
        process.standardInput = inPipe ?? FileHandle.nullDevice

        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe

        let outCollector = PipeCollector()
        let errCollector = PipeCollector()
        let readGroup = DispatchGroup()
        outCollector.collect(from: outPipe.fileHandleForReading, in: readGroup)
        errCollector.collect(from: errPipe.fileHandleForReading, in: readGroup)

        let finished = DispatchSemaphore(value: 0)
        do {
            try command.launch(process) { finished.signal() }
        } catch {
            outPipe.fileHandleForWriting.closeFile()
            errPipe.fileHandleForWriting.closeFile()
            readGroup.wait()
            return CommandResult(status: -1, stdout: "", stderr: error.localizedDescription, timedOut: false, stopped: command.isStopped)
        }

        if let inPipe, let input {
            inPipe.fileHandleForWriting.write(Data(input.utf8))
            inPipe.fileHandleForWriting.closeFile()
        }

        let timedOut = finished.wait(timeout: .now() + timeout) == .timedOut
        if timedOut {
            command.end()
            finished.wait()
        }
        let stopped = command.isStopped
        // A child that outlived a kill, or one git left running after it exited, could hold the pipes open, so they get a short grace, then the group ends.
        var drained = true
        if timedOut || stopped || readGroup.wait(timeout: .now() + RunningCommand.pipeGrace) == .timedOut {
            command.waitForGroup()
            drained = readGroup.wait(timeout: .now() + RunningCommand.pipeGrace) == .success
        }

        let status = process.terminationStatus
        // Output cut short by a child that left git's group is only a failure when git's own run was one.
        if !drained && !stopped && status == 0 && !timedOut {
            NSLog("RepoSync: git %@ exited 0 but a child outside its process group held its output open, so the output was cut short", args.first ?? "")
        }
        return CommandResult(
            status: status,
            stdout: String(decoding: outCollector.snapshot(), as: UTF8.self),
            stderr: String(decoding: errCollector.snapshot(), as: UTF8.self),
            timedOut: timedOut || (!drained && !stopped && status != 0),
            stopped: stopped
        )
    }
}

// Collects what a pipe delivers as it arrives, so output read before a cut stays available.
private final class PipeCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()

    func collect(from handle: FileHandle, in group: DispatchGroup) {
        group.enter()
        DispatchQueue.global(qos: .utility).async { [self] in
            while true {
                let chunk = handle.availableData
                if chunk.isEmpty { break }
                lock.lock()
                data.append(chunk)
                lock.unlock()
            }
            group.leave()
        }
    }

    func snapshot() -> Data {
        lock.lock()
        defer { lock.unlock() }
        return data
    }
}

// The git a stoppable run started, so a stop from another thread signals it and only it.
// Process starts git as the leader of its own process group, so the group is git and everything it started.
final class RunningCommand: @unchecked Sendable {
    static let pipeGrace: TimeInterval = 2
    private static let poll: TimeInterval = 0.02

    private let lock = NSLock()
    private let grace: TimeInterval
    private let signal: (pid_t, Int32) -> Int32
    private var process: Process?
    private var stopRequested = false
    // Set as git is reaped, so nothing signals a pid that may already belong to another process.
    private var exited = false

    init(grace: TimeInterval = 2, signal: @escaping (pid_t, Int32) -> Int32 = kill) {
        self.grace = grace
        self.signal = signal
    }

    var isStopped: Bool {
        lock.lock()
        defer { lock.unlock() }
        return stopRequested
    }

    // Throws without starting anything when the stop came first.
    func launch(_ process: Process, onExit: @escaping () -> Void) throws {
        process.terminationHandler = { [self] _ in
            lock.lock()
            exited = true
            lock.unlock()
            onExit()
        }
        lock.lock()
        defer { lock.unlock() }
        guard !stopRequested else { throw CancellationError() }
        try process.run()
        self.process = process
    }

    func stop() {
        lock.lock()
        stopRequested = true
        lock.unlock()
        end()
    }

    // SIGTERM to the group first, as Process.terminate does, so git cleans up after itself; SIGKILL if git is still there after the grace period.
    func end() {
        guard signalWhileRunning(pid: { -$0 }, SIGTERM) else { return }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + grace) { [self] in
            _ = signalWhileRunning(pid: { -$0 }, SIGKILL)
        }
    }

    // After git exits, waits for anything it started, killing the group if it outlasts the grace period.
    func waitForGroup() {
        guard let pid = lockedPid() else { return }
        if waitUntilGroupEnds(pid, for: grace) { return }
        _ = signal(-pid, SIGKILL)
        _ = waitUntilGroupEnds(pid, for: grace)
    }

    private func signalWhileRunning(pid target: (pid_t) -> pid_t, _ number: Int32) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let process, !exited, process.isRunning else { return false }
        _ = signal(target(process.processIdentifier), number)
        return true
    }

    private func lockedPid() -> pid_t? {
        lock.lock()
        defer { lock.unlock() }
        return process?.processIdentifier
    }

    // While any process is left in the group its id can't be reused, so polling it never reaches another process.
    private func waitUntilGroupEnds(_ pid: pid_t, for seconds: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while signal(-pid, 0) == 0 {
            if Date() >= deadline { return false }
            Thread.sleep(forTimeInterval: Self.poll)
        }
        return true
    }
}

// Runs a quick command with no terminal and nothing on stdin, keeping only its stdout.
enum Subprocess {
    static func run(_ executable: URL, _ arguments: [String], environment: [String: String], timeout: TimeInterval) async -> CommandResult {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = executable
                process.arguments = arguments
                process.environment = environment
                process.standardInput = FileHandle.nullDevice
                let output = Pipe()
                process.standardOutput = output
                process.standardError = FileHandle.nullDevice
                do {
                    try process.run()
                } catch {
                    continuation.resume(returning: CommandResult(status: -1, stdout: "", stderr: error.localizedDescription, timedOut: false))
                    return
                }
                let deadline = DispatchWorkItem { if process.isRunning { process.terminate() } }
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: deadline)
                let data = output.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                deadline.cancel()
                continuation.resume(returning: CommandResult(
                    status: process.terminationStatus, stdout: String(decoding: data, as: UTF8.self), stderr: "", timedOut: false
                ))
            }
        }
    }
}
