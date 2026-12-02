import Foundation

enum OnboardingStep: Int, CaseIterable {
    case welcome, checklist, folder, whatsNew, move, repos, cloning, done
}

enum OnboardingDots {
    // Only the current dot is full; passed ones are the same colour dimmed, and later ones are the empty grey.
    static let passedOpacity = 0.4
    // Dimmed accent sinks into a dark window, so passed dots keep more of it there.
    static let passedOpacityDark = 0.6

    static func fillOpacity(position: Int, current: Int, dark: Bool = false) -> Double? {
        if position == current { return 1 }
        return position < current ? (dark ? passedOpacityDark : passedOpacity) : nil
    }

    // The steps this run visits from where it started, or nil where dots don't help: a detour from Settings or the menu,
    // a two-step run, or What's new before Continue, when the run isn't known yet.
    static func steps(
        flow: OnboardingFlow, from first: OnboardingStep, current: OnboardingStep, visitsMove: Bool, visitsRepos: Bool, visitsCloning: Bool
    ) -> [OnboardingStep]? {
        guard flow != .existing, current != .whatsNew else { return nil }
        let start = flow.steps.firstIndex(of: first) ?? 0
        let steps = flow.steps.enumerated().filter { index, step in
            guard step != current else { return true }
            guard index >= start else { return false }
            switch step {
            case .move: return visitsMove
            case .repos: return visitsRepos
            case .cloning: return visitsCloning
            case .welcome, .checklist, .folder, .whatsNew, .done: return true
            }
        }.map(\.element)
        return steps.count > 2 ? steps : nil
    }
}

enum OnboardingFlow: Equatable {
    case newInstall
    case existing
    case whatsNew

    var steps: [OnboardingStep] {
        switch self {
        case .newInstall: return [.welcome, .checklist, .folder, .repos, .cloning, .done]
        case .existing: return [.checklist, .repos, .cloning, .done]
        case .whatsNew: return [.whatsNew, .move, .repos, .cloning, .done]
        }
    }
}

struct RepoChoice: Identifiable, Equatable {
    let repo: GitHubRepo
    var selected: Bool
    let alreadyHere: Bool
    // Where it is when it's here, which can be a folder its org left, or where it would be cloned.
    let path: String
    // The owner of a different repo holding its name in the folder, so it can't be cloned there.
    var takenBy: String?
    // An entry in the folder that isn't a GitHub repo holds its name.
    var inTheWay = false
    // Known or last seen in a configured folder that can't be read now.
    var inMissingFolder = false
    var inUnreadableFolder = false
    // An earlier org cloning into the same folder gets the name first.
    var claimedBy: String?
    // It was here and was deleted, so it's asked about rather than cloned unless it's ticked.
    var removedBefore = false
    // Its org is held and nothing says whether it was here, so it may be one the person deleted.
    var inDoubt = false

    var id: String { repo.name }
    // The clone planner never clones archived repos or over anything holding the name, so only ones already here can be ticked then.
    var isSelectable: Bool { alreadyHere || (!repo.archived && takenBy == nil && !inTheWay && !inMissingFolder && claimedBy == nil) }
    // Ticking it clones it, since it isn't here yet.
    var clones: Bool { isSelectable && !alreadyHere }
}

@MainActor
protocol OnboardingSettings: AnyObject {
    var sources: RepoSources { get set }
    var hasSources: Bool { get }
    var defaultFolder: String { get }
    var exclusions: Set<String> { get }
    var knownPaths: Set<String>? { get }
    var setup: SetupReport? { get }
    var memberships: Memberships? { get }
    var githubLogin: String? { get }
    var notOrganizations: Set<String> { get }
    var whatsNewShown: Bool { get set }
    func exclude(path: String)
    func unexclude(path: String)
    func noteNotOrganization(_ owner: String)
    func requestSync(clonesAfterStop: Bool)
    // Lowercased owners released, after Choose repos showed their repos and finished, so cloning held after a lost state file can go on.
    func releaseCloneHold(owners: Set<String>)
    // Orgs that clone and still wait for Choose repos.
    var heldCloneOwners: [String] { get }
    func scanRepos() async -> [RepoRef]
    func scanRepos(adding folders: [String]) async -> [RepoRef]
    func namesInMissingFolders() -> Set<String>
    func namesInUnreadableFolders() -> Set<String>
    func movePlan(for owner: String, to folder: String) async -> MovePlan
    func setFolder(of owner: String, to folder: String)
    func leave(_ plan: MovePlan)
    func move(_ plan: MovePlan) -> Task<Void, Never>?
}

extension AppModel: OnboardingSettings {}

enum OrganizationList {
    private static let separator: Character = ","

    static func parse(_ text: String) -> [String] {
        text.split(separator: separator).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
}

enum ReposLoadState: Equatable {
    case loading
    case loaded
    case failed(String)
    case ssoRequired(URL?)
}

@MainActor
final class OnboardingModel: ObservableObject {
    nonisolated static let reposUnreachable = "Couldn't load repos from GitHub. Check your connection and try again."
    nonisolated static let orgsUnreachable = "Couldn't load your organizations from GitHub. Check your connection and try again."
    static let defaultFolderName = "Code"
    static let checklistPollSeconds = 3

    @Published private(set) var step: OnboardingStep
    @Published private(set) var flow: OnboardingFlow
    // nil until the first check finishes.
    @Published private(set) var setup: SetupReport?
    @Published private(set) var isInstallingGit = false

    // The org rows of the folder and What's new steps, which change the settings only at Continue.
    @Published private(set) var orgsState: ReposLoadState = .loading
    @Published private(set) var memberships: Memberships?
    @Published private(set) var draft = RepoSources(orgs: [], other: nil)
    @Published private(set) var folderError: String?
    @Published private(set) var localRepos: [RepoRef] = []
    // Keyed by lowercased owner.
    @Published private(set) var repoCounts: [String: Int] = [:]
    @Published private(set) var isPlanningMoves = false
    // The folder Continue is checking for repos to move, while it does.
    @Published private(set) var planningFolder: String?

    @Published private(set) var pendingMoves: [MovePlan] = []
    @Published private(set) var isMoving = false

    @Published private var listedRepos: [OrgRepos] = [] {
        didSet { readFreeSpaceForNewFolders() }
    }
    // Free space on each loaded org's folder, keyed by folder, read off the main thread as listings load.
    @Published private(set) var volumeSpaces: [String: VolumeSpace] = [:]
    private var spaceFolders: Set<String> = []
    // In the clone planner's order, so a name two orgs in one folder list is counted once.
    var orgRepos: [OrgRepos] { ChooseRepos.claiming(listedRepos) }
    // Whether the person has changed a tick since the step loaded, which tells a start with nothing ticked from unticking it all.
    @Published private(set) var ticksChanged = false
    var startsUnticked: Bool { ChooseRepos.startsUnticked(orgRepos, ticksChanged: ticksChanged) }
    // Ticked owners GitHub has no organization for, so the step can say why they aren't listed.
    @Published private(set) var leftOut: [String] = []
    // Orgs left syncing without cloning because their repos couldn't load, for the done step.
    @Published private(set) var notCloning: [String] = []
    // Orgs still waiting for Choose repos when the step finished, for the done step.
    @Published private(set) var stillHeld: [String] = []
    // Worked out when a step is entered, so the dots never change while you stay on it.
    @Published private(set) var dotSteps: [OnboardingStep]?
    // nil until known: whether What's new shows the move step, and whether Choose repos started a clone.
    private var showsMoveStep: Bool?
    private var startedCloning: Bool?

    let firstStep: OnboardingStep
    private let settings: OnboardingSettings
    private let checkSetup: () async -> SetupReport
    private let requestGitInstall: () -> Void
    private let makeClient: () async -> GitHubClient?
    private let sleep: (Int) async -> Void
    private let freeSpace: (String) -> VolumeSpace?
    private let homeFolder: String
    private var history: [OnboardingStep] = []
    // What's new and a Settings row pick the orgs whose repos are chosen; nil means every ticked org.
    private var choosing: [String]?
    private var targets: [String: OrgFolder] = [:]
    private var checklistTask: Task<Void, Never>?
    private var orgsTask: Task<Void, Never>?
    private var countTasks: [Task<Void, Never>] = []
    private var movesTask: Task<Void, Never>?
    // Folder changes Continue saved but hasn't applied or asked about yet, and moves it found that aren't shown yet.
    private var foldersToPlan: [FolderTarget] = []
    private var plannedMoves: [MovePlan] = []
    private var reposTask: Task<Void, Never>?
    private var orgTasks: [String: Task<Void, Never>] = [:]
    // Keyed by org id, so trying one org again never drops another's.
    private var retryTasks: [String: Task<Void, Never>] = [:]
    // The repos in the folders being chosen for, read once per visit to the step.
    private var scanTask: Task<[RepoRef], Never>?

    init(
        settings: OnboardingSettings,
        start: OnboardingStep,
        choosing: [String]? = nil,
        checkSetup: @escaping () async -> SetupReport,
        requestGitInstall: @escaping () -> Void,
        makeClient: @escaping () async -> GitHubClient?,
        sleep: @escaping (Int) async -> Void,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        freeSpace: @escaping (String) -> VolumeSpace? = { _ in nil }
    ) {
        self.settings = settings
        self.freeSpace = freeSpace
        self.checkSetup = checkSetup
        self.requestGitInstall = requestGitInstall
        self.makeClient = makeClient
        self.sleep = sleep
        self.choosing = choosing
        step = start
        firstStep = start
        if start == .whatsNew {
            flow = .whatsNew
        } else {
            flow = settings.hasSources ? .existing : .newInstall
        }
        homeFolder = homeDirectory.appendingPathComponent(Self.defaultFolderName, isDirectory: true).path
        setup = settings.setup
    }

    static func live(
        settings: AppModel, start: OnboardingStep, choosing: [String]? = nil, freeSpace: @escaping (String) -> VolumeSpace? = FreeSpace.read
    ) -> OnboardingModel {
        OnboardingModel(
            settings: settings,
            start: start,
            choosing: choosing,
            checkSetup: { await settings.checkSetup(probingGitLogin: true) },
            requestGitInstall: GitInstall.requestInstall,
            makeClient: { await settings.githubClient() },
            sleep: { try? await Task.sleep(nanoseconds: UInt64($0) * 1_000_000_000) },
            homeDirectory: settings.onboardingHome,
            freeSpace: freeSpace
        )
    }

    // nil means onboarding shouldn't open on launch.
    nonisolated static func initialStep(folderConfigured: Bool, setupReady: Bool) -> OnboardingStep? {
        if !folderConfigured { return .welcome }
        return setupReady ? nil : .checklist
    }

    nonisolated static func resolvedStart(_ requested: OnboardingStep, setupReady: Bool, folderConfigured: Bool) -> OnboardingStep {
        guard requested == .repos else { return requested }
        if !setupReady { return .checklist }
        return folderConfigured ? .repos : .folder
    }

    // `excluded` and `known` hold paths; a repo that's here is looked up where it is, one that isn't where it would be cloned.
    // `leftIn` are the folders the org left repos in, where a known repo that's gone was deleted, as in the org's own folder.
    nonisolated static func choices(
        for repos: [GitHubRepo], folder: String, disk: ChoiceDisk, excluded: Set<String>, known: Set<String>?, leftIn: [String] = [],
        held: Bool = false
    ) -> [RepoChoice] {
        repos
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            .map { repo in
                let key = RepoName.key(repo.name)
                let herePath = disk.here[key]
                let path = herePath ?? RepoPaths.path(of: repo.name, in: folder)
                let elsewhere = herePath == nil
                let knownAt = ([folder] + leftIn).map { RepoPaths.path(of: repo.name, in: $0) }
                var choice = RepoChoice(
                    repo: repo, selected: false, alreadyHere: !elsewhere, path: path, takenBy: elsewhere ? disk.takenBy[key] : nil,
                    inTheWay: elsewhere && disk.inTheWay.contains(key), inMissingFolder: elsewhere && disk.inMissingFolder.contains(key),
                    inUnreadableFolder: elsewhere && disk.inUnreadableFolder.contains(key),
                    removedBefore: elsewhere && known.map { known in knownAt.contains { RepoPaths.contains(known, $0) } } == true
                )
                choice.inDoubt = held && elsewhere && !choice.removedBefore && choice.isSelectable
                choice.selected = !RepoPaths.contains(excluded, path)
                    && (choice.alreadyHere || (choice.isSelectable && !choice.removedBefore && !choice.inDoubt))
                return choice
            }
    }

    // MARK: Derived

    var isSetupReady: Bool { setup?.isReady == true }
    // Drawing the step reads only what's stored, never the disk.
    var freeSpaceWarning: String? { ChooseRepos.freeSpaceWarning(orgRepos, spaces: volumeSpaces) }

    func refreshFreeSpace() async {
        await readFreeSpace(loadedFolders)
    }

    private var loadedFolders: [String] {
        var seen = Set<String>()
        return listedRepos.filter { $0.state == .loaded }.map(\.folder).filter { seen.insert(RepoPaths.key($0)).inserted }
    }

    private func readFreeSpaceForNewFolders() {
        let folders = loadedFolders.filter { !spaceFolders.contains(RepoPaths.key($0)) && volumeSpaces[RepoPaths.key($0)] == nil }
        guard !folders.isEmpty else { return }
        spaceFolders.formUnion(folders.map(RepoPaths.key))
        Task { await readFreeSpace(folders) }
    }

    private func readFreeSpace(_ folders: [String]) async {
        let read = freeSpace
        let readings = await Task.detached(priority: .utility) { folders.map { (folder: $0, space: read($0)) } }.value
        // A folder that can't be read now keeps its last reading, as a preview's given readings do.
        for reading in readings { if let space = reading.space { volumeSpaces[RepoPaths.key(reading.folder)] = space } }
    }

    // Back from the done step would apply the chosen repos again.
    var canGoBack: Bool { !history.isEmpty && step != .cloning && step != .done }

    var canContinueFolder: Bool { orgsState == .loaded && NewInstall.canContinue(draft) }
    var folderHint: String? { orgsState == .loaded ? NewInstall.hint(draft) : nil }

    var whatsNewRows: [WhatsNewRow] {
        guard let memberships else { return [] }
        return WhatsNew.rows(draft: draft, saved: settings.sources, memberships: memberships, local: localRepos, repoCounts: repoCounts)
    }

    var currentMove: MovePlan? { pendingMoves.first }

    var cloneCount: Int { orgRepos.filter { $0.state == .loaded }.reduce(0) { $0 + $1.cloneCount } }

    var canFinishRepos: Bool { step == .repos && !orgRepos.contains { $0.state == .loading } }

    private func refreshDots() {
        dotSteps = OnboardingDots.steps(
            flow: flow, from: firstStep, current: step, visitsMove: showsMoveStep ?? false, visitsRepos: visitsRepos, visitsCloning: visitsCloning
        )
    }

    private var visitsRepos: Bool {
        flow != .whatsNew || choosing?.isEmpty == false
    }

    private var visitsCloning: Bool {
        if let startedCloning { return startedCloning }
        if step == .repos { return !orgRepos.isEmpty }
        switch flow {
        case .newInstall: return orgsState != .loaded || draft.orgs.contains(where: \.enabled)
        case .whatsNew: return visitsRepos
        case .existing: return true
        }
    }

    // MARK: Navigation

    func begin() {
        enter(step)
        refreshDots()
    }

    func next() {
        guard step != .checklist || isSetupReady, let following = followingStep else { return }
        history.append(step)
        move(to: following)
    }

    func back() {
        guard canGoBack, let previous = history.popLast() else { return }
        move(to: previous)
    }

    func close() {
        checklistTask?.cancel()
        orgsTask?.cancel()
        movesTask?.cancel()
        cancelCounts()
        cancelRepos()
        keepChosenFolders()
    }

    // Continue saved the ticks, so closing keeps the folders chosen with them; repos not moved yet stay where they are and keep syncing.
    private func keepChosenFolders() {
        let waiting = isMoving ? Array(pendingMoves.dropFirst()) : pendingMoves
        for plan in plannedMoves + waiting { settings.leave(plan) }
        for target in foldersToPlan where target.changesFolder { settings.setFolder(of: target.owner, to: target.folder) }
        plannedMoves = []
        foldersToPlan = []
        pendingMoves = isMoving ? Array(pendingMoves.prefix(1)) : []
        planningFolder = nil
        isPlanningMoves = false
    }

    // Closing the window during What's new counts as Not now, so it's shown once.
    func windowClosed() {
        if step == .whatsNew { settings.whatsNewShown = true }
        close()
    }

    private var followingStep: OnboardingStep? {
        let steps = flow.steps
        guard let index = steps.firstIndex(of: step), steps.indices.contains(index + 1) else { return nil }
        return steps[index + 1]
    }

    private func move(to newStep: OnboardingStep) {
        leave(step)
        step = newStep
        enter(newStep)
        refreshDots()
    }

    private func enter(_ step: OnboardingStep) {
        switch step {
        case .checklist: startChecking()
        case .folder, .whatsNew: loadOrgs()
        case .repos: loadRepos()
        case .welcome, .move, .cloning, .done: break
        }
    }

    private func leave(_ step: OnboardingStep) {
        switch step {
        case .checklist: checklistTask?.cancel()
        case .folder, .whatsNew:
            orgsTask?.cancel()
            cancelCounts()
        case .repos: cancelRepos()
        case .welcome, .move, .cloning, .done: break
        }
    }

    // MARK: Checklist

    func installGit() {
        requestGitInstall()
        isInstallingGit = true
    }

    func waitForChecklist() async {
        await checklistTask?.value
    }

    // Keeps checking until everything passes, since the fixes happen outside the app; coming back to the step checks again.
    private func startChecking() {
        checklistTask?.cancel()
        checklistTask = Task { [weak self] in
            while let self, !Task.isCancelled {
                let report = await self.checkSetup()
                guard !Task.isCancelled else { return }
                self.setup = report
                if report.gitInstalled { self.isInstallingGit = false }
                if report.isReady { return }
                await self.sleep(Self.checklistPollSeconds)
            }
        }
    }

    // MARK: Organizations

    func setTicked(_ owner: String, _ ticked: Bool) {
        draft = OrgDraft.ticking(owner, ticked, in: draft)
    }

    func setFolder(_ folder: String, for owner: String) {
        draft = OrgDraft.choosingFolder(folder, for: owner, in: draft)
    }

    func setOtherRepos(enabled: Bool, folder: String) {
        draft = OrganizationRows.settingOther(enabled: enabled, folder: folder, in: draft)
    }

    func reloadOrgs() {
        orgsState = .loading
        loadOrgs(force: true)
    }

    // Coming back to the step keeps what was picked; What's new uses the listing that decided to show it.
    private func loadOrgs(force: Bool = false) {
        guard force || orgsState != .loaded else { return }
        if flow == .whatsNew, let known = settings.memberships {
            showOrgs(known)
            return
        }
        orgsTask?.cancel()
        orgsState = .loading
        orgsTask = Task { [weak self] in
            guard let client = await self?.makeClient() else {
                guard let self, !Task.isCancelled else { return }
                self.loginRejected()
                return
            }
            do {
                let listed = try await client.organizationsNamingHidden()
                guard let self, !Task.isCancelled else { return }
                self.showOrgs(listed)
            } catch GitHubError.unauthorized {
                guard let self, !Task.isCancelled else { return }
                self.loginRejected()
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.orgsState = .failed(Self.orgsUnreachable)
            }
        }
    }

    private func showOrgs(_ memberships: Memberships) {
        self.memberships = memberships
        if flow == .whatsNew {
            draft = WhatsNew.draft(sources: settings.sources, memberships: memberships, defaultFolder: settings.defaultFolder)
            orgsState = .loaded
            loadCounts(memberships)
        } else {
            draft = NewInstall.draft(memberships: memberships, folder: homeFolder)
            orgsState = .loaded
        }
    }

    // Only the configured folders are read; GitHub is asked only about orgs that don't sync yet.
    private func loadCounts(_ memberships: Memberships) {
        cancelCounts()
        let owners = WhatsNew.ownersToCount(draft: draft, saved: settings.sources, memberships: memberships)
        countTasks = [Task { [weak self] in
            guard let self else { return }
            let repos = await self.settings.scanRepos()
            guard !Task.isCancelled else { return }
            self.localRepos = repos
        }]
        guard !owners.isEmpty else { return }
        countTasks.append(Task { [weak self] in
            guard let client = await self?.makeClient(), let self, !Task.isCancelled else { return }
            for owner in owners {
                self.countTasks.append(Task { [weak self] in
                    guard let count = try? await client.repos(org: owner).count, let self, !Task.isCancelled else { return }
                    self.repoCounts[owner.lowercased()] = count
                })
            }
        })
    }

    private func cancelCounts() {
        countTasks.forEach { $0.cancel() }
        countTasks = []
    }

    // MARK: Folder

    func confirmFolder() {
        guard step == .folder, canContinueFolder else { return }
        for folder in NewInstall.committing(draft).folders {
            do {
                try FileManager.default.createDirectory(at: URL(fileURLWithPath: folder, isDirectory: true), withIntermediateDirectories: true)
            } catch {
                folderError = "Couldn't create \(folder.abbreviatingHome): \(error.localizedDescription)"
                return
            }
        }
        folderError = nil
        // Someone who just picked among several orgs never needs What's new; with one org it waits until they join a second.
        if WhatsNew.hasSeveral(memberships?.all ?? []) { settings.whatsNewShown = true }
        next()
    }

    // MARK: What's new

    // Once Continue saved the choices, leaving now would drop the folder changes still to come.
    func notNow() {
        guard !isPlanningMoves else { return }
        settings.whatsNewShown = true
        close()
    }

    func continueWhatsNew() {
        guard step == .whatsNew, orgsState == .loaded, !isPlanningMoves, let memberships else { return }
        settings.whatsNewShown = true
        let commit = WhatsNew.committing(draft: draft, saved: settings.sources, memberships: memberships)
        settings.sources = commit.sources
        choosing = commit.choosing
        history.removeAll()
        isPlanningMoves = true
        foldersToPlan = commit.folders
        plannedMoves = []
        planningFolder = foldersToPlan.first { $0.checksMoves }?.folder
        movesTask = Task { [weak self] in
            guard let self else { return }
            while let target = self.foldersToPlan.first {
                if target.checksMoves {
                    self.planningFolder = target.folder
                    let plan = await self.settings.movePlan(for: target.owner, to: target.folder)
                    guard !Task.isCancelled else { return }
                    if !plan.moving.isEmpty || !plan.staying.isEmpty {
                        self.plannedMoves.append(plan)
                        self.foldersToPlan.removeFirst()
                        continue
                    }
                }
                if target.changesFolder { self.settings.setFolder(of: target.owner, to: target.folder) }
                self.foldersToPlan.removeFirst()
            }
            guard !Task.isCancelled else { return }
            let plans = self.plannedMoves
            self.plannedMoves = []
            self.planningFolder = nil
            self.isPlanningMoves = false
            self.showsMoveStep = !plans.isEmpty
            self.pendingMoves = plans
            self.move(to: plans.isEmpty ? self.afterMoves : .move)
        }
    }

    private var afterMoves: OnboardingStep {
        choosing?.isEmpty == false ? .repos : .done
    }

    // MARK: Move

    func leaveMove() {
        guard step == .move, !isMoving, let plan = currentMove else { return }
        settings.leave(plan)
        finishedMove()
    }

    func confirmMove() {
        guard step == .move, !isMoving, let plan = currentMove, let moving = settings.move(plan) else { return }
        isMoving = true
        movesTask = Task { [weak self] in
            await moving.value
            guard let self, !Task.isCancelled else { return }
            self.isMoving = false
            self.finishedMove()
        }
    }

    private func finishedMove() {
        pendingMoves = Array(pendingMoves.dropFirst())
        if pendingMoves.isEmpty { move(to: afterMoves) }
    }

    // MARK: Repos

    func toggleOrg(_ org: String) {
        ticksChanged = true
        update(org) { $0.state == .loaded ? $0.toggled() : $0 }
    }

    func setExpanded(_ org: String, _ expanded: Bool) {
        update(org) { repos in
            var changed = repos
            changed.expanded = expanded
            return changed
        }
    }

    func setSelected(_ selected: Bool, repo: String, in org: String) {
        ticksChanged = true
        update(org) { $0.setting(repo, selected: selected) }
    }

    func selectAll() {
        ticksChanged = true
        listedRepos = orgRepos.map { $0.selecting(true) }
    }

    func selectNone() {
        ticksChanged = true
        listedRepos = orgRepos.map { $0.selecting(false) }
    }

    func retry(_ org: String) {
        guard let target = targets[org.lowercased()] else { return }
        retryTasks[target.id]?.cancel()
        retryTasks[target.id] = Task { [weak self] in
            guard let client = await self?.makeClient() else {
                guard let self, !Task.isCancelled else { return }
                self.loginRejected()
                return
            }
            guard let self, !Task.isCancelled else { return }
            self.load(target, client: client)
        }
    }

    func finishRepos() {
        guard canFinishRepos else { return }
        if flow == .newInstall { settings.sources = NewInstall.committing(draft) }
        let loadedOrgs = orgRepos.filter { $0.state == .loaded }
        let unticked = loadedOrgs.flatMap(\.choices).filter { $0.isSelectable && !$0.selected }.map(\.path)
        for org in loadedOrgs { applyChoices(org, keepingExcluded: unticked) }
        let cloning = cloneCount > 0
        notCloning = ChooseRepos.notCloning(orgRepos)
        startedCloning = cloning
        // An org whose repos weren't shown keeps syncing without cloning; Settings' "Choose repos to clone" brings it back here.
        if !orgRepos.isEmpty { settings.sources = loadedOrgs.reduce(settings.sources) { OrganizationRows.cloningNewRepos($1.org, in: $0) } }
        // Only the orgs whose repos were shown stop waiting, before the sync, so it clones what was ticked for them.
        settings.releaseCloneHold(owners: Set(loadedOrgs.map(\.id)))
        stillHeld = settings.heldCloneOwners
        if !orgRepos.isEmpty { settings.requestSync(clonesAfterStop: true) }
        history.append(step)
        move(to: cloning ? .cloning : .done)
    }

    // A repo is excluded or included where it is, which for one left in an older folder isn't the org's folder.
    // A path some row leaves unticked stays excluded, whatever another row with the same path says.
    private func applyChoices(_ org: OrgRepos, keepingExcluded unticked: [String]) {
        for choice in org.choices where choice.isSelectable {
            let excluded = RepoPaths.contains(settings.exclusions, choice.path)
            if !choice.selected {
                if !excluded { settings.exclude(path: choice.path) }
            } else if (excluded || choice.removedBefore) && !RepoPaths.contains(unticked, choice.path) {
                settings.unexclude(path: choice.path)
            }
        }
    }

    private func reposTargets() -> [OrgFolder] {
        if let choosing {
            let ids = Set(choosing.map { $0.lowercased() })
            return settings.sources.orgs.filter { ids.contains($0.id) }
        }
        if flow == .newInstall { return draft.orgs.filter(\.enabled) }
        // Every ticked org, members or not, so cloning can be chosen again; your own account, or any user account, has no org repos to list.
        let login = settings.githubLogin
        return settings.sources.orgs.filter { org in
            org.enabled && login.map { org.owner.caseInsensitiveCompare($0) != .orderedSame } != false
                && !settings.notOrganizations.contains(org.id)
        }
    }

    private func loadRepos() {
        cancelRepos()
        ticksChanged = false
        let list = reposTargets()
        let listedIDs = Set(list.map(\.id))
        let login = settings.githubLogin?.lowercased()
        leftOut = flow == .newInstall || choosing != nil
            ? [] : settings.sources.orgs.filter { $0.enabled && !listedIDs.contains($0.id) && $0.id != login }.map(\.owner)
        targets = Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        listedRepos = list.map { target in
            OrgRepos(
                org: target.owner, folder: target.folderPath, state: .loading, choices: [],
                expanded: ChooseRepos.startsExpanded(organizations: list.count), clonesAlready: flow != .newInstall && target.clones
            )
        }
        guard !list.isEmpty else { return }
        _ = scanned(for: list)
        reposTask = Task { [weak self] in
            guard let client = await self?.makeClient() else {
                guard let self, !Task.isCancelled else { return }
                self.loginRejected()
                return
            }
            guard let self, !Task.isCancelled else { return }
            for target in list { self.load(target, client: client) }
        }
    }

    private func scanned(for targets: [OrgFolder]) -> Task<[RepoRef], Never> {
        if let scanTask { return scanTask }
        let folders = targets.flatMap { [$0.folderPath] + $0.leftIn }
        let task = Task { [settings] in await settings.scanRepos(adding: folders) }
        scanTask = task
        return task
    }

    // Each org loads on its own, so one that fails or is slow leaves the others usable.
    private func load(_ target: OrgFolder, client: GitHubClient) {
        let id = target.id
        orgTasks[id]?.cancel()
        setState(.loading, of: id)
        let scan = scanned(for: [target])
        orgTasks[id] = Task { [weak self] in
            do {
                let repos = try await client.repos(org: target.owner)
                let local = await scan.value
                guard let self, !Task.isCancelled else { return }
                let choices = self.choices(for: repos, in: target, local: local)
                self.update(id) { org in
                    var loaded = org
                    loaded.choices = choices
                    loaded.state = .loaded
                    return loaded
                }
            } catch GitHubError.unauthorized {
                guard let self, !Task.isCancelled else { return }
                self.loginRejected()
            } catch GitHubError.ssoRequired(let url) {
                guard let self, !Task.isCancelled else { return }
                self.setState(.ssoRequired(url), of: id)
            } catch GitHubError.notFound {
                guard let self, !Task.isCancelled else { return }
                self.leaveOut(target)
            } catch {
                guard let self, !Task.isCancelled else { return }
                let hidden = (self.memberships ?? self.settings.memberships)?.hides(target.owner) == true
                self.setState(hidden ? .ssoRequired(nil) : .failed(Self.reposUnreachable), of: id)
            }
        }
    }

    // The org's repos wherever they are, in its folder or left in an older one, are already here and never cloned again.
    private func choices(for repos: [GitHubRepo], in target: OrgFolder, local: [RepoRef]) -> [RepoChoice] {
        var disk = ChoiceDisk.reading(
            owner: target.owner, folders: [target.folderPath] + target.leftIn, repos: local,
            entries: AppModel.folderEntries(in: URL(fileURLWithPath: target.folderPath, isDirectory: true))
        )
        disk.inMissingFolder = RepoName.keys(settings.namesInMissingFolders())
        disk.inUnreadableFolder = RepoName.keys(settings.namesInUnreadableFolders())
        return Self.choices(
            for: repos, folder: target.folderPath, disk: disk, excluded: settings.exclusions, known: settings.knownPaths,
            leftIn: OrganizationRows.leftFolders(of: target), held: settings.heldCloneOwners.contains { $0.lowercased() == target.id }
        )
    }

    // GitHub has no organization by this name, so there's nothing to choose; its Settings row says so.
    private func leaveOut(_ target: OrgFolder) {
        settings.noteNotOrganization(target.owner)
        leftOut.append(target.owner)
        listedRepos = orgRepos.filter { $0.id != target.id }
        targets[target.id] = nil
    }

    private func setState(_ state: ReposLoadState, of id: String) {
        update(id) { org in
            var changed = org
            changed.state = state
            return changed
        }
    }

    private func update(_ org: String, _ change: (OrgRepos) -> OrgRepos) {
        let id = org.lowercased()
        listedRepos = orgRepos.map { $0.id == id ? change($0) : $0 }
    }

    private func cancelRepos() {
        reposTask?.cancel()
        orgTasks.values.forEach { $0.cancel() }
        orgTasks = [:]
        retryTasks.values.forEach { $0.cancel() }
        retryTasks = [:]
        scanTask?.cancel()
        scanTask = nil
    }

    // No token from gh, or GitHub refused it, so go back to the checklist that says what to run.
    private func loginRejected() {
        setup = (setup ?? .ready).rejectingGitHubLogin()
        if flow == .whatsNew { flow = .existing }
        if flow == .newInstall {
            orgsState = .loading
            memberships = nil
        }
        history.removeAll { $0.rawValue >= OnboardingStep.checklist.rawValue }
        move(to: .checklist)
    }

    // MARK: Preview

    func loadPreview(
        step: OnboardingStep, flow: OnboardingFlow? = nil, setup: SetupReport? = .ready, installingGit: Bool = false, history: [OnboardingStep] = []
    ) {
        self.step = step
        if let flow { self.flow = flow }
        self.setup = setup
        isInstallingGit = installingGit
        self.history = history
        refreshDots()
    }

    func showPreview(
        memberships: Memberships? = nil, draft: RepoSources? = nil, localRepos: [RepoRef] = [], repoCounts: [String: Int] = [:],
        orgRepos: [OrgRepos] = [], moves: [MovePlan] = [], notCloning: [String] = [], choosing: [String]? = nil, planningFolder: String? = nil,
        leftOut: [String] = [], moving: Bool = false, volumeSpaces: [String: VolumeSpace] = [:], stillHeld: [String] = []
    ) {
        self.stillHeld = stillHeld
        self.volumeSpaces = volumeSpaces
        self.leftOut = leftOut
        isMoving = moving
        if let memberships {
            self.memberships = memberships
            orgsState = .loaded
        }
        if let draft { self.draft = draft }
        self.localRepos = localRepos
        self.repoCounts = repoCounts
        listedRepos = orgRepos
        pendingMoves = moves
        self.notCloning = notCloning
        if let choosing { self.choosing = choosing }
        self.planningFolder = planningFolder
        isPlanningMoves = planningFolder != nil
    }
}
