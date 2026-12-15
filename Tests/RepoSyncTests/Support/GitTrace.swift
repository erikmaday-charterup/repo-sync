import Foundation
@testable import RepoSync

// Has git write down every command it runs, so a test can count them and see which folders they ran in.
struct GitTrace {
    private static let variable = "GIT_TRACE2_EVENT"
    private let folder: URL

    // The world or sandbox that set up git's environment takes this out of it again.
    init(in root: URL) throws {
        folder = root.appendingPathComponent("git-trace", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        Git.environment[Self.variable] = folder.path
    }

    // Each command since the last `forget`, as the folder it ran in and its arguments.
    func commands() throws -> [(folder: String, arguments: [String])] {
        try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).flatMap { file in
            try String(contentsOf: file, encoding: .utf8).split(separator: "\n").compactMap(Self.command)
        }
    }

    // True as soon as git has started something, even before its command is written down.
    var hasCommands: Bool {
        get throws { try !FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty }
    }

    func count(of command: String) throws -> Int {
        try commands().filter { $0.arguments.first == command }.count
    }

    func forget() throws {
        for file in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) {
            try FileManager.default.removeItem(at: file)
        }
    }

    // Only what the app started itself: git gives a command that git started a session id under its own.
    private static func command(_ line: Substring) -> (folder: String, arguments: [String])? {
        guard let event = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any], event["event"] as? String == "start",
              let session = event["sid"] as? String, !session.contains("/"),
              let words = event["argv"] as? [String], words.count > 3, words[1] == "-C" else { return nil }
        return (words[2], Array(words.dropFirst(3)))
    }
}
