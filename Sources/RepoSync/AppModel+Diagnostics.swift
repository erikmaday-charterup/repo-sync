import Foundation

struct DiagnosticsNames {
    let repos: [String]
    let organizations: [String]
    let branches: [String]
}

@MainActor
extension AppModel {
    // Asks nothing of GitHub and starts no sync: the report is what the app last knew. A click while one is being made joins it.
    @discardableResult
    func copyDiagnostics(to copy: @escaping (String) -> Void = Clipboard.copy) -> Task<Void, Never> {
        if let diagnosticsTask { return diagnosticsTask }
        let task = Task {
            async let git = ghStatus.gitInstallation()?.version
            async let gh = ghStatus.version()
            let now = Date()
            let facts = diagnosticsFacts(git: await git, gh: await gh, now: now)
            let names = diagnosticsNames(failures: facts.failures)
            let account = githubLogin
            // With hundreds of names to look for, the cleaning takes long enough to be felt on the main thread.
            let text = await Task.detached(priority: .userInitiated) {
                let redactor = Redactor(repos: names.repos, organizations: names.organizations, branches: names.branches, account: account)
                return Diagnostics.text(facts, redactor: redactor, now: now)
            }.value
            copy(text)
            // An action shows its own result before it counts as over.
            if !isActing || actionResult == nil { showResult(Diagnostics.copied, failed: false) }
            diagnosticsTask = nil
        }
        diagnosticsTask = task
        return task
    }

    private func diagnosticsFacts(git: String?, gh: String?, now: Date) -> DiagnosticsFacts {
        let system = ProcessInfo.processInfo.operatingSystemVersion
        var facts = DiagnosticsFacts(macOSVersion: "\(system.majorVersion).\(system.minorVersion).\(system.patchVersion)", setup: setup)
        facts.appVersion = Updater.currentVersion()?.description
        facts.gitVersion = git
        facts.ghVersion = gh

        facts.access = access
        facts.reachability = reachability
        facts.overHTTPS = accessCheckedOverHTTPS
        facts.isNetworkUp = isNetworkPathUp
        facts.networkCost = networkCost
        facts.isLowPower = isLowPower

        facts.intervalMinutes = intervalMinutes
        facts.waitsOnHotspots = waitsOnHotspots
        facts.waitsInLowPower = waitsInLowPower
        facts.hold = hold(at: now)
        facts.opensAtLogin = openAtLogin
        facts.notifiesFailures = notifiesFailures
        facts.notifiesUpdates = notifiesUpdates

        facts.organizations = syncedOrgs.count
        facts.folders = sources.distinctFolderCount
        facts.missingFolders = missingFolders.count
        facts.tally = statusLineState.tally
        facts.excluded = exclusions.count
        facts.archived = archivedPaths.count
        facts.deleted = pendingDeletionPaths.count

        let lastRun = history.first { $0.started == lastSync && $0.stopped == nil }
        facts.isSyncing = isSyncing
        facts.lastSync = lastSync
        facts.lastSyncHow = lastRun.map { ($0.trigger, $0.summary) }
        facts.lastStop = history.first.flatMap { run in run.stopped.map { (run.started, $0) } }
        facts.nextSync = nextSync(at: now).flatMap { $0 == .distantFuture ? nil : $0 }
        facts.failures = diagnosticsFailures(lastRun)
        facts.problems = (lastRun?.failed ?? []).filter { $0.path == nil }.map { ($0.name, $0.reason) }
        return facts
    }

    // The repos that need attention and the clones that failed, failures first. Within each, by hash rather than name: the order and the
    // numbers it gives stay put while the app runs, but can't be checked against an alphabetical list.
    private func diagnosticsFailures(_ lastRun: SyncRun?) -> [(repo: String, outcome: RepoOutcome)] {
        let statusPaths = Set(statuses.map { RepoPaths.key($0.path) })
        let clones = (lastRun?.failed ?? []).compactMap { failure -> (path: String, name: String, outcome: RepoOutcome)? in
            guard let path = failure.path, !statusPaths.contains(RepoPaths.key(path)) else { return nil }
            return (path, failure.name, .failed(reason: failure.reason))
        }
        let all = needsAttention.map { (path: $0.path, name: $0.name, outcome: $0.outcome) } + clones
        let mixed = all.sorted { $0.path.hashValue < $1.path.hashValue }
        return (mixed.filter(\.outcome.isFailed) + mixed.filter { !$0.outcome.isFailed }).map { ($0.name, $0.outcome) }
    }

    // Every name the app knows, the ones the report shows first.
    func diagnosticsNames(failures: [(repo: String, outcome: RepoOutcome)] = []) -> DiagnosticsNames {
        let reasonBranches = failures.compactMap { failure -> String? in
            switch failure.outcome {
            case .failed(let reason), .skipped(let reason, _): return DiagnosticsReason.branch(in: reason)
            case .current, .pulled: return nil
            }
        }
        return DiagnosticsNames(
            repos: failures.map(\.repo) + Self.mixed(knownRepoNames),
            organizations: Self.mixed(knownOwners),
            branches: reasonBranches + Self.mixed(knownBranches)
        )
    }

    private static func mixed(_ names: [String]) -> [String] {
        Set(names).sorted { $0.hashValue < $1.hashValue }
    }

    // Folder names count too, since a clone or a worktree can sit in a folder named after something else.
    private var knownRepoNames: [String] {
        let runs = history.flatMap { run in
            run.cloned + run.pulled.map(\.name) + run.skipped.map(\.name) + run.failed.filter { $0.path != nil }.map(\.name)
        }
        let worktrees = live.flatMap(\.worktrees) + worktreeDetails.map(\.worktree)
        let paths = repos.map(\.url.path) + statuses.map(\.path) + live.map(\.path) + worktrees.map(\.path) + stashes.map(\.repoPath)
            + localWork.items.map(\.folder) + cloneActivity.items.map(\.path) + history.flatMap(\.listedPaths) + pendingDeletionPaths
            + exclusions + (knownPaths ?? []) + lastSeen + archivedPaths + githubNames.keys + resolvedOwners.keys + (cloneHold?.allowedPaths ?? [])
        return repos.flatMap { [$0.name, $0.originName, $0.renamedTo].compactMap { $0 } } + statuses.map(\.name) + live.map(\.name)
            + githubNames.values + resolvedOwners.values.compactMap(\.name) + (cloneHold?.listedNames ?? []) + runs
            + paths.map { URL(fileURLWithPath: $0).lastPathComponent }
    }

    private var knownOwners: [String] {
        let resolved = resolvedOwners.values.flatMap { [$0.owner, $0.origin, $0.movedOwner].compactMap { $0 } + $0.checked }
        return sources.orgs.map(\.owner) + repos.flatMap { [$0.owner, $0.movedTo].compactMap { $0 } } + resolved + (memberships?.all ?? [])
            + orgProblems.keys + listedOwners + notOrganizations + (cloneHold?.heldOwners ?? []) + [githubLogin].compactMap { $0 }
    }

    private var knownBranches: [String] {
        live.flatMap { [$0.branch, $0.defaultBranch] + $0.worktrees.map(\.branch) } + worktreeDetails.map(\.worktree.branch)
            + stashes.compactMap(\.branch) + leftoverBranches.flatMap { [$0.name, $0.askName] } + localWork.items.compactMap(\.branch)
            + cleanUpItems.compactMap(\.branch) + cleanUpItems.compactMap(\.tracking).map(LocalBranches.shortName(ofRef:))
    }
}
