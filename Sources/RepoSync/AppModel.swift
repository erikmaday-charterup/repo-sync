import AppKit
import Foundation
import ServiceManagement

@MainActor
final class AppModel: ObservableObject {
    enum Key {
        static let folderPath = "folderPath"
        static let filter = "repoFilter"
        static let organizations = "organizations"
        static let intervalMinutes = "intervalMinutes"
        // Keeps its original name so existing installs keep their open at login choice.
        static let openAtLoginDefaulted = "launchedBefore"
        static let cloneOrgs = "cloneOrgs"
        static let exclusions = "exclusions"
        static let lastUpdateCheck = "lastUpdateCheck"
        static let onboardingDismissed = "onboardingDismissed"
        static let repoSources = "repoSources"
        static let whatsNewShown = "multiOrgIntroShown"
        static let pathExclusions = "pathExclusions"
    }

    enum StopReason {
        // A folder that's there but can't be read says how to allow it.
        static func folderMissing(count: Int, unreadable: [String] = []) -> String {
            guard unreadable.isEmpty else { return AccessGuidance.unreadable(unreadable) }
            return count > 1 ? "Your repos folders are missing" : "Your repos folder is missing"
        }
        static let accessFailed = "GitHub access failed"
        static let unreachable = "Couldn't reach GitHub"
        static let listingFailed = "Couldn't list repos on GitHub"
        static let loginRejected = "GitHub rejected gh's login"
        static let gitMissing = "git isn't installed"
    }

    struct AvailableUpdate {
        let version: Version
        let release: Release
    }

    static let intervalChoices = [15, 30, 60, 120]

    @Published var intervalMinutes: Int {
        didSet { defaults.set(intervalMinutes, forKey: Key.intervalMinutes) }
    }
    // The orgs and folders that sync. Older versions read one folder and its cloning orgs, so those are also written to the old keys.
    @Published var sources: RepoSources {
        didSet {
            if !mode.allowsSources(sources) {
                log("Sandbox: refused repo sources with a folder outside the sandbox folder")
                sources = oldValue
                return
            }
            let previousFirst = Self.firstFolder(of: oldValue, lastFolder: lastFolder)
            if let first = sources.folders.first { lastFolder = first }
            guard !isPreview else { return }
            let firstChanged = firstFolder != previousFirst
            SourcesStorage.save(sources, legacy: legacyMirror, exclusions: firstChanged ? exclusions : nil, defaults: defaults)
            if firstChanged { saveState() }
            settingsChanged()
        }
    }
    // Paths of excluded repos.
    @Published private(set) var exclusions: Set<String> {
        didSet {
            if !isPreview { SourcesStorage.saveExclusions(exclusions, defaults: defaults) }
            settingsChanged()
        }
    }
    @Published var openAtLogin: Bool = false

    @Published private(set) var lastSync: Date?
    @Published private(set) var isSyncing = false
    @Published private(set) var progress = (done: 0, total: 0)
    @Published private(set) var statuses: [RepoStatus] = []
    @Published private(set) var live: [RepoLive] = []
    @Published private(set) var repoCount = 0
    @Published private(set) var access: AccessState = .unknown
    @Published private(set) var accessChecked: Date?
    @Published private(set) var isCheckingAccess = false
    // Keyed by lowercased owner.
    @Published private(set) var orgProblems: [String: OrgProblem] = [:]
    @Published private(set) var history: [SyncRun] = []
    @Published private(set) var isCloning = false
    @Published private(set) var cloneActivity = CloneActivity()
    // nil until git and gh have been checked once.
    @Published private(set) var setup: SetupReport?
    @Published private(set) var githubLogin: String?
    @Published private(set) var isCheckingSetup = false
    @Published private(set) var accessCheckedOverHTTPS = true
    // Paths of repos seen in the clone folders, so one that disappears is reported instead of cloned again.
    @Published private(set) var knownPaths: Set<String>?
    @Published private(set) var pendingDeletionPaths: [String] = []
    // True when every configured folder is missing; one missing folder only stops what lives in it.
    @Published private(set) var folderMissing = false
    // Keys of configured folders that are missing or can't be read.
    @Published private(set) var missingFolders: Set<String> = []
    // Keys of the ones among them that are there but can't be read, like a folder macOS hasn't allowed.
    @Published private(set) var unreadableFolders: Set<String> = []
    // nil until gh lists your orgs.
    @Published private(set) var memberships: Memberships?
    // Lowercased owners in the rows that GitHub has no organization for, like a user account.
    @Published private(set) var notOrganizations: Set<String> = []
    // Lowercased owners whose repo listing has worked, so a later 404 means a renamed or deleted organization.
    @Published private(set) var listedOwners: Set<String> = []
    @Published private(set) var isLoadingMemberships = false
    @Published private(set) var pendingMove: PendingMove?
    // The org whose move is being worked out, and the folder it would move to.
    @Published private(set) var planningMove: MovePlanning?
    // Keyed by org id: its repos still in folders it left.
    @Published private(set) var leftRepos: [String: LeftRepos] = [:]
    // Why the latest sync couldn't look for new repos, for the onboarding cloning step.
    @Published private(set) var cloneProblem: String?
    @Published private(set) var availableUpdate: AvailableUpdate?
    @Published private(set) var isInstallingUpdate = false
    @Published private(set) var updateFailed = false
    @Published private(set) var stashes: [RepoSyncStash] = []
    @Published private(set) var restoreModes: [String: RestoreMode] = [:]
    @Published private(set) var worktreeDetails: [WorktreeDetails] = []
    @Published private(set) var backToMainPlan: BackToMainPlan?
    @Published private(set) var isActing = false
    @Published private(set) var movingPaths: Set<String> = []
    @Published private(set) var actionProgress = (done: 0, total: 0)
    @Published private(set) var actionResult: String?
    @Published private(set) var actionResultFailed = false
    @Published private(set) var actionHistory: [ActionRun] = []
    @Published var pane: Pane = .main {
        didSet {
            if let pendingMove, pane != .moveRepos(org: pendingMove.plan.org) { self.pendingMove = nil }
        }
    }

    let defaults: UserDefaults
    // The launch's first scan, the latest sync, and the scan after a settings change, so a test can wait for them.
    private(set) var startup: Task<Void, Never>?
    private(set) var syncTask: Task<Void, Never>?
    private(set) var discoveryTask: Task<Void, Never>?
    private var timer: Timer?
    private var repos: [RepoRef] = []
    // The folders `repos` were last scanned from.
    private var scannedFolders: [String] = []
    private var followUpSync = FollowUpSync()
    private var actionGate = ActionGate()
    private var menuOpensSinceResult = 0
    private var isCheckingForUpdate = false
    private var resolvedOwners: [String: ResolvedOwner] = [:]
    // Paths of repos that synced from configured folders that are missing now, so none of them is cloned again meanwhile.
    private var lastSeen: Set<String> = []
    private var planningTask: Task<Void, Never>?
    private var membershipLoads = 0
    // The first folder last configured, kept while nothing is ticked so names and the old keys still have a folder.
    private var lastFolder: String?
    private let ghStatus: GhStatus

    private static let historyLimit = 500
    private static let actionConcurrency = 4
    private static let inspectionConcurrency = 8
    private static let resultMenuOpens = 2
    private static let previewGhStatus = GhStatus(
        runGh: { _ in CommandResult(status: -1, stdout: "", stderr: "", timedOut: false) },
        gitInstallation: { nil },
        gitHasLogin: { false }
    )

    private let stateURL: URL
    private let historyURL: URL
    private let actionHistoryStore: ActionHistoryStore
    let logURL: URL
    let mode: RunMode
    let onboardingHome: URL
    private let githubTransport: HTTPTransport
    private var isPreview: Bool { mode == .preview }

    // Preview and sandbox keep their state, history, log and repos apart from the real ones and never reach GitHub, check for updates or register at login.
    init(mode: RunMode = .live, sandboxSettingsSuite: String = RunMode.sandboxSettingsSuite) {
        let fileManager = FileManager.default
        self.mode = mode
        let folders = mode.folders(
            applicationSupport: fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0],
            home: fileManager.homeDirectoryForCurrentUser,
            temporary: fileManager.temporaryDirectory
        )
        let support = folders.support
        logURL = folders.log
        onboardingHome = folders.home
        switch mode {
        case .live:
            defaults = .standard
            ghStatus = .live
            githubTransport = HTTPTransports.urlSession
        case .preview:
            UserDefaults.standard.removePersistentDomain(forName: RunMode.previewSettingsSuite)
            defaults = UserDefaults(suiteName: RunMode.previewSettingsSuite)!
            ghStatus = Self.previewGhStatus
            githubTransport = { _ in throw GitHubError.notFound }
        case .sandbox(let root):
            // A rebuilt sandbox has no support folder yet, so its first launch starts from empty settings and onboarding.
            if !fileManager.fileExists(atPath: support.path) {
                UserDefaults.standard.removePersistentDomain(forName: sandboxSettingsSuite)
            }
            defaults = UserDefaults(suiteName: sandboxSettingsSuite)!
            ghStatus = SandboxGitHub.ghStatus
            githubTransport = SandboxGitHub.transport(root: root)
            Git.environment = SandboxGitHub.gitEnvironment(Git.environment, root: root)
        }
        if mode == .preview { try? fileManager.removeItem(at: support) }
        try? fileManager.createDirectory(at: support, withIntermediateDirectories: true)
        if mode.isLive, let bundleIdentifier = Bundle.main.bundleIdentifier {
            SettingsMigration.run(defaults: defaults, domain: bundleIdentifier)
        }
        stateURL = support.appendingPathComponent("state.json")
        historyURL = support.appendingPathComponent("history.json")
        actionHistoryStore = ActionHistoryStore(url: support.appendingPathComponent("actions.json"))

        if let repos = folders.repos {
            try? fileManager.createDirectory(at: repos, withIntermediateDirectories: true)
        }
        // Preview never reads the person's own settings, so its renders only show sample names.
        let legacy = folders.repos.map { LegacySettings(folderPath: $0.path, filter: .allGitHub, organizations: "", cloneOrgs: []) }
            ?? SourcesStorage.legacy(in: defaults)
        whatsNewShown = defaults.bool(forKey: Key.whatsNewShown)
        let storedInterval = defaults.integer(forKey: Key.intervalMinutes)
        intervalMinutes = Self.intervalChoices.contains(storedInterval) ? storedInterval : 60
        let stored = mode == .preview ? nil : SourcesStorage.load(defaults: defaults)
        let initialSources = stored ?? SourcesStorage.derived(from: legacy) ?? Self.noSources
        let sourcesRefused = !mode.allowsSources(initialSources)
        let startingSources = sourcesRefused ? Self.noSources : initialSources
        let startingFolder = legacy.folderPath.flatMap { mode.allowsFolder($0) ? RepoPaths.normalized($0) : nil }
        sources = startingSources
        lastFolder = startingSources.folders.first ?? startingFolder
        exclusions = SourcesStorage.loadExclusions(defaults: defaults, firstFolder: Self.firstFolder(of: startingSources, lastFolder: startingFolder))

        loadState()
        loadHistory()
        actionHistory = actionHistoryStore.load()
        if sourcesRefused { log("Sandbox: refused the saved repo sources, which have a folder outside the sandbox folder") }

        openAtLogin = SMAppService.mainApp.status == .enabled
        guard mode.syncs else { return }
        guard mode.isLive else {
            start()
            return
        }

        let alreadyDefaulted = defaults.bool(forKey: Key.openAtLoginDefaulted)
        if AppLocation.shouldDefaultOpenAtLogin(
            alreadyDefaulted: alreadyDefaulted, bundleURL: Bundle.main.bundleURL, home: fileManager.homeDirectoryForCurrentUser
        ) {
            defaults.set(true, forKey: Key.openAtLoginDefaulted)
            setOpenAtLogin(true)
        }
        start()
    }

    private func start() {
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.syncIfDue()
                self?.checkForUpdateIfDue()
            }
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.syncIfDue() }
        }

        startup = Task {
            await refreshRepos()
            syncIfDue()
        }
        Task { await checkForUpdate() }
    }

    // MARK: Derived

    var firstFolder: String? { Self.firstFolder(of: sources, lastFolder: lastFolder) }

    // Falls back to the last configured folder while no row is ticked, so a name still has a folder to belong to.
    private static func firstFolder(of sources: RepoSources, lastFolder: String?) -> String? {
        sources.folders.first ?? lastFolder.map(RepoPaths.normalized)
    }

    private static let noSources = RepoSources(orgs: [], other: nil)

    private var legacyMirror: LegacyMirror {
        LegacyMirror.of(
            sources: sources, lastFolder: lastFolder, exclusions: exclusions, knownPaths: knownPaths, pendingDeletionPaths: pendingDeletionPaths,
            syncedPaths: statuses.map(\.path) + repos.map(\.url.path) + lastSeen.sorted()
        )
    }

    // The folders a name from an older version's state file may belong to.
    private var recordFolders: [String] {
        sources.folders.isEmpty ? [firstFolder].compactMap { $0 } : sources.folders
    }

    var nextSync: Date? {
        guard !sources.folders.isEmpty else { return nil }
        guard let lastSync else { return Date() }
        return lastSync.addingTimeInterval(TimeInterval(intervalMinutes * 60))
    }

    var needsAttention: [RepoStatus] {
        statuses.filter { $0.outcome.needsAttention }
    }

    var hasPendingDeletions: Bool { !pendingDeletionPaths.isEmpty }

    var setupProblem: SetupItem? { setup?.firstProblem }

    var offDefault: [RepoLive] {
        live.filter(\.isOffDefault)
    }

    var hasFailure: Bool {
        if folderMissing || setupProblem == .git { return true }
        if case .refused = access { return true }
        if case .unreachable = access { return true }
        if !troubledOrgs.isEmpty || !missingFolderPaths.isEmpty { return true }
        return statuses.contains { if case .failed = $0.outcome { return true } else { return false } }
    }

    var troubledOrgs: [String] { OrgAccess.troubledOrgs(orgProblems, in: sources) }

    // Missing folders a row can choose again; the icon, the menu notice and the history line all read this one list.
    var missingFolderPaths: [String] { sources.missingRowFolders(missingFolders) }

    var unreadableFolderPaths: [String] { sources.missingRowFolders(unreadableFolders) }

    // Every configured folder that's there but can't be read, left folders included, for when none can be read.
    var allUnreadableFolders: [String] { sources.folders.filter { unreadableFolders.contains(RepoPaths.key($0)) } }

    var goneOrganizations: [String] { OrganizationRows.gone(sources, notOrganizations: notOrganizations, listedOwners: listedOwners) }

    var notPulledRows: [NotPulledRow] {
        let owners = Dictionary(repos.map { (RepoPaths.key($0.url.path), $0.owner) }, uniquingKeysWith: { first, _ in first })
        return NotPulled.rows(statuses, owners: owners, orgs: syncedOrgs)
    }

    // Every repo the menu lists, deleted ones included, so a repeated name reads the same in every section.
    var folderHints: FolderHints {
        FolderHints(paths: live.map(\.path) + pendingDeletionPaths)
    }

    // MARK: Actions

    // Picking a folder in the open panel is the person granting it, so it may be read from then on.
    func pickFolder(message: String, startingAt start: URL?) -> String? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        panel.message = message
        if let start { panel.directoryURL = start }
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        guard mode.allowsFolder(url.path) else {
            log("Sandbox: refused \(url.path), which is outside the sandbox folder")
            return nil
        }
        return url.path
    }

    // MARK: Organizations

    var defaultFolder: String {
        firstFolder ?? onboardingHome.appendingPathComponent(OnboardingModel.defaultFolderName, isDirectory: true).path
    }

    // Only reads: what memberships say is shown on the rows and never changes what clones.
    func loadMemberships() async {
        guard !isPreview, setup?.isReady == true else { return }
        membershipLoads += 1
        isLoadingMemberships = true
        defer {
            membershipLoads -= 1
            isLoadingMemberships = membershipLoads > 0
        }
        guard let client = await githubClient() else { return }
        do {
            let loaded = try await client.organizationsNamingHidden()
            let checked = await checkOrganizations(notIn: loaded, client: client)
            // Together, so a row never reads as an organization you left before it's known not to be one.
            memberships = loaded
            notOrganizations = checked.reduce(notOrganizations) { owners, check in
                check.isOrganization.map { NotOrganizations.noting(check.owner, isOrganization: $0, in: owners) } ?? owners
            }
            // Members' orgs and confirmed ones are organizations, so a later 404 for one means it was renamed or deleted.
            let confirmed = Set((loaded.all + checked.filter { $0.isOrganization == true }.map(\.owner)).map { $0.lowercased() })
            if !confirmed.isSubset(of: listedOwners) {
                listedOwners.formUnion(confirmed)
                saveState()
            }
        } catch GitHubError.unauthorized {
            githubRejectedLogin()
        } catch {
            log("Couldn't list your GitHub organizations: \(error)")
        }
    }

    // A ticked owner you're not a member of may be a user account, which has no organization repos to clone or choose.
    // nil where GitHub didn't answer either way.
    private func checkOrganizations(notIn memberships: Memberships, client: GitHubClient) async -> [(owner: String, isOrganization: Bool?)] {
        let owners = sources.orgs.filter { $0.enabled && !memberships.contains($0.owner) }.map(\.owner)
        return await concurrentMap(owners, limit: Self.inspectionConcurrency) { owner in (owner, try? await client.isOrganization(owner)) }
    }

    func noteNotOrganization(_ owner: String) {
        notOrganizations = NotOrganizations.noting(owner, isOrganization: false, in: notOrganizations)
    }

    // Rows say nothing about memberships until What's new has been decided, or won't be shown for these memberships.
    // Previews draw Settings as it looks afterwards.
    var judgesMemberships: Bool {
        isPreview || whatsNewShown || !WhatsNew.hasSeveral(memberships?.all ?? [])
    }

    func stopCloning(_ owner: String) {
        sources = OrganizationRows.stoppingCloning(owner, in: sources)
    }

    func setTicked(_ row: OrgRow, _ ticked: Bool) {
        sources = ticked ? OrganizationRows.ticking(row, in: sources) : OrganizationRows.unticking(row.owner, in: sources)
    }

    func setOtherRepos(enabled: Bool, folder: String) {
        sources = OrganizationRows.settingOther(enabled: enabled, folder: folder, in: sources)
    }

    // A ticked org with repos outside the new folder asks first; anything else changes right away. Returns the planning, if any.
    @discardableResult
    func changeFolder(of owner: String, to folder: String) -> Task<Void, Never>? {
        guard mode.allowsFolder(folder) else {
            log("Sandbox: refused \(folder), which is outside the sandbox folder")
            return nil
        }
        guard OrganizationRows.needsMovePlan(owner: owner, to: folder, in: sources) else {
            cancelPlanning()
            changeFolderInPlace(of: owner, to: folder)
            return nil
        }
        return planMove(of: owner, to: folder, changesFolder: true) { [self] in changeFolderInPlace(of: owner, to: folder) }
    }

    // Offers to move a ticked org's repos out of the folders it left and into its own; a "Leave them" earlier can be revisited.
    @discardableResult
    func moveLeftRepos(of owner: String) -> Task<Void, Never>? {
        guard let org = sources.orgs.first(where: { $0.id == owner.lowercased() }), org.enabled else { return nil }
        return planMove(of: org.owner, to: org.folderPath, from: OrganizationRows.leftFolders(of: org), changesFolder: false) {}
    }

    // `from` limits the plan to those folders; nothingToMove runs when the plan finds none of the org's repos outside the folder.
    private func planMove(
        of owner: String, to folder: String, from: [String]? = nil, changesFolder: Bool, nothingToMove: @escaping () -> Void
    ) -> Task<Void, Never> {
        cancelPlanning()
        let planning = Task {
            let plan = await movePlan(for: owner, to: folder, from: from)
            guard !Task.isCancelled else { return }
            planningMove = nil
            guard !plan.moving.isEmpty || !plan.staying.isEmpty else { return nothingToMove() }
            pendingMove = PendingMove(plan: plan, changesFolder: changesFolder)
            pane = .moveRepos(org: owner)
        }
        planningMove = MovePlanning(owner: owner, folder: folder)
        planningTask = planning
        return planning
    }

    // The folder stays as it was.
    func cancelPlanning() {
        planningTask?.cancel()
        planningMove = nil
    }

    func reposLeft(of owner: String) -> LeftRepos? {
        leftRepos[owner.lowercased()]
    }

    // Worked out after each scan, since it reads the disk.
    private func updateLeftRepos(
        existingNames: (String) -> Set<String> = { folderEntries(in: URL(fileURLWithPath: $0, isDirectory: true)) },
        sameVolume: (String, String) -> Bool = RepoMover.sameVolume
    ) {
        var left: [String: LeftRepos] = [:]
        for org in sources.orgs {
            left[org.id] = OrganizationRows.reposLeft(
                of: org.owner, in: sources, repos: repos, existingNames: existingNames(org.folderPath), sameVolume: sameVolume
            )
        }
        leftRepos = left
    }

    func movePlan(for owner: String, to folder: String) async -> MovePlan {
        await movePlan(for: owner, to: folder, from: nil)
    }

    // This org's repos in the configured folders, or only in `from`, that would move to the folder.
    func movePlan(for owner: String, to folder: String, from: [String]?) async -> MovePlan {
        let repos = await SyncEngine.scan(folders: from ?? sources.folders, resolvedOwners: resolvedOwners).filter {
            $0.owner.caseInsensitiveCompare(owner) == .orderedSame
        }
        return await Self.movePlan(org: owner, repos: repos, to: folder)
    }

    func setFolder(of owner: String, to folder: String) {
        guard mode.allowsFolder(folder) else { return log("Sandbox: refused \(folder), which is outside the sandbox folder") }
        let current = sources.orgs.first { $0.id == owner.lowercased() }?.folderPath
        guard current.map({ RepoPaths.key($0) != RepoPaths.key(folder) }) ?? true else { return }
        changeFolderInPlace(of: owner, to: folder)
    }

    // Exclusions, gone repos and pending deletions go along, and the old folders are kept until nothing of the org is in them.
    private func changeFolderInPlace(of owner: String, to folder: String) {
        adopt(FolderChange.carrying(
            from: OrganizationRows.oldFolders(of: owner, in: sources), to: folder, state: pathState, entries: Self.readableEntries,
            sharedFolders: OrganizationRows.foldersUsed(byOthersThan: owner, in: sources)
        ))
        sources = OrganizationRows.changingFolder(of: owner, to: folder, in: sources)
        saveState()
    }

    private nonisolated static func readableEntries(in folder: String) -> Set<String>? {
        let url = URL(fileURLWithPath: folder, isDirectory: true)
        return CloneStep.folderIsReadable(url) ? folderEntries(in: url) : nil
    }

    // The org's listing says which names in the folder were its own; without it every name is carried, which never clones.
    @discardableResult
    func forgetLeftFolder(_ folder: String, of owner: String) -> Task<Void, Never> {
        Task {
            let listed = await listedNames(of: owner)
            let forgotten = LeftFolders.forgetting(folder, of: owner, in: sources, state: pathState, listed: listed)
            adopt(forgotten.state)
            sources = forgotten.sources
            saveState()
            requestSync()
        }
    }

    private func listedNames(of owner: String) async -> Set<String>? {
        guard !isPreview, let client = await githubClient(), let repos = try? await client.repos(org: owner) else { return nil }
        return Set(repos.map(\.name))
    }

    func removeOrg(_ owner: String) {
        sources = OrganizationRows.removing(owner, in: sources)
    }

    private nonisolated static func movePlan(org: String, repos: [RepoRef], to folder: String) async -> MovePlan {
        var blocked: [String: String] = [:]
        var inside: [String: Int] = [:]
        for repo in repos {
            if let reason = await RepoMover.blocker(for: repo) { blocked[repo.url.path] = reason }
            inside[repo.url.path] = await RepoMover.worktreesInside(repo)
        }
        return MovePlanner.plan(
            org: org, repos: repos, to: folder, existingNames: folderEntries(in: URL(fileURLWithPath: folder, isDirectory: true)),
            sameVolume: RepoMover.sameVolume, worktreesInside: inside, blocked: blocked
        )
    }

    func leaveRepos() {
        guard let move = pendingMove else { return }
        pendingMove = nil
        leave(move.plan)
        pane = .settings
    }

    @discardableResult
    func moveRepos() -> Task<Void, Never>? {
        guard let move = pendingMove else { return nil }
        pendingMove = nil
        return self.move(move.plan)
    }

    // The org's folder changes and the repos stay where they are, still syncing for it.
    func leave(_ plan: MovePlan) {
        setFolder(of: plan.org, to: plan.to)
        sources = OrganizationRows.keepingLeft(plan.from, of: plan.org, in: sources)
        saveState()
    }

    // nil when the move couldn't start, like while a sync runs.
    @discardableResult
    func move(_ plan: MovePlan) -> Task<Void, Never>? {
        let total = plan.moving.count
        let destination = URL(fileURLWithPath: plan.to, isDirectory: true)
        return runAction(total: total, moving: Set(plan.moving.map(\.repo.url.path))) { [self] in
            var done = 0
            let results = await MoveRunner.run(
                plan,
                commitIntent: { leave(plan) },
                move: { await RepoMover.move($0, to: destination) },
                record: { result in
                    if case .failed(let reason) = result.outcome { log("Couldn't move \(result.item.repo.url.path): \(reason)") }
                    adopt(MoveBookkeeping.applying([result], to: pathState))
                    saveState()
                    done += 1
                    advanceActionProgress(done: done, total: total)
                }
            )
            saveState()
            // The gate holds both until the move ends: the repos are scanned again where they are now, then synced.
            _ = actionGate.requestDiscovery(isActing: true)
            syncNow(trigger: .manual)
            let summary = MoveSummary.text(plan: plan, results: results)
            return (summary.text, summary.failed)
        }
    }

    private var pathState: MovePathState {
        MovePathState(
            statuses: statuses, knownPaths: knownPaths, pendingDeletionPaths: pendingDeletionPaths, exclusions: exclusions,
            resolvedOwners: resolvedOwners
        )
    }

    private func adopt(_ state: MovePathState) {
        statuses = state.statuses
        knownPaths = state.knownPaths
        pendingDeletionPaths = state.pendingDeletionPaths
        if state.exclusions != exclusions { exclusions = state.exclusions }
        resolvedOwners = state.resolvedOwners
    }

    // MARK: Onboarding

    // A folder from before the update counts, even when nothing in it was set to sync.
    var hasSources: Bool { !sources.orgs.isEmpty || sources.other != nil || firstFolder != nil }

    // Published, so an open Settings pane learns when What's new was decided.
    @Published var whatsNewShown: Bool {
        didSet { if !isPreview { defaults.set(whatsNewShown, forKey: Key.whatsNewShown) } }
    }

    // Names of repos known or last seen in a configured folder that's missing now; the clone planner leaves them alone.
    func namesInMissingFolders() -> Set<String> {
        Set(RepoPaths.union(knownPaths ?? [], lastSeen).filter { missingFolders.contains(RepoPaths.key(RepoPaths.folder(of: $0))) }.map {
            URL(fileURLWithPath: RepoPaths.normalized($0)).lastPathComponent
        })
    }

    func namesInUnreadableFolders() -> Set<String> {
        Set(RepoPaths.union(knownPaths ?? [], lastSeen).filter { unreadableFolders.contains(RepoPaths.key(RepoPaths.folder(of: $0))) }.map {
            URL(fileURLWithPath: RepoPaths.normalized($0)).lastPathComponent
        })
    }

    func scanRepos() async -> [RepoRef] {
        await scanRepos(adding: [])
    }

    // The configured folders and any being set up, like the folders picked in onboarding before they're saved.
    func scanRepos(adding folders: [String]) async -> [RepoRef] {
        await SyncEngine.scan(folders: sources.folders + folders, resolvedOwners: resolvedOwners)
    }

    var onboardingDismissed: Bool {
        get { defaults.bool(forKey: Key.onboardingDismissed) }
        set { defaults.set(newValue, forKey: Key.onboardingDismissed) }
    }

    func setOpenAtLogin(_ enabled: Bool) {
        guard mode.isLive else { return }
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            log("Couldn't change open at login: \(error.localizedDescription)")
        }
        openAtLogin = SMAppService.mainApp.status == .enabled
    }

    func openLog() {
        if !FileManager.default.fileExists(atPath: logURL.path) {
            FileManager.default.createFile(atPath: logURL.path, contents: nil)
        }
        NSWorkspace.shared.open(logURL)
    }

    func openInTerminal(_ path: String) {
        let terminal = URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")
        NSWorkspace.shared.open(
            [URL(fileURLWithPath: path)], withApplicationAt: terminal, configuration: NSWorkspace.OpenConfiguration()
        )
    }

    func showInFinder(_ path: String) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    func refreshLive() {
        guard !isPreview, actionGate.allowsBackgroundRefresh(isActing: isActing) else { return }
        Task { await loadLive() }
    }

    func checkAccessNow() {
        guard mode.syncs, !isCheckingAccess else { return }
        isCheckingAccess = true
        Task {
            switch await makeCloneStep().preflight() {
            case .checked(let report):
                adopt(report)
            case .folderMissing:
                folderMissing = true
            case .nothingToCheck:
                break
            }
            isCheckingAccess = false
            saveState()
        }
    }

    func excludeDeleted(path: String) {
        exclude(path: path)
    }

    func recloneDeleted(path: String) {
        forgetDeletion(path)
        saveState()
        requestSync()
    }

    // The path's own record stays, which keeps its name known for an older version; copies under folders its org left go, as on Clone it again.
    func exclude(path: String) {
        pendingDeletionPaths = RepoPaths.removing(path, from: pendingDeletionPaths)
        forgetDeletion(path, keepingOwnRecord: true)
        let key = RepoPaths.key(path)
        if !exclusions.contains(where: { RepoPaths.key($0) == key }) { exclusions.insert(RepoPaths.normalized(path)) }
        saveState()
    }

    func unexclude(path: String) {
        forgetDeletion(path)
        let key = RepoPaths.key(path)
        exclusions = exclusions.filter { RepoPaths.key($0) != key }
        saveState()
    }

    private func forgetDeletion(_ path: String, keepingOwnRecord: Bool = false) {
        for remembered in LeftFolders.remembered(with: path, in: sources).dropFirst(keepingOwnRecord ? 1 : 0) {
            pendingDeletionPaths = RepoPaths.removing(remembered, from: pendingDeletionPaths)
            knownPaths = knownPaths.map { Set(RepoPaths.removing(remembered, from: $0)) }
        }
    }

    func usesHTTPS(owner: String) -> Bool {
        repos.contains { $0.owner.caseInsensitiveCompare(owner) == .orderedSame && $0.usesHTTPS }
    }

    // MARK: git and gh

    @discardableResult
    func checkSetup(probingGitLogin: Bool = false) async -> SetupReport {
        isCheckingSetup = true
        defer { isCheckingSetup = false }
        let report = await ghStatus.check(probingGitLogin: probingGitLogin)
        setup = report
        if report.isReady {
            if githubLogin == nil { await loadGitHubLogin() }
        } else {
            githubLogin = nil
        }
        // Reading the account can find GitHub rejecting gh's token, which the report alone doesn't show.
        return setup ?? report
    }

    func checkSetupAgain() {
        guard !isCheckingSetup else { return }
        githubLogin = nil
        Task { await checkSetup(probingGitLogin: true) }
    }

    func githubClient() async -> GitHubClient? {
        await ghStatus.token().map { GitHubClient(token: $0, transport: githubTransport) }
    }

    func githubRejectedLogin() {
        setup = (setup ?? .ready).rejectingGitHubLogin()
        githubLogin = nil
    }

    private func loadGitHubLogin() async {
        guard let client = await githubClient() else { return }
        do {
            githubLogin = try await client.user().login
        } catch GitHubError.unauthorized {
            log("GitHub rejected gh's login when reading the account")
            githubRejectedLogin()
        } catch {
            log("Couldn't read the GitHub account gh is signed in to: \(error)")
        }
    }

    func checkForUpdateIfDue() {
        guard Updater.isCheckDue(lastCheck: defaults.object(forKey: Key.lastUpdateCheck) as? Date, now: Date()) else { return }
        Task { await checkForUpdate() }
    }

    private func checkForUpdate() async {
        guard mode.isLive, !isCheckingForUpdate, !isInstallingUpdate, setup?.isReady == true else { return }
        isCheckingForUpdate = true
        defer { isCheckingForUpdate = false }
        guard let updater = await makeUpdater() else { return }
        defaults.set(Date(), forKey: Key.lastUpdateCheck)
        do {
            let result = try await updater.check()
            switch result {
            case .upToDate:
                availableUpdate = nil
            case .available(let version, let release):
                if availableUpdate?.version != version { updateFailed = false }
                availableUpdate = AvailableUpdate(version: version, release: release)
            }
        } catch GitHubError.unauthorized {
            log("Update check failed: GitHub rejected gh's login")
            githubRejectedLogin()
        } catch {
            log("Update check failed: \(error)")
        }
    }

    func installUpdate() {
        guard let update = availableUpdate, !isInstallingUpdate else { return }
        isInstallingUpdate = true
        updateFailed = false
        Task {
            guard let updater = await makeUpdater() else {
                isInstallingUpdate = false
                return
            }
            do {
                try await updater.install(update.release, appURL: Bundle.main.bundleURL)
            } catch UpdateError.notWritable(let releasePage) {
                NSWorkspace.shared.open(releasePage)
                isInstallingUpdate = false
            } catch GitHubError.unauthorized {
                log("Update to \(update.version) failed: GitHub rejected gh's login")
                githubRejectedLogin()
                isInstallingUpdate = false
            } catch {
                log("Update to \(update.version) failed: \(error)")
                updateFailed = true
                isInstallingUpdate = false
                NSWorkspace.shared.open(update.release.htmlURL)
            }
        }
    }

    private func makeUpdater() async -> Updater? {
        guard let current = Updater.currentVersion(), let client = await githubClient() else { return nil }
        return Updater(current: current, client: client)
    }

    // MARK: Sync

    func syncIfDue() {
        guard !isSyncing, let nextSync, nextSync <= Date() else { return }
        syncNow(trigger: .schedule)
    }

    // Starts a sync now, or right after the one in flight so it sees settings changed meanwhile.
    func requestSync() {
        if followUpSync.request(whileSyncing: isSyncing) { syncNow() }
    }

    // Returns the sync, or nil when none started; a follow-up starts as its own sync.
    @discardableResult
    func syncNow(trigger: SyncTrigger = .manual) -> Task<Void, Never>? {
        guard mode.syncs, !isSyncing, !sources.folders.isEmpty, actionGate.requestSync(isActing: isActing, trigger: trigger) else { return nil }
        isSyncing = true
        progress = (0, 0)
        let sync = Task {
            await runSync(trigger: trigger)
            isSyncing = false
            pruneLeftFolders()
            updateLeftRepos()
            if followUpSync.finishSync() { syncNow() }
        }
        syncTask = sync
        return sync
    }

    private func runSync(trigger: SyncTrigger) async {
        await refreshRepos()
        let started = Date()
        cloneProblem = nil
        cloneActivity = CloneActivity()
        let report = await checkSetup()
        guard report.gitInstalled else {
            log("Sync stopped: git isn't installed")
            stopRun(started: started, trigger: trigger, reason: StopReason.gitMissing)
            return
        }
        let step = makeCloneStep()
        var accessReport: AccessReport?

        switch await step.preflight() {
        case .folderMissing:
            folderMissing = true
            log("Sync stopped: every repos folder is missing (\(sources.folders.joined(separator: ", ")))")
            stopRun(
                started: started, trigger: trigger, reason: StopReason.folderMissing(count: sources.distinctFolderCount, unreadable: allUnreadableFolders)
            )
            return
        case .checked(let report):
            adopt(report)
            accessReport = report
            guard !report.allFailed else {
                log("Sync stopped before pulling: \(accessDescription)")
                let reason: String
                if case .unreachable = report.overall { reason = StopReason.unreachable } else { reason = StopReason.accessFailed }
                stopRun(started: started, trigger: trigger, reason: reason)
                return
            }
        case .nothingToCheck:
            break
        }

        let hadNothingToSync = repos.allSatisfy(\.excluded)
        let cloneRun = await step.cloneNewRepos(access: accessReport, onStart: {
            isCloning = true
            progress = (0, 0)
        }, progress: { [weak self] done, total in
            self?.progress = (done, total)
            if done == 0 { self?.cloneActivity.begin(total: total) }
        })
        isCloning = false
        if let cloneRun {
            apply(cloneRun)
            notOrganizations = NotOrganizations.updated(notOrganizations, listed: cloneRun.result.listings.keys, notFound: cloneRun.result.notOrganizations)
            listedOwners.formUnion(cloneRun.result.listings.keys.map { $0.lowercased() })
        } else if !sources.cloneTargets().isEmpty, let problem = setupProblem {
            cloneProblem = problem.failedTitle
        }
        orgProblems = OrgAccess.updated(previous: orgProblems, orgs: syncedOrgs, access: accessReport, listing: cloneRun?.result)
        if let cloneRun { await followTransfers(cloneRun.result.resolvedOwners) }
        let cloned = cloneRun?.result.cloned ?? []
        let clonedPaths = cloneRun?.result.clonedPaths ?? []
        let cloneFailures = cloneRun?.result.failed ?? []
        if !cloned.isEmpty {
            await refreshRepos()
            if hadNothingToSync {
                access = .working
                accessChecked = Date()
            }
        }

        let syncable = repos.filter { !$0.excluded }
        let blocked = accessReport.map { OrgAccess.blocked(syncable, by: $0, orgs: syncedOrgs, previous: statuses) } ?? BlockedRepos()
        let blockedPaths = Set(blocked.statuses.map { RepoPaths.key($0.path) })
        for check in accessReport?.checks ?? [] where !check.state.isWorking {
            log("Didn't pull \(check.group ?? "the repos outside every organization"): \(Self.describe(check.state))")
        }
        let otherFailures = cloneFailures + blocked.failures + OrgAccess.missingFolderFailures(missingFolderPaths, unreadable: unreadableFolderPaths)
        let targets = syncable.filter { !blockedPaths.contains(RepoPaths.key($0.url.path)) }
        guard !targets.isEmpty else {
            lastSync = started
            statuses = RepoStatuses.sorted(blocked.statuses)
            if !cloned.isEmpty || !otherFailures.isEmpty {
                record(SyncRun(
                    started: started, duration: Date().timeIntervalSince(started), trigger: trigger,
                    repoCount: 0, failed: otherFailures.sorted { $0.name < $1.name }, cloned: cloned, clonedPaths: clonedPaths
                ))
            }
            saveState()
            return
        }

        progress = (0, targets.count)
        let previous = RepoStatuses.byPath(statuses)
        var results: [RepoStatus] = []
        var run = SyncRun(started: started, duration: 0, trigger: trigger, repoCount: targets.count)

        await withTaskGroup(of: (RepoRef, SyncResult).self) { group in
            var pending = targets.makeIterator()
            for _ in 0..<min(8, targets.count) {
                if let repo = pending.next() {
                    group.addTask { (repo, await SyncEngine.sync(repo)) }
                }
            }
            while let (repo, result) = await group.next() {
                let outcome = result.outcome
                let pulledNow: Bool
                switch outcome {
                case .current:
                    pulledNow = true
                case .pulled(let count):
                    pulledNow = true
                    run.pulled.append(PulledRepo(name: repo.name, count: count, commits: result.commits, path: repo.url.path))
                case .skipped(let reason, let behind):
                    pulledNow = false
                    run.skipped.append(SkippedRepo(name: repo.name, reason: reason, behind: behind, path: repo.url.path))
                case .failed(let reason):
                    pulledNow = false
                    run.failed.append(FailedRepo(name: repo.name, reason: reason, path: repo.url.path))
                }
                results.append(RepoStatus(
                    name: repo.name,
                    path: repo.url.path,
                    outcome: outcome,
                    lastPulled: pulledNow ? Date() : previous[RepoPaths.key(repo.url.path)]?.lastPulled
                ))
                progress.done += 1
                if let next = pending.next() {
                    group.addTask { (next, await SyncEngine.sync(next)) }
                }
            }
        }

        statuses = RepoStatuses.sorted(results + blocked.statuses)
        lastSync = started
        record(SyncRun(
            started: started,
            duration: Date().timeIntervalSince(started),
            trigger: trigger,
            repoCount: targets.count,
            pulled: run.pulled.sorted { $0.name < $1.name },
            skipped: run.skipped.sorted { $0.name < $1.name },
            failed: (run.failed + otherFailures).sorted { $0.name < $1.name },
            cloned: cloned,
            clonedPaths: clonedPaths
        ))
        saveState()
        logSummary(duration: Date().timeIntervalSince(started))
        await loadLive()
    }

    private func stopRun(started: Date, trigger: SyncTrigger, reason: String) {
        lastSync = started
        cloneProblem = reason
        var run = SyncRun(
            started: started, duration: Date().timeIntervalSince(started), trigger: trigger,
            repoCount: repos.filter { !$0.excluded }.count
        )
        run.stopped = reason
        record(run)
        saveState()
    }

    private func adopt(_ report: AccessReport) {
        access = report.overall
        accessChecked = Date()
        accessCheckedOverHTTPS = report.guidingCheck?.repo.usesHTTPS ?? true
        orgProblems = OrgAccess.updated(previous: orgProblems, orgs: syncedOrgs, access: report, listing: nil)
    }

    private var syncedOrgs: [String] {
        sources.orgs.filter(\.enabled).map(\.owner)
    }

    private func apply(_ cloneRun: CloneRun) {
        if cloneRun.result.tokenRevoked {
            cloneProblem = StopReason.loginRejected
        } else if cloneRun.result.listingFailed {
            cloneProblem = StopReason.listingFailed
        }
        guard let bookkeeping = cloneRun.bookkeeping else { return }
        knownPaths = bookkeeping.knownPaths
        pendingDeletionPaths = bookkeeping.pendingDeletionPaths
    }

    private func followTransfers(_ resolved: [String: ResolvedOwner]) async {
        guard !resolved.isEmpty else { return }
        resolvedOwners = OwnerResolver.merge(cached: resolvedOwners, resolved: resolved)
        saveState()
        await refreshRepos()
    }

    private func makeCloneStep() -> CloneStep {
        CloneStep(
            settings: { [unowned self] in
                CloneStepSettings(
                    folders: sources.folders, orgs: syncedOrgs, targets: sources.cloneTargets(), known: knownPaths, exclusions: exclusions,
                    pending: pendingDeletionPaths, resolvedOwners: resolvedOwners, lastSeen: lastSeen
                )
            },
            folderExists: CloneStep.folderIsReadable,
            folderEntries: Self.folderEntries,
            localRepos: { [unowned self] in await SyncEngine.scan(folders: sources.folders) },
            syncedRepos: { [unowned self] in repos.filter { !$0.excluded } },
            checkAccess: { await SyncEngine.checkAccess(using: $0) },
            readToken: { [unowned self] in await ghStatus.token() },
            loginRejected: { [unowned self] in githubRejectedLogin() },
            makeCoordinator: { [unowned self] token in
                let client = GitHubClient(token: token, transport: githubTransport)
                return CloneCoordinator(
                    listRepos: { try await client.repos(org: $0) },
                    clone: { [weak self] repo, folder in
                        let path = RepoPaths.path(of: repo.name, in: folder.path)
                        self?.cloneActivity.started(path)
                        let outcome = await Cloner.clone(repo, into: folder)
                        self?.cloneActivity.finished(path, outcome: outcome)
                        return outcome
                    },
                    fullName: { owner, name in try await client.fullName(owner: owner, name: name) }
                )
            },
            log: { [unowned self] in log($0) }
        )
    }

    nonisolated static func folderEntries(in folder: URL) -> Set<String> {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return Set(names.filter { !Cloner.isInProgressClone($0) })
    }

    // MARK: Discovery

    // Preview never scans folders, so its renders only ever show the samples.
    private func settingsChanged() {
        guard !isPreview else { return }
        discoveryTask?.cancel()
        discoveryTask = Task {
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard !Task.isCancelled, actionGate.requestDiscovery(isActing: isActing) else { return }
            await refreshRepos()
        }
    }

    private func refreshRepos() async {
        guard !isPreview else { return }
        let scanned = sources
        let folders = scanned.folders
        guard !folders.isEmpty else {
            repos = []
            scannedFolders = []
            repoCount = 0
            live = []
            clearActionState()
            missingFolders = []
            unreadableFolders = []
            folderMissing = false
            leftRepos = [:]
            lastSeen = []
            return
        }
        let unread = folders.filter { !CloneStep.folderIsReadable(URL(fileURLWithPath: $0)) }
        missingFolders = Set(unread.map(RepoPaths.key))
        unreadableFolders = Set(unread.filter { CloneStep.directoryExists(URL(fileURLWithPath: $0)) }.map(RepoPaths.key))
        folderMissing = missingFolders.count == Set(folders.map(RepoPaths.key)).count
        lastSeen = LastSeen.kept(lastSeen, synced: statuses.map(\.path) + repos.map(\.url.path), missing: missingFolders)
        repos = await SyncEngine.discover(sources: scanned, resolvedOwners: resolvedOwners, excluded: exclusions)
        scannedFolders = folders
        pruneLeftFolders()
        updateLeftRepos()
        repoCount = repos.count
        statuses = RepoStatuses.pruned(statuses, keeping: repos.filter { !$0.excluded })
        await loadLive()
    }

    private func pruneLeftFolders() {
        let pruned = LeftFolders.pruned(
            sources, scanned: scannedFolders, repos: repos, knownPaths: knownPaths, pendingDeletionPaths: pendingDeletionPaths,
            busy: isSyncing || isActing,
            exists: { FileManager.default.fileExists(atPath: $0) }, readable: { CloneStep.folderIsReadable(URL(fileURLWithPath: $0)) }
        )
        if pruned != sources { sources = pruned }
    }

    private func loadLive() async {
        let snapshot = repos
        let folders = sources.folders
        let scope: @Sendable (String) -> Bool = { path in FolderScope.contains(anyOf: folders, path) }
        let results = await concurrentMap(snapshot, limit: 12) { await SyncEngine.live($0) }
        live = results

        let loadedStashes = await concurrentMap(snapshot, limit: Self.inspectionConcurrency) {
            await Stashes.load(repoName: $0.name, repo: $0.url)
        }.flatMap { $0 }
        let modes = await concurrentMap(loadedStashes, limit: Self.inspectionConcurrency) { stash -> (String, RestoreMode) in
            let read = await RestorePlanner.facts(for: stash, mayRead: scope)
            return (stash.hash, RestorePlanner.mode(for: stash, facts: read.0, commitsSinceStash: read.commitsSinceStash))
        }
        stashes = Stashes.newestFirst(loadedStashes)
        restoreModes = Dictionary(modes, uniquingKeysWith: { first, _ in first })

        let names = Dictionary(snapshot.map { ($0.url.path, $0.name) }, uniquingKeysWith: { first, _ in first })
        let pairs = results.flatMap { entry in entry.worktrees.map { (entry, $0) } }
        worktreeDetails = await concurrentMap(pairs, limit: Self.inspectionConcurrency) { pair in
            await WorktreeActions.details(
                repoName: names[pair.0.path] ?? pair.0.name, repo: URL(fileURLWithPath: pair.0.path), worktree: pair.1, inspect: scope(pair.1.path)
            )
        }

        backToMainPlan = await inspectedPlan(paths: BackToMainPlanner.inspectionPaths(results))
    }

    private func clearActionState() {
        stashes = []
        restoreModes = [:]
        worktreeDetails = []
        backToMainPlan = nil
    }

    private func inspectedPlan(paths: Set<String>) async -> BackToMainPlan {
        let targets = repos.filter { !$0.excluded && paths.contains($0.url.path) }
        let checkouts = await concurrentMap(targets, limit: Self.inspectionConcurrency) { repo -> (name: String, checkout: RepoCheckout) in
            (repo.name, await RepoInspector.inspect(repo.url))
        }
        return BackToMainPlanner.plan(checkouts, excludedPaths: exclusions)
    }

    // MARK: Back to main, stashes and worktrees

    func openBackToMainAll() {
        pane = .backToMainAll
    }

    func backToMain(path: String, stash: Bool = false) {
        guard !isActing else { return }
        guard !isSyncing else { return endWithoutAction(ActionSummary.waitingForSync) }
        movingPaths = [path]
        Task {
            let plan = await inspectedPlan(paths: [path])
            if let item = plan.ready.first {
                startBackToMain([(item, false)], skipped: [])
            } else if let item = plan.needsChoice.first {
                if stash {
                    startBackToMain([(item, true)], skipped: [])
                } else {
                    movingPaths = []
                    backToMainPlan = (backToMainPlan ?? BackToMainPlan(ready: [], needsChoice: [], blocked: [])).replacing(item)
                    pane = .backToMainOne(path: path)
                }
            } else if let item = plan.blocked.first, case .blocked(let reason) = item.status {
                endWithoutAction(ActionSummary.couldNotMoveBack(repo: item.name, reason: reason))
            } else {
                let name = repos.first { $0.url.path == path }?.name ?? URL(fileURLWithPath: path).lastPathComponent
                endWithoutAction(ActionSummary.nothingToMoveBack(repo: name))
            }
        }
    }

    func runBackToMain(shown: BackToMainPlan, stashing: Set<String>) {
        guard !isActing else { return }
        guard !isSyncing else { return endWithoutAction(ActionSummary.waitingForSync) }
        Task {
            let fresh = await inspectedPlan(paths: Set((shown.ready + shown.needsChoice).map(\.path)))
            let list = BackToMainPlanner.runList(shown: shown, fresh: fresh, stashing: stashing)
            startBackToMain(list.moves, skipped: list.skipped, blocked: list.blocked)
        }
    }

    func restore(hash: String, newBranch: String? = nil) {
        guard let stash = stashes.first(where: { $0.hash == hash }), let mode = restoreModes[hash] else { return }
        runAction {
            switch await RestorePlanner.restore(stash, mode: mode, newBranch: newBranch) {
            case .restored(let files, let branch, let repo):
                return (ActionSummary.restored(files: files, branch: branch, repo: repo), false)
            case .refused(let reason):
                return ("\(reason).", true)
            case .failed(let reason):
                return ("Couldn't restore the stash in \(stash.repoName): \(reason)", true)
            }
        }
    }

    func deleteStash(hash: String) {
        guard let stash = stashes.first(where: { $0.hash == hash }) else { return }
        let branch = stash.branch ?? "detached"
        runAction {
            await RestorePlanner.delete(stash)
                ? (ActionSummary.deletedStash(branch: branch, repo: stash.repoName), false)
                : ("Couldn't delete the stash from \(branch) in \(stash.repoName)", true)
        }
    }

    func removeWorktree(_ confirmed: WorktreeDetails) {
        let branch = confirmed.worktree.branch
        runAction { [self] in
            switch await WorktreeActions.remove(confirmed: confirmed) {
            case .removed:
                return (ActionSummary.removedWorktree(branch: branch, repo: confirmed.repoName), false)
            case .changed:
                return (ActionSummary.worktreeChanged(folder: confirmed.worktree.folderName), true)
            case .failed(let reason):
                log("Couldn't remove the worktree at \(confirmed.worktree.path): \(reason)")
                return ("Couldn't remove the \(branch) worktree from \(confirmed.repoName)", true)
            }
        }
    }

    func cleanUpStaleWorktrees() {
        let all = worktreeDetails
        runAction { (ActionSummary.clearedStale(count: await WorktreeActions.cleanUpStale(all)), false) }
    }

    // Opening a worktree outside the repos folder is the person asking, so its folder is read now, never in the background.
    func inspectWorktree(path: String) async {
        guard let current = worktreeDetails.first(where: { $0.worktree.path == path }), !current.inspected else { return }
        let fresh = await WorktreeActions.details(
            repoName: current.repoName, repo: URL(fileURLWithPath: current.repoPath), worktree: current.worktree
        )
        worktreeDetails = worktreeDetails.map { $0.worktree.path == path ? fresh : $0 }
    }

    func dismissActionResult() {
        actionResult = nil
    }

    // The result stays through the first menu open after it was set and clears on the second.
    func menuOpened() {
        guard actionResult != nil else { return }
        menuOpensSinceResult += 1
        if menuOpensSinceResult >= Self.resultMenuOpens { actionResult = nil }
    }

    private func startBackToMain(_ entries: [(item: BackToMainItem, stash: Bool)], skipped: [String], blocked: [BackToMainItem] = []) {
        let ownerByPath = Dictionary(repos.map { ($0.url.path, $0.owner) }, uniquingKeysWith: { first, _ in first })
        runAction(total: entries.count, moving: Set(entries.map(\.item.path))) { [self] in
            let outcomes = await BackToMainRunner.runAll(
                entries,
                owner: { ownerByPath[$0.path] ?? "" },
                limit: Self.actionConcurrency,
                progress: { done, total in
                    Task { @MainActor [weak self] in self?.advanceActionProgress(done: done, total: total) }
                }
            )
            return backToMainSummary(entries: entries, outcomes: outcomes, skipped: skipped, blocked: blocked)
        }
    }

    private func backToMainSummary(
        entries: [(item: BackToMainItem, stash: Bool)], outcomes: [String: BackToMainOutcome], skipped: [String], blocked: [BackToMainItem]
    ) -> (summary: String, failed: Bool) {
        var moved: [BackToMainItem] = []
        var stashed: [String] = []
        var notPulled: [String] = []
        var failed: [FailedRepo] = []
        for entry in entries {
            let name = entry.item.name
            switch outcomes[entry.item.path] {
            case .moved(let pulled):
                moved.append(entry.item)
                if !pulled { notPulled.append(name) }
            case .movedAndStashed(_, let pulled):
                moved.append(entry.item)
                stashed.append(name)
                if !pulled { notPulled.append(name) }
            case .failed(let reason):
                failed.append(FailedRepo(name: name, reason: reason))
                log("Back to main failed for \(name): \(reason)")
            case nil:
                failed.append(FailedRepo(name: name, reason: "didn't finish"))
            }
        }
        for item in blocked {
            if case .blocked(let reason) = item.status { failed.append(FailedRepo(name: item.name, reason: reason)) }
        }
        let summary = ActionSummary.backToMain(
            moved: moved.map(\.name), defaultBranches: moved.map(\.defaultBranch), stashed: stashed, skipped: skipped,
            notPulled: notPulled, failed: failed
        )
        return (summary, !failed.isEmpty)
    }

    // Progress callbacks hop to the main actor out of order, so only a higher count is taken.
    private func advanceActionProgress(done: Int, total: Int) {
        guard isActing, done > actionProgress.done else { return }
        actionProgress = (done, total)
    }

    // Shows why a confirmed action didn't run, so a click never ends with nothing visible.
    private func endWithoutAction(_ reason: String) {
        movingPaths = []
        actionResult = reason
        actionResultFailed = true
        menuOpensSinceResult = 0
        pane = .main
        if !isSyncing { refreshLive() }
    }

    @discardableResult
    private func runAction(
        total: Int = 0, moving: Set<String> = [], _ work: @escaping () async -> (summary: String, failed: Bool)
    ) -> Task<Void, Never>? {
        guard !isActing else { return nil }
        guard actionGate.requestAction(isSyncing: isSyncing) else {
            endWithoutAction(ActionSummary.waitingForSync)
            return nil
        }
        isActing = true
        movingPaths = moving
        actionProgress = (0, total)
        actionResult = nil
        // The bulk pane shows the run's progress, so it returns to the menu only when the run ends.
        if pane != .backToMainAll { pane = .main }
        let started = Date()
        return Task {
            let (summary, failed) = await work()
            let run = ActionRun(started: started, summary: summary, failed: failed)
            actionHistory = actionHistoryStore.appending(run, to: actionHistory, limit: Self.historyLimit)
            actionHistoryStore.save(actionHistory)
            actionResult = summary
            actionResultFailed = failed
            menuOpensSinceResult = 0
            if pane == .backToMainAll { pane = .main }
            if actionGate.takeDeferredDiscovery() { await refreshRepos() } else { await loadLive() }
            movingPaths = []
            isActing = false
            let after = actionGate.afterAction()
            if let trigger = after.sync {
                syncNow(trigger: trigger)
            } else if after.discover {
                discoveryTask?.cancel()
                discoveryTask = Task { await refreshRepos() }
            }
        }
    }

    // MARK: Persistence and logging

    var accessDescription: String { Self.describe(access) }

    private static func describe(_ state: AccessState) -> String {
        switch state {
        case .unknown: return "Not checked yet"
        case .working: return "Working"
        case .refused(let detail): return "GitHub refused access (\(detail))"
        case .unreachable(let detail): return "Couldn't reach GitHub (\(detail))"
        }
    }

    func run(id: UUID) -> SyncRun? {
        history.first { $0.id == id }
    }

    private func record(_ run: SyncRun) {
        history.insert(run, at: 0)
        if history.count > Self.historyLimit { history.removeLast(history.count - Self.historyLimit) }
        if let data = try? JSONEncoder().encode(history) {
            try? data.write(to: historyURL, options: .atomic)
        }
    }

    private func loadHistory() {
        guard let data = try? Data(contentsOf: historyURL),
              let runs = try? JSONDecoder().decode([SyncRun].self, from: data) else { return }
        history = runs
    }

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

    func showPreviewAccess(_ state: AccessState, folderMissing: Bool = false) {
        access = state
        self.folderMissing = folderMissing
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

    private func loadState() {
        guard let data = try? Data(contentsOf: stateURL) else { return }
        guard let state = try? JSONDecoder().decode(PersistedState.self, from: data) else { return keepUnreadableState(data) }
        lastSync = state.lastSync
        statuses = state.statuses
        access = state.access
        accessChecked = state.accessChecked
        let records = state.cloneRecords(folders: recordFolders)
        knownPaths = records.known
        pendingDeletionPaths = records.pending
        resolvedOwners = state.resolvedOwners
        lastSeen = state.lastSeen
        listedOwners = state.listedOwners
    }

    // The next save overwrites state.json, so a file that can't be read is kept beside it first.
    private func keepUnreadableState(_ data: Data) {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let name = "\(stateURL.lastPathComponent).unreadable-\(formatter.string(from: Date()))"
        let copy = stateURL.deletingLastPathComponent().appendingPathComponent(name)
        let saved = (try? data.write(to: copy, options: .withoutOverwriting)) != nil
        log(saved ? "Couldn't read state.json, so it was kept as \(name) and the app started without it"
            : "Couldn't read state.json, and couldn't keep a copy as \(name)")
    }

    private func saveState() {
        let state = PersistedState.saving(
            lastSync: lastSync, statuses: statuses, access: access, accessChecked: accessChecked,
            knownPaths: knownPaths, pendingDeletionPaths: pendingDeletionPaths, legacy: legacyMirror, resolvedOwners: resolvedOwners,
            lastSeen: lastSeen, listedOwners: listedOwners
        )
        if let data = try? JSONEncoder().encode(state) {
            try? data.write(to: stateURL, options: .atomic)
        }
    }

    private func logSummary(duration: TimeInterval) {
        let pulled = statuses.filter { if case .pulled = $0.outcome { return true } else { return false } }
        var lines = ["Synced \(statuses.count) repos in \(Int(duration))s: \(pulled.count) pulled, \(needsAttention.count) need attention"]
        for status in pulled {
            if case .pulled(let commits) = status.outcome { lines.append("  pulled \(status.name) (\(commits) commits)") }
        }
        for status in needsAttention {
            switch status.outcome {
            case .skipped(let reason, let behind): lines.append("  skipped \(status.name): \(reason), \(behind) behind")
            case .failed(let reason): lines.append("  failed \(status.name): \(reason)")
            default: break
            }
        }
        lines.forEach(log)
    }

    func log(_ message: String) {
        let stamp = ISO8601DateFormatter.string(from: Date(), timeZone: .current, formatOptions: [.withInternetDateTime])
        let line = "\(stamp) \(message)\n"
        if let handle = try? FileHandle(forWritingTo: logURL) {
            handle.seekToEndOfFile()
            handle.write(Data(line.utf8))
            try? handle.close()
        } else {
            try? Data(line.utf8).write(to: logURL)
        }
    }
}
