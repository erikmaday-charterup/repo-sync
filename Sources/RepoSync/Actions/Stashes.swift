import Foundation

struct RepoSyncStash: Equatable, Identifiable {
    let repoName: String
    let repoPath: String
    let hash: String
    let base: String
    let branch: String?
    let created: Date
    let files: [ChangedFile]
    var id: String { hash }
}

enum Stashes {
    struct Entry: Equatable {
        let hash: String
        let subject: String
        let created: Date
    }

    enum Listing: Equatable { case listed([Entry]), unreadable(String) }

    private static let detachedPrefix = "\(BackToMainItem.detachedLabel) "
    private static let subjectPrefix = "On "
    private static let subjectSeparator = ": "
    private static let listArguments = ["stash", "list", "--format=%H%x09%gs%x09%ct"]

    static func parseList(_ output: String) -> [Entry] {
        output.split(separator: "\n").compactMap { line -> Entry? in
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard fields.count == 3, let seconds = TimeInterval(fields[2]) else { return nil }
            return Entry(hash: String(fields[0]), subject: String(fields[1]), created: Date(timeIntervalSince1970: seconds))
        }
    }

    // git writes "On <branch>: <message>", and a branch name can't hold a colon, so the marker must open the message.
    static func branch(fromSubject subject: String) -> String?? {
        guard subject.hasPrefix(subjectPrefix), let separator = subject.range(of: subjectSeparator) else { return nil }
        let message = subject[separator.upperBound...]
        guard message.hasPrefix(BackToMainRunner.stashMarker) else { return nil }
        let rest = String(message.dropFirst(BackToMainRunner.stashMarker.count))
        if rest.hasPrefix(detachedPrefix) { return .some(nil) }
        return .some(rest)
    }

    static func list(in repo: URL) async -> Listing {
        let list = await Git.run(listArguments, in: repo, timeout: 30)
        return list.ok ? .listed(parseList(list.stdout)) : .unreadable(RepoInspector.failureMessage(list))
    }

    static func load(repoName: String, repo: URL) async -> [RepoSyncStash] {
        await load(repoName: repoName, repo: repo, from: await list(in: repo))
    }

    static func load(repoName: String, repo: URL, from listing: Listing) async -> [RepoSyncStash] {
        guard case .listed(let entries) = listing else { return [] }
        var stashes: [RepoSyncStash] = []
        for entry in entries {
            guard let branch = branch(fromSubject: entry.subject) else { continue }
            let base = await Git.run(["rev-parse", "\(entry.hash)^1"], in: repo, timeout: 10)
            let shown = await Git.run(["stash", "show", "--name-status", entry.hash], in: repo, timeout: 30)
            guard base.ok, shown.ok else { continue }
            stashes.append(RepoSyncStash(
                repoName: repoName, repoPath: repo.path, hash: entry.hash, base: base.trimmed,
                branch: branch, created: entry.created, files: parseFiles(shown.stdout)
            ))
        }
        return stashes
    }

    // Nil when git couldn't list the stashes, which `load` would otherwise read as having none.
    static func stashedBranches(in listing: Listing) -> Set<String>? {
        guard case .listed(let entries) = listing else { return nil }
        return Set(entries.compactMap { branch(fromSubject: $0.subject) ?? nil })
    }

    static func newestFirst(_ stashes: [RepoSyncStash]) -> [RepoSyncStash] {
        stashes.sorted { ($0.created, $1.repoName, $1.hash) > ($1.created, $0.repoName, $0.hash) }
    }

    static func position(of hash: String, in repo: URL) async -> String? {
        let list = await Git.run(["stash", "list", "--format=%H"], in: repo, timeout: 30)
        guard list.ok else { return nil }
        let hashes = list.stdout.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        guard let index = hashes.firstIndex(of: hash) else { return nil }
        return "stash@{\(index)}"
    }

    private static func parseFiles(_ output: String) -> [ChangedFile] {
        output.split(separator: "\n").compactMap { line -> ChangedFile? in
            let fields = line.split(separator: "\t")
            guard fields.count >= 2, let letter = fields[0].first, let path = fields.last else { return nil }
            return ChangedFile(status: String(letter), path: String(path))
        }
    }
}
