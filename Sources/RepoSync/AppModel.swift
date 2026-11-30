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
    @Published var exclusions: Set<String> {
        didSet {
            if !isPreview { SourcesStorage.saveExclusions(exclusions, defaults: defaults) }
            settingsChanged()
        }
    }
    @Published var openAtLogin: Bool = false

    @Published var lastSync: Date?
    @Published var isSyncing = false
    @Published var progress = (done: 0, total: 0)
    @Published var statuses: [RepoStatus] = []
    @Published var live: [RepoLive] = []
    @Published var repoCount = 0
    @Published var access: AccessState = .unknown
    @Published var accessChecked: Date?
    @Published var isCheckingAccess = false
    // Keyed by lowercased owner.
    @Published var orgProblems: [String: OrgProblem] = [:]
    @Published var history: [SyncRun] = []
    @Published var isCloning = false
    @Published var cloneActivity = CloneActivity()
    // nil until git and gh have been checked once.
    @Published var setup: SetupReport?
    @Published var githubLogin: String?
    @Published private(set) var isCheckingSetup = false
    @Published var accessCheckedOverHTTPS = true
    // Paths of repos seen in the clone folders, so one that disappears is reported instead of cloned again.
    @Published var knownPaths: Set<String>?
    @Published var pendingDeletionPaths: [String] = []
    // True when every configured folder is missing; one missing folder only stops what lives in it.
    @Published var folderMissing = false
    // Keys of configured folders that are missing or can't be read.
    @Published var missingFolders: Set<String> = []
    // Keys of the ones among them that are there but can't be read, like a folder macOS hasn't allowed.
    @Published var unreadableFolders: Set<String> = []
    // nil until gh lists your orgs.
    @Published var memberships: Memberships?
    // Lowercased owners in the rows that GitHub has no organization for, like a user account.
    @Published var notOrganizations: Set<String> = []
    // Lowercased owners whose repo listing has worked, so a later 404 means a renamed or deleted organization.
    @Published var listedOwners: Set<String> = []
    @Published var isLoadingMemberships = false
    @Published var pendingMove: PendingMove?
    // The org whose move is being worked out, and the folder it would move to.
    @Published var planningMove: MovePlanning?
    // Keyed by org id: its repos still in folders it left.
    @Published var leftRepos: [String: LeftRepos] = [:]
    // Why the latest sync couldn't look for new repos, for the onboarding cloning step.
    @Published var cloneProblem: String?
    @Published var availableUpdate: AvailableUpdate?
    @Published private(set) var isInstallingUpdate = false
    @Published var updateFailed = false
    @Published var stashes: [RepoSyncStash] = []
    @Published var restoreModes: [String: RestoreMode] = [:]
    @Published var worktreeDetails: [WorktreeDetails] = []
    @Published var backToMainPlan: BackToMainPlan?
    @Published var isActing = false
    @Published var movingPaths: Set<String> = []
    @Published var actionProgress = (done: 0, total: 0)
    @Published var actionResult: String?
    @Published var actionResultFailed = false
    @Published var actionHistory: [ActionRun] = []
    @Published var pane: Pane = .main {
        didSet {
            if let pendingMove, pane != .moveRepos(org: pendingMove.plan.org) { self.pendingMove = nil }
        }
    }

    let defaults: UserDefaults
    // The launch's first scan, the latest sync, and the scan after a settings change, so a test can wait for them.
    private(set) var startup: Task<Void, Never>?
    var syncTask: Task<Void, Never>?
    var discoveryTask: Task<Void, Never>?
    private var timer: Timer?
    var repos: [RepoRef] = []
    // The folders `repos` were last scanned from.
    var scannedFolders: [String] = []
    var followUpSync = FollowUpSync()
    var actionGate = ActionGate()
    var menuOpensSinceResult = 0
    private var isCheckingForUpdate = false
    var resolvedOwners: [String: ResolvedOwner] = [:]
    // Paths of repos that synced from configured folders that are missing now, so none of them is cloned again meanwhile.
    var lastSeen: Set<String> = []
    var planningTask: Task<Void, Never>?
    var membershipLoads = 0
    // The first folder last configured, kept while nothing is ticked so names and the old keys still have a folder.
    private var lastFolder: String?
    let ghStatus: GhStatus

    static let historyLimit = 500
    static let actionConcurrency = 4
    static let inspectionConcurrency = 8
    static let resultMenuOpens = 2
    private static let previewGhStatus = GhStatus(
        runGh: { _ in CommandResult(status: -1, stdout: "", stderr: "", timedOut: false) },
        gitInstallation: { nil },
        gitHasLogin: { false }
    )

    let stateURL: URL
    let historyURL: URL
    let actionHistoryStore: ActionHistoryStore
    let logURL: URL
    let mode: RunMode
    let onboardingHome: URL
    let githubTransport: HTTPTransport
    var isPreview: Bool { mode == .preview }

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

    var legacyMirror: LegacyMirror {
        LegacyMirror.of(
            sources: sources, lastFolder: lastFolder, exclusions: exclusions, knownPaths: knownPaths, pendingDeletionPaths: pendingDeletionPaths,
            syncedPaths: statuses.map(\.path) + repos.map(\.url.path) + lastSeen.sorted()
        )
    }

    // The folders a name from an older version's state file may belong to.
    var recordFolders: [String] {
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
}
