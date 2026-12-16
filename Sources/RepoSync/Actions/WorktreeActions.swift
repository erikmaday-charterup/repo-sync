import Foundation

struct WorktreeDetails: Equatable, Identifiable {
    let repoName: String
    let repoPath: String
    let worktree: Worktree
    let changes: [ChangedFile]
    // As git names them, so a folder that is ignored as a whole is one name.
    let ignored: [String]
    let hasSubmodules: Bool
    let headIsKept: Bool
    let lastCommit: Date?
    let driveConnected: Bool
    let readError: String?
    // false for a folder outside the repos folder, which is only read when the person acts on it.
    var inspected = true
    // Read only for an entry git can't find; nil reads as unsure.
    var folderCheck: FolderCheck? = nil
    // Another worktree git lists for the repo, as its path inside this folder.
    var worktreeInside: String? = nil
    var isRebasing = false
    // True when git's record of a rebase couldn't be read, so one may be running here.
    var isRebaseUnknown = false
    // git won't remove the folder unforced then, even with nothing in it to lose.
    var keepsUnusedSubmodule = false

    var ignoredCount: Int { ignored.count }
    var firstIgnored: String? { ignored.first }
    var holdsWorktree: Bool { worktreeInside != nil }
    var key: WorktreeKey { WorktreeKey(repoPath: repoPath, path: worktree.path) }
    // Two repos can each have had a worktree at the same path, so the repo is part of what names one.
    var id: WorktreeKey { key }

    // This worktree as git lists it now, with what an earlier look inside its folder found.
    func withFolder(from read: WorktreeDetails) -> WorktreeDetails {
        WorktreeDetails(
            repoName: repoName, repoPath: repoPath, worktree: worktree, changes: read.changes, ignored: read.ignored,
            hasSubmodules: read.hasSubmodules, headIsKept: headIsKept, lastCommit: lastCommit, driveConnected: driveConnected,
            readError: read.readError, inspected: read.inspected, folderCheck: folderCheck,
            worktreeInside: worktreeInside, isRebasing: isRebasing, isRebaseUnknown: isRebaseUnknown,
            keepsUnusedSubmodule: read.keepsUnusedSubmodule
        )
    }
}

struct WorktreeKey: Hashable {
    let repoPath: String
    let path: String
}

// `gitSaid` is for the log: nobody but git would put it that way.
enum WorktreeRemovalResult: Equatable {
    case removed
    case changed
    case failed(reason: String)
    // Another worktree, or a repo with work in it, is inside the folder.
    case holdsRepo(at: String?)
    // git wouldn't start, for a reason the app has no words for.
    case refused(gitSaid: String)
    // git no longer lists the worktree, but couldn't delete everything in its folder.
    case filesLeft(gitSaid: String)
    // The folder went, but git still lists it.
    case entryLeft(gitSaid: String)
    // git stopped or was stopped on the way, and still lists the worktree.
    case unfinished(gitSaid: String)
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

    static let unusedSubmodule = "A submodule it no longer uses has unpushed commits"
    static let submoduleNotChecked = "Couldn't check a submodule it no longer uses"
    static let submoduleInTheWay = "Git won't remove a folder that keeps a submodule it no longer uses"

    static func unusedSubmodule(named name: String) -> String {
        "\(unusedSubmodule): \(name)"
    }

    static func submoduleNotChecked(named name: String) -> String {
        "\(submoduleNotChecked): \(name)"
    }

    static func submoduleInTheWay(named name: String) -> String {
        "\(submoduleInTheWay): \(name)"
    }

    static func repoInside(at path: String?) -> String {
        path.map { "\(holdsRepo), at \($0)" } ?? holdsRepo
    }
}

enum WorktreeActions {
    static let detached = "detached"

    private static let ignoredStatus = "!"
    // What git exits with when it checks first and won't go on; a delete that failed on the way exits with another.
    private static let refusalStatus: Int32 = 128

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
            return WorktreeDetails(repoName: repoName, repoPath: repo.path, worktree: worktree, changes: [], ignored: [], hasSubmodules: false, headIsKept: headIsKept, lastCommit: lastCommit, driveConnected: connected, readError: nil, folderCheck: FolderCheck.of(worktree.path, probe: probe))
        }

        let rebases = await RebaseState.read(in: repo)
        let isRebasing = rebases?.isBusy(worktree.path) ?? false
        let listed: [Worktree]
        if let others { listed = others } else { listed = await SyncEngine.worktrees(in: repo) }
        let worktreeInside = NestedRepos.worktree(among: listed.filter { !$0.prunable }.map(\.path), inside: worktree.path)

        guard inspect else {
            return WorktreeDetails(repoName: repoName, repoPath: repo.path, worktree: worktree, changes: [], ignored: [], hasSubmodules: false, headIsKept: headIsKept, lastCommit: lastCommit, driveConnected: connected, readError: nil, inspected: false, worktreeInside: worktreeInside, isRebasing: isRebasing, isRebaseUnknown: rebases == nil)
        }

        var readError: String?
        let changed = await RepoInspector.changedFilesResult(in: folder, includeUntracked: true)
        let hidden = await RepoInspector.hiddenEdits(in: folder)
        let changes = RepoInspector.merged(changed.files, hidden.files)
        readError = changed.failure ?? hidden.failure

        var ignored: [String] = []
        let ignoredResult = await Git.run(["status", "--porcelain", "-z", "--ignored=matching", "--untracked-files=all"], in: folder, timeout: 30)
        if ignoredResult.ok {
            ignored = RepoInspector.parseStatus(ignoredResult.stdout).filter { $0.status == ignoredStatus }.map(\.path)
        } else if readError == nil {
            readError = failureText(ignoredResult)
        }

        // The same reading the search before removal skips submodules by, so none is skipped that the warning doesn't name.
        let submodules = await NestedRepos.registeredSubmodules(in: folder, timeout: 30)
        let hasSubmodules = submodules?.isEmpty != true
        let keepsUnusedSubmodule = hasSubmodules ? false : await NestedRepos.firstUnusedSubmodule(in: folder, registered: submodules) != nil

        return WorktreeDetails(repoName: repoName, repoPath: repo.path, worktree: worktree, changes: changes, ignored: ignored, hasSubmodules: hasSubmodules, headIsKept: headIsKept, lastCommit: lastCommit, driveConnected: connected, readError: readError, worktreeInside: worktreeInside, isRebasing: isRebasing, isRebaseUnknown: rebases == nil, keepsUnusedSubmodule: keepsUnusedSubmodule)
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
    static func remove(confirmed: WorktreeDetails, allowsForce: Bool = true, timeLimit: TimeInterval = 60) async -> WorktreeRemovalResult {
        let repo = URL(fileURLWithPath: confirmed.repoPath)
        let listed = await SyncEngine.worktrees(in: repo)
        guard let current = listed.first(where: { $0.path == confirmed.worktree.path }) else { return .changed }
        let others = listed.filter { $0.path != current.path }
        let fresh = await details(repoName: confirmed.repoName, repo: repo, worktree: current, others: others)
        guard !decisionChanged(from: confirmed, to: fresh) else { return .changed }
        let force: [String]
        switch removal(for: fresh) {
        case .blocked(WorktreeRemoval.holdsRepo): return .holdsRepo(at: fresh.worktreeInside)
        case .blocked(let reason): return .failed(reason: reason)
        case .absent(let absence): return .failed(reason: absence.text)
        case .withChanges:
            guard allowsForce else { return .changed }
            force = ["--force"]
        case .clean: force = []
        }
        switch await NestedRepos.check(folder: URL(fileURLWithPath: current.path), otherWorktrees: others.map(\.path)) {
        case .none: break
        case .worktree(let path), .work(let path): return .holdsRepo(at: path)
        case .unusedSubmodule(let name): return .failed(reason: WorktreeRemoval.unusedSubmodule(named: name))
        case .uncheckedSubmodule(let name): return .failed(reason: WorktreeRemoval.submoduleNotChecked(named: name))
        case .unsure: return .failed(reason: WorktreeRemoval.notSearched)
        }
        let result = await Git.run(["worktree", "remove"] + force + [fresh.worktree.path], in: repo, timeout: timeLimit)
        return result.ok ? .removed : await afterFailure(result, of: current.path, in: repo, isForced: !force.isEmpty)
    }

    // git deletes the files first, then its record of the worktree even when some files stayed, so a failure can leave any part of it.
    private static func afterFailure(_ result: CommandResult, of path: String, in repo: URL, isForced: Bool) async -> WorktreeRemovalResult {
        let gitSaid = failureText(result)
        guard let listed = await SyncEngine.listedWorktrees(in: repo) else { return .unfinished(gitSaid: gitSaid) }
        guard listed.others.contains(where: { $0.path == path }) else {
            return FileManager.default.fileExists(atPath: path) ? .filesLeft(gitSaid: gitSaid) : .removed
        }
        if FolderCheck.of(path) == .gone { return .entryLeft(gitSaid: gitSaid) }
        guard result.status == refusalStatus, !result.timedOut else { return .unfinished(gitSaid: gitSaid) }
        // git's own words for this are about submodules the folder does use.
        if !isForced, let name = await NestedRepos.firstUnusedSubmodule(in: URL(fileURLWithPath: path)) {
            return .failed(reason: WorktreeRemoval.submoduleInTheWay(named: name))
        }
        return .refused(gitSaid: gitSaid)
    }

    static func decisionChanged(from confirmed: WorktreeDetails, to fresh: WorktreeDetails) -> Bool {
        removal(for: confirmed) != removal(for: fresh)
            || confirmed.worktree.branch != fresh.worktree.branch
            || confirmed.worktree.head != fresh.worktree.head
            || confirmed.worktree.locked != fresh.worktree.locked
            || confirmed.changes != fresh.changes
            || confirmed.hasSubmodules != fresh.hasSubmodules
            || confirmed.ignored != fresh.ignored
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

    static func failureText(_ result: CommandResult) -> String {
        let message = SyncEngine.firstLine(result.stderr)
        return result.timedOut || message.isEmpty ? "Timed out" : message
    }
}
