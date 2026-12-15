import Foundation

@MainActor
extension AppModel {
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
        Task {
            await checkSetup(probingGitLogin: true)
            await noteGitHubReach()
        }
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
            log("Couldn't read the GitHub account gh is signed in to: \(Self.describe(error))")
        }
    }
}
