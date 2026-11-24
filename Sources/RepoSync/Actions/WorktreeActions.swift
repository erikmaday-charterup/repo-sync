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

    var id: String { worktree.path }
}

enum WorktreeRemovalResult: Equatable {
    case removed
    case changed
    case failed(reason: String)
}

enum WorktreeRemoval: Equatable {
    case clean
    case withChanges
    case blocked(reason: String)

    static let folderGone = "Folder is gone"
    static let checking = "Checking this folder for changes…"
}

enum WorktreeActions {
    static func details(repoName: String, repo: URL, worktree: Worktree, inspect: Bool = true) async -> WorktreeDetails {
        let folder = URL(fileURLWithPath: worktree.path)
        let connected = isDriveConnected(path: worktree.path, mountedVolumes: mountedVolumeNames())
        let isDetached = worktree.branch == "detached"

        var headIsKept = true
        if isDetached {
            let kept = await Git.run(["for-each-ref", "--contains", worktree.head, "--count=1", "--format=%(refname)", "refs/heads", "refs/tags", "refs/remotes"], in: repo, timeout: 10)
            headIsKept = kept.ok && !kept.trimmed.isEmpty
        }

        var lastCommit: Date?
        if !worktree.head.isEmpty {
            let log = await Git.run(["log", "-1", "--format=%ct", worktree.head], in: repo, timeout: 10)
            if log.ok, let seconds = TimeInterval(log.trimmed) { lastCommit = Date(timeIntervalSince1970: seconds) }
        }

        guard !worktree.prunable, inspect else {
            return WorktreeDetails(repoName: repoName, repoPath: repo.path, worktree: worktree, changes: [], ignoredCount: 0, firstIgnored: nil, hasSubmodules: false, headIsKept: headIsKept, lastCommit: lastCommit, driveConnected: connected, readError: nil, inspected: worktree.prunable)
        }

        var readError: String?
        let changed = await RepoInspector.changedFilesResult(in: folder, includeUntracked: true)
        readError = changed.failure

        var ignored: [String] = []
        let ignoredResult = await Git.run(["status", "--porcelain", "--ignored=matching", "--untracked-files=all"], in: folder, timeout: 30)
        if ignoredResult.ok {
            ignored = ignoredResult.stdout.split(whereSeparator: \.isNewline).filter { $0.hasPrefix("!! ") }.map { String($0.dropFirst(3)) }
        } else if readError == nil {
            readError = failureText(ignoredResult)
        }

        var hasSubmodules = false
        if FileManager.default.fileExists(atPath: folder.appendingPathComponent(".gitmodules").path) {
            let submodules = await Git.run(["submodule", "status"], in: folder, timeout: 30)
            if submodules.ok {
                hasSubmodules = !submodules.trimmed.isEmpty
            } else if readError == nil {
                readError = failureText(submodules)
            }
        }

        return WorktreeDetails(repoName: repoName, repoPath: repo.path, worktree: worktree, changes: changed.files, ignoredCount: ignored.count, firstIgnored: ignored.first, hasSubmodules: hasSubmodules, headIsKept: headIsKept, lastCommit: lastCommit, driveConnected: connected, readError: readError)
    }

    static func removal(for details: WorktreeDetails) -> WorktreeRemoval {
        if let reason = details.worktree.locked {
            return .blocked(reason: reason.isEmpty ? "Locked" : "Locked: \(reason)")
        }
        if details.worktree.prunable { return .blocked(reason: WorktreeRemoval.folderGone) }
        if details.worktree.branch == "detached" && !details.headIsKept {
            return .blocked(reason: "Detached on commits no branch keeps")
        }
        if !details.inspected { return .blocked(reason: WorktreeRemoval.checking) }
        if details.readError != nil || !details.changes.isEmpty || details.hasSubmodules { return .withChanges }
        return .clean
    }

    static func isDriveConnected(path: String, mountedVolumes: Set<String>) -> Bool {
        let parts = path.split(separator: "/", omittingEmptySubsequences: true)
        guard parts.count >= 2, parts[0] == "Volumes" else { return true }
        return mountedVolumes.contains(String(parts[1]))
    }

    // Read again when the person confirms, so a folder that changed after the confirmation was shown is never removed.
    static func remove(confirmed: WorktreeDetails) async -> WorktreeRemovalResult {
        let repo = URL(fileURLWithPath: confirmed.repoPath)
        guard let current = await SyncEngine.worktrees(in: repo).first(where: { $0.path == confirmed.worktree.path }) else {
            return .changed
        }
        let fresh = await details(repoName: confirmed.repoName, repo: repo, worktree: current)
        guard !decisionChanged(from: confirmed, to: fresh) else { return .changed }
        let force: [String]
        switch removal(for: fresh) {
        case .blocked(let reason): return .failed(reason: reason)
        case .withChanges: force = ["--force"]
        case .clean: force = []
        }
        let result = await Git.run(["worktree", "remove"] + force + [fresh.worktree.path], in: repo, timeout: 60)
        return result.ok ? .removed : .failed(reason: failureText(result))
    }

    static func decisionChanged(from confirmed: WorktreeDetails, to fresh: WorktreeDetails) -> Bool {
        removal(for: confirmed) != removal(for: fresh)
            || confirmed.worktree.head != fresh.worktree.head
            || confirmed.worktree.locked != fresh.worktree.locked
            || confirmed.changes != fresh.changes
            || confirmed.ignoredCount != fresh.ignoredCount
            || confirmed.firstIgnored != fresh.firstIgnored
    }

    // `git worktree prune` takes every prunable entry in a repo, so the entries are read again now and a repo with one on a drive that isn't connected is left alone.
    static func cleanUpStale(_ all: [WorktreeDetails], isConnected: (String) -> Bool = connectedNow()) async -> Int {
        let repoPaths = Set(all.filter { $0.worktree.prunable && $0.worktree.locked == nil }.map(\.repoPath))
        var cleared = 0
        for repoPath in repoPaths.sorted() {
            let repo = URL(fileURLWithPath: repoPath)
            let stale = await SyncEngine.worktrees(in: repo).filter { $0.prunable && $0.locked == nil }
            guard !stale.isEmpty, stale.allSatisfy({ isConnected($0.path) }) else { continue }
            let result = await Git.run(["worktree", "prune"], in: repo, timeout: 30)
            if result.ok { cleared += stale.count }
        }
        return cleared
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
