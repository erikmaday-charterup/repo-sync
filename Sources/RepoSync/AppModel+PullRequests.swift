import Foundation

enum MenuTab { case repos, pullRequests }

@MainActor
extension AppModel {
    // Enabled organizations plus the owners of repos Repo Sync knows, excluded ones included.
    var watchedOwners: Set<String> {
        let repoOwners = repos.map { ($0.movedTo ?? $0.owner).lowercased() }.filter { !$0.isEmpty }
        return Set(syncedOrgs.map { $0.lowercased() }).union(repoOwners)
    }

    func loadPullSnapshot() {
        guard !isPreview, watchesPullRequests, let snapshot = pullStore.load() else { return }
        pullSnapshot = snapshot
        pullBoard = PullBoard.make(snapshot, me: snapshot.login, now: Date())
    }

    // Pausing syncing and the hotspot and Low Power waits don't stop it: a round is one small request.
    func pullsIfDue(now: Date = Date()) {
        guard pullClock.isDue(at: now), !schedule.isAsleep, isNetworkPathUp, mayCheckPulls else { return }
        isCheckingPulls = true
        pullRound = Task { await runPullRound(now: now) }
    }

    func checkPullsNow(now: Date = Date()) async {
        guard mayCheckPulls else { return }
        isCheckingPulls = true
        await runPullRound(now: now)
    }

    private var mayCheckPulls: Bool {
        !isPreview && watchesPullRequests && isSetupFinished && githubLogin != nil && !isCheckingPulls
    }

    // A round that fails leaves the snapshot, the board and the file as they were, so nothing reads as every pull request gone.
    private func runPullRound(now: Date) async {
        let generation = pullGeneration
        guard watchesPullRequests else {
            isCheckingPulls = false
            return
        }
        // With no owners every search result would be dropped, and saving that would make the next round read everything as new.
        let owners = watchedOwners
        guard let asked = githubLogin, !owners.isEmpty, let client = await githubClient() else {
            pullClock = pullClock.checked(at: now)
            isCheckingPulls = false
            return
        }
        let result: PullRoundResult
        let me: String
        do {
            let read = try await client.watchedPulls(me: asked, owners: owners)
            logPullCost(read.cost)
            // The searches follow gh's token, which may now belong to another account; a new login starts a silent baseline.
            me = read.login
            let first = PullChanges.round(previous: pullSnapshot, read: read.pulls, searched: read.searched, outcomes: nil, me: me, owners: owners, now: now)
            if first.needsOutcomes.isEmpty {
                result = first
            } else {
                let outcomes = try await client.pullOutcomes(ids: first.needsOutcomes)
                // Read after the lookup, so a set aside made meanwhile is kept; the pull requests themselves only change in a round.
                result = PullChanges.round(previous: pullSnapshot, read: read.pulls, searched: read.searched, outcomes: outcomes, me: me, owners: owners, now: now)
            }
        } catch {
            failPullRound(error, now: now)
            isCheckingPulls = false
            return
        }
        pullClock = pullClock.checked(at: now)
        isCheckingPulls = false
        // Switched off (and maybe on again) or signed out while GitHub answered.
        guard watchesPullRequests, pullGeneration == generation, githubLogin == asked else { return }
        if me != asked { githubLogin = me }
        pullSnapshot = result.snapshot
        pullStore.save(result.snapshot)
        pullBoard = PullBoard.make(result.snapshot, me: me, now: now)
        pullsChecked = now
        await announcePulls(result.notices, me: me)
    }

    private func failPullRound(_ error: Error, now: Date) {
        switch error {
        case PullWatchError.rateLimited(let retryAfter):
            pullClock = pullClock.rateLimited(at: now, retryAfter: retryAfter)
            log("Pull requests: GitHub asked for fewer requests, next check in \(Int((pullClock.next ?? now).timeIntervalSince(now))) seconds")
        case GitHubError.unauthorized:
            pullClock = pullClock.checked(at: now)
            log("Pull requests: GitHub rejected gh's login")
            githubRejectedLogin()
        case GitHubError.ssoRequired:
            pullClock = pullClock.checked(at: now)
            log("Couldn't check pull requests: single sign-on required")
        default:
            pullClock = pullClock.checked(at: now)
            log("Couldn't check pull requests: \(Self.describe(error))")
        }
    }

    private func logPullCost(_ cost: Int?) {
        guard !pullCostLogged, let cost else { return }
        pullCostLogged = true
        log("Pull requests: one check costs \(cost) GraphQL points")
    }

    // The first notice to post asks macOS, if the switch never did; a no turns the switch off.
    private func announcePulls(_ notices: [PullNotice], me: String) async {
        guard notifiesPullRequests, isSetupFinished, !notices.isEmpty else { return }
        guard await notifier.requestPermission() else {
            notifiesPullRequests = false
            pullNotificationsRefused = true
            return
        }
        guard notifiesPullRequests, watchesPullRequests, githubLogin == me else { return }
        switch PullChanges.delivery(notices) {
        case .each(let each): each.forEach(notifier.postPull)
        case .summary(let count): notifier.postPullSummary(count)
        }
    }

    func setAside(_ row: PullRow) {
        guard let snapshot = pullSnapshot else { return }
        keepPullSnapshot(snapshot.settingAside(id: row.id))
    }

    func bringBack(_ id: String) {
        guard let snapshot = pullSnapshot else { return }
        keepPullSnapshot(snapshot.bringingBack(id))
    }

    private func keepPullSnapshot(_ snapshot: PullSnapshot) {
        pullSnapshot = snapshot
        pullStore.save(snapshot)
        pullBoard = PullBoard.make(snapshot, me: snapshot.login, now: Date())
    }

    // Turning it back on starts from nothing saved, so the first round is silent.
    func setWatchesPullRequests(_ on: Bool) {
        watchesPullRequests = on
        pullGeneration += 1
        pullClock = PullClock()
        guard !on else { return }
        pullStore.delete()
        pullSnapshot = nil
        pullBoard = .empty
        pullsChecked = nil
        menuTab = .repos
    }

    // Turning it on asks macOS first; a no turns it back off, and Settings says where to allow it.
    @discardableResult
    func setNotifiesPullRequests(_ on: Bool) -> Task<Void, Never>? {
        pullNotificationsRefused = false
        notifiesPullRequests = on
        guard on else { return nil }
        return Task {
            guard await !notifier.requestPermission() else { return }
            notifiesPullRequests = false
            pullNotificationsRefused = true
        }
    }

    func openPull(_ row: PullRow) {
        guard let scheme = row.url.scheme?.lowercased(), NotificationClicks.openableSchemes.contains(scheme), row.url.host != nil else { return }
        openURL(row.url)
    }

    func showMenuTab(_ tab: MenuTab) {
        menuTab = PullMenuTab.shown(tab, watching: watchesPullRequests)
    }

    // The summary notification can arrive while the menu shows another pane.
    func showPullRequestsFromSummary() {
        pane = .main
        showMenuTab(.pullRequests)
    }

    var showsPullRequestsTab: Bool {
        PullMenuTab.shown(menuTab, watching: watchesPullRequests) == .pullRequests
    }

    // The menu opens on Repos every time.
    func menuClosed() {
        menuTab = .repos
    }
}
