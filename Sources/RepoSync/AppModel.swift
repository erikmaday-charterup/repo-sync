import AppKit
import Foundation
import Network
import ServiceManagement

enum MenuBadge: Equatable {
    case failure, attention, update
}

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
        static let notifiesFailures = "notifiesFailures"
        static let notifiesUpdates = "notifiesUpdates"
        static let lastNotifiedUpdate = "lastNotifiedUpdate"
        static let editor = "editorBundleIdentifier"
        static let syncPause = "syncPause"
        static let waitsInLowPower = "waitsInLowPower"
        static let waitsOnHotspots = "waitsOnHotspots"
        static let lastRunVersion = "lastRunVersion"
        static let updatedTo = "updatedTo"
        static let watchesPullRequests = "watchesPullRequests"
        static let notifiesPullRequests = "notifiesPullRequests"
        static let pullGroupsOpened = "pullGroupsOpened"
    }

    enum StopReason {
        // A folder that's there but can't be read says how to allow it.
        static func folderMissing(count: Int, unreadable: [String] = []) -> String {
            guard unreadable.isEmpty else { return AccessGuidance.unreadable(unreadable) }
            return count > 1 ? "Your repos folders are missing" : "Your repos folder is missing"
        }
        static let accessFailed = "GitHub access failed"
        static let unreachable = "Couldn't reach GitHub"
        static let unreachableRepeatedly = "Couldn't reach GitHub after 3 tries"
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
            let holdChanged = pruneCloneHold()
            let firstChanged = firstFolder != previousFirst
            SourcesStorage.save(sources, legacy: legacyMirror, exclusions: firstChanged ? exclusions : nil, defaults: defaults)
            if firstChanged || holdChanged { saveState() }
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
    // Off until the person asks for it, and off again if macOS says no.
    @Published var notifiesFailures: Bool {
        didSet { if !isPreview { defaults.set(notifiesFailures, forKey: Key.notifiesFailures) } }
    }
    // Set when the person turned notifications on and macOS refused, so Settings can say where to allow them.
    @Published var notificationsRefused = false
    // On until the person switches it off, and off again if macOS says no.
    @Published var notifiesUpdates: Bool {
        didSet { if !isPreview { defaults.set(notifiesUpdates, forKey: Key.notifiesUpdates) } }
    }
    @Published var updateNotificationsRefused = false
    // On until the person switches it off; off deletes the saved pull requests.
    @Published var watchesPullRequests: Bool {
        didSet { if !isPreview { defaults.set(watchesPullRequests, forKey: Key.watchesPullRequests) } }
    }
    // On until the person switches it off, and off again if macOS says no.
    @Published var notifiesPullRequests: Bool {
        didSet { if !isPreview { defaults.set(notifiesPullRequests, forKey: Key.notifiesPullRequests) } }
    }
    @Published var pullNotificationsRefused = false
    @Published var pullBoard = PullBoard.empty
    // The last round that read GitHub; a failed round doesn't move it.
    @Published var pullsChecked: Date?
    @Published var menuTab = MenuTab.repos
    // The setup window is up, so nothing may ask macOS for anything yet.
    @Published var isOnboardingOpen = false
    // The editor repos open in, by bundle identifier; nil picks the first one installed.
    @Published var editorChoice: String? {
        didSet { if !isPreview { defaults.set(editorChoice, forKey: Key.editor) } }
    }
    @Published var installedEditors: [Editor] = []
    // Can be over already; `hold(at:)` says whether it still keeps syncs waiting.
    @Published var pause: SyncPause? {
        didSet { savePause() }
    }
    @Published var waitsInLowPower: Bool {
        didSet { if !isPreview { defaults.set(waitsInLowPower, forKey: Key.waitsInLowPower) } }
    }
    @Published var waitsOnHotspots: Bool {
        didSet { if !isPreview { defaults.set(waitsOnHotspots, forKey: Key.waitsOnHotspots) } }
    }
    @Published var updateCheck: UpdateCheckStatus?

    // The last run that pulled or checked something; a run that stopped doesn't move it.
    @Published var lastSync: Date?
    @Published var schedule = SyncSchedule()
    // Whether the Mac has a network path at all, from NWPathMonitor; the sandbox reads its offline marker instead.
    @Published var networkPathUp = true
    @Published var networkCost = NetworkCost.normal
    @Published var isLowPower = false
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
    // The last clone step was stopped with repos left to clone.
    @Published var cloneStopped = false
    // nil until git and gh have been checked once.
    @Published var setup: SetupReport?
    @Published var githubLogin: String?
    @Published var isCheckingSetup = false
    @Published var accessCheckedOverHTTPS = true
    // Paths of repos seen in the clone folders, so one that disappears is reported instead of cloned again.
    @Published var knownPaths: Set<String>?
    @Published var pendingDeletionPaths: [String] = []
    // Path to GitHub name for known repos whose folder has another name.
    @Published var githubNames: [String: String] = [:]
    // Keys of repo paths whose repo is archived on GitHub.
    @Published var archivedPaths: Set<String> = []
    // Set when state.json was there but its clone records couldn't be read; syncs list and pull but clone nothing until Choose repos finishes.
    @Published var cloneHold: CloneHold?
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
    // What to do about it, when the access guidance doesn't already say.
    @Published var cloneNextStep: String?
    @Published var availableUpdate: AvailableUpdate?
    @Published var isInstallingUpdate = false
    @Published var updateFailed = false
    // The version this launch is the first of, until the line saying so is opened or closed.
    @Published var updatedTo: Version? {
        didSet { saveUpdatedTo() }
    }
    @Published var stashes: [RepoSyncStash] = []
    @Published var restoreModes: [String: RestoreMode] = [:]
    @Published var settlingStash: SettlingStash?
    private(set) var stashSettler = StashSettler()
    @Published var worktreeDetails: [WorktreeDetails] = []
    @Published var liveLoaded = false
    @Published var backToMainPlan: BackToMainPlan?
    // By repo path, the branches GitHub had once and no longer has.
    var goneBranches: [String: Set<String>] = [:]
    @Published var cleanUpItems: [CleanUpItem] = []
    // The folder checks the person asked for that are still running.
    @Published var folderChecks = 0
    // True once every repo has been read.
    @Published var cleanUpLoaded = false
    @Published var localWork = LocalWork()
    private(set) var localWorkReadsBegun = 0
    private(set) var localWorkShownFromRead = 0
    // Brings the menu panel up for an action started from another window; tests replace it.
    private(set) var revealPanel: () -> Void = { PanelControl.show() }
    // Tells VoiceOver how an action ended; tests replace it.
    private(set) var speak: (String) -> Void = { VoiceOver.announce($0) }

    func beginLocalWorkRead() -> Int {
        localWorkReadsBegun += 1
        return localWorkReadsBegun
    }

    // A branch refresh drops its rows when any read publishes while it runs.
    func publishLocalWork(_ work: LocalWork, from read: Int) {
        localWork = work
        localWorkShownFromRead = read
    }

    func onRevealPanel(_ reveal: @escaping () -> Void) {
        revealPanel = reveal
    }

    func onSpeak(_ speak: @escaping (String) -> Void) {
        self.speak = speak
    }

    // Tests hold the restored row's check on a clock they move by hand.
    func useStashSettler(_ settler: StashSettler) {
        stashSettler.cancel()
        stashSettler = settler
    }
    @Published var isActing = false
    @Published var movingPaths: Set<String> = []
    // The repo being synced on its own.
    @Published var singleSyncPath: String?
    @Published var actionProgress = (done: 0, total: 0)
    // The delete or put back under way, until its result shows.
    @Published var countedRun: CountedRun?
    @Published var actionResult: String?
    @Published var actionResultFailed = false
    // What the result shown can put back, so it goes with that result.
    @Published var lastDeleted: [DeletedBranch] = []
    @Published var actionHistory: [ActionRun] = []
    @Published var pane: Pane = .main {
        didSet {
            if let pendingMove, pane != .moveRepos(org: pendingMove.plan.org) { self.pendingMove = nil }
        }
    }
    // Published, so an open Settings pane learns when What's new was decided.
    @Published var whatsNewShown: Bool {
        didSet { if !isPreview { defaults.set(whatsNewShown, forKey: Key.whatsNewShown) } }
    }

    let defaults: UserDefaults
    // The launch's first scan, the latest sync, and the scan after a settings change, so a test can wait for them.
    private(set) var startup: Task<Void, Never>?
    // Removes the partial clones an earlier run left; every sync waits for it.
    private(set) var launchSweep: Task<Void, Never>?
    var syncTask: Task<Void, Never>?
    // The clone step of the sync in flight, which Stop cancels.
    var cloneTask: Task<CloneRun?, Never>?
    // The pulls of the sync in flight, which going to sleep cancels.
    var pullTask: Task<PullPass, Never>?
    // The Mac went to sleep while the pulls in flight were running.
    var sleptWhilePulling = false
    // The repos being moved, which Quit waits for.
    var moveTask: Task<[MoveResult], Never>?
    // The branches and folders being deleted, which Quit waits for.
    var cleanUpTask: Task<[(item: CleanUpItem, outcome: CleanUpOutcome)], Never>?
    var discoveryTask: Task<Void, Never>?
    var diagnosticsTask: Task<Void, Never>?
    // The pull request round in flight, so a test can wait for it.
    var pullRound: Task<Void, Never>?
    var isCheckingPulls = false
    // Bumped when watching is switched, so a round started before can't save or announce.
    var pullGeneration = 0
    var pullClock = PullClock()
    var pullSnapshot: PullSnapshot?
    var pullCostLogged = false
    let pullStore: PullSnapshotStore
    private var timer: Timer?
    private var networkMonitor: NWPathMonitor?
    private var systemObservers: [NSObjectProtocol] = []
    private var powerObserver: NSObjectProtocol?
    private var lastTick: Date?
    // When the schedule was last put to sleep, so a tick right after isn't taken for the wake.
    private var sleepNoted: Date?
    // When the display was first found off in this stretch of being awake.
    private var darkSince: Date?
    // Repos the last sync never got to judge, which go first in the next one.
    var unjudgedPaths: Set<String> = []
    // GitHub's saved answers about local branches, by `BranchCheckCache.key`.
    var branchChecks: [String: BranchCheck] = [:]
    // The tip each failed pull request lookup was for, kept only until the next sync asks again.
    var failedBranchTips: [String: String] = [:]
    // The last read of each repo that syncs, by its path.
    var cleanUpReads: [String: CleanUpRead] = [:]
    // Whether GitHub could be asked when the items were made.
    var cleanUpReach = GitHubReach.reachable
    var cleanUpBuild: Task<Void, Never>?
    // The number of the read `cleanUpReads` came from.
    var cleanUpShownFromRead = 0
    // What was found in folders outside the repos folders, read only when the person asked.
    var checkedFolders: [WorktreeKey: WorktreeDetails] = [:]
    // The folders a delete found another repo inside, and how often, until the app quits or the worktree changes.
    var refusedFolders: [WorktreeKey: RefusedFolder] = [:]
    let sameChanges = SameChangesCache()
    let cleanUpMemory = CleanUpMemory()
    let cleanUpReadLimit = ReadLimit(cleanUpReadsAtOnce)
    static let tickInterval: TimeInterval = 30
    static let sleepGap: TimeInterval = tickInterval * 3
    // A dark wake is over in a minute or two; awake longer than this with the display off, the Mac is being kept awake.
    static let darkWakeLimit: TimeInterval = 5 * 60
    var repos: [RepoRef] = []
    // The folders `repos` were last scanned from.
    var scannedFolders: [String] = []
    var followUpSync = FollowUpSync()
    var actionGate = ActionGate()
    var menuOpensSinceResult = 0
    var isCheckingForUpdate = false
    // The last try, whether or not GitHub answered, so a check that fails isn't repeated on every tick.
    var lastUpdateAttempt: Date?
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
    let branchCheckStore: BranchCheckStore
    let logURL: URL
    let mode: RunMode
    let onboardingHome: URL
    let githubTransport: HTTPTransport
    // How a check after wake or a network return waits; tests pass one that doesn't, so nothing outlives them on the real clock.
    let wait: (TimeInterval) async -> Void
    // Tests pass one that records the URL, so nothing opens a real browser.
    let openURL: (URL) -> Void
    // The same for a folder, which opens in the app at the second URL.
    let openFolder: (URL, URL) -> Void
    // Tests wrap these to act at a chosen moment of a real clone or move.
    let cloneRepo: (GitHubRepo, URL) async -> CloneOutcome
    let moveRepo: (MoveItem, URL) async -> MoveOutcome
    let syncRepo: (RepoRef) async -> SyncResult
    // Asks GitHub about one repo, to tell a lost connection from repos that are unreachable on their own.
    let probeAccess: (RepoRef) async -> AccessState
    let notifier: Notifier
    // Where an app is installed, by bundle identifier. Preview finds none, so its renders don't depend on this Mac's apps.
    let locateApp: (String) -> URL?
    // Seconds the Mac has been awake, which stand still while it sleeps.
    let awakeTime: () -> TimeInterval
    // False in a dark wake, when macOS runs timers for a few seconds with the display off and then sleeps again.
    let isDisplayAwake: () -> Bool
    // Off in tests, which call timerTicked and macDidWake themselves, so no real tick or wake lands in the middle of one.
    private let watchesSystem: Bool
    // The launch's sync waits for it, so a Mac that starts on a hotspot doesn't sync before that's known.
    private var firstNetworkReport: (() async -> Void)?
    private static let networkReportLimit: UInt64 = 2_000_000_000
    var isPreview: Bool { mode == .preview }

    // Preview and sandbox keep their state, history, log and repos apart from the real ones and never reach GitHub, check for updates or register at login.
    init(
        mode: RunMode = .live, sandboxSettingsSuite: String = RunMode.sandboxSettingsSuite,
        wait: @escaping (TimeInterval) async -> Void = { try? await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000)) },
        openURL: @escaping (URL) -> Void = { NSWorkspace.shared.open($0) },
        openFolder: @escaping (URL, URL) -> Void = {
            NSWorkspace.shared.open([$0], withApplicationAt: $1, configuration: NSWorkspace.OpenConfiguration())
        },
        cloneRepo: @escaping (GitHubRepo, URL) async -> CloneOutcome = { await Cloner.clone($0, into: $1) },
        moveRepo: @escaping (MoveItem, URL) async -> MoveOutcome = { await RepoMover.move($0, to: $1) },
        syncRepo: @escaping (RepoRef) async -> SyncResult = { await SyncEngine.sync($0) },
        probeAccess: ((RepoRef) async -> AccessState)? = nil,
        awakeTime: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        isDisplayAwake: (() -> Bool)? = nil,
        notifier: Notifier? = nil,
        locateApp: ((String) -> URL?)? = nil,
        watchesSystem: Bool = true,
        firstNetworkReport: (() async -> Void)? = nil
    ) {
        let fileManager = FileManager.default
        self.mode = mode
        self.wait = wait
        self.openURL = openURL
        self.openFolder = openFolder
        self.cloneRepo = cloneRepo
        self.moveRepo = moveRepo
        self.syncRepo = syncRepo
        self.probeAccess = probeAccess ?? { repo in
            guard case .sandbox(let root) = mode else { return await SyncEngine.checkAccess(using: repo) }
            return await SandboxGitHub.checkAccess(using: repo, root: root)
        }
        self.awakeTime = awakeTime
        // Only the live app reads the real display, so no test or sandbox depends on the screen it runs on.
        self.isDisplayAwake = isDisplayAwake ?? (mode.isLive ? Self.mainDisplayIsAwake : { true })
        self.locateApp = locateApp ?? (mode == .preview ? { _ in nil } : { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) })
        // Notification Center needs the real app's bundle, which only the live app has.
        self.notifier = notifier ?? (mode.isLive && Bundle.main.bundleIdentifier != nil ? .notificationCenter : .silent)
        self.watchesSystem = watchesSystem
        self.firstNetworkReport = firstNetworkReport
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
            ghStatus = SandboxGitHub.ghStatus(root: root)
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
        branchCheckStore = BranchCheckStore(url: support.appendingPathComponent(BranchCheckStore.fileName))
        pullStore = PullSnapshotStore(url: support.appendingPathComponent(PullSnapshotStore.fileName))

        if let repos = folders.repos {
            try? fileManager.createDirectory(at: repos, withIntermediateDirectories: true)
        }
        // Preview never reads the person's own settings, so its renders only show sample names.
        let legacy = folders.repos.map { LegacySettings(folderPath: $0.path, filter: .allGitHub, organizations: "", cloneOrgs: []) }
            ?? SourcesStorage.legacy(in: defaults)
        whatsNewShown = defaults.bool(forKey: Key.whatsNewShown)
        notifiesFailures = defaults.bool(forKey: Key.notifiesFailures)
        notifiesUpdates = defaults.object(forKey: Key.notifiesUpdates) as? Bool ?? true
        editorChoice = defaults.string(forKey: Key.editor)
        pause = Self.savedPause(in: defaults)
        waitsInLowPower = defaults.object(forKey: Key.waitsInLowPower) as? Bool ?? true
        waitsOnHotspots = defaults.object(forKey: Key.waitsOnHotspots) as? Bool ?? true
        watchesPullRequests = defaults.object(forKey: Key.watchesPullRequests) as? Bool ?? true
        notifiesPullRequests = defaults.object(forKey: Key.notifiesPullRequests) as? Bool ?? true
        let storedInterval = defaults.integer(forKey: Key.intervalMinutes)
        intervalMinutes = Self.intervalChoices.contains(storedInterval) ? storedInterval : 60
        // Read before loading, which migrates 1.0.1's settings and saves them.
        let sourcesWereSaved = mode != .preview && defaults.data(forKey: Key.repoSources) != nil
        let wasSetUp = Self.wasSetUp(in: defaults, isPreview: mode == .preview)
        let stored = mode == .preview ? nil : SourcesStorage.load(defaults: defaults)
        let initialSources = stored ?? SourcesStorage.derived(from: legacy) ?? Self.noSources
        let sourcesRefused = !mode.allowsSources(initialSources)
        let startingSources = sourcesRefused ? Self.noSources : initialSources
        let startingFolder = legacy.folderPath.flatMap { mode.allowsFolder($0) ? RepoPaths.normalized($0) : nil }
        sources = startingSources
        lastFolder = startingSources.folders.first ?? startingFolder
        exclusions = SourcesStorage.loadExclusions(defaults: defaults, firstFolder: Self.firstFolder(of: startingSources, lastFolder: startingFolder))

        // History first, since a state file that can't be read is partly rebuilt from it.
        loadHistory()
        loadState(sourcesWereSaved: sourcesWereSaved)
        // A saved state that couldn't reach GitHub gets a sync at launch, rather than a promise of one in a few minutes.
        if case .unreachable = access { schedule = schedule.attempted(at: .distantPast, outcome: .unreachable) }
        loadActionHistory()
        if !isPreview { branchChecks = branchCheckStore.load() }
        loadPullSnapshot()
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
        noteLaunch(of: Updater.currentVersion(), wasSetUp: wasSetUp)
        start()
    }

    private func start() {
        if watchesSystem { watchSystem() }
        refreshEditors()
        launchSweep = Task { await sweepPartialClones() }
        startup = Task {
            await launchSweep?.value
            await refreshRepos()
            await firstNetworkReport?()
            syncIfDue()
        }
        Task { await checkForUpdate() }
    }

    // The repeating tick, sleep and wake, and in the live app the network path and Low Power Mode.
    private func watchSystem() {
        timer = Timer.scheduledTimer(withTimeInterval: Self.tickInterval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.timerTicked()
                self?.checkForUpdateIfDue()
            }
        }
        let center = NSWorkspace.shared.notificationCenter
        systemObservers = [
            center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in self?.macWillSleep() }
            },
            center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in self?.macDidWake() }
            }
        ]
        // The sandbox's GitHub is a folder, so only the live app watches the network and the power.
        if mode.isLive {
            watchNetwork()
            watchPower()
        }
    }

    private func watchNetwork() {
        let (reports, report) = AsyncStream.makeStream(of: Void.self)
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let up = path.status == .satisfied
            let cost = NetworkCost.of(expensive: path.isExpensive, constrained: path.isConstrained)
            Task { @MainActor [weak self] in
                self?.noteNetworkPath(up: up, cost: cost)
                report.finish()
            }
        }
        monitor.start(queue: .main)
        networkMonitor = monitor
        Task {
            try? await Task.sleep(nanoseconds: Self.networkReportLimit)
            report.finish()
        }
        if firstNetworkReport == nil { firstNetworkReport = { for await _ in reports {} } }
    }

    private func watchPower() {
        // macOS only posts the change to an app that has read the setting.
        noteLowPower(ProcessInfo.processInfo.isLowPowerModeEnabled)
        powerObserver = NotificationCenter.default.addObserver(
            forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main
        ) { [weak self] _ in
            let on = ProcessInfo.processInfo.isLowPowerModeEnabled
            Task { @MainActor [weak self] in self?.noteLowPower(on) }
        }
    }

    var isWatchingSystem: Bool { timer != nil }

    func stopWatchingSystem() {
        timer?.invalidate()
        timer = nil
        for observer in systemObservers { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        systemObservers = []
        if let powerObserver { NotificationCenter.default.removeObserver(powerObserver) }
        powerObserver = nil
        networkMonitor?.cancel()
        networkMonitor = nil
    }

    func timerTicked(at now: Date = Date()) {
        syncTicked(at: now)
        pullsIfDue(now: now)
    }

    // A long gap since the last tick means the Mac slept, even if the wake notification hasn't come yet.
    private func syncTicked(at now: Date) {
        clearPauseIfOver(at: now)
        let previous = lastTick
        lastTick = now
        let gap = previous.map { now.timeIntervalSince($0) > Self.sleepGap } ?? false
        if gap { darkSince = nil }
        guard gap || schedule.isAsleep else { return syncIfDue(now: now) }
        // A tick between the sleep notice and the sleep itself isn't a wake.
        if !gap, let sleepNoted, now.timeIntervalSince(sleepNoted) <= Self.sleepGap { return }
        let keptAwake = darkSince.map { now.timeIntervalSince($0) >= Self.darkWakeLimit } ?? false
        if isDisplayAwake() || keptAwake { return macDidWake(at: now) }
        // With the display off it's likely a dark wake, which sleeps again within seconds, so scheduled syncs wait.
        darkSince = darkSince ?? now
        schedule = schedule.asleep()
    }

    // Pulls in flight end here, since a fetch that sleeps partway comes back as a failure that says nothing about its repo.
    func macWillSleep(at now: Date = Date()) {
        if !schedule.isAsleep { sleepNoted = now }
        schedule = schedule.asleep()
        if let pullTask {
            sleptWhilePulling = true
            pullTask.cancel()
        }
    }

    func macDidWake(at now: Date = Date()) {
        sleepNoted = nil
        darkSince = nil
        schedule = schedule.woke(at: now)
        pullClock = pullClock.woke(at: now)
        checkSyncDue(after: SyncSchedule.wakeDelay)
    }

    nonisolated static func mainDisplayIsAwake() -> Bool {
        var count: UInt32 = 0
        // With no display to judge by, like a Mac with none attached, every wake counts as a full one.
        guard CGGetOnlineDisplayList(0, nil, &count) == .success, count > 0 else { return true }
        return CGDisplayIsAsleep(CGMainDisplayID()) == 0
    }

    func networkBecameAvailable(at now: Date = Date()) {
        guard schedule.isRetrying else { return }
        schedule = schedule.networkCameBack(at: now)
        checkSyncDue(after: SyncSchedule.networkSettleDelay)
    }

    func checkSyncDue(after seconds: TimeInterval) {
        Task { [weak self, wait] in
            await wait(seconds)
            self?.syncIfDue()
        }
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
            syncedPaths: statuses.map(\.path) + repos.map(\.url.path) + lastSeen.sorted(), heldNames: cloneHold?.listedNames
        )
    }

    // The folders a name from an older version's state file may belong to.
    var recordFolders: [String] {
        sources.folders.isEmpty ? [firstFolder].compactMap { $0 } : sources.folders
    }

    var nextSync: Date? { nextSync(at: Date()) }

    func nextSync(at now: Date) -> Date? {
        guard !sources.folders.isEmpty else { return nil }
        let scheduled = schedule.next(lastSync: lastSync, interval: TimeInterval(intervalMinutes * 60), now: now)
        return max(scheduled, hold(at: now)?.earliest(lastSync: lastSync) ?? .distantPast)
    }

    var needsAttention: [RepoStatus] {
        statuses.filter { $0.outcome.needsAttention }
    }

    var hasPendingDeletions: Bool { !pendingDeletionPaths.isEmpty }

    var cloneHeld: Bool { cloneHold != nil }

    // Orgs that clone and still wait for Choose repos, as named in the settings. An owner GitHub has no organization for clones nothing.
    var heldCloneOwners: [String] {
        guard let cloneHold else { return [] }
        let login = githubLogin?.lowercased()
        return sources.cloneTargets().filter { cloneHold.holds($0.id) && !notOrganizations.contains($0.id) && $0.id != login }.map(\.owner)
    }

    var showsCloneHoldNote: Bool { !heldCloneOwners.isEmpty }

    var setupProblem: SetupItem? { setup?.firstProblem }

    var offDefault: [RepoLive] {
        live.filter(\.isOffDefault)
    }

    // The mark on the menu bar icon: red when something needs fixing, orange when repos need a look, an arrow when only an update is waiting.
    var menuBadge: MenuBadge? {
        if hasFailure { return .failure }
        if !needsAttention.isEmpty || hasPendingDeletions || setupProblem != nil { return .attention }
        if availableUpdate != nil { return .update }
        return nil
    }

    var hasFailure: Bool {
        if folderMissing || setupProblem == .git { return true }
        if accessRefused || reachability == .failing { return true }
        if !troubledOrgs.isEmpty || !missingFolderPaths.isEmpty { return true }
        return statuses.contains { if case .failed = $0.outcome { return true } else { return false } }
    }

    // Lists dim while git's login is refused; offline they stay as the last sync left them.
    var accessRefused: Bool {
        if case .refused = access { return true }
        return false
    }

    var isNetworkPathUp: Bool {
        if case .sandbox(let root) = mode { return !SandboxGitHub.isOffline(root: root) }
        return networkPathUp
    }

    // Offline only when the network is down; online, GitHub not answering retries quietly, then counts as a failure.
    var reachability: Reachability {
        guard case .unreachable = access else { return .reachable }
        if !isNetworkPathUp { return .offline }
        // Quiet only while a quick retry is really on its way or a hold is what stops it; otherwise not reaching GitHub is a failure.
        return !schedule.reachFailing && (schedule.quickRetryPending || hold(at: Date()) != nil) ? .retrying : .failing
    }

    // What the menu says above the lists when something keeps Repo Sync from syncing or cloning.
    var accessGuidance: AccessGuidance? {
        AccessGuidance.make(
            folderMissing: folderMissing, folderCount: sources.distinctFolderCount, folder: sources.folders.first, unreadable: allUnreadableFolders,
            access: access, problem: setupProblem, overHTTPS: accessCheckedOverHTTPS, reachability: reachability,
            isHeld: hold(at: Date()) != nil, isPaused: activePause(at: Date()) != nil
        )
    }

    // Part of what's configured isn't syncing; hidden only when a failure stopped everything and the line above says so.
    var menuNoticeItems: [MenuNotice] {
        if let guidance = accessGuidance, guidance.syncStopped, !guidance.isQuiet { return [] }
        let problems = Dictionary(
            sources.orgs.compactMap { org in orgProblems[org.id].map { (org.owner, $0) } }, uniquingKeysWith: { first, _ in first }
        )
        return AccessGuidance.noticeItems(
            troubledOrgs: troubledOrgs, missingFolders: missingFolderPaths, unreadable: unreadableFolderPaths, problems: problems
        )
    }

    var menuNotices: [String] { menuNoticeItems.map(\.message) }

    var troubledOrgs: [String] { OrgAccess.troubledOrgs(orgProblems, in: sources) }

    // Missing folders a row can choose again; the icon, the menu notice and the history line all read this one list.
    var missingFolderPaths: [String] { sources.missingRowFolders(missingFolders) }

    var unreadableFolderPaths: [String] { sources.missingRowFolders(unreadableFolders) }

    // Every configured folder that's there but can't be read, left folders included, for when none can be read.
    var allUnreadableFolders: [String] { sources.folders.filter { unreadableFolders.contains(RepoPaths.key($0)) } }

    var goneOrganizations: [String] { OrganizationRows.gone(sources, notOrganizations: notOrganizations, listedOwners: listedOwners) }

    var notPulledRows: [NotPulledRow] {
        let owners = Dictionary(repos.map { (RepoPaths.key($0.url.path), $0.owner) }, uniquingKeysWith: { first, _ in first })
        return NotPulled.rows(statuses, owners: owners, orgs: syncedOrgs, refused: OrgAccess.refused(orgProblems))
    }

    // Every repo the menu lists, deleted ones included, so a repeated name reads the same in every section.
    var folderHints: FolderHints {
        FolderHints(paths: live.map(\.path) + pendingDeletionPaths)
    }

    // MARK: Mac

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
        openFolder(URL(fileURLWithPath: path), terminal)
    }

    func showInFinder(_ path: String) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }
}
