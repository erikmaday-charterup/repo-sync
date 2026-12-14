import XCTest

// The Local work reader may only run git commands that read.
final class LocalWorkReadOnlyTests: XCTestCase {
    private static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    private static let folder = root.appendingPathComponent("Sources/RepoSync/LocalWork", isDirectory: true)

    func testLocalWorkOnlyRunsGitCommandsThatRead() throws {
        let allowed: Set<String> = ["for-each-ref", "rev-list", "cat-file", "log", "status", "stash", "rev-parse", "remote"]
        let used = try gitSubcommands()
        XCTAssertFalse(used.isEmpty)
        XCTAssertTrue(used.isSubset(of: allowed), "\(used.subtracting(allowed)) can write")
        XCTAssertFalse(try sourceText().contains("\"push\""))
    }

    private func sourceText() throws -> String {
        let files = try FileManager.default.contentsOfDirectory(at: Self.folder, includingPropertiesForKeys: nil).filter { $0.pathExtension == "swift" }
        return try files.map { try String(contentsOf: $0, encoding: .utf8) }.joined(separator: "\n")
    }

    // A subcommand is the first element of a literal array passed to Git.run or assigned to a constant, which is how the reader names its git arguments.
    private func gitSubcommands() throws -> Set<String> {
        let text = try sourceText()
        let pattern = try NSRegularExpression(pattern: #"(?:static let \w+(?::\s*\[String\])?\s*=|Git\.run\()\s*\[\s*"([a-z][a-z-]*)""#)
        let matches = pattern.matches(in: text, range: NSRange(text.startIndex..., in: text))
        let names = matches.compactMap { Range($0.range(at: 1), in: text).map { String(text[$0]) } }
        return Set(names.filter { !$0.hasPrefix("--") })
    }
}
