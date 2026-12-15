import Foundation
import XCTest

// AppModel's setters are internal so its extensions can live in files of their own; this keeps every other file to its methods.
final class AppModelWriteGuardTests: XCTestCase {
    // Views bind the pane, the interval and what syncs wait for, and set onboardingDismissed; onboarding saves sources and What's new through OnboardingSettings.
    private static let writable: Set<String> = [
        "pane", "intervalMinutes", "waitsInLowPower", "waitsOnHotspots", "onboardingDismissed", "whatsNewShown", "sources"
    ]
    // In tests, `settings` is a stand-in for OnboardingSettings, not AppModel.
    private static let sourceReceivers = ["model", "appModel", "settings"]
    private static let testReceivers = ["model", "appModel"]
    private static let mutatingCalls = [
        "insert", "remove", "removeAll", "removeFirst", "removeLast", "append", "formUnion", "subtract", "formIntersection", "toggle",
        "sort", "merge", "begin", "started", "finished"
    ]

    private static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    private static let sources = root.appendingPathComponent("Sources/RepoSync", isDirectory: true)
    private static let tests = root.appendingPathComponent("Tests/RepoSyncTests", isDirectory: true)

    func testOnlyAppModelWritesItsState() throws {
        let modelFiles = try Self.swiftFiles(in: Self.sources).filter(Self.isAppModelFile)
        let properties = try Set(modelFiles.flatMap(Self.properties)).subtracting(Self.writable)
        XCTAssertTrue(properties.isSuperset(of: ["statuses", "exclusions", "isSyncing"]), "Couldn't read AppModel's properties")

        let checked = try Self.swiftFiles(in: Self.sources).filter { !Self.isAppModelFile($0) }.map { ($0, Self.sourceReceivers) }
            + Self.swiftFiles(in: Self.tests).filter { $0.path != URL(fileURLWithPath: #filePath).path }.map { ($0, Self.testReceivers) }
        XCTAssertGreaterThan(checked.count, 20)
        for (file, receivers) in checked {
            for violation in try Self.writes(in: file, receivers: receivers, properties: properties) {
                XCTFail("\(file.lastPathComponent):\(violation.line) writes AppModel.\(violation.property); add a method on AppModel instead.")
            }
        }
    }

    private static func isAppModelFile(_ url: URL) -> Bool {
        url.deletingLastPathComponent().path == sources.path && url.lastPathComponent.hasPrefix("AppModel")
    }

    private static func swiftFiles(in folder: URL) throws -> [URL] {
        guard let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil) else { return [] }
        return walker.compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
    }

    private static func properties(in file: URL) throws -> [String] {
        let text = try String(contentsOf: file, encoding: .utf8)
        let declaration = try NSRegularExpression(pattern: #"^    (?:@Published\s+)?(?:(?:private|fileprivate)(?:\(set\))?\s+)*var\s+(\w+)"#, options: .anchorsMatchLines)
        return declaration.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
            Range(match.range(at: 1), in: text).map { String(text[$0]) }
        }
    }

    // An assignment (to the property or a member of it), a subscript assignment, a mutating call or a binding.
    private static func writes(in file: URL, receivers: [String], properties: Set<String>) throws -> [(line: Int, property: String)] {
        let receiver = "(?:\(receivers.joined(separator: "|")))"
        let names = properties.sorted().joined(separator: "|")
        let calls = mutatingCalls.joined(separator: "|")
        let patterns = try [
            #"(?<![\w$])"# + receiver + #"\.("# + names + #")(?:\.\w+)*(?:\s*[-+]?=(?!=)|\s*\[[^\]]*\]\s*=(?!=)|\.(?:"# + calls + #")\()"#,
            #"\$"# + receiver + #"\.("# + names + #")\b"#
        ].map { try NSRegularExpression(pattern: $0) }
        let lines = try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n")
        return lines.enumerated().flatMap { index, line -> [(line: Int, property: String)] in
            guard !line.trimmingCharacters(in: .whitespaces).hasPrefix("//") else { return [] }
            return patterns.flatMap { pattern in
                pattern.matches(in: line, range: NSRange(line.startIndex..., in: line)).compactMap { match in
                    Range(match.range(at: 1), in: line).map { (index + 1, String(line[$0])) }
                }
            }
        }
    }
}
