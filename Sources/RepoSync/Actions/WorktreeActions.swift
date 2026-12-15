import Foundation

struct WorktreeDetails: Equatable, Identifiable {
    let repoName: String
    let repoPath: String
    let worktree: Worktree
    let changes: [ChangedFile]
    let ignoredCount: Int
    let firstIgnored: String?
    let hasSubmodules: Bool
    let headIsKept: Bool
    let lastCommit: Date?
    let driveConnected: Bool
    let readError: String?
    // false for a folder outside the repos folder, which is only read when the person acts on it.
    var inspected = true
    // Read only for an entry git can't find; nil reads as unsure.
    var folderCheck: FolderCheck? = nil
    // Another worktree git lists is inside this folder.
    var holdsWorktree = false
    var isRebasing = false
    // True when git's record of a rebase couldn't be read, so one may be running here.
    var isRebaseUnknown = false

    var key: WorktreeKey { WorktreeKey(repoPath: repoPath, path: worktree.path) }
    // Two repos can each have had a worktree at the same path, so the repo is part of what names one.
    var id: WorktreeKey { key }
}

struct WorktreeKey: Hashable {
    let repoPath: String
    let path: String
}

enum WorktreeRemovalResult: Equatable {
    case removed
    case changed
    case failed(reason: String)
}

enum WorktreeClearResult: Equatable {
    case cleared
    case changed
    case keptCommits
    case failed(reason: String)
}

struct WorktreeCleanUp: Equatable {
    var cleared = 0
    var kept = 0
    var failures: [String] = []
}

enum WorktreeRemoval: Equatable {
    case clean
    case withChanges
    case blocked(reason: String)
    case absent(WorktreeAbsence)

    static let folderGone = "Folder is gone"
    static let checking = "Checking this folder for changes…"
    static let holdsRepo = "Another repo is inside its folder"
    static let rebasing = "In the middle of a rebase"
    static let rebaseUnknown = "Couldn't tell if it's in the middle of a rebase"
    static let notSearched = "Couldn't check its folder for other repos"
}

enum WorktreeActions {
    static let detached = "detached"

    private static let untracked = "?"
    private static let ignored = "!"

    // `others` is what git lists for the repo, when the caller already has it.
    static func details(
        repoName: String, repo: URL, worktree: Worktree, others: [Worktree]? = nil, inspect: Bool = true, probe: FolderProbe = .live
    ) async -> WorktreeDetails {
        let folder = URL(fileURLWithPath: worktree.path)
        let connected = isDriveConnected(path: worktree.path, mountedVolumes: mountedVolumeNames())
        let isDetached = worktree.branch == detached

        let headIsKept = isDetached ? await Self.headIsKept(worktree.head, in: repo) : true

        var lastCommit: Date?
        if !worktree.head.isEmpty {
            let log = await Git.run(["log", "-1", "--format=%ct", worktree.head], in: repo, timeout: 10)
            if log.ok, let seconds = TimeInterval(log.trimmed) { lastCommit = Date(timeIntervalSince1970: seconds) }
        }

        guard !worktree.prunable else {
            return WorktreeDetails(repoName: repoName, repoPath: repo.path, worktree: worktree, changes: [], ignoredCount: 0, firstIgnored: nil, hasSubmodules: false, headIsKept: headIsKept, lastCommit: lastCommit, driveConnected: connected, readError: nil, folderCheck: FolderCheck.of(worktree.path, probe: probe))
        }

        let rebases = await RebaseState.read(in: repo)
        let isRebasing = rebases?.isBusy(worktree.path) ?? false
        let listed: [Worktree]
        if let others { listed = others } else { listed = await SyncEngine.worktrees(in: repo) }
        let holdsWorktree = NestedRepos.worktree(among: listed.filter { !$0.prunable }.map(\.path), inside: worktree.path) != nil

        guard inspect else {
            return WorktreeDetails(repoName: repoName, repoPath: repo.path, worktree: worktree, changes: [], ignoredCount: 0, firstIgnored: nil, hasSubmodules: false, headIsKept: headIsKept, lastCommit: lastCommit, driveConnected: connected, readError: nil, inspected: false, holdsWorktree: holdsWorktree, isRebasing: isRebasing, isRebaseUnknown: rebases == nil)
        }

        var readError: String?
        let changed = await RepoInspector.changedFilesResult(in: folder, includeUntracked: true)
        readError = changed.failure

        let unsaved = await unsavedFiles(in: folder)
        readError = readError ?? unsaved.failure
        let ignoredPaths = unsaved.files.filter { $0.status == ignored }.map(\.path)

        var hasSubmodules = false
        if FileManager.default.fileExists(atPath: folder.appendingPathComponent(".gitmodules").path) {
            let submodules = await Git.run(["submodule", "status"], in: folder, timeout: 30)
            if submodules.ok {
                hasSubmodules = !submodules.trimmed.isEmpty
            } else if readError == nil {
                readError = failureText(submodules)
            }
        }

        return WorktreeDetails(repoName: repoName, repoPath: repo.path, worktree: worktree, changes: changed.files, ignoredCount: ignoredPaths.count, firstIgnored: ignoredPaths.first, hasSubmodules: hasSubmodules, headIsKept: headIsKept, lastCommit: lastCommit, driveConnected: connected, readError: readError, holdsWorktree: holdsWorktree, isRebasing: isRebasing, isRebaseUnknown: rebases == nil)
    }

    // Everything git status lists, ignored files with the rest; a whole ignored folder, or an untracked repo, is one path ending in a slash.
    private static func unsavedFiles(in folder: URL) async -> (files: [ChangedFile], failure: String?) {
        let result = await Git.run(["status", "--porcelain", "-z", "--ignored=matching", "--untracked-files=all"], in: folder, timeout: 30)
        guard result.ok else { return ([], failureText(result)) }
        return (RepoInspector.parseStatus(result.stdout), nil)
    }

    static func removal(for details: WorktreeDetails) -> WorktreeRemoval {
        let absence = WorktreeAbsence(details)
        if let absence, absence != .folderGone { return .absent(absence) }
        if let reason = details.worktree.locked {
            return .blocked(reason: reason.isEmpty ? "Locked" : "Locked: \(reason)")
        }
        if let absence { return .absent(absence) }
        if details.isRebasing { return .blocked(reason: WorktreeRemoval.rebasing) }
        if details.isRebaseUnknown { return .blocked(reason: WorktreeRemoval.rebaseUnknown) }
        if details.holdsWorktree { return .blocked(reason: WorktreeRemoval.holdsRepo) }
        if details.worktree.branch == detached && !details.headIsKept {
            return .blocked(reason: "Detached on commits no branch keeps")
        }
        if !details.inspected { return .blocked(reason: WorktreeRemoval.checking) }
        if details.readError != nil || !details.changes.isEmpty || details.hasSubmodules { return .withChanges }
        return .clean
    }

    static func volumeName(of path: String) -> String? {
        let parts = path.split(separator: "/", omittingEmptySubsequences: true)
        guard parts.count >= 2, parts[0] == "Volumes" else { return nil }
        return String(parts[1])
    }

    static func isDriveConnected(path: String, mountedVolumes: Set<String>) -> Bool {
        guard let volume = volumeName(of: path) else { return true }
        return mountedVolumes.contains(volume)
    }

    // Everything is read again, the folder last: an entry only away, unreadable or come back is left. On a missing folder this deletes only the entry's record, never its branch.
    // A folder that comes back as a clean checkout in the moment between that last read and git's would still be removed by git, ignored files with it.
    static func clearEntry(
        _ confirmed: WorktreeDetails, isConnected: (String) -> Bool = { _ in true }, probe: FolderProbe = .live
    ) async -> WorktreeClearResult {
        let repo = URL(fileURLWithPath: confirmed.repoPath)
        guard let current = await SyncEngine.worktrees(in: repo).first(where: { $0.path == confirmed.worktree.path }),
              current.prunable, current.locked == nil,
              isConnected(current.path), connectedNow()(current.path)
        else { return .changed }
        if current.branch == detached, !(await headIsKept(current.head, in: repo)) { return .keptCommits }
        guard FolderCheck.of(current.path, probe: probe) == .gone else { return .changed }
        let result = await Git.run(["worktree", "remove", current.path], in: repo, timeout: 30)
        return result.ok ? .cleared : .failed(reason: failureText(result))
    }

    static func headIsKept(_ head: String, in repo: URL) async -> Bool {
        guard !head.isEmpty else { return false }
        let kept = await Git.run(["for-each-ref", "--contains", head, "--count=1", "--format=%(refname)", "refs/heads", "refs/tags", "refs/remotes"], in: repo, timeout: 10)
        return kept.ok && !kept.trimmed.isEmpty
    }

    // Read again when the person confirms, so a folder that changed after the confirmation was shown is never removed.
    static func remove(confirmed: WorktreeDetails, allowsForce: Bool = true) async -> WorktreeRemovalResult {
        let repo = URL(fileURLWithPath: confirmed.repoPath)
        let listed = await SyncEngine.worktrees(in: repo)
        guard let current = listed.first(where: { $0.path == confirmed.worktree.path }) else { return .changed }
        let others = listed.filter { $0.path != current.path }
        let fresh = await details(repoName: confirmed.repoName, repo: repo, worktree: current, others: others)
        guard !decisionChanged(from: confirmed, to: fresh) else { return .changed }
        let force: [String]
        switch removal(for: fresh) {
        case .blocked(let reason): return .failed(reason: reason)
        case .absent(let absence): return .failed(reason: absence.text)
        case .withChanges:
            guard allowsForce else { return .changed }
            force = ["--force"]
        case .clean: force = []
        }
        switch await nestedRepos(in: current, others: others) {
        case .none: break
        case .worktree, .work: return .failed(reason: WorktreeRemoval.holdsRepo)
        case .unsure: return .failed(reason: WorktreeRemoval.notSearched)
        }
        let result = await Git.run(["worktree", "remove"] + force + [fresh.worktree.path], in: repo, timeout: 60)
        return result.ok ? .removed : .failed(reason: failureText(result))
    }

    // Untracked paths are searched too, since git lists a repo among them as one folder without saying what's in it.
    private static func nestedRepos(in worktree: Worktree, others: [Worktree]) async -> NestedRepos.Finding {
        let folder = URL(fileURLWithPath: worktree.path)
        let unsaved = await unsavedFiles(in: folder)
        guard unsaved.failure == nil else { return .unsure }
        let paths = unsaved.files.filter { [untracked, ignored].contains($0.status) }.map(\.path)
        return await NestedRepos.check(folder: folder, ignored: paths, otherWorktrees: others.map(\.path))
    }

    static func decisionChanged(from confirmed: WorktreeDetails, to fresh: WorktreeDetails) -> Bool {
        removal(for: confirmed) != removal(for: fresh)
            || confirmed.worktree.head != fresh.worktree.head
            || confirmed.worktree.locked != fresh.worktree.locked
            || confirmed.changes != fresh.changes
            || confirmed.ignoredCount != fresh.ignoredCount
            || confirmed.firstIgnored != fresh.firstIgnored
    }

    // Each entry is cleared on its own rather than with a repo-wide `git worktree prune`, which would also drop an entry whose drive was unplugged after the listing.
    static func cleanUpStale(
        _ all: [WorktreeDetails], isConnected: (String) -> Bool = { _ in true }, probe: FolderProbe = .live
    ) async -> WorktreeCleanUp {
        var result = WorktreeCleanUp(kept: WorktreeListing.keptCount(all))
        for entry in all where WorktreeListing.canClear(entry) {
            switch await clearEntry(entry, isConnected: isConnected, probe: probe) {
            case .cleared: result.cleared += 1
            case .keptCommits: result.kept += 1
            case .changed: break
            case .failed(let reason): result.failures.append("\(entry.worktree.path): \(reason)")
            }
        }
        return result
    }

    static func connectedNow() -> (String) -> Bool {
        let mounted = mountedVolumeNames()
        return { isDriveConnected(path: $0, mountedVolumes: mounted) }
    }

    private static func mountedVolumeNames() -> Set<String> {
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: []) ?? []
        return Set(urls.map(\.lastPathComponent))
    }

    private static func failureText(_ result: CommandResult) -> String {
        let message = SyncEngine.firstLine(result.stderr)
        return result.timedOut || message.isEmpty ? "Timed out" : message
    }
}
