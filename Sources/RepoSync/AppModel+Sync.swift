import Foundation

@MainActor
extension AppModel {
    func syncIfDue(now: Date = Date()) {
        guard !isSyncing, let due = nextSync(at: now), due <= now else { return }
        syncNow(trigger: .schedule)
    }

    // Starts a sync now, or right after the one in flight so it sees settings changed meanwhile.
    // Choose repos passes `clonesAfterStop`, since Clone N asks for those clones even right after a Stop.
    func requestSync(clonesAfterStop: Bool = false) {
        if followUpSync.request(whileSyncing: isSyncing, clonesAfterStop: clonesAfterStop) { syncNow() }
    }

    // Returns the sync, or nil when none started; a follow-up starts as its own sync.
    // A follow-up after a Stop doesn't clone unless Choose repos asked for it, so the rest wait for the next scheduled sync or Sync now
    // as the stop copy says.
    @discardableResult
    func syncNow(trigger: SyncTrigger = .manual, cloning: Bool = true) -> Task<Void, Never>? {
        guard mode.syncs, !isSyncing, !sources.folders.isEmpty, actionGate.requestSync(isActing: isActing, trigger: trigger) else { return nil }
        isSyncing = true
        progress = (0, 0)
        let sync = Task {
            await runSync(trigger: trigger, cloning: cloning)
            noteGitHubReach()
            await cleanUpBuild?.value
            isSyncing = false
            pruneLeftFolders()
            updateLeftRepos()
            if case .sync(let clonesAfterStop) = followUpSync.finishSync() { syncNow(cloning: clonesAfterStop || !cloneStopped) }
        }
        syncTask = sync
        return sync
    }

    private func runSync(trigger: SyncTrigger, cloning: Bool) async {
        await launchSweep?.value
        await refreshRepos()
        let started = Date()
        cloneProblem = nil
        cloneNextStep = nil
        if cloning {
            cloneActivity = CloneActivity()
            cloneStopped = false
        }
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
                if case .unreachable = report.overall {
                    stopRun(started: started, trigger: trigger, reason: StopReason.unreachable, outcome: reachOutcome)
                } else {
                    stopRun(started: started, trigger: trigger, reason: StopReason.accessFailed)
                }
                return
            }
        case .nothingToCheck:
            break
        }

        let hadNothingToSync = repos.allSatisfy(\.excluded)
        let reposBefore = repos
        let stepRun = cloning ? await cloneNewRepos(step, access: accessReport) : nil
        // A step that only listed the orgs that sync, for their marks, cloned nothing.
        let cloneRun = stepRun?.marksOnly == true ? nil : stepRun
        if !cloning { log("Didn't clone in this follow-up sync: cloning was stopped, so the rest clone on the next sync") }
        let clonesStopped = cloneRun?.result.stopped == true
        if cloning { cloneStopped = clonesStopped }
        let stoppedClones = cloneRun.flatMap { $0.result.stopped ? ClonesStopped(done: $0.result.cloneDone, total: $0.result.cloneTotal) : nil }
        if let cloneRun, clonesStopped {
            let summary = StoppedCloningCopy.result(cloned: cloneRun.result.cloned.count)
            log(summary)
            showResult(summary, failed: false)
        }
        if let cloneRun {
            apply(cloneRun)
            notOrganizations = NotOrganizations.updated(notOrganizations, listed: cloneRun.result.listings.keys, notFound: cloneRun.result.notOrganizations)
            listedOwners.formUnion(cloneRun.result.listings.keys.map { $0.lowercased() })
            cloneHold?.listedNames.formUnion(cloneRun.result.listings.values.flatMap { $0.map(\.name) })
        } else if !sources.cloneTargets().isEmpty, let problem = setupProblem {
            cloneProblem = problem.failedTitle
        }
        orgProblems = OrgAccess.updated(previous: orgProblems, orgs: syncedOrgs, access: accessReport, listing: cloneRun?.result)
        if let stepRun { await followTransfers(stepRun.result.resolvedOwners) }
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
        let notes = noteArchivedRepos(stepRun?.result) + GitHubMoves.notes(before: reposBefore, after: repos)
        if accessReport == nil, let result = cloneRun?.result, cloned.isEmpty, case .unreachable = access, Self.githubAnswered(result) {
            // GitHub answered, so it's reachable again, though git's own access is still unchecked.
            access = .unknown
        }

        let syncable = repos.filter { !$0.excluded }
        let blocked = accessReport.map { OrgAccess.blocked(syncable, by: $0, orgs: syncedOrgs, previous: statuses) } ?? BlockedRepos()
        let blockedPaths = Set(blocked.statuses.map { RepoPaths.key($0.path) })
        for check in accessReport?.checks ?? [] where !check.state.isWorking {
            log("Didn't pull \(check.group ?? "the repos outside every organization"): \(Self.describe(check.state))")
        }
        let otherFailures = cloneFailures + blocked.failures + OrgAccess.missingFolderFailures(missingFolderPaths, unreadable: unreadableFolderPaths)
        let unblocked = syncable.filter { !blockedPaths.contains(RepoPaths.key($0.url.path)) }
        let isUnjudged = { (repo: RepoRef) in self.unjudgedPaths.contains(RepoPaths.key(repo.url.path)) }
        let targets = unblocked.filter(isUnjudged) + unblocked.filter { !isUnjudged($0) }
        if syncable.isEmpty, cloned.isEmpty, let result = cloneRun?.result, result.tokenRevoked {
            stopRun(started: started, trigger: trigger, reason: StopReason.loginRejected, notes: notes)
            return
        }
        if syncable.isEmpty, cloned.isEmpty, let result = cloneRun?.result, result.listingFailed, !result.listed {
            stopListing(result, started: started, trigger: trigger, notes: notes)
            return
        }
        guard !targets.isEmpty else {
            lastSync = started
            schedule = schedule.attempted(at: started, outcome: .reached)
            statuses = RepoStatuses.sorted(blocked.statuses)
            if !cloned.isEmpty || !otherFailures.isEmpty || clonesStopped || !notes.isEmpty {
                record(SyncRun(
                    started: started, duration: Date().timeIntervalSince(started), trigger: trigger,
                    repoCount: 0, failed: otherFailures.sorted { $0.name < $1.name }, cloned: cloned, clonedPaths: clonedPaths,
                    clonesStopped: stoppedClones, notes: notes
                ))
            }
            saveState()
            return
        }

        progress = (0, targets.count)
        let previous = RepoStatuses.byPath(statuses)
        let clock = AwakeClock(started: Date(), startedAwake: awakeTime())
        let pass = await pull(targets, previous: previous)
        let verdict = PullVerdict.make(pass, of: targets.count, slept: sleptWhilePulling || clock.slept(now: Date(), awake: awakeTime()))
        var results: [RepoStatus] = []
        var run = SyncRun(started: started, duration: 0, trigger: trigger, repoCount: targets.count, notes: notes)
        for (repo, result) in verdict.counted {
            switch result.outcome {
            case .current:
                break
            case .pulled(let count):
                run.pulled.append(PulledRepo(name: repo.name, count: count, commits: result.commits, path: repo.url.path))
            case .skipped(let reason, let behind):
                run.skipped.append(SkippedRepo(name: repo.name, reason: reason, behind: behind, path: repo.url.path))
            case .failed(let reason):
                run.failed.append(FailedRepo(name: repo.name, reason: reason, path: repo.url.path))
            }
            let before = previous[RepoPaths.key(repo.url.path)]
            results.append(RepoStatuses.status(of: repo, outcome: result.outcome, before: before, started: started, now: Date()))
        }

        if verdict.isCutShort {
            let counted = Set(results.map { RepoPaths.key($0.path) })
            unjudgedPaths = Set(targets.map { RepoPaths.key($0.url.path) }).subtracting(counted)
            let kept = targets.compactMap { previous[RepoPaths.key($0.url.path)] }.filter { !counted.contains(RepoPaths.key($0.path)) }
            let news = FailureNews.make(before: statuses, after: results + kept + blocked.statuses)
            statuses = RepoStatuses.sorted(results + kept + blocked.statuses)
            log(CutShortCopy.log(slept: verdict.slept, checked: results.count, of: targets.count))
            let reachedGitHub = !cloned.isEmpty || results.contains { $0.outcome.reachedGitHub }
            if verdict.lostConnection, !reachedGitHub {
                access = .unreachable(detail: SyncEngine.unreachableReason)
                accessChecked = Date()
                stopRun(started: started, trigger: trigger, reason: StopReason.unreachable, outcome: reachOutcome, notes: notes)
                announce(news)
                return
            }
            // Cut short after GitHub answered isn't a failure to reach it: the retry comes soon, as it does after being offline.
            schedule = schedule.attempted(at: started, outcome: .offline)
            // The run can end after the wake, and the wait for the network still holds.
            if verdict.slept, !schedule.isAsleep { schedule = schedule.woke(at: Date()) }
            guard reachedGitHub || !run.failed.isEmpty || !notes.isEmpty else {
                saveState()
                return
            }
            if reachedGitHub { lastSync = started }
            // An org's listing that the same lost connection dropped isn't a failure of its own.
            let droppedListings = Set((cloneRun?.result.listingProblems ?? [:]).filter { $0.value == .unreachable }.keys)
            record(SyncRun(
                started: started, duration: Date().timeIntervalSince(started), trigger: trigger, repoCount: results.count,
                pulled: run.pulled.sorted { $0.name < $1.name },
                skipped: run.skipped.sorted { $0.name < $1.name },
                failed: (run.failed + otherFailures.filter { !droppedListings.contains($0.name.lowercased()) }).sorted { $0.name < $1.name },
                cloned: cloned, clonedPaths: clonedPaths, clonesStopped: stoppedClones, notes: notes
            ))
            saveState()
            announce(news)
            await loadLive()
            return
        }
        unjudgedPaths = []

        if cloned.isEmpty, RepoStatuses.allUnreachable(results.map(\.outcome)) {
            log("Sync stopped: no repo could reach GitHub")
            access = .unreachable(detail: SyncEngine.unreachableReason)
            accessChecked = Date()
            stopRun(started: started, trigger: trigger, reason: StopReason.unreachable, outcome: reachOutcome, notes: notes)
            return
        }
        let news = FailureNews.make(before: statuses, after: results + blocked.statuses)
        statuses = RepoStatuses.sorted(results + blocked.statuses)
        lastSync = started
        schedule = schedule.attempted(at: started, outcome: .reached)
        record(SyncRun(
            started: started,
            duration: Date().timeIntervalSince(started),
            trigger: trigger,
            repoCount: targets.count,
            pulled: run.pulled.sorted { $0.name < $1.name },
            skipped: run.skipped.sorted { $0.name < $1.name },
            failed: (run.failed + otherFailures).sorted { $0.name < $1.name },
            cloned: cloned,
            clonedPaths: clonedPaths,
            clonesStopped: stoppedClones,
            notes: notes
        ))
        saveState()
        logSummary(duration: Date().timeIntervalSince(started))
        announce(news)
        await loadLive()
        await askAboutBranches()
        await expireDeletedBranches()
    }

    // In a task of its own, so going to sleep cancels the pulls and never the rest of the sync.
    private func pull(_ targets: [RepoRef], previous: [String: RepoStatus]) async -> PullPass {
        sleptWhilePulling = false
        let pulling = Task { () -> PullPass in
            // A repo that reached GitHub in the last sync stands in until one does in this one.
            let knownGood = { (unreached: [RepoRef]) in
                targets.first { previous[RepoPaths.key($0.url.path)]?.outcome.reachedGitHub == true && !unreached.contains($0) }
            }
            let lost = { (pass: PullPass, fallback: RepoRef?) async -> Bool in
                let unreached = pass.results.filter { $0.result.outcome.isUnreachable }.map(\.repo)
                // With no repo to ask about, every repo is tried, as a full run would.
                guard let probe = pass.lastReached ?? fallback ?? knownGood(unreached) else { return false }
                if case .unreachable = await self.probeAccess(probe) { return true }
                return false
            }
            var pass = await Puller.run(
                targets, sync: syncRepo, networkUp: { self.isNetworkPathUp }, connectionLost: { await lost($0, nil) }
            ) { _, _ in self.progress.done += 1 }
            let unreached = pass.results.filter { $0.result.outcome.isUnreachable }.map(\.repo)
            guard !pass.isCutShort, !unreached.isEmpty, unreached.count < pass.results.count else { return pass }
            // One more try, since a single dropped connection is common and says nothing about the repo.
            let reached = pass.lastReached
            let retry = await Puller.run(
                unreached, sync: syncRepo, networkUp: { self.isNetworkPathUp }, connectionLost: { await lost($0, reached) }
            )
            let retried = Dictionary(retry.results.map { ($0.repo, $0.result) }, uniquingKeysWith: { first, _ in first })
            pass.results = pass.results.map { ($0.repo, retried[$0.repo] ?? $0.result) }
            pass.lostConnection = retry.lostConnection
            pass.cancelled = retry.cancelled
            return pass
        }
        pullTask = pulling
        let pass = await pulling.value
        pullTask = nil
        return pass
    }

    // In a task of its own, so Stop cancels the cloning and never the rest of the sync.
    private func cloneNewRepos(_ step: CloneStep, access: AccessReport?) async -> CloneRun? {
        let cloning = Task {
            await step.cloneNewRepos(access: access, onStart: {
                isCloning = true
                progress = (0, 0)
            }, progress: { [weak self] done, total in
                self?.progress = (done, total)
                if done == 0 { self?.cloneActivity.begin(total: total) }
            })
        }
        cloneTask = cloning
        let cloneRun = await cloning.value
        cloneTask = nil
        isCloning = false
        return cloneRun
    }

    private var reachOutcome: SyncSchedule.Outcome {
        isNetworkPathUp ? .unreachable : .offline
    }

    // A stopped run isn't a sync, so the last sync stays; one that couldn't reach GitHub retries soon.
    // A retry that stops for that same reason again isn't news, so history keeps one entry for the stretch.
    private func stopRun(
        started: Date, trigger: SyncTrigger, reason given: String, outcome: SyncSchedule.Outcome = .stopped, notes: [String] = []
    ) {
        schedule = schedule.attempted(at: started, outcome: outcome)
        // The try that turns it red is news, so history says so.
        let reason = outcome == .unreachable && schedule.onlineTries == SyncSchedule.failingAfter ? StopReason.unreachableRepeatedly : given
        cloneProblem = reason
        var run = SyncRun(
            started: started, duration: Date().timeIntervalSince(started), trigger: trigger,
            repoCount: repos.filter { !$0.excluded }.count
        )
        run.stopped = reason
        run.notes = notes
        if !notes.isEmpty || !(reason == StopReason.unreachable && history.first?.stopped == StopReason.unreachable) { record(run) }
        saveState()
    }

    // Any answer from GitHub, even a refusal, means it can be reached.
    private static func githubAnswered(_ result: CloneStepResult) -> Bool {
        result.listed || result.tokenRevoked || !result.notOrganizations.isEmpty || result.listingProblems.values.contains { $0 != .unreachable }
    }

    // Nothing is here yet and no organization's repos could be listed: a stop, not a sync.
    private func stopListing(_ result: CloneStepResult, started: Date, trigger: SyncTrigger, notes: [String]) {
        let problems = Array(result.listingProblems.values)
        if !problems.isEmpty, problems.allSatisfy({ $0 == .unreachable }) {
            log("Sync stopped: couldn't reach GitHub to list repos")
            access = .unreachable(detail: StopReason.listingFailed)
            accessChecked = Date()
            stopRun(started: started, trigger: trigger, reason: StopReason.unreachable, outcome: reachOutcome, notes: notes)
            return
        }
        let failed = result.listingProblems.keys.sorted()
        let owners = failed.map { key in syncedOrgs.first { $0.lowercased() == key } ?? key }
        let copy = ListingStopCopy.make(owners: owners, problems: failed.compactMap { result.listingProblems[$0] })
        log("Sync stopped: \(copy.problem)")
        stopRun(started: started, trigger: trigger, reason: copy.problem, notes: notes)
        cloneNextStep = copy.nextStep
    }

    // Marks follow this run's listings, the clone targets' and the mark-only orgs' alike; returns a note per repo newly archived.
    private func noteArchivedRepos(_ result: CloneStepResult?) -> [String] {
        let listings = (result?.listings ?? [:]).merging(result?.markListings ?? [:]) { first, _ in first }
        let before = archivedPaths
        let after = ArchivedRepos.updated(before, repos: repos, listings: listings, known: knownPaths)
        if after != before { archivedPaths = after }
        return ArchivedRepos.newlyArchived(before: before, after: after, repos: repos).map(GitHubChangeCopy.archivedNote)
    }

    private func adopt(_ report: AccessReport) {
        access = report.overall
        accessChecked = Date()
        accessCheckedOverHTTPS = report.guidingCheck?.repo.usesHTTPS ?? true
        orgProblems = OrgAccess.updated(previous: orgProblems, orgs: syncedOrgs, access: report, listing: nil)
    }

    var syncedOrgs: [String] {
        sources.orgs.filter(\.enabled).map(\.owner)
    }

    private func apply(_ cloneRun: CloneRun) {
        if cloneRun.result.tokenRevoked {
            cloneProblem = StopReason.loginRejected
        } else if cloneRun.result.listingFailed {
            cloneProblem = StopReason.listingFailed
        }
        guard let bookkeeping = cloneRun.bookkeeping else {
            // What this run cloned is known even when the rest waits, so one deleted before the next sync is asked about, not cloned again.
            if !cloneRun.result.clonedPaths.isEmpty { knownPaths = RepoPaths.union(knownPaths ?? [], cloneRun.result.clonedPaths) }
            return
        }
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
                    folders: sources.folders, orgs: syncedOrgs, targets: sources.cloneTargets(), markOnly: sources.markOnlyOrgs(),
                    known: knownPaths, exclusions: exclusions,
                    pending: pendingDeletionPaths, resolvedOwners: resolvedOwners, lastSeen: lastSeen,
                    heldOwners: cloneHold.map { hold in Set(sources.cloneTargets().map(\.id).filter(hold.holds)) } ?? [],
                    allowedWhileHeld: cloneHold?.allowedPaths ?? [], githubNames: githubNames, configuredOwners: sources.configuredOwners
                )
            },
            folderExists: CloneStep.folderIsReadable,
            folderEntries: Self.folderEntries,
            localRepos: { [unowned self] in await SyncEngine.scan(folders: sources.folders) },
            syncedRepos: { [unowned self] in repos.filter { !$0.excluded } },
            checkAccess: { [mode] repo in
                guard case .sandbox(let root) = mode else { return await SyncEngine.checkAccess(using: repo) }
                return await SandboxGitHub.checkAccess(using: repo, root: root)
            },
            readToken: { [unowned self] in await ghStatus.token() },
            loginRejected: { [unowned self] in githubRejectedLogin() },
            makeCoordinator: { [unowned self] token in
                let client = GitHubClient(token: token, transport: githubTransport)
                return CloneCoordinator(
                    listRepos: { try await client.repos(org: $0) },
                    clone: { [weak self] repo, folder in
                        let path = RepoPaths.path(of: repo.name, in: folder.path)
                        self?.cloneActivity.started(path)
                        let outcome = await self?.cloneRepo(repo, folder) ?? .stopped
                        self?.cloneActivity.finished(path, outcome: outcome)
                        return outcome
                    },
                    fullName: { owner, name in try await client.fullName(owner: owner, name: name) },
                    wait: wait
                )
            },
            log: { [unowned self] in log($0) }
        )
    }

    // Only in the configured folders, and never one whose clone is running, though nothing clones before the first sync.
    func sweepPartialClones() async {
        let folders = sources.folders
        let inFlight = Set(cloneActivity.items.filter { $0.state == .cloning }.map(\.path))
        let removed = await Task.detached(priority: .utility) { PartialCloneSweep.sweep(folders: folders, skipping: inFlight) }.value
        for path in removed { log("Removed a partial clone left from an earlier run: \(path)") }
    }

    nonisolated static func folderEntries(in folder: URL) -> Set<String> {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return Set(names.filter { !Cloner.isInProgressClone($0) })
    }

    @discardableResult
    func checkAccessNow() -> Task<Void, Never>? {
        guard mode.syncs, !isCheckingAccess else { return nil }
        isCheckingAccess = true
        return Task {
            switch await makeCloneStep().preflight() {
            case .checked(let report):
                adopt(report)
                // Not reaching GitHub here gets the same quick retries a sync would, so the quiet copy's promise holds.
                if case .unreachable = report.overall { schedule = schedule.attempted(at: Date(), outcome: reachOutcome) }
            case .folderMissing:
                folderMissing = true
            case .nothingToCheck:
                break
            }
            isCheckingAccess = false
            saveState()
        }
    }
}

@MainActor
extension AppModel {
    // Cloning that Stop hasn't ended yet, for the progress line and the menu bar tooltip.
    var clonesInProgress: Bool { isCloning && !cloneActivity.stopped }
    var canStopCloning: Bool { clonesInProgress && progress.total > 0 }
    var cloningStepCopy: CloningStepCopy {
        CloningStepCopy(isSyncing: isSyncing, isCloning: isCloning, activity: cloneActivity, stopped: cloneStopped)
    }

    // Ends the clones in flight without a trace and leaves the rest for the next sync; repos already here are never touched.
    func stopCloning() {
        guard canStopCloning, let cloneTask else { return }
        log("Stopping cloning; the rest clone on the next sync")
        cloneActivity.stop()
        cloneTask.cancel()
    }
}

@MainActor
extension AppModel {
    // Returns false when nothing needs time, so Quit goes ahead at once; otherwise `reply` runs once, later: when the clones in flight
    // have ended and the repo being moved or the item being deleted is done, or when `limit` passes.
    func prepareForQuit(within limit: TimeInterval = 10, then reply: @escaping () -> Void) -> Bool {
        let clones = clonesNeedEndingBeforeQuit
        let move = moveNeedsFinishingBeforeQuit
        let cleanUp = cleanUpTask != nil
        guard clones || move || cleanUp else { return false }
        var waiting = [clones, move, cleanUp].filter { $0 }.count
        let oneEnded = {
            waiting -= 1
            if waiting == 0 { reply() }
        }
        if clones { endCloningForQuit(within: limit, then: oneEnded) }
        if move { finishMovingForQuit(within: limit, then: oneEnded) }
        if cleanUp { finishCleanUpForQuit(within: limit, then: oneEnded) }
        return true
    }

    var clonesNeedEndingBeforeQuit: Bool { cloneTask != nil }

    var moveNeedsFinishingBeforeQuit: Bool { moveTask != nil }

    // Quit ends the clones in flight as Stop does, so no git or hidden folder outlives the app. `reply` runs once: when the
    // clone step has ended or when `limit` passes, whichever is first, since a step that ignores the stop mustn't hold Quit.
    func endCloningForQuit(within limit: TimeInterval = 10, then reply: @escaping () -> Void) {
        guard let cloneTask else { return reply() }
        if canStopCloning { stopCloning() } else { cloneTask.cancel() }
        answerOnce(reply, when: { _ = await cloneTask.value }, within: limit)
    }

    // A Quit between a repo's rename and its worktree repair would leave its worktrees pointing at the old folder, so Quit lets that
    // repo finish and starts no more. `reply` runs once, as for the clones.
    func finishMovingForQuit(within limit: TimeInterval = 10, then reply: @escaping () -> Void) {
        guard let moveTask else { return reply() }
        moveTask.cancel()
        answerOnce(reply, when: { _ = await moveTask.value }, within: limit)
    }

    // A Quit between a branch's delete and its line in History would leave nothing to put it back with, so Quit lets that item finish
    // and starts no more. `reply` runs once, as for the clones.
    func finishCleanUpForQuit(within limit: TimeInterval = 10, then reply: @escaping () -> Void) {
        guard let cleanUpTask else { return reply() }
        cleanUpTask.cancel()
        answerOnce(reply, when: { _ = await cleanUpTask.value }, within: limit)
    }

    private func answerOnce(_ reply: @escaping () -> Void, when ended: @escaping () async -> Void, within limit: TimeInterval) {
        let answer = ReplyOnce(reply)
        Task {
            await ended()
            answer.send()
        }
        Task {
            try? await Task.sleep(nanoseconds: UInt64(limit * 1_000_000_000))
            answer.send()
        }
    }
}

@MainActor
private final class ReplyOnce {
    private var reply: (() -> Void)?

    init(_ reply: @escaping () -> Void) {
        self.reply = reply
    }

    func send() {
        let pending = reply
        reply = nil
        pending?()
    }
}

enum StoppedCloningCopy {
    static let stop = "Stop"
    static let stopHelp = "Cancel the clones in progress. The rest clone on the next sync."
    static let stopping = "Stopping…"
    static let stopped = "Stopped"

    static func result(cloned: Int) -> String {
        guard cloned > 0 else { return "Stopped. No repos cloned; they clone on the next sync." }
        return "Stopped. \(RepoCount.text(cloned)) cloned; the rest clone on the next sync."
    }
}
