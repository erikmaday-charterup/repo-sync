import AppKit
import Foundation

@MainActor
extension AppModel {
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
