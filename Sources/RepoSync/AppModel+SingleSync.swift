import Foundation

enum SingleSyncCopy {
    static let title = "Sync this repo"
    static let syncing = "Syncing…"
    static let folderMissing = "Its folder is missing"

    static func result(_ outcome: RepoOutcome, name: String) -> (summary: String, failed: Bool) {
        switch outcome {
        case .current: return ("\(name) is already up to date", false)
        case .pulled(let count): return ("\(name) pulled \(HistoryCopy.commits(count))", false)
        case .skipped(let reason, _): return ("\(name) wasn't pulled: \(reason)", true)
        case .failed where outcome.isUnreachable: return ("Couldn't reach GitHub, so \(name) wasn't synced", true)
        case .failed(let reason): return (couldNotSync(name, reason: reason), true)
        }
    }

    static func couldNotSync(_ name: String, reason: String) -> String {
        "Couldn't sync \(name): \(reason)"
    }
}

@MainActor
extension AppModel {
    // A person asked for it, so no hold stops it, and it isn't a sync of everything: the last sync and the schedule stay.
    @discardableResult
    func syncThisRepo(path: String) -> Task<Void, Never>? {
        let key = RepoPaths.key(path)
        // `exclusions` rather than `excluded`, which only changes at the next scan.
        guard mode.syncs, !RepoPaths.contains(exclusions, path), let repo = repos.first(where: { RepoPaths.key($0.url.path) == key }) else { return nil }
        let action = runAction(moving: [repo.url.path], recordsSummary: false) { [self] in
            defer { singleSyncPath = nil }
            return await syncAlone(repo)
        }
        if action != nil { singleSyncPath = repo.url.path }
        return action
    }

    private func syncAlone(_ repo: RepoRef) async -> (summary: String, failed: Bool) {
        let started = Date()
        // Without Apple's tools, running git brings up macOS's install dialog.
        guard await ghStatus.gitInstallation() != nil else { return (SingleSyncCopy.couldNotSync(repo.name, reason: StopReason.gitMissing), true) }
        guard CloneStep.directoryExists(repo.url) else {
            await refreshRepos()
            return (SingleSyncCopy.couldNotSync(repo.name, reason: SingleSyncCopy.folderMissing), true)
        }
        let outcome = await outcomeAlone(repo)
        let result = SingleSyncCopy.result(outcome, name: repo.name)
        log(result.summary)
        guard !outcome.isUnreachable else { return result }
        adopt(outcome, for: repo, started: started)
        switch outcome {
        case .pulled, .failed: recordAction(ActionRun(started: started, summary: result.summary, failed: result.failed))
        case .current, .skipped: break
        }
        return result
    }

    // A refused login still goes on to the pull, whose own answer says more about this repo, unless its whole organization is refused.
    private func outcomeAlone(_ repo: RepoRef) async -> RepoOutcome {
        switch await probeAccess(repo) {
        case .unreachable: return .failed(reason: SyncEngine.unreachableReason)
        case .refused where OrgAccess.refused(orgProblems).contains(repo.owner.lowercased()): return .failed(reason: OrgAccess.refusedReason)
        case .refused, .unknown, .working: return await syncRepo(repo).outcome
        }
    }

    private func adopt(_ outcome: RepoOutcome, for repo: RepoRef, started: Date) {
        let key = RepoPaths.key(repo.url.path)
        let before = RepoStatuses.byPath(statuses)[key]
        statuses = RepoStatuses.replacing(RepoStatuses.status(of: repo, outcome: outcome, before: before, started: started, now: Date()), in: statuses)
        unjudgedPaths.remove(key)
        saveState()
    }
}
