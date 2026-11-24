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
        static let folderMissing = "Your repos folder is missing"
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

    @Published var folderPath: String? {
        didSet {
            if let folderPath, !mode.allowsFolder(folderPath) {
                log("Sandbox: refused \(folderPath), which is outside the sandbox folder")
                self.folderPath = oldValue
                return
            }
            defaults.set(folderPath, forKey: Key.folderPath)
            if folderPath != oldValue { forgetKnownRepos() }
            legacySettingsChanged()
            if folderPath != oldValue { rebaseExclusions(from: oldValue, to: folderPath) }
            settingsChanged()
        }
    }
    @Published var filter: RepoFilter {
        didSet { defaults.set(filter.rawValue, forKey: Key.filter); legacySettingsChanged(); settingsChanged() }
    }
    @Published var organizations: String {
        didSet { defaults.set(organizations, forKey: Key.organizations); legacySettingsChanged(); settingsChanged() }
    }
    @Published var intervalMinutes: Int {
        didSet { defaults.set(intervalMinutes, forKey: Key.intervalMinutes) }
    }
    @Published var cloneOrgs: [String] {
        didSet { defaults.set(cloneOrgs, forKey: Key.cloneOrgs); legacySettingsChanged() }
    }
    // Which folders exist; until the Settings UI edits it directly, it's re-derived whenever an old setting changes.
    @Published private(set) var sources: RepoSources {
        didSet {
            if !mode.allowsSources(sources) {
                log("Sandbox: refused repo sources with a folder outside the sandbox folder")
                sources = oldValue
                return
            }
            if !isPreview { SourcesStorage.save(sources, defaults: defaults) }
        }
    }
    // Paths of excluded repos.
    @Published private(set) var exclusions: Set<String> {
        didSet {
            if !isPreview { SourcesStorage.saveExclusions(exclusions, firstFolder: firstFolder, defaults: defaults) }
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
    @Published private(set) var folderMissing = false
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
    @Published var pane: Pane = .main

    private let defaults: UserDefaults
    private var timer: Timer?
    private var discoveryTask: Task<Void, Never>?
    private var repos: [RepoRef] = []
    private var followUpSync = FollowUpSync()
    private var actionGate = ActionGate()
    private var menuOpensSinceResult = 0
    private var isCheckingForUpdate = false
    private var resolvedOwners: [String: String] = [:]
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
    init(mode: RunMode = .live) {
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
            defaults = .standard
            ghStatus = Self.previewGhStatus
            githubTransport = { _ in throw GitHubError.notFound }
        case .sandbox(let root):
            // A rebuilt sandbox has no support folder yet, so its first launch starts from empty settings and onboarding.
            if !fileManager.fileExists(atPath: support.path) {
                UserDefaults.standard.removePersistentDomain(forName: RunMode.sandboxSettingsSuite)
            }
            defaults = UserDefaults(suiteName: RunMode.sandboxSettingsSuite)!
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

        let saved = SourcesStorage.legacy(in: defaults)
        if let repos = folders.repos {
            try? fileManager.createDirectory(at: repos, withIntermediateDirectories: true)
        }
        let legacy = LegacySettings(
            folderPath: folders.repos?.path ?? saved.folderPath, filter: saved.filter, organizations: saved.organizations, cloneOrgs: saved.cloneOrgs
        )
        folderPath = legacy.folderPath
        filter = legacy.filter
        organizations = legacy.organizations
        let storedInterval = defaults.integer(forKey: Key.intervalMinutes)
        intervalMinutes = Self.intervalChoices.contains(storedInterval) ? storedInterval : 60
        cloneOrgs = legacy.cloneOrgs
        let stored = mode == .preview ? nil : SourcesStorage.load(defaults: defaults)
        let initialSources = stored ?? SourcesStorage.derived(from: legacy) ?? Self.noSources
        let sourcesRefused = !mode.allowsSources(initialSources)
        let startingSources = sourcesRefused ? Self.noSources : initialSources
        sources = startingSources
        exclusions = SourcesStorage.loadExclusions(defaults: defaults, firstFolder: Self.firstFolder(of: startingSources, folderPath: legacy.folderPath))

        loadState()
        loadHistory()
        actionHistory = actionHistoryStore.load()
        if sourcesRefused { log("Sandbox: refused the saved repo sources, which have a folder outside the sandbox folder") }

        openAtLogin = SMAppService.mainApp.status == .enabled
        guard mode.syncs else {
            Task { await refreshRepos() }
            return
        }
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

        Task {
            await refreshRepos()
            syncIfDue()
        }
        Task { await checkForUpdate() }
    }

    // MARK: Derived

    var folderURL: URL? { folderPath.map { URL(fileURLWithPath: $0) } }

    var firstFolder: String? { Self.firstFolder(of: sources, folderPath: folderPath) }

    // Falls back to the old repos folder while no row is ticked, so a name still has a folder to belong to.
    private static func firstFolder(of sources: RepoSources, folderPath: String?) -> String? {
        sources.folders.first ?? folderPath.map(RepoPaths.normalized)
    }

    private static let noSources = RepoSources(orgs: [], other: nil)

    var excludedNames: Set<String> {
        firstFolder.map { Set(RepoPaths.names(in: $0, of: exclusions)) } ?? []
    }

    var organizationList: [String] {
        OrganizationList.parse(organizations)
    }

    var nextSync: Date? {
        guard folderPath != nil else { return nil }
        guard let lastSync else { return Date() }
        return lastSync.addingTimeInterval(TimeInterval(intervalMinutes * 60))
    }

    var needsAttention: [RepoStatus] {
        statuses.filter { $0.outcome.needsAttention }
    }

    var hasPendingDeletions: Bool { !pendingDeletionPaths.isEmpty }

    var knownRepos: Set<String>? {
        guard let knownPaths else { return nil }
        return firstFolder.map { Set(RepoPaths.names(in: $0, of: knownPaths)) } ?? []
    }

    var setupProblem: SetupItem? { setup?.firstProblem }

    var offDefault: [RepoLive] {
        live.filter(\.isOffDefault)
    }

    var hasFailure: Bool {
        if folderMissing || setupProblem == .git { return true }
        if case .refused = access { return true }
        if case .unreachable = access { return true }
        return statuses.contains { if case .failed = $0.outcome { return true } else { return false } }
    }

    func status(for name: String) -> RepoStatus? {
        statuses.first { $0.name == name }
    }

    // MARK: Actions

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        panel.message = "Choose the folder that holds your repos"
        if let folderURL { panel.directoryURL = folderURL }
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, let url = panel.url {
            folderPath = url.path
        }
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

    func exclude(_ name: String) {
        guard let firstFolder else { return }
        exclude(path: RepoPaths.path(of: name, in: firstFolder))
    }

    func unexclude(_ name: String) {
        guard let firstFolder else { return }
        unexclude(path: RepoPaths.path(of: name, in: firstFolder))
    }

    func exclude(path: String) {
        pendingDeletionPaths = RepoPaths.removing(path, from: pendingDeletionPaths)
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

    private func forgetDeletion(_ path: String) {
        pendingDeletionPaths = RepoPaths.removing(path, from: pendingDeletionPaths)
        knownPaths = knownPaths.map { Set(RepoPaths.removing(path, from: $0)) }
    }

    private func legacySettingsChanged() {
        let legacy = LegacySettings(folderPath: folderPath, filter: filter, organizations: organizations, cloneOrgs: cloneOrgs)
        let derived = SourcesStorage.derived(from: legacy) ?? Self.noSources
        if derived != sources { sources = derived }
    }

    // Old exclusions were names that followed the repos folder, so they move with it until Settings edits sources directly.
    private func rebaseExclusions(from oldFolder: String?, to newFolder: String?) {
        guard let oldFolder, let newFolder else { return }
        let rebased = RepoPaths.rebased(exclusions, from: oldFolder, to: newFolder)
        if rebased != exclusions { exclusions = rebased }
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

    private func forgetKnownRepos() {
        knownPaths = nil
        pendingDeletionPaths = []
        saveState()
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

    func syncNow(trigger: SyncTrigger = .manual) {
        guard mode.syncs, !isSyncing, folderURL != nil, actionGate.requestSync(isActing: isActing, trigger: trigger) else { return }
        isSyncing = true
        progress = (0, 0)
        Task {
            await runSync(trigger: trigger)
            isSyncing = false
            if followUpSync.finishSync() { syncNow() }
        }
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
            log("Sync stopped: the repos folder \(folderPath ?? "") is missing")
            stopRun(started: started, trigger: trigger, reason: StopReason.folderMissing)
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
        } else if !sources.cloneTargets().isEmpty, let problem = setupProblem {
            cloneProblem = problem.failedTitle
        }
        orgProblems = OrgAccess.updated(previous: orgProblems, orgs: syncedOrgs, access: accessReport, listing: cloneRun?.result)
        if let cloneRun { await followTransfers(cloneRun.result.resolvedOwners) }
        let cloned = cloneRun?.result.cloned ?? []
        let cloneFailures = cloneRun?.result.failed ?? []
        if !cloned.isEmpty {
            await refreshRepos()
            if hadNothingToSync {
                access = .working
                accessChecked = Date()
            }
        }

        // Repos of an org whose access check failed would fail the same way, so they keep their last status.
        let blocked = repos.filter { !$0.excluded && accessReport?.blocks($0) == true }
        let blockedPaths = Set(blocked.map { RepoPaths.key($0.url.path) })
        let held = statuses.filter { blockedPaths.contains(RepoPaths.key($0.path)) }
        if !blocked.isEmpty { log("Didn't pull \(blocked.count) repos whose access check failed") }
        let targets = repos.filter { !$0.excluded && !blockedPaths.contains(RepoPaths.key($0.url.path)) }
        guard !targets.isEmpty else {
            lastSync = started
            statuses = held
            if !cloned.isEmpty || !cloneFailures.isEmpty {
                record(SyncRun(
                    started: started, duration: Date().timeIntervalSince(started), trigger: trigger,
                    repoCount: 0, failed: cloneFailures, cloned: cloned
                ))
            }
            saveState()
            return
        }

        progress = (0, targets.count)
        let previous = Dictionary(uniqueKeysWithValues: statuses.map { ($0.name, $0) })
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
                    run.pulled.append(PulledRepo(name: repo.name, count: count, commits: result.commits))
                case .skipped(let reason, let behind):
                    pulledNow = false
                    run.skipped.append(SkippedRepo(name: repo.name, reason: reason, behind: behind))
                case .failed(let reason):
                    pulledNow = false
                    run.failed.append(FailedRepo(name: repo.name, reason: reason))
                }
                results.append(RepoStatus(
                    name: repo.name,
                    path: repo.url.path,
                    outcome: outcome,
                    lastPulled: pulledNow ? Date() : previous[repo.name]?.lastPulled
                ))
                progress.done += 1
                if let next = pending.next() {
                    group.addTask { (next, await SyncEngine.sync(next)) }
                }
            }
        }

        statuses = (results + held).sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        lastSync = started
        record(SyncRun(
            started: started,
            duration: Date().timeIntervalSince(started),
            trigger: trigger,
            repoCount: targets.count,
            pulled: run.pulled.sorted { $0.name < $1.name },
            skipped: run.skipped.sorted { $0.name < $1.name },
            failed: (run.failed + cloneFailures).sorted { $0.name < $1.name },
            cloned: cloned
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

    private func followTransfers(_ resolved: [String: String]) async {
        guard !resolved.isEmpty else { return }
        resolvedOwners = OwnerResolver.merge(cached: resolvedOwners, resolved: resolved)
        saveState()
        await refreshRepos()
    }

    private func makeCloneStep() -> CloneStep {
        CloneStep(
            settings: { [unowned self] in
                CloneStepSettings(
                    folder: folderURL, orgs: syncedOrgs, targets: sources.cloneTargets(), known: knownPaths, exclusions: exclusions,
                    pending: pendingDeletionPaths, resolvedOwners: resolvedOwners
                )
            },
            folderExists: CloneStep.directoryExists,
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
                        self?.cloneStarted(repo.name)
                        let outcome = await Cloner.clone(repo, into: folder)
                        self?.cloneFinished(repo.name, outcome: outcome)
                        return outcome
                    },
                    fullName: { owner, name in try await client.fullName(owner: owner, name: name) }
                )
            },
            log: { [unowned self] in log($0) }
        )
    }

    private func cloneStarted(_ name: String) {
        cloneActivity.started(name)
    }

    private func cloneFinished(_ name: String, outcome: CloneOutcome) {
        cloneActivity.finished(name, outcome: outcome)
    }

    nonisolated static func folderEntries(in folder: URL) -> Set<String> {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return Set(names.filter { !Cloner.isInProgressClone($0) })
    }

    // MARK: Discovery

    private func settingsChanged() {
        discoveryTask?.cancel()
        discoveryTask = Task {
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard !Task.isCancelled else { return }
            await refreshRepos()
        }
    }

    private func refreshRepos() async {
        guard let folderURL else {
            repos = []
            repoCount = 0
            live = []
            clearActionState()
            folderMissing = false
            return
        }
        folderMissing = !CloneStep.directoryExists(folderURL)
        repos = await SyncEngine.discover(sources: sources, resolvedOwners: resolvedOwners, excluded: exclusions)
        repoCount = repos.count
        let names = Set(repos.filter { !$0.excluded }.map(\.name))
        statuses.removeAll { !names.contains($0.name) }
        await loadLive()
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

    private func runAction(total: Int = 0, moving: Set<String> = [], _ work: @escaping () async -> (summary: String, failed: Bool)) {
        guard !isActing else { return }
        guard actionGate.requestAction(isSyncing: isSyncing) else { return endWithoutAction(ActionSummary.waitingForSync) }
        isActing = true
        movingPaths = moving
        actionProgress = (0, total)
        actionResult = nil
        // The bulk pane shows the run's progress, so it returns to the menu only when the run ends.
        if pane != .backToMainAll { pane = .main }
        let started = Date()
        Task {
            let (summary, failed) = await work()
            let run = ActionRun(started: started, summary: summary, failed: failed)
            actionHistory = actionHistoryStore.appending(run, to: actionHistory, limit: Self.historyLimit)
            actionHistoryStore.save(actionHistory)
            actionResult = summary
            actionResultFailed = failed
            menuOpensSinceResult = 0
            if pane == .backToMainAll { pane = .main }
            await loadLive()
            movingPaths = []
            isActing = false
            if let trigger = actionGate.actionFinished() { syncNow(trigger: trigger) }
        }
    }

    // MARK: Persistence and logging

    var accessDescription: String {
        switch access {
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
        pendingDeletionPaths = state.cloneRecords(firstFolder: firstFolder).pending
    }

    private func loadState() {
        guard let data = try? Data(contentsOf: stateURL),
              let state = try? JSONDecoder().decode(PersistedState.self, from: data) else { return }
        lastSync = state.lastSync
        statuses = state.statuses
        access = state.access
        accessChecked = state.accessChecked
        let records = state.cloneRecords(firstFolder: firstFolder)
        knownPaths = records.known
        pendingDeletionPaths = records.pending
        resolvedOwners = state.resolvedOwners
    }

    private func saveState() {
        let state = PersistedState.saving(
            lastSync: lastSync, statuses: statuses, access: access, accessChecked: accessChecked,
            knownPaths: knownPaths, pendingDeletionPaths: pendingDeletionPaths, firstFolder: firstFolder, resolvedOwners: resolvedOwners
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
