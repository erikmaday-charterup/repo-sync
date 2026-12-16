import Foundation
import XCTest
@testable import RepoSync

struct TestRepos {
    struct GitFailure: Error, CustomStringConvertible {
        let arguments: [String]
        let output: String
        var description: String { "git \(arguments.joined(separator: " ")) failed: \(output)" }
    }

    static let remoteURLPrefix = "https://github.com/test-org/"

    static func requireGit(_ major: Int, _ minor: Int, for feature: String) throws {
        let installed = installedGitVersion()
        guard let installed, installed.lexicographicallyPrecedes([major, minor]) else { return }
        throw XCTSkip("\(feature) needs git \(major).\(minor) or later; this Mac has git \(installed.map(String.init).joined(separator: "."))")
    }

    static func gitVersion(from output: String) -> [Int]? {
        guard let number = output.split(separator: " ").first(where: { $0.first?.isNumber == true }) else { return nil }
        let parts = number.split(separator: ".").prefix(2).compactMap { Int($0) }
        return parts.count == 2 ? parts : nil
    }

    private static func installedGitVersion() -> [Int]? {
        let output = try? runGit(["--version"], in: URL(fileURLWithPath: "/"), environment: Git.environment, timeout: 30)
        return output.flatMap(gitVersion(from:))
    }

    let root: URL
    let folder: URL
    let remotes: URL
    private let seeds: URL
    private let previousEnvironment: [String: String]

    static func makeSandbox() throws -> TestRepos {
        TestGit.setUp
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("repo-sync-tests-\(UUID().uuidString)")
        let folder = root.appendingPathComponent("code")
        let remotes = root.appendingPathComponent("remotes")
        let seeds = root.appendingPathComponent("seeds")
        for directory in [folder, remotes, seeds] {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        }

        let config = """
        [user]
        \tname = Test
        \temail = test@example.com
        [init]
        \tdefaultBranch = main
        [url "\(remotes.path)/"]
        \tinsteadOf = \(remoteURLPrefix)

        """
        let configURL = root.appendingPathComponent("gitconfig")
        try config.write(to: configURL, atomically: true, encoding: .utf8)

        let previous = Git.environment
        Git.environment["GIT_CONFIG_GLOBAL"] = configURL.path
        Git.environment["GIT_CONFIG_NOSYSTEM"] = "1"
        return TestRepos(root: root, folder: folder, remotes: remotes, seeds: seeds, previousEnvironment: previous)
    }

    func makeRemote(_ name: String, commits: Int) throws {
        let bare = remotes.appendingPathComponent("\(name).git")
        let seed = seeds.appendingPathComponent(name)
        try git(["init", "-q", "--bare", "--initial-branch=main", bare.path], in: root)
        try git(["clone", "-q", bare.path, seed.path], in: root)
        try git(["commit", "-q", "--allow-empty", "-m", "first"], in: seed)
        for index in 1..<max(commits, 1) {
            try git(["commit", "-q", "--allow-empty", "-m", "seed \(index)"], in: seed)
        }
        try git(["push", "-q", "origin", "main"], in: seed)
    }

    func advance(_ name: String, by count: Int) throws {
        let seed = seeds.appendingPathComponent(name)
        for index in 1...count {
            try git(["commit", "-q", "--allow-empty", "-m", "remote \(index)"], in: seed)
        }
        try git(["push", "-q", "origin", "main"], in: seed)
    }

    @discardableResult
    func clone(_ name: String, of remote: String? = nil) throws -> URL {
        let destination = folder.appendingPathComponent(name)
        try git(["clone", "-q", "\(Self.remoteURLPrefix)\(remote ?? name).git", destination.path], in: root)
        return destination
    }

    // Stops a rebase halfway with nothing uncommitted, so the folder reads as detached and clean.
    func pauseRebase(in folder: URL) throws {
        try git(["commit", "-q", "--allow-empty", "-m", "rebased"], in: folder)
        try git(["-c", "sequence.editor=printf 'break\\n' >", "rebase", "-q", "-i", "HEAD~1"], in: folder)
    }

    @discardableResult
    func git(_ arguments: [String], in directory: URL) throws -> String {
        try Self.runGit(arguments, in: directory, environment: Git.environment)
    }

    struct GitTimedOut: Error, CustomStringConvertible {
        let arguments: [String]
        let seconds: TimeInterval
        var description: String { "git \(arguments.joined(separator: " ")) didn't finish in \(Int(seconds)) s, so it was killed" }
    }

    // A git that hangs fails the test that ran it, naming the command, instead of holding up the whole suite.
    // The exit is awaited with a semaphore, since waitUntilExit spins the main run loop, and the output is read on its own thread
    // so a child that keeps the pipe open can't hold the wait.
    static func runGit(_ arguments: [String], in directory: URL, environment: [String: String], timeout: TimeInterval = 120) throws -> String {
        let process = Process()
        process.executableURL = Git.executable
        process.arguments = ["-C", directory.path] + arguments
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        let read = GitOutput()
        try process.run()
        DispatchQueue.global(qos: .utility).async { read.finish(output.fileHandleForReading.readDataToEndOfFile()) }
        guard exited.wait(timeout: .now() + timeout) == .success else {
            kill(-process.processIdentifier, SIGKILL)
            process.terminate()
            throw GitTimedOut(arguments: arguments, seconds: timeout)
        }
        guard let data = read.wait(seconds: timeout) else {
            kill(-process.processIdentifier, SIGKILL)
            throw GitTimedOut(arguments: arguments, seconds: timeout)
        }
        let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard process.terminationStatus == 0 else { throw GitFailure(arguments: arguments, output: text) }
        return text
    }

    func cleanup() {
        Git.environment = previousEnvironment
        try? FileManager.default.removeItem(at: root)
    }
}

private final class GitOutput: @unchecked Sendable {
    private let done = DispatchSemaphore(value: 0)
    private var data = Data()

    func finish(_ read: Data) {
        data = read
        done.signal()
    }

    func wait(seconds: TimeInterval) -> Data? {
        done.wait(timeout: .now() + seconds) == .success ? data : nil
    }
}
