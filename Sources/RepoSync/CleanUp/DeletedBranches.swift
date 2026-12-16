import Foundation

// All it takes to put a deleted branch back where it was.
struct DeletedBranch: Codable, Equatable {
    let repoPath, repoName, branch, tip, ref: String
    let remote, merge: String?
    let deleted: Date
}

// git can drop a deleted branch's commits at its next tidy-up, so a hidden ref in the same repo keeps them for a while.
enum DeletedBranches {
    enum PutBack: Equatable { case done, nameTaken, gone, failed(String) }

    private enum RefRead: Equatable { case commit(String), missing, unreadable }
    private enum Setting { case value(String?), unreadable }

    static let refPrefix = "refs/repo-sync/deleted/"
    static let keptFor: TimeInterval = 30 * 24 * 60 * 60

    private static let idLength = 8
    private static let dateEnd: Character = "-"
    private static let pathSeparator: Character = "/"
    private static let fieldSeparator: Character = " "
    private static let listFormat = "--format=%(objectname)\(fieldSeparator)%(refname)"
    private static let nameFormat = "--format=%(refname:lstrip=2)"
    // As the value a ref is expected to have, it means the ref mustn't exist yet.
    private static let notThereYet = ""
    // What git exits with when a ref or a setting isn't there.
    private static let notThere: Int32 = 1
    private static let timeout: TimeInterval = 10

    // MARK: Keeping

    // Nil when the commit isn't safely kept, so the branch mustn't be deleted.
    static func keep(branch: String, tip: String, repoName: String, repo: URL, now: Date) async -> DeletedBranch? {
        guard LocalWorkReader.isCommitID(tip), case .value(let remote) = await setting(remoteKey(branch), in: repo),
              case .value(let merge) = await setting(mergeKey(branch), in: repo) else { return nil }
        let seconds = Int(now.timeIntervalSince1970)
        let ref = "\(refPrefix)\(seconds)\(dateEnd)\(UUID().uuidString.prefix(idLength).lowercased())\(pathSeparator)\(branch)"
        _ = await Git.run(["update-ref", ref, tip, notThereYet], in: repo, timeout: timeout)
        guard await read(ref, in: repo) == .commit(tip) else { return nil }
        // The whole seconds its ref is named by, so the branch is offered for exactly as long as its commit is kept.
        return DeletedBranch(
            repoPath: repo.path, repoName: repoName, branch: branch, tip: tip, ref: ref, remote: remote, merge: merge,
            deleted: Date(timeIntervalSince1970: TimeInterval(seconds))
        )
    }

    static func forget(_ deleted: DeletedBranch) async {
        _ = await remove(deleted.ref, at: deleted.tip, in: URL(fileURLWithPath: deleted.repoPath))
    }

    // MARK: Putting back

    static func putBack(_ deleted: DeletedBranch) async -> PutBack {
        let repo = URL(fileURLWithPath: deleted.repoPath)
        guard CloneStep.directoryExists(repo) else { return .failed(ActionSummary.repoFolderMissing) }
        switch await read(deleted.ref, in: repo) {
        case .commit(deleted.tip): break
        case .commit, .missing: return .gone
        case .unreadable: return .failed(ActionSummary.savedCommitUnreadable)
        }
        guard let names = await branchNames(in: repo) else { return .failed(ActionSummary.branchesNotListed) }
        // Branches are files on a disk that ignores letter case, and a file can't have the name of a folder.
        let wanted = deleted.branch.lowercased()
        if names.contains(where: { $0.lowercased() == wanted }) { return .nameTaken }
        if let other = names.first(where: { Self.isInside($0.lowercased(), wanted) || Self.isInside(wanted, $0.lowercased()) }) {
            return .failed(ActionSummary.branchInTheWay(other))
        }
        let made = await Git.run(
            ["update-ref", LocalBranches.localRefsPrefix + deleted.branch, deleted.tip, notThereYet], in: repo, timeout: timeout
        )
        guard made.ok else { return .failed(ActionSummary.gitRefusedPutBack) }
        for (key, value) in [(remoteKey(deleted.branch), deleted.remote), (mergeKey(deleted.branch), deleted.merge)] {
            guard let value else { continue }
            _ = await Git.run(["config", "--local", key, value], in: repo, timeout: timeout)
        }
        await forget(deleted)
        return .done
    }

    private static func isInside(_ name: String, _ other: String) -> Bool {
        name.hasPrefix(other + String(pathSeparator))
    }

    // MARK: Expiring

    // Returns why a ref that is due couldn't go, if one couldn't; it's due again the next time.
    @discardableResult
    static func expire(in repo: URL, now: Date) async -> String? {
        let listed = await Git.run(["for-each-ref", listFormat, refPrefix], in: repo, timeout: timeout)
        guard listed.ok else { return RepoInspector.failureMessage(listed) }
        var failure: String?
        for line in listed.stdout.split(separator: "\n") {
            let fields = line.split(separator: fieldSeparator, maxSplits: 1).map(String.init)
            guard fields.count == 2, let deleted = date(of: fields[1]), now.timeIntervalSince(deleted) >= keptFor else { continue }
            let removed = await remove(fields[1], at: fields[0], in: repo)
            if !removed.ok { failure = RepoInspector.failureMessage(removed) }
        }
        return failure
    }

    // Nil for a name this app didn't give it.
    private static func date(of ref: String) -> Date? {
        let parts = ref.dropFirst(refPrefix.count).split(separator: pathSeparator, maxSplits: 1)
        guard parts.count == 2 else { return nil }
        let stamp = parts[0].split(separator: dateEnd, maxSplits: 1, omittingEmptySubsequences: false)
        guard stamp.count == 2, !stamp[1].isEmpty, stamp[0].allSatisfy(\.isNumber), let seconds = Int(stamp[0]) else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(seconds))
    }

    // MARK: Reading and writing the repo

    private static func remove(_ ref: String, at tip: String, in repo: URL) async -> CommandResult {
        await Git.run(["update-ref", "--no-deref", "-d", ref, tip], in: repo, timeout: timeout)
    }

    private static func read(_ ref: String, in repo: URL) async -> RefRead {
        let result = await Git.run(["rev-parse", "--verify", "--quiet", ref], in: repo, timeout: timeout)
        if result.ok { return .commit(result.trimmed) }
        return isNotThere(result) ? .missing : .unreadable
    }

    private static func branchNames(in repo: URL) async -> [String]? {
        let result = await Git.run(["for-each-ref", nameFormat, LocalBranches.localRefsPrefix], in: repo, timeout: timeout)
        return result.ok ? result.stdout.split(separator: "\n").map(String.init) : nil
    }

    // Only the repo's own settings, since those are what goes with the branch.
    private static func setting(_ key: String, in repo: URL) async -> Setting {
        let result = await Git.run(["config", "--local", "--get", key], in: repo, timeout: timeout)
        if result.ok { return .value(result.trimmed) }
        return isNotThere(result) ? .value(nil) : .unreadable
    }

    private static func isNotThere(_ result: CommandResult) -> Bool {
        result.status == notThere && result.stderr.isEmpty && !result.timedOut
    }

    private static func remoteKey(_ branch: String) -> String { "branch.\(branch).remote" }
    private static func mergeKey(_ branch: String) -> String { "branch.\(branch).merge" }
}
