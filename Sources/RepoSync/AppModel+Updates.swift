import AppKit
import Foundation

@MainActor
extension AppModel {
    func checkForUpdateIfDue(now: Date = Date()) {
        guard Updater.isCheckDue(lastAttempt: lastUpdateAttempt, now: now, asleep: schedule.isAsleep) else { return }
        Task { await checkForUpdate() }
    }

    // Settings' button: checks whatever the schedule says, and says how it went.
    @discardableResult
    func checkForUpdateNow() -> Task<Void, Never> {
        // A check already on its way reports when it ends.
        if isCheckingForUpdate { updateCheck = .checking }
        return Task { await checkForUpdate(askedFor: true) }
    }

    // A check nobody asked for waits for the network and stays quiet; one from Settings always tries and reports.
    func checkForUpdate(askedFor: Bool = false, now: Date = Date()) async {
        guard mode.isLive, !isCheckingForUpdate, !isInstallingUpdate else { return }
        guard askedFor || (setup?.isReady == true && isNetworkPathUp) else { return }
        isCheckingForUpdate = true
        defer { isCheckingForUpdate = false }
        if askedFor { updateCheck = .checking }
        // Settings shows the latest check once it has shown one, so a quiet check can't leave it saying something old.
        let report = { (status: UpdateCheckStatus) in
            if askedFor || self.updateCheck != nil { self.updateCheck = status }
        }
        lastUpdateAttempt = now
        guard let updater = await makeUpdater() else {
            report(.failed(UpdateCheckStatus.notSignedIn))
            return
        }
        do {
            let result = try await updater.check()
            defaults.set(now, forKey: Key.lastUpdateCheck)
            switch result {
            case .upToDate:
                availableUpdate = nil
                report(.upToDate(updater.current.description))
            case .available(let version, let release):
                if availableUpdate?.version != version { updateFailed = false }
                availableUpdate = AvailableUpdate(version: version, release: release)
                report(.available(version.description))
                await announceUpdate(version)
            }
        } catch GitHubError.unauthorized {
            log("Update check failed: GitHub rejected gh's login")
            githubRejectedLogin()
            report(.failed(UpdateCheckStatus.notSignedIn))
        } catch {
            log("Update check failed: \(Self.describe(error))")
            report(.failed(UpdateCheckStatus.couldNotCheck(error)))
        }
    }

    // One notification per version, and the first ask for permission waits for an update worth telling about.
    func announceUpdate(_ version: Version) async {
        guard notifiesUpdates, isSetupFinished, UpdateNews.isNews(version, lastNotified: defaults.string(forKey: Key.lastNotifiedUpdate)) else { return }
        guard await notifier.requestPermission() else {
            notifiesUpdates = false
            updateNotificationsRefused = true
            return
        }
        notifier.postUpdate(UpdateNotice(version: version))
        defaults.set(version.description, forKey: Key.lastNotifiedUpdate)
    }

    // Asks macOS nothing; that waits for the first update there is to tell about.
    func setNotifiesUpdates(_ on: Bool) {
        updateNotificationsRefused = false
        notifiesUpdates = on
    }

    // Only opens the release page; nothing is downloaded or installed.
    func openReleaseNotes() {
        guard let update = availableUpdate else { return }
        openURL(update.release.htmlURL)
    }

    func installUpdate() {
        guard let update = availableUpdate, !isInstallingUpdate else { return }
        isInstallingUpdate = true
        updateFailed = false
        Task {
            guard let updater = await makeUpdater() else {
                log("Update to \(update.version) couldn't start: no GitHub login from gh")
                updateFailed = true
                isInstallingUpdate = false
                openURL(update.release.htmlURL)
                return
            }
            do {
                try await updater.install(update.release, appURL: Bundle.main.bundleURL)
            } catch UpdateError.notWritable(let releasePage) {
                openURL(releasePage)
                isInstallingUpdate = false
            } catch GitHubError.unauthorized {
                log("Update to \(update.version) failed: GitHub rejected gh's login")
                githubRejectedLogin()
                updateFailed = true
                isInstallingUpdate = false
                openURL(update.release.htmlURL)
            } catch {
                log("Update to \(update.version) failed: \(Self.describe(error))")
                updateFailed = true
                isInstallingUpdate = false
                openURL(update.release.htmlURL)
            }
        }
    }

    private func makeUpdater() async -> Updater? {
        guard let current = Updater.currentVersion(), let client = await githubClient() else { return nil }
        return Updater(current: current, client: client)
    }
}

// How the check asked for in Settings went.
enum UpdateCheckStatus: Equatable {
    case checking
    case upToDate(String)
    case available(String)
    case failed(String)

    static let notSignedIn = "Couldn't check: gh isn't signed in to GitHub"

    static func couldNotCheck(_ error: Error) -> String {
        error is URLError ? "Couldn't check: GitHub didn't answer" : "Couldn't check for updates"
    }

    var text: String {
        switch self {
        case .checking: return "Checking…"
        case .upToDate(let version): return "\(version) is the latest version"
        case .available(let version): return "\(version) is available. Update from the menu."
        case .failed(let reason): return reason
        }
    }
}
