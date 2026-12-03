import AppKit
import Foundation

@MainActor
extension AppModel {
    func checkForUpdateIfDue() {
        guard Updater.isCheckDue(lastCheck: defaults.object(forKey: Key.lastUpdateCheck) as? Date, now: Date()) else { return }
        Task { await checkForUpdate() }
    }

    func checkForUpdate() async {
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
                log("Update to \(update.version) failed: \(error)")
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
