import Foundation

struct RestoreFacts: Equatable {
    let branchTip: String?
    let branchWorktree: String?
    let mainCheckoutDirty: Bool
    let worktreeDirty: Bool
    let existingBranches: Set<String>
}

enum NewBranchReason: Equatable {
    case moved(commits: Int)
    case deleted
    case detached
}

enum RestoreMode: Equatable {
    case usual(branch: String)
    case inWorktree(branch: String, path: String)
    case newBranch(suggested: String, reason: NewBranchReason)
    case waiting(reason: String)
}

enum RestoreOutcome: Equatable {
    case restored(files: Int, branch: String, repo: String)
    case failed(reason: String)
}

enum RestorePlanner {
    private static let restoredSuffix = "restored"
    private static let goneReason = "This stash no longer exists"

    static func mode(for stash: RepoSyncStash, facts: RestoreFacts, commitsSinceStash: Int) -> RestoreMode {
        let mainWaiting = RestoreMode.waiting(reason: waitingReason(folder: stash.repoName))
        guard let branch = stash.branch else {
            if facts.mainCheckoutDirty { return mainWaiting }
            return .newBranch(suggested: deduped(restoredSuffix, existing: facts.existingBranches), reason: .detached)
        }
        guard let tip = facts.branchTip else {
            if facts.mainCheckoutDirty { return mainWaiting }
            return .newBranch(suggested: suggestedName(for: branch, existing: facts.existingBranches), reason: .deleted)
        }
        if tip != stash.base {
            if facts.mainCheckoutDirty { return mainWaiting }
            let suggested = suggestedName(for: branch, existing: facts.existingBranches)
            return .newBranch(suggested: suggested, reason: .moved(commits: commitsSinceStash))
        }
        if let worktree = facts.branchWorktree {
            if facts.worktreeDirty { return .waiting(reason: waitingReason(folder: URL(fileURLWithPath: worktree).lastPathComponent)) }
            return .inWorktree(branch: branch, path: worktree)
        }
        if facts.mainCheckoutDirty { return mainWaiting }
        return .usual(branch: branch)
    }

    static func suggestedName(for branch: String, existing: Set<String>) -> String {
        deduped("\(branch)-\(restoredSuffix)", existing: existing)
    }

    static func facts(for stash: RepoSyncStash) async -> (RestoreFacts, commitsSinceStash: Int) {
        let repo = URL(fileURLWithPath: stash.repoPath)
        var tip: String?
        if let branch = stash.branch {
            let result = await Git.run(["rev-parse", "--verify", "-q", "refs/heads/\(branch)"], in: repo, timeout: 10)
            tip = result.ok ? result.trimmed : nil
        }

        let ownPath = repo.resolvingSymlinksInPath().path
        let linked = await SyncEngine.worktrees(in: repo).filter {
            URL(fileURLWithPath: $0.path).resolvingSymlinksInPath().path != ownPath
        }
        let worktree = stash.branch.flatMap { branch in linked.first { $0.branch == branch }?.path }

        let mainDirty = !(await RepoInspector.changedFiles(in: repo, includeUntracked: false)).isEmpty
        var worktreeDirty = false
        if let worktree {
            worktreeDirty = !(await RepoInspector.changedFiles(in: URL(fileURLWithPath: worktree), includeUntracked: false)).isEmpty
        }

        let refs = await Git.run(["for-each-ref", "--format=%(refname:short)", "refs/heads"], in: repo, timeout: 10)
        let existing = Set(refs.stdout.split(whereSeparator: \.isNewline).map(String.init))

        var commits = 0
        if let tip {
            let count = await Git.run(["rev-list", "--count", "\(stash.base)..\(tip)"], in: repo, timeout: 30)
            commits = count.ok ? Int(count.trimmed) ?? 0 : 0
        }

        let facts = RestoreFacts(
            branchTip: tip, branchWorktree: worktree, mainCheckoutDirty: mainDirty,
            worktreeDirty: worktreeDirty, existingBranches: existing
        )
        return (facts, commits)
    }

    static func restore(_ stash: RepoSyncStash, mode: RestoreMode, newBranch: String?) async -> RestoreOutcome {
        let repo = URL(fileURLWithPath: stash.repoPath)
        guard let position = await Stashes.position(of: stash.hash, in: repo) else { return .failed(reason: goneReason) }

        let fresh = await facts(for: stash)
        let current = self.mode(for: stash, facts: fresh.0, commitsSinceStash: fresh.commitsSinceStash)
        if let refusal = refusal(requested: mode, current: current, facts: fresh.0, repoName: stash.repoName) {
            return .failed(reason: refusal)
        }

        switch mode {
        case .usual(let branch):
            let switched = await Git.run(["switch", branch], in: repo, timeout: 60)
            guard switched.ok else { return .failed(reason: SyncEngine.firstLine(switched.stderr)) }
            return await applyAndDrop(stash, in: repo, branch: branch)
        case .inWorktree(let branch, let path):
            return await applyAndDrop(stash, in: URL(fileURLWithPath: path), branch: branch)
        case .newBranch(let suggested, _):
            let name = newBranch ?? suggested
            let created = await Git.run(["stash", "branch", name, position], in: repo, timeout: 60)
            guard created.ok else { return .failed(reason: SyncEngine.firstLine(created.stderr)) }
            return .restored(files: stash.files.count, branch: name, repo: stash.repoName)
        case .waiting(let reason):
            return .failed(reason: reason)
        }
    }

    static func delete(_ stash: RepoSyncStash) async -> Bool {
        let repo = URL(fileURLWithPath: stash.repoPath)
        guard let position = await Stashes.position(of: stash.hash, in: repo) else { return false }
        return await Git.run(["stash", "drop", position], in: repo, timeout: 30).ok
    }

    // Re-checked at run time so a stale pane can't apply onto a moved branch or on top of new changes.
    private static func refusal(requested: RestoreMode, current: RestoreMode, facts: RestoreFacts, repoName: String) -> String? {
        if case .newBranch = requested {
            return facts.mainCheckoutDirty ? waitingReason(folder: repoName) : nil
        }
        if requested == current { return nil }
        if case .waiting(let reason) = current { return reason }
        return "\(repoName) changed while this was open, so nothing was restored"
    }

    private static func applyAndDrop(_ stash: RepoSyncStash, in folder: URL, branch: String) async -> RestoreOutcome {
        let repo = URL(fileURLWithPath: stash.repoPath)
        let applied = await Git.run(["stash", "apply", "--index", stash.hash], in: folder, timeout: 60)
        guard applied.ok else { return .failed(reason: SyncEngine.firstLine(applied.stderr)) }
        if let position = await Stashes.position(of: stash.hash, in: repo) {
            let dropped = await Git.run(["stash", "drop", position], in: repo, timeout: 30)
            guard dropped.ok else {
                return .failed(reason: "Put the changes back, but couldn't delete the stash: \(SyncEngine.firstLine(dropped.stderr))")
            }
        }
        return .restored(files: stash.files.count, branch: branch, repo: stash.repoName)
    }

    private static func waitingReason(folder: String) -> String {
        "Waiting: \(folder) has uncommitted changes"
    }

    private static func deduped(_ name: String, existing: Set<String>) -> String {
        guard existing.contains(name) else { return name }
        var counter = 2
        while existing.contains("\(name)-\(counter)") { counter += 1 }
        return "\(name)-\(counter)"
    }
}
