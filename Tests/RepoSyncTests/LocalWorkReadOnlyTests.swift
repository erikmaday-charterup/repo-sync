import XCTest

// The Local work reader may only run git commands that read.
final class LocalWorkReadOnlyTests: XCTestCase {
    private static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    private static let folder = root.appendingPathComponent("Sources/RepoSync/LocalWork", isDirectory: true)

    func testLocalWorkOnlyRunsGitCommandsThatRead() throws {
        let allowed: Set<String> = ["for-each-ref", "rev-list", "cat-file", "log", "status", "stash", "rev-parse", "remote"]
        let commands = try gitCommands()
        let used = Set(commands.compactMap(\.first))
        XCTAssertFalse(used.isEmpty)
        XCTAssertTrue(used.isSubset(of: allowed), "\(used.subtracting(allowed)) can write")
        for command in commands where command.first == "stash" { XCTAssertEqual(command.dropFirst().first, "list", "\(command) can write") }
        for command in commands where command.first == "remote" { XCTAssertEqual(command, ["remote"], "\(command) can write") }
        XCTAssertFalse(try sourceText().contains("\"push\""))
    }

    private func sourceText() throws -> String {
        let files = try FileManager.default.contentsOfDirectory(at: Self.folder, includingPropertiesForKeys: nil).filter { $0.pathExtension == "swift" }
        return try files.map { try String(contentsOf: $0, encoding: .utf8) }.joined(separator: "\n")
    }

    // A command is a literal array passed to Git.run or assigned to a constant, which is how the reader names its git arguments.
    private func gitCommands() throws -> [[String]] {
        let text = try sourceText()
        let arrays = try NSRegularExpression(pattern: #"(?:static let \w+(?::\s*\[String\])?\s*=|Git\.run\()\s*\[([^\]]*)\]"#)
        let strings = try NSRegularExpression(pattern: #""([^"]*)""#)
        return arrays.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
            guard let body = Range(match.range(at: 1), in: text).map({ String(text[$0]) }) else { return nil }
            let elements = strings.matches(in: body, range: NSRange(body.startIndex..., in: body)).compactMap { element in
                Range(element.range(at: 1), in: body).map { String(body[$0]) }
            }
            guard let first = elements.first, first.range(of: #"^[a-z][a-z-]*$"#, options: .regularExpression) != nil else { return nil }
            return elements
        }
    }
}
