import Foundation

enum LocalWorkReader {
    private static let countCommits = ["rev-list", "--count"]
    private static let notOnAnyRemote = ["--not", "--remotes"]
    private static let commitCheck = ["cat-file", "-e"]
    private static let commitSuffix = "^{commit}"
    private static let remoteBranchNames = ["for-each-ref", "--format=%(refname:lstrip=2)", LocalBranches.remoteRefsPrefix]
    private static let remoteNames = ["remote"]
    private static let remoteSeparator = "/"
    private static let timeout: TimeInterval = 20

    static func commitsOffRemotes(tip: String, in repo: URL, excluding heads: [String] = []) async -> Int? {
        var known: [String] = []
        for head in heads where await commitExists(head, in: repo) { known.append(head) }
        let result = await Git.run(countCommits + [tip] + notOnAnyRemote + known, in: repo, timeout: timeout)
        guard result.ok else { return nil }
        return Int(result.trimmed)
    }

    static func branchWork(
        repoName: String, repo: URL, listing: LocalBranches.Listing, proofs: [String: MergedProof]
    ) async -> LocalWork {
        switch listing {
        case .unreadable(let reason):
            return LocalWork(items: [], failures: [failure(repoName, repo, reason)])
        case .listed(let branches):
            return await branchWork(repoName: repoName, repo: repo, branches: branches, proofs: proofs)
        }
    }

    private static func branchWork(
        repoName: String, repo: URL, branches: [LocalBranch], proofs: [String: MergedProof]
    ) async -> LocalWork {
        var work = LocalWork()
        var remotes = RemoteRead.notRead
        func fail(_ reason: String) {
            if work.failures.isEmpty { work.failures.append(failure(repoName, repo, reason)) }
        }
        for branch in branches where branch.mayHaveLocalCommits && proofs[branch.name]?.merged != true {
            let heads = branch.state == .gone ? proofs[branch.name]?.mergedHeads ?? [] : []
            guard let count = await commitsOffRemotes(tip: branch.tip, in: repo, excluding: heads) else {
                fail(LocalWorkCopy.commitsUncounted)
                continue
            }
            guard count > 0 else { continue }
            if branch.state != .gone, branch.state != .ahead, case .notRead = remotes {
                remotes = await remoteBranches(in: repo).map(RemoteRead.read) ?? .failed
            }
            guard let kind = kind(for: branch, count: count, remotes: remotes) else {
                fail(LocalWorkCopy.remotesUnread)
                continue
            }
            work.items.append(LocalWorkItem(
                repoName: repoName, repoPath: repo.path, folder: repo.path, branch: branch.name,
                worktreeName: nil, kind: kind, lastTouched: branch.tipDate
            ))
        }
        return work
    }

    private static func kind(for branch: LocalBranch, count: Int, remotes: RemoteRead) -> LocalWorkKind? {
        switch branch.state {
        case .gone: return .goneOnGitHub(count)
        case .none, .local:
            guard case .read(let found) = remotes else { return nil }
            return found.hasBranch(named: branch.name) ? .commits(count) : .neverPushed(count)
        case .inStep, .behind, .ahead: return .commits(count)
        }
    }

    private enum RemoteRead {
        case notRead, read(RemoteBranches), failed
    }

    private struct RemoteBranches {
        let remotes: [String]
        let refs: Set<String>

        func hasBranch(named name: String) -> Bool {
            remotes.contains { refs.contains($0 + remoteSeparator + name) }
        }
    }

    private static func remoteBranches(in repo: URL) async -> RemoteBranches? {
        let remotes = await Git.run(remoteNames, in: repo, timeout: timeout)
        let refs = await Git.run(remoteBranchNames, in: repo, timeout: timeout)
        guard remotes.ok, refs.ok else { return nil }
        return RemoteBranches(
            remotes: remotes.stdout.split(separator: "\n").map(String.init),
            refs: Set(refs.stdout.split(separator: "\n").map(String.init))
        )
    }

    private static func commitExists(_ sha: String, in repo: URL) async -> Bool {
        await Git.run(commitCheck + [sha + commitSuffix], in: repo, timeout: timeout).ok
    }

    private static func failure(_ name: String, _ repo: URL, _ reason: String) -> LocalWorkFailure {
        LocalWorkFailure(name: name, path: repo.path, part: .branches, reason: reason)
    }
}

extension LocalWorkReader {
    static let ageFileLimit = 200

    private static let detachedBranch = BackToMainItem.detachedLabel
    private static let gitDirRead = ["rev-parse", "--absolute-git-dir"]
    private static let headRead = ["rev-parse", "--verify", "-q", "HEAD"]
    private static let keepingRefs = ["for-each-ref", "--contains"]
    private static let keepingRefsLimit = ["--count=1", "refs/heads", "refs/tags", "refs/remotes"]
    private static let commitsOnNoRef = ["rev-list", "--count"]
    private static let noRefs = ["--not", "--branches", "--tags", "--remotes"]
    private static let commitDate = ["log", "-1", "--format=%ct"]
    private static let stashDates = ["stash", "list", "--format=%ct"]
    private static let commonDirRead = ["rev-parse", "--path-format=absolute", "--git-common-dir"]
    private static let adminFolders = "worktrees"
    private static let adminPointer = "gitdir"
    private static let dotGit = ".git"
    private static let rebaseHeadNames = ["rebase-merge/head-name", "rebase-apply/head-name"]
    private static let originalTipNames = ["rebase-merge/orig-head", "rebase-apply/orig-head", "BISECT_START"]
    private static let commitIDLengths: Set<Int> = [40, 64]
    private static let hexDigits = Set("0123456789abcdefABCDEF".utf8)
    private static let pathSeparator: Character = "/"
    private static let currentFolder = "."
    private static let parentFolder = ".."

    private struct Checkout {
        let path: String
        let branch: String?
        let head: String?
        let worktreeName: String?
        let isRead: Bool
    }

    static func isCommitID(_ text: String) -> Bool {
        commitIDLengths.contains(text.utf8.count) && text.utf8.allSatisfy(hexDigits.contains)
    }

    private enum OriginalTips {
        case leftToBranch, read([String], complete: Bool)
    }

    private enum GitFile {
        case text(String), missing, unreadable
    }

    static func modificationDate(_ path: String) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
    }

    static func read(
        repoName: String, repo: URL, entry: RepoLive, listing: LocalBranches.Listing, proofs: [String: MergedProof],
        inspect: @Sendable (String) -> Bool
    ) async -> LocalWork {
        let branches = await branchWork(repoName: repoName, repo: repo, listing: listing, proofs: proofs)
        let checkouts = await checkoutWork(repoName: repoName, repo: repo, entry: entry, inspect: inspect)
        return LocalWork(items: branches.items + checkouts.items, failures: branches.failures + checkouts.failures)
    }

    static func checkoutWork(
        repoName: String, repo: URL, entry: RepoLive, inspect: @Sendable (String) -> Bool,
        modified: @Sendable (String) -> Date? = { LocalWorkReader.modificationDate($0) }
    ) async -> LocalWork {
        guard entry.worktreesListed else {
            return LocalWork(items: [], failures: [failure(repoName, repo, .worktrees, LocalWorkCopy.worktreesUnlisted)])
        }
        var work = LocalWork()
        let checkouts = await checkouts(repo: repo, entry: entry, inspect: inspect)
        for checkout in checkouts where checkout.isRead {
            work = merged(work, await uncommittedWork(repoName: repoName, repo: repo, checkout: checkout, modified: modified))
        }
        for checkout in checkouts where checkout.branch == nil {
            work = merged(work, await detachedWork(repoName: repoName, repo: repo, checkout: checkout))
        }
        return merged(work, await stashWork(repoName: repoName, repo: repo))
    }

    private static func uncommittedWork(
        repoName: String, repo: URL, checkout: Checkout, modified: @Sendable (String) -> Date?
    ) async -> LocalWork {
        let found = await RepoInspector.changedFilesResult(in: URL(fileURLWithPath: checkout.path), includeUntracked: true)
        if let reason = found.failure { return LocalWork(items: [], failures: [failure(repoName, repo, .uncommittedFiles, reason)]) }
        guard !found.files.isEmpty else { return LocalWork() }
        let touched = found.files.prefix(ageFileLimit).compactMap { modified(checkout.path + "/" + $0.path) }.max()
        return LocalWork(items: [item(repoName, repo, checkout, .uncommitted(found.files.count), touched)], failures: [])
    }

    private static func checkouts(repo: URL, entry: RepoLive, inspect: @Sendable (String) -> Bool) async -> [Checkout] {
        let ownBranch = entry.branch == detachedBranch ? nil : entry.branch
        let ownHead = ownBranch == nil ? await headSHA(in: repo) : nil
        let own = Checkout(path: repo.path, branch: ownBranch, head: ownHead, worktreeName: nil, isRead: true)
        let linked = entry.worktrees.map { tree in
            Checkout(
                path: tree.path, branch: tree.branch == detachedBranch ? nil : tree.branch, head: tree.head.isEmpty ? nil : tree.head,
                worktreeName: tree.folderName, isRead: !tree.prunable && inspect(tree.path)
            )
        }
        return [own] + linked
    }

    private static func headSHA(in repo: URL) async -> String? {
        let result = await Git.run(headRead, in: repo, timeout: timeout)
        return result.ok && !result.trimmed.isEmpty ? result.trimmed : nil
    }

    private static func detachedWork(repoName: String, repo: URL, checkout: Checkout) async -> LocalWork {
        func failed(_ reason: String) -> LocalWork { LocalWork(items: [], failures: [failure(repoName, repo, .worktrees, reason)]) }
        guard let head = checkout.head else { return failed(LocalWorkCopy.commitsUnread) }
        guard case .read(let original, let complete) = await originalTips(of: checkout, in: repo) else { return LocalWork() }
        let nothingToList = complete ? LocalWork() : failed(LocalWorkCopy.gitFolderUnread)
        let tips = [head] + original.filter { $0 != head }
        if tips.count == 1 {
            let kept = await Git.run(keepingRefs + [head] + keepingRefsLimit, in: repo, timeout: timeout)
            guard kept.ok else { return failed(RepoInspector.failureMessage(kept)) }
            guard kept.trimmed.isEmpty else { return nothingToList }
        }
        let count = await Git.run(commitsOnNoRef + tips + noRefs, in: repo, timeout: timeout)
        guard count.ok else { return failed(RepoInspector.failureMessage(count)) }
        guard let commits = Int(count.trimmed) else { return failed(LocalWorkCopy.commitsUnread) }
        guard commits > 0 else { return nothingToList }
        var touched: Date?
        for tip in tips {
            let date = await Git.run(commitDate + [tip], in: repo, timeout: timeout)
            guard date.ok, let seconds = TimeInterval(date.trimmed) else { continue }
            touched = max(touched ?? .distantPast, Date(timeIntervalSince1970: seconds))
        }
        return LocalWork(items: [item(repoName, repo, checkout, .detached(commits), touched)], failures: [])
    }

    // The commits a stopped rebase or a bisect moved HEAD off, unless a rebase of a branch leaves them to that branch's own row.
    private static func originalTips(of checkout: Checkout, in repo: URL) async -> OriginalTips {
        guard let gitDir = await gitDirectory(of: checkout, in: repo) else { return .read([], complete: false) }
        let headNames = rebaseHeadNames.map { gitFile(gitDir, $0) }
        if headNames.contains(where: { if case .text(let name) = $0 { return name.hasPrefix(LocalBranches.localRefsPrefix) } else { return false } }) {
            return .leftToBranch
        }
        var unreadable = headNames.contains { if case .unreadable = $0 { return true } else { return false } }
        var tips: [String] = []
        for name in originalTipNames {
            switch gitFile(gitDir, name) {
            case .missing: continue
            case .unreadable: unreadable = true
            case .text(let tip):
                guard isCommitID(tip), await commitExists(tip, in: repo) else { continue }
                tips.append(tip)
            }
        }
        return .read(tips, complete: !unreadable)
    }

    private static func gitFile(_ gitDir: URL, _ name: String) -> GitFile {
        do {
            let text = try String(contentsOf: gitDir.appendingPathComponent(name), encoding: .utf8)
            return .text(text.trimmingCharacters(in: .whitespacesAndNewlines))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return .missing
        } catch {
            return .unreadable
        }
    }

    private static func gitDirectory(of checkout: Checkout, in repo: URL) async -> URL? {
        if checkout.worktreeName == nil {
            let result = await Git.run(gitDirRead, in: repo, timeout: timeout)
            return result.ok ? URL(fileURLWithPath: result.trimmed) : nil
        }
        let common = await Git.run(commonDirRead, in: repo, timeout: timeout)
        guard common.ok else { return nil }
        let admin = URL(fileURLWithPath: common.trimmed).appendingPathComponent(adminFolders, isDirectory: true)
        let folders = (try? FileManager.default.contentsOfDirectory(at: admin, includingPropertiesForKeys: nil)) ?? []
        let target = lexicallyNormalized(checkout.path + String(pathSeparator) + dotGit)
        return folders.first { folder in
            guard let text = try? String(contentsOf: folder.appendingPathComponent(adminPointer), encoding: .utf8) else { return false }
            let pointer = text.trimmingCharacters(in: .whitespacesAndNewlines)
            let absolute = pointer.first == pathSeparator ? pointer : folder.path + String(pathSeparator) + pointer
            return lexicallyNormalized(absolute) == target
        }
    }

    // Folds `.` and `..` as text, so nothing under a worktree outside the chosen folders is touched.
    private static func lexicallyNormalized(_ path: String) -> String {
        let folded = path.split(separator: pathSeparator).reduce(into: [Substring]()) { parts, part in
            switch part {
            case Substring(currentFolder): break
            case Substring(parentFolder): _ = parts.popLast()
            default: parts.append(part)
            }
        }
        return String(pathSeparator) + folded.joined(separator: String(pathSeparator))
    }

    private static func stashWork(repoName: String, repo: URL) async -> LocalWork {
        let result = await Git.run(stashDates, in: repo, timeout: timeout)
        guard result.ok else {
            return LocalWork(items: [], failures: [failure(repoName, repo, .stashes, RepoInspector.failureMessage(result))])
        }
        let dates = result.stdout.split(separator: "\n").map { TimeInterval($0).map { Date(timeIntervalSince1970: $0) } }
        guard !dates.isEmpty else { return LocalWork() }
        let stash = LocalWorkItem(
            repoName: repoName, repoPath: repo.path, folder: repo.path, branch: nil, worktreeName: nil,
            kind: .stashes(dates.count), lastTouched: dates.compactMap { $0 }.min()
        )
        return LocalWork(items: [stash], failures: [])
    }

    private static func item(_ repoName: String, _ repo: URL, _ checkout: Checkout, _ kind: LocalWorkKind, _ touched: Date?) -> LocalWorkItem {
        LocalWorkItem(
            repoName: repoName, repoPath: repo.path, folder: checkout.path, branch: checkout.branch,
            worktreeName: checkout.worktreeName, kind: kind, lastTouched: touched
        )
    }

    private static func failure(_ name: String, _ repo: URL, _ part: LocalWorkPart, _ reason: String) -> LocalWorkFailure {
        LocalWorkFailure(name: name, path: repo.path, part: part, reason: reason)
    }

    // One failure per part keeps LocalWorkFailure.id unique for a repo.
    private static func merged(_ first: LocalWork, _ second: LocalWork) -> LocalWork {
        let extra = second.failures.filter { new in !first.failures.contains { $0.part == new.part } }
        return LocalWork(items: first.items + second.items, failures: first.failures + extra)
    }
}
