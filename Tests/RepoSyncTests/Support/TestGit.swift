import Foundation
@testable import RepoSync

// Starts git about three times faster than /usr/bin/git, which looks up the real one on every call.
enum TestGit {
    private static let selectedTools = "/var/db/xcode_select_link"
    // The test runner's own library paths, which slow the real git down as much as the lookup does.
    private static let runnerPathPrefix = "DYLD_"

    // Once for each test process, before its first sandbox.
    static let setUp: Void = {
        if let real { Git.executable = real }
        Git.environment = Git.environment.filter { !$0.key.hasPrefix(runnerPathPrefix) }
    }()

    // The same git that /usr/bin/git would run. Nil when it isn't there.
    private static var real: URL? {
        let chosen = ProcessInfo.processInfo.environment["DEVELOPER_DIR"] ?? (try? FileManager.default.destinationOfSymbolicLink(atPath: selectedTools))
        guard let chosen else { return nil }
        let developer = chosen.hasSuffix(".app") ? chosen + "/Contents/Developer" : chosen
        let git = URL(fileURLWithPath: developer).appendingPathComponent("usr/bin/git")
        return FileManager.default.isExecutableFile(atPath: git.path) ? git : nil
    }
}
