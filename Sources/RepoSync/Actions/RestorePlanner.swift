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
    case waiting(folder: String)
}

enum RestoreOutcome: Equatable {
    // switchedBranch: the main checkout ended on another branch than it was on before.
    case restored(files: Int, branch: String, repo: String, switchedBranch: Bool)
    case refused(reason: String)
    case failed(reason: String)
}

enum RestorePlanner {
    private static let restoredSuffix = "restored"
    private static let goneReason = "This stash no longer exists"

    static func mode(for stash: RepoSyncStash, facts: RestoreFacts, commitsSinceStash: Int) -> RestoreMode {
        if let folder = dirtyFolder(for: stash, facts: facts) { return .waiting(folder: folder) }
        guard let branch = stash.branch else {
            return .newBranch(suggested: deduped(restoredSuffix, existing: facts.existingBranches), reason: .detached)
        }
        guard let tip = facts.branchTip else {
            return .newBranch(suggested: suggestedName(for: branch, existing: facts.existingBranches), reason: .deleted)
        }
        if tip != stash.base {
            let suggested = suggestedName(for: branch, existing: facts.existingBranches)
            return .newBranch(suggested: suggested, reason: .moved(commits: commitsSinceStash))
        }
        if let worktree = facts.branchWorktree { return .inWorktree(branch: branch, path: worktree) }
        return .usual(branch: branch)
    }

    // The folder a restore would put the changes in, when it has changes of its own; only an unmoved branch open in a worktree goes there.
    private static func dirtyFolder(for stash: RepoSyncStash, facts: RestoreFacts) -> String? {
        if stash.branch != nil, let tip = facts.branchTip, tip == stash.base, let worktree = facts.branchWorktree {
            return facts.worktreeDirty ? URL(fileURLWithPath: worktree).lastPathComponent : nil
        }
        return facts.mainCheckoutDirty ? stash.repoName : nil
    }

    static func suggestedName(for branch: String, existing: Set<String>) -> String {
        deduped("\(branch)-\(restoredSuffix)", existing: existing)
    }

    // Background reads pass a scope so a worktree outside the repos folder is only read when the person restores into it.
    static func facts(for stash: RepoSyncStash, mayRead: (String) -> Bool = { _ in true }) async -> (RestoreFacts, commitsSinceStash: Int) {
        let read = await readFacts(for: stash, mayRead: mayRead)
        return (read.facts, read.commitsSinceStash)
    }

    // A status read that fails counts as dirty, so restore never runs on a checkout it couldn't inspect.
    private static func readFacts(
        for stash: RepoSyncStash, mayRead: (String) -> Bool = { _ in true }
    ) async -> (facts: RestoreFacts, commitsSinceStash: Int, statusFailure: String?) {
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

        let mainStatus = await RepoInspector.changedFilesResult(in: repo, includeUntracked: false)
        var statusFailure = mainStatus.failure.map { statusFailureReason(folder: stash.repoName, message: $0) }
        let mainDirty = mainStatus.failure != nil || !mainStatus.files.isEmpty
        var worktreeDirty = false
        if let worktree, mayRead(worktree) {
            let status = await RepoInspector.changedFilesResult(in: URL(fileURLWithPath: worktree), includeUntracked: false)
            worktreeDirty = status.failure != nil || !status.files.isEmpty
            if statusFailure == nil, let failure = status.failure {
                statusFailure = statusFailureReason(folder: URL(fileURLWithPath: worktree).lastPathComponent, message: failure)
            }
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
        return (facts, commits, statusFailure)
    }

    static func restore(_ stash: RepoSyncStash, mode: RestoreMode, newBranch: String?) async -> RestoreOutcome {
        let repo = URL(fileURLWithPath: stash.repoPath)
        guard await Stashes.position(of: stash.hash, in: repo) != nil else { return .failed(reason: goneReason) }

        let fresh = await readFacts(for: stash)
        if let failure = fresh.statusFailure { return .failed(reason: failure) }
        let current = self.mode(for: stash, facts: fresh.facts, commitsSinceStash: fresh.commitsSinceStash)
        if let refusal = refusal(requested: mode, current: current, stash: stash, facts: fresh.facts) {
            return .refused(reason: refusal)
        }

        switch mode {
        case .usual(let branch):
            let before = await Git.run(["symbolic-ref", "--short", "-q", "HEAD"], in: repo, timeout: 10)
            let switched = await Git.run(["switch", branch], in: repo, timeout: 60)
            guard switched.ok else { return .failed(reason: SyncEngine.firstLine(switched.stderr)) }
            let stayed = before.ok && before.trimmed == branch
            return await applyAndDrop(stash, in: repo, branch: branch, switchedBranch: !stayed)
        case .inWorktree(let branch, let path):
            return await applyAndDrop(stash, in: URL(fileURLWithPath: path), branch: branch, switchedBranch: false)
        case .newBranch(let suggested, _):
            let name = newBranch ?? suggested
            // Given a hash rather than stash@{n}, git creates the branch and applies but leaves the drop to us.
            let created = await Git.run(["stash", "branch", name, stash.hash], in: repo, timeout: 60)
            guard created.ok else { return .failed(reason: SyncEngine.firstLine(created.stderr)) }
            return await dropAfterApply(stash, branch: name, switchedBranch: true)
        case .waiting:
            return .refused(reason: changedReason(repo: stash.repoName))
        }
    }

    static func delete(_ stash: RepoSyncStash) async -> Bool {
        let repo = URL(fileURLWithPath: stash.repoPath)
        guard let position = await Stashes.position(of: stash.hash, in: repo) else { return false }
        return await Git.run(["stash", "drop", position], in: repo, timeout: 30).ok
    }

    // Re-checked at run time so a stale pane can't apply onto a moved branch or on top of new changes.
    private static func refusal(requested: RestoreMode, current: RestoreMode, stash: RepoSyncStash, facts: RestoreFacts) -> String? {
        if case .newBranch = requested {
            return facts.mainCheckoutDirty ? dirtyReason(folder: stash.repoName) : nil
        }
        if let folder = dirtyFolder(for: stash, facts: facts) { return dirtyReason(folder: folder) }
        if requested == current { return nil }
        return changedReason(repo: stash.repoName)
    }

    private static func applyAndDrop(_ stash: RepoSyncStash, in folder: URL, branch: String, switchedBranch: Bool) async -> RestoreOutcome {
        let applied = await Git.run(["stash", "apply", "--index", stash.hash], in: folder, timeout: 60)
        guard applied.ok else { return .failed(reason: SyncEngine.firstLine(applied.stderr)) }
        return await dropAfterApply(stash, branch: branch, switchedBranch: switchedBranch)
    }

    private static func dropAfterApply(_ stash: RepoSyncStash, branch: String, switchedBranch: Bool) async -> RestoreOutcome {
        let repo = URL(fileURLWithPath: stash.repoPath)
        if let position = await Stashes.position(of: stash.hash, in: repo) {
            let dropped = await Git.run(["stash", "drop", position], in: repo, timeout: 30)
            guard dropped.ok else {
                return .failed(reason: "Put the changes back, but couldn't delete the stash: \(SyncEngine.firstLine(dropped.stderr))")
            }
        }
        return .restored(files: stash.files.count, branch: branch, repo: stash.repoName, switchedBranch: switchedBranch)
    }

    private static func statusFailureReason(folder: String, message: String) -> String {
        "Couldn't check \(folder) for uncommitted changes: \(message)"
    }

    private static func dirtyReason(folder: String) -> String {
        "\(folder) has uncommitted changes, so nothing was restored"
    }

    private static func changedReason(repo: String) -> String {
        "\(repo) changed while this was open, so nothing was restored"
    }

    private static func deduped(_ name: String, existing: Set<String>) -> String {
        guard existing.contains(name) else { return name }
        var counter = 2
        while existing.contains("\(name)-\(counter)") { counter += 1 }
        return "\(name)-\(counter)"
    }
}
