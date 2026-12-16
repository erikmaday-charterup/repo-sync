import Foundation

// All it takes to put a deleted branch back where it was.
struct DeletedBranch: Codable, Equatable {
    var repoPath: String
    let repoName, branch, tip, ref: String
    let remote, merge: String?
    let deleted: Date
}

// git can drop a deleted branch's commits at its next tidy-up, so a hidden ref in the same repo keeps them for a while.
enum DeletedBranches {
    // `untracked` is back, but without the remote branch it tracked.
    enum PutBack: Equatable {
        case done, untracked, nameTaken, gone, failed(String)

        var isBack: Bool { self == .done || self == .untracked }
    }

    private enum RefRead: Equatable { case commit(String), missing, unreadable }
    private enum Setting { case value(String?), unreadable }

    static let refPrefix = "refs/repo-sync/deleted/"
    static let keptFor: TimeInterval = 30 * 24 * 60 * 60

    private static let idLength = 8
    private static let dateEnd: Character = "-"
    private static let pathSeparator: Character = "/"
    private static let fieldSeparator: Character = " "
    private static let listFormat = "--format=%(objectname)\(fieldSeparator)%(refname)"
    private static let fetchSettings = #"^remote\..*\.fetch$"#
    private static let refspecSeparator: Character = ":"
    private static let wildcard: Character = "*"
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
        guard await isDroppedByFetching(ref, in: repo) == false else { return nil }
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

    // A fetch that prunes drops whatever a remote's fetch setting covers and the remote doesn't have. Nil when git couldn't say.
    private static func isDroppedByFetching(_ ref: String, in repo: URL) async -> Bool? {
        let result = await Git.run(["config", "-z", "--get-regexp", fetchSettings], in: repo, timeout: timeout)
        if isNotThere(result) { return false }
        guard result.ok else { return nil }
        return result.stdout.split(separator: "\0").contains { setting in
            let refspec = setting.split(separator: "\n", maxSplits: 1).last?.split(separator: refspecSeparator, maxSplits: 1) ?? []
            return refspec.count == 2 && Self.covers(refspec[1], ref)
        }
    }

    private static func covers(_ pattern: Substring, _ ref: String) -> Bool {
        let ends = pattern.split(separator: wildcard, maxSplits: 1, omittingEmptySubsequences: false)
        guard ends.count == 2 else { return pattern == ref }
        return ref.count >= ends[0].count + ends[1].count && ref.hasPrefix(ends[0]) && ref.hasSuffix(ends[1])
    }

    // MARK: Putting back

    static func putBack(_ deleted: DeletedBranch) async -> PutBack {
        let repo = URL(fileURLWithPath: deleted.repoPath)
        guard CloneStep.directoryExists(repo) else { return .failed(ActionSummary.repoFolderMissing) }
        let saved = await read(deleted.ref, in: repo)
        guard saved != .unreadable else { return .failed(ActionSummary.savedCommitUnreadable) }
        guard let tips = await branchTips(in: repo) else { return .failed(ActionSummary.branchesNotListed) }
        // An earlier try can have been cut short once the branch was there.
        let isThere = tips[deleted.branch] == deleted.tip
        guard saved == .commit(deleted.tip) else { return isThere ? .done : .gone }
        if !isThere, let problem = await make(deleted, beside: Array(tips.keys), in: repo) { return problem }
        let isTracking = await restoreTracking(deleted, in: repo)
        await forget(deleted)
        return isTracking ? .done : .untracked
    }

    // Nil once the branch is there. Branches are files on a disk that ignores letter case, and a file can't have the name of a folder.
    private static func make(_ deleted: DeletedBranch, beside names: [String], in repo: URL) async -> PutBack? {
        let wanted = deleted.branch.lowercased()
        if names.contains(where: { $0.lowercased() == wanted }) { return .nameTaken }
        if let other = names.first(where: { Self.isInside($0.lowercased(), wanted) || Self.isInside(wanted, $0.lowercased()) }) {
            return .failed(ActionSummary.branchInTheWay(other))
        }
        if let other = names.first(where: { Self.spellsFolderDifferently($0, deleted.branch) }) {
            return .failed(ActionSummary.folderSpelledDifferently(other))
        }
        let ref = LocalBranches.localRefsPrefix + deleted.branch
        // Some versions of git write over a name that points at a missing branch, which no listing shows.
        let alias = await Git.run(["symbolic-ref", "--quiet", ref], in: repo, timeout: timeout)
        if alias.ok { return .failed(ActionSummary.gitRefusedPutBack) }
        let made = await Git.run(["update-ref", "--no-deref", ref, deleted.tip, notThereYet], in: repo, timeout: timeout)
        guard made.ok else { return .failed(ActionSummary.gitRefusedPutBack) }
        guard let after = await branchTips(in: repo) else { return .failed(ActionSummary.branchesNotListed) }
        // An empty folder left in another spelling would give the branch that spelling.
        if after[deleted.branch] == nil {
            _ = await remove(ref, at: deleted.tip, in: repo)
            return .failed(ActionSummary.gitRefusedPutBack)
        }
        return nil
    }

    private static func restoreTracking(_ deleted: DeletedBranch, in repo: URL) async -> Bool {
        var isRestored = true
        for (key, value) in [(remoteKey(deleted.branch), deleted.remote), (mergeKey(deleted.branch), deleted.merge)] {
            guard let value else { continue }
            let set = await Git.run(["config", "--local", key, value], in: repo, timeout: timeout)
            isRestored = isRestored && set.ok
        }
        return isRestored
    }

    private static func isInside(_ name: String, _ other: String) -> Bool {
        name.hasPrefix(other + String(pathSeparator))
    }

    private static func spellsFolderDifferently(_ name: String, _ other: String) -> Bool {
        let folders = zip(name.split(separator: pathSeparator).dropLast(), other.split(separator: pathSeparator).dropLast())
        return folders.first { $0 != $1 }.map { $0.lowercased() == $1.lowercased() } ?? false
    }

    // MARK: Expiring

    // Returns why a ref that is due couldn't go, if one couldn't; it's due again the next time.
    @discardableResult
    static func expire(in repo: URL, now: Date) async -> String? {
        let listed = await list(refPrefix, in: repo)
        guard listed.ok else { return RepoInspector.failureMessage(listed) }
        var failure: String?
        for (ref, tip) in refs(in: listed) {
            guard let deleted = date(of: ref), now.timeIntervalSince(deleted) >= keptFor else { continue }
            let removed = await remove(ref, at: tip, in: repo)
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

    private static func list(_ prefix: String, in repo: URL) async -> CommandResult {
        await Git.run(["for-each-ref", listFormat, prefix], in: repo, timeout: timeout)
    }

    private static func refs(in listing: CommandResult) -> [(ref: String, tip: String)] {
        listing.stdout.split(separator: "\n").compactMap { line in
            let fields = line.split(separator: fieldSeparator, maxSplits: 1).map(String.init)
            return fields.count == 2 ? (fields[1], fields[0]) : nil
        }
    }

    private static func branchTips(in repo: URL) async -> [String: String]? {
        let listed = await list(LocalBranches.localRefsPrefix, in: repo)
        guard listed.ok else { return nil }
        return Dictionary(refs(in: listed).map { (LocalBranches.shortName(ofRef: $0.ref), $0.tip) }, uniquingKeysWith: { first, _ in first })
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
