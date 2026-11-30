import Foundation

@MainActor
extension AppModel {
    func showPreviewProgress(done: Int, total: Int, cloning: Bool = false) {
        isSyncing = true
        isCloning = cloning
        progress = (done, total)
    }

    func showPreviewIdle() {
        isSyncing = false
        isCloning = false
        isActing = false
    }

    func showPreviewMoving(_ paths: Set<String>) {
        movingPaths = paths
    }

    func showPreviewActing(done: Int, total: Int) {
        isActing = true
        actionProgress = (done, total)
    }

    func showPreviewActions(
        live: [RepoLive], repoCount: Int, lastSync: Date?, stashes: [RepoSyncStash], restoreModes: [String: RestoreMode],
        worktrees: [WorktreeDetails], plan: BackToMainPlan?, result: String?, resultFailed: Bool = false
    ) {
        self.live = live
        self.repoCount = repoCount
        self.lastSync = lastSync
        self.stashes = Stashes.newestFirst(stashes)
        self.restoreModes = restoreModes
        worktreeDetails = worktrees
        backToMainPlan = plan
        actionResult = result
        actionResultFailed = resultFailed
    }

    func showPreviewStatuses(_ statuses: [RepoStatus], pendingDeletionPaths: [String] = [], repos: [RepoRef] = []) {
        self.statuses = statuses
        self.pendingDeletionPaths = pendingDeletionPaths
        self.repos = repos
    }

    func showPreviewAccess(_ state: AccessState, folderMissing: Bool = false, overHTTPS: Bool = true) {
        access = state
        self.folderMissing = folderMissing
        accessCheckedOverHTTPS = overHTTPS
    }

    // A sync that couldn't reach GitHub at `attempt`, after the last one that did at `lastSync`.
    func showPreviewOffline(lastSync: Date, attempt: Date) {
        access = .unreachable(detail: SandboxGitHub.offlineDetail)
        self.lastSync = lastSync
        schedule = SyncSchedule().attempted(at: attempt, offline: true)
    }

    func showPreviewOnline(lastSync: Date) {
        access = .working
        self.lastSync = lastSync
        schedule = SyncSchedule()
    }

    func showPreviewUpdate(_ update: AvailableUpdate?, failed: Bool) {
        availableUpdate = update
        updateFailed = failed
    }

    func showPreviewSetup(_ report: SetupReport?, login: String?) {
        setup = report
        githubLogin = login
    }

    func showPreviewCloneProblem(_ problem: String?) {
        showPreviewIdle()
        cloneActivity = CloneActivity()
        cloneProblem = problem
    }

    func showPreviewOrganizations(
        _ sources: RepoSources, memberships: Memberships?, problems: [String: OrgProblem], repoCount: Int, missingFolders: [String] = [],
        exclusions: Set<String> = [], repos: [RepoRef]? = nil, planning: MovePlanning? = nil, loadingMemberships: Bool = false,
        unreadableFolders: [String] = [], goneOrganizations: [String] = []
    ) {
        self.sources = sources
        self.exclusions = exclusions
        self.memberships = memberships
        if let repos { self.repos = repos }
        updateLeftRepos(existingNames: { _ in [] }, sameVolume: { _, _ in true })
        planningMove = planning
        isLoadingMemberships = loadingMemberships
        orgProblems = problems
        self.repoCount = repoCount
        self.missingFolders = Set((missingFolders + unreadableFolders).map(RepoPaths.key))
        self.unreadableFolders = Set(unreadableFolders.map(RepoPaths.key))
        notOrganizations = Set(goneOrganizations.map { $0.lowercased() })
        listedOwners = notOrganizations
    }

    func showPreviewMove(_ move: PendingMove) {
        pendingMove = move
        pane = .moveRepos(org: move.plan.org)
    }

    func showPreviewCloneActivity(_ activity: CloneActivity) {
        cloneActivity = activity
    }

    func loadPreviewHistory(_ runs: [SyncRun], actions: [ActionRun] = []) {
        history = runs
        actionHistory = actions
    }

    func loadPreviewState(from url: URL) {
        guard let data = try? Data(contentsOf: url),
              let state = try? JSONDecoder().decode(PersistedState.self, from: data) else { return }
        statuses = state.statuses
        access = state.access
        pendingDeletionPaths = state.cloneRecords(folders: recordFolders).pending
    }
}
