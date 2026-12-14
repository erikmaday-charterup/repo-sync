import Foundation

enum RemoteAddress {
    private static let gitSuffix = ".git"

    // The same address pointing at another owner and name; scheme, host, user and a trailing ".git" are kept. nil when it isn't a GitHub address.
    static func replacing(_ remote: String, owner: String, name: String) -> String? {
        var core = remote.trimmingCharacters(in: .whitespacesAndNewlines)
        while core.hasSuffix("/") { core.removeLast() }
        let hasGitSuffix = core.lowercased().hasSuffix(gitSuffix)
        if hasGitSuffix { core.removeLast(gitSuffix.count) }
        guard let current = GitHubWeb.identity(forRemote: remote) else { return nil }
        let tail = "\(current.owner)/\(current.name)"
        guard core.lowercased().hasSuffix(tail.lowercased()) else { return nil }
        return core.dropLast(tail.count) + "\(owner)/\(name)" + (hasGitSuffix ? gitSuffix : "")
    }
}
