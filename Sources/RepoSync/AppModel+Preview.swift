import Foundation

@MainActor
extension AppModel {
    func showPreviewProgress(done: Int, total: Int, cloning: Bool = false) {
        isSyncing = true
        isCloning = cloning
        progress = (done, total)
    }

    func showPreviewHold(pause: SyncPause? = nil, networkCost: NetworkCost = .normal, isLowPower: Bool = false) {
        self.pause = pause
        self.networkCost = networkCost
        self.isLowPower = isLowPower
    }

    func showPreviewWaits(lowPower: Bool, hotspots: Bool) {
        waitsInLowPower = lowPower
        waitsOnHotspots = hotspots
    }

    func showPreviewIdle() {
        isSyncing = false
        isCloning = false
        isActing = false
        countedRun = nil
    }

    func showPreviewPulls(_ board: PullBoard, checked: Date?) {
        pullBoard = board
        pullsChecked = checked
    }

    func showPreviewMenuTab(_ tab: MenuTab) {
        menuTab = tab
    }

    func showPreviewMoving(_ paths: Set<String>) {
        movingPaths = paths
    }

    func showPreviewSingleSync(_ path: String?) {
        isActing = path != nil
        singleSyncPath = path
        movingPaths = Set([path].compactMap { $0 })
    }

    func showPreviewActing(done: Int, total: Int, counting run: CountedRun? = nil) {
        isActing = true
        countedRun = run
        actionProgress = (done, total)
    }

    func showPreviewActions(
        live: [RepoLive], repoCount: Int, lastSync: Date?, stashes: [RepoSyncStash], restoreModes: [String: RestoreMode],
        worktrees: [WorktreeDetails], plan: BackToMainPlan?, result: String?, resultFailed: Bool = false
    ) {
        self.live = live
        liveLoaded = true
        self.repoCount = repoCount
        self.lastSync = lastSync
        self.stashes = Stashes.newestFirst(stashes)
        self.restoreModes = restoreModes
        worktreeDetails = worktrees
        backToMainPlan = plan
        actionResult = result
        actionResultFailed = resultFailed
    }

    func showPreviewCleanUp(_ items: [CleanUpItem], loaded: Bool = true) {
        cleanUpItems = items
        cleanUpLoaded = loaded
    }

    func showPreviewLocalWork(_ work: LocalWork) {
        localWork = work
    }

    func showPreviewSettling(_ settling: SettlingStash?) {
        settlingStash = settling
    }

    func showPreviewStatuses(_ statuses: [RepoStatus], pendingDeletionPaths: [String] = [], repos: [RepoRef]? = nil) {
        self.statuses = statuses
        self.pendingDeletionPaths = pendingDeletionPaths
        self.repos = repos ?? statuses.map {
            let url = URL(fileURLWithPath: $0.path)
            return RepoRef(name: $0.name, url: url, owner: "acme-engineering", folder: url.deletingLastPathComponent().path)
        }
    }

    func showPreviewGitHubChanges(repos: [RepoRef], archived: Set<String>) {
        self.repos = repos
        archivedPaths = Set(archived.map(RepoPaths.key))
    }

    func showPreviewAccess(_ state: AccessState, folderMissing: Bool = false, overHTTPS: Bool = true, checked: Date? = nil) {
        access = state
        accessChecked = checked
        self.folderMissing = folderMissing
        accessCheckedOverHTTPS = overHTTPS
    }

    // Syncs that couldn't reach GitHub, the last at `attempt`, after the last one that did at `lastSync`.
    // With the network down that's offline; up, `tries` in a row, where three is past the retries.
    func showPreviewUnreachable(lastSync: Date, attempt: Date, networkUp: Bool, tries: Int = 1) {
        access = .unreachable(detail: networkUp ? SandboxGitHub.downDetail : SandboxGitHub.offlineDetail)
        accessCheckedOverHTTPS = false
        networkPathUp = networkUp
        self.lastSync = lastSync
        schedule = (0..<tries).reduce(SyncSchedule()) { schedule, _ in
            schedule.attempted(at: attempt, outcome: networkUp ? .unreachable : .offline)
        }
    }

    func showPreviewOnline(lastSync: Date) {
        access = .working
        accessCheckedOverHTTPS = true
        networkPathUp = true
        self.lastSync = lastSync
        schedule = SyncSchedule()
    }

    func showPreviewNetworkPath(up: Bool) {
        networkPathUp = up
    }

    func showPreviewMissingFolders(_ folders: [String]) {
        missingFolders = Set(folders.map(RepoPaths.key))
    }

    func showPreviewAppSettings(editors: [Editor], updateCheck: UpdateCheckStatus?, notifies: Bool = false, refused: Bool = false, notifiesUpdates: Bool = true, updatesRefused: Bool = false) {
        installedEditors = editors
        self.updateCheck = updateCheck
        notifiesFailures = notifies
        notificationsRefused = refused
        self.notifiesUpdates = notifiesUpdates
        updateNotificationsRefused = updatesRefused
    }

    func showPreviewUpdate(_ update: AvailableUpdate?, failed: Bool) {
        availableUpdate = update
        updateFailed = failed
    }

    func showPreviewUpdated(_ version: Version?) {
        updatedTo = version
    }

    func showPreviewSetup(_ report: SetupReport?, login: String?) {
        setup = report
        githubLogin = login
    }

    func showPreviewCloneProblem(_ problem: String?, nextStep: String? = nil) {
        showPreviewIdle()
        cloneActivity = CloneActivity()
        cloneStopped = false
        cloneProblem = problem
        cloneNextStep = nextStep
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

    func showPreviewCloneActivity(_ activity: CloneActivity, stopped: Bool = false) {
        cloneActivity = activity
        cloneStopped = stopped
    }

    // nil owners holds every org that clones.
    func showPreviewCloneHold(_ held: Bool, owners: Set<String>? = nil) {
        cloneHold = held ? CloneHold(heldOwners: owners) : nil
    }

    func showPreviewResult(_ result: String?, failed: Bool = false, offering deleted: [DeletedBranch] = []) {
        actionResult = result
        actionResultFailed = failed
        lastDeleted = deleted
    }

    func loadPreviewHistory(_ runs: [SyncRun], actions: [ActionRun] = []) {
        history = runs
        actionHistory = actions
    }

    // As if the last scan had looked through these folders.
    func showPreviewScan(_ folders: [String]) {
        scannedFolders = folders
    }

    func loadPreviewState(from url: URL) {
        guard let data = try? Data(contentsOf: url),
              let state = try? JSONDecoder().decode(PersistedState.self, from: data) else { return }
        statuses = state.statuses
        access = state.access
        pendingDeletionPaths = state.cloneRecords(folders: recordFolders).pending
    }
}
