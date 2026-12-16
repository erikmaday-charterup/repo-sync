import Foundation

enum BranchCopy {
    private static let shortCommitLength = 7

    static func branches(_ count: Int) -> String {
        "\(count) \(count == 1 ? "branch" : "branches")"
    }

    static func shortCommit(_ id: String) -> String {
        String(id.prefix(shortCommitLength))
    }
}
