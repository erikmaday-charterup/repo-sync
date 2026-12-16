import XCTest
@testable import RepoSync

private final class FakeGh {
    var installed = true
    var signedIn = true
    var offline = false
    var token = "gho_from_gh\n"
    var gitInstallation: GitInstallation? = GitInstallation(version: "2.54")
    var gitHasLogin = true
    private(set) var calls: [[String]] = []
    private(set) var gitLoginChecks = 0

    var status: GhStatus {
        GhStatus(
            runGh: { [self] arguments in
                calls.append(arguments)
                guard installed else { return CommandResult(status: 127, stdout: "", stderr: "", timedOut: false) }
                switch arguments {
                case ["--version"]:
                    return CommandResult(status: 0, stdout: "gh version 2.87.3 (2026-02-23)\n", stderr: "", timedOut: false)
                case ["auth", "status", "--hostname", "github.com"]:
                    return CommandResult(status: signedIn && !offline ? 0 : 1, stdout: "", stderr: "", timedOut: false)
                case ["auth", "token", "--hostname", "github.com"]:
                    return CommandResult(status: signedIn ? 0 : 1, stdout: signedIn ? token : "", stderr: "", timedOut: false)
                default:
                    return CommandResult(status: 1, stdout: "", stderr: "unexpected", timedOut: false)
                }
            },
            gitInstallation: { [self] in gitInstallation },
            gitHasLogin: { [self] in
                gitLoginChecks += 1
                return gitHasLogin
            }
        )
    }
}

final class GhStatusTests: XCTestCase {
    private var gh: FakeGh!

    override func setUp() {
        gh = FakeGh()
    }

    func testEverythingInPlaceIsReady() async {
        let report = await gh.status.check(probingGitLogin: true)

        XCTAssertTrue(report.isReady)
        XCTAssertNil(report.firstProblem)
        XCTAssertEqual(report.gitVersion, "2.54")
        XCTAssertEqual(gh.calls, [["--version"], ["auth", "token", "--hostname", "github.com"]])
        XCTAssertEqual(gh.gitLoginChecks, 1)
        XCTAssertEqual(SetupItem.allCases.map(report.state(of:)), [.passed, .passed, .passed, .passed])
    }

    func testMissingGitStopsBeforeRunningAnythingElse() async {
        gh.gitInstallation = nil

        let report = await gh.status.check(probingGitLogin: true)

        XCTAssertEqual(report.firstProblem, .git)
        XCTAssertEqual(gh.calls, [])
        XCTAssertEqual(gh.gitLoginChecks, 0)
        XCTAssertEqual(SetupItem.allCases.map(report.state(of:)), [.failed, .waiting, .waiting, .waiting])
    }

    func testMissingGhWaitsOnTheLaterItems() async {
        gh.installed = false

        let report = await gh.status.check(probingGitLogin: true)

        XCTAssertEqual(report.firstProblem, .gh)
        XCTAssertEqual(gh.calls, [["--version"]])
        XCTAssertEqual(gh.gitLoginChecks, 0)
        XCTAssertEqual(SetupItem.allCases.map(report.state(of:)), [.passed, .failed, .waiting, .waiting])
    }

    func testOfflineGhStillCountsAsSignedIn() async {
        gh.offline = true

        let report = await gh.status.check(probingGitLogin: true)

        XCTAssertTrue(report.isReady)
        XCTAssertNotEqual(report.firstProblem, .ghLogin)
        XCTAssertFalse(gh.calls.contains(["auth", "status", "--hostname", "github.com"]))
    }

    func testBackgroundCheckLeavesGitsLoginToTheAccessCheck() async {
        gh.gitHasLogin = false

        let report = await gh.status.check(probingGitLogin: false)

        XCTAssertEqual(gh.gitLoginChecks, 0)
        XCTAssertNil(report.gitUsesLogin)
        XCTAssertTrue(report.isReady)
    }

    func testSignedOutGhAsksForGhAuthLogin() async {
        gh.signedIn = false

        let report = await gh.status.check(probingGitLogin: true)

        XCTAssertEqual(report.firstProblem, .ghLogin)
        XCTAssertEqual(report.firstProblem?.command, "gh auth login")
        XCTAssertEqual(gh.gitLoginChecks, 0)
        XCTAssertEqual(SetupItem.allCases.map(report.state(of:)), [.passed, .passed, .failed, .waiting])
    }

    func testGitWithoutAGitHubLoginAsksForSetupGit() async {
        gh.gitHasLogin = false

        let report = await gh.status.check(probingGitLogin: true)

        XCTAssertEqual(report.firstProblem, .gitLogin)
        XCTAssertEqual(report.firstProblem?.command, "gh auth setup-git")
        XCTAssertEqual(SetupItem.allCases.map(report.state(of:)), [.passed, .passed, .passed, .failed])
    }

    func testTokenIsGhsTrimmedOutput() async {
        let token = await gh.status.token()

        XCTAssertEqual(token, "gho_from_gh")
        XCTAssertEqual(gh.calls, [["auth", "token", "--hostname", "github.com"]])
    }

    func testNoTokenWhenGhIsSignedOutOrMissing() async {
        gh.signedIn = false
        let signedOut = await gh.status.token()
        XCTAssertNil(signedOut)

        gh.signedIn = true
        gh.token = "  \n"
        let blank = await gh.status.token()
        XCTAssertNil(blank)

        gh.installed = false
        let missing = await gh.status.token()
        XCTAssertNil(missing)
    }

    func testGhRunsWithoutPromptsOrUpdateNotices() {
        XCTAssertEqual(GhStatus.environment["GH_PROMPT_DISABLED"], "1")
        XCTAssertEqual(GhStatus.environment["GH_NO_UPDATE_NOTIFIER"], "1")
        XCTAssertEqual(GhStatus.environment["GIT_TERMINAL_PROMPT"], "0")
        XCTAssertTrue(GhStatus.environment["PATH"]?.split(separator: ":").contains("/opt/homebrew/bin") == true)
    }

    func testRejectedLoginTurnsIntoGhAuthLoginGuidance() {
        let rejected = SetupReport.ready.rejectingGitHubLogin()

        XCTAssertEqual(rejected.firstProblem, .ghLogin)
        XCTAssertEqual(SetupItem.allCases.map(rejected.state(of:)), [.passed, .passed, .failed, .waiting])
    }

    func testEachProblemSaysWhatToRun() {
        XCTAssertNil(SetupItem.git.command)
        XCTAssertEqual(SetupItem.gh.command, "brew install gh")
        XCTAssertEqual(SetupItem.ghLogin.command, "gh auth login")
        XCTAssertEqual(SetupItem.gitLogin.command, "gh auth setup-git")
    }

    func testPanelMessageSaysWhetherSyncingStopped() {
        XCTAssertEqual(SetupItem.ghLogin.panelMessage(syncStopped: false), "gh isn't signed in to GitHub, so nothing new is cloned.")
        XCTAssertEqual(SetupItem.gitLogin.panelMessage(syncStopped: true), "git doesn't have a GitHub login, so nothing was pulled.")
    }

    // MARK: Panel guidance

    func testUnreachableGitHubIsShownInsteadOfASignInHint() throws {
        let guidance = try XCTUnwrap(AccessGuidance.make(
            folderMissing: false, access: .unreachable(detail: "Could not resolve host"),
            problem: .ghLogin, overHTTPS: true, reachability: .offline
        ))

        XCTAssertEqual(guidance.message, "Offline. Repo Sync will sync when it can reach GitHub.")
        XCTAssertNil(guidance.command)
        XCTAssertFalse(guidance.offersSetup)
        XCTAssertTrue(guidance.syncStopped)
        XCTAssertTrue(guidance.isQuiet)
        XCTAssertTrue(guidance.isOffline)
    }

    func testOfflineDuringAPauseDoesNotPromiseASync() throws {
        let guidance = try XCTUnwrap(AccessGuidance.make(
            folderMissing: false, access: .unreachable(detail: "Could not resolve host"),
            problem: nil, overHTTPS: true, reachability: .offline, isPaused: true
        ))
        XCTAssertEqual(guidance.message, "Offline. Scheduled syncs are paused.")
        XCTAssertEqual(guidance.message, AccessGuidance.offlinePaused)
        XCTAssertTrue(guidance.isQuiet)
        XCTAssertTrue(guidance.isOffline)
    }

    func testOfflineOnAHotspotKeepsTheOfflineText() throws {
        let guidance = try XCTUnwrap(AccessGuidance.make(
            folderMissing: false, access: .unreachable(detail: "Could not resolve host"),
            problem: nil, overHTTPS: true, reachability: .offline, isHeld: true
        ))
        XCTAssertEqual(guidance.message, AccessGuidance.offline)
        XCTAssertTrue(guidance.isQuiet)
        XCTAssertTrue(guidance.isOffline)
    }

    // Online but GitHub doesn't answer: quiet while retrying, then a failure with a step to take.
    func testGitHubNotAnsweringWhileOnlineSaysSoThenGoesLoud() throws {
        let retrying = try XCTUnwrap(AccessGuidance.make(
            folderMissing: false, access: .unreachable(detail: "Connection timed out"), problem: nil, overHTTPS: false, reachability: .retrying
        ))
        XCTAssertEqual(retrying.message, "Couldn't reach GitHub, so nothing was pulled. Repo Sync tries again in a few minutes.")
        XCTAssertTrue(retrying.isQuiet)
        XCTAssertFalse(retrying.isOffline)

        let failing = try XCTUnwrap(AccessGuidance.make(
            folderMissing: false, access: .unreachable(detail: "Connection timed out"), problem: nil, overHTTPS: false, reachability: .failing
        ))
        XCTAssertEqual(
            failing.message, "Couldn't reach GitHub, so nothing was pulled. Check your network and GitHub's status page, then sync again."
        )
        XCTAssertEqual(failing.command, "ssh -T git@github.com")
        XCTAssertFalse(failing.isQuiet)
        XCTAssertNil(AccessGuidance.make(
            folderMissing: false, access: .unreachable(detail: "Connection timed out"), problem: nil, overHTTPS: true, reachability: .failing
        )?.command)
    }

    // Captured from git: the line that names the problem isn't always the first, so the kind comes from all of git's error.
    private func refused(_ stderr: String, overHTTPS: Bool) throws -> AccessGuidance {
        let state = SyncEngine.accessState(from: CommandResult(status: 128, stdout: "", stderr: stderr, timedOut: false))
        guard case .refused = state else { throw XCTSkip("Expected a refusal, got \(state)") }
        return try XCTUnwrap(AccessGuidance.make(folderMissing: false, access: state, problem: nil, overHTTPS: overHTTPS))
    }

    func testAStaleHTTPSTokenOffersSetupGitWhenGitsFirstLineIsGitHubsMessage() throws {
        let guidance = try refused("""
            remote: Invalid username or token. Password authentication is not supported for Git operations.
            fatal: Authentication failed for 'https://github.com/acme-web/api.git/'
            """, overHTTPS: true)

        XCTAssertEqual(guidance.message, AccessGuidance.refusedOverHTTPS)
        XCTAssertEqual(guidance.command, "gh auth setup-git")
    }

    func testSingleSignOnRefusalSaysToApproveGhsLogin() throws {
        let guidance = try refused("""
            remote: The 'acme-web' organization has enabled or enforced SAML SSO.
            remote: To access this repository, you must re-authorize the OAuth Application 'GitHub CLI'.
            fatal: unable to access 'https://github.com/acme-web/api.git/': The requested URL returned error: 403
            """, overHTTPS: true)

        XCTAssertEqual(guidance.message, AccessGuidance.refusedSingleSignOn)
        XCTAssertEqual(guidance.command, OrganizationRows.ssoCommand)
    }

    private static let sshSingleSignOnStderr = """
        Warning: Permanently added 'github.com' (ED25519) to the list of known hosts.
        ERROR: The 'acme' organization has enabled or enforced SAML SSO. To access this repository, you must use the HTTPS remote with a personal access token or SSH key and password authorized for this organization.
        fatal: Could not read from remote repository.
        """

    func testSingleSignOnOverSSHSaysToAuthorizeTheKeyNotGhsLogin() throws {
        let guidance = try refused(Self.sshSingleSignOnStderr, overHTTPS: false)

        XCTAssertEqual(
            guidance.message,
            "GitHub refused git's SSH key for an organization with single sign\u{2011}on, so nothing was pulled. Authorize the key for it on github.com under Settings, SSH and GPG keys, Configure SSO, then sync again."
        )
        XCTAssertNil(guidance.command)
        XCTAssertFalse(guidance.message.contains("gh auth refresh"))
        XCTAssertFalse(guidance.command?.contains("gh auth refresh") ?? false)
        XCTAssertTrue(guidance.forCloning.message.hasSuffix("then press Try again."))
        XCTAssertFalse(guidance.forCloning.message.contains("gh's login"))
    }

    func testSingleSignOnOverHTTPSStillGetsGhsFix() throws {
        let guidance = try refused(Self.sshSingleSignOnStderr, overHTTPS: true)

        XCTAssertEqual(guidance.message, AccessGuidance.refusedSingleSignOn)
        XCTAssertEqual(guidance.command, "gh auth refresh -h github.com")
    }

    func testSettingsNoteForSingleSignOnFollowsTheTransport() throws {
        let detail = SyncEngine.accessState(from: CommandResult(status: 128, stdout: "", stderr: Self.sshSingleSignOnStderr, timedOut: false))
        let overSSH = try XCTUnwrap(AccessGuidance.settingsNote(access: detail, setupProblem: nil, overHTTPS: false))
        XCTAssertEqual(
            overSSH.message,
            "GitHub refused git's SSH key for an organization with single sign\u{2011}on, so nothing was pulled. Authorize the key for it on github.com under Settings, SSH and GPG keys, Configure SSO, then press Check again."
        )
        XCTAssertFalse(overSSH.message.contains("gh auth refresh"))
        XCTAssertNil(overSSH.command)
        let overHTTPS = try XCTUnwrap(AccessGuidance.settingsNote(access: detail, setupProblem: nil, overHTTPS: true))
        XCTAssertEqual(overHTTPS.command, "gh auth refresh -h github.com")
    }

    func testARefusedKeyIsFoundPastAnSSHWarning() throws {
        let guidance = try refused("""
            Warning: Permanently added 'github.com' (ED25519) to the list of known hosts.
            git@github.com: Permission denied (publickey).
            fatal: Could not read from remote repository.

            Please make sure you have the correct access rights
            and the repository exists.
            """, overHTTPS: false)

        XCTAssertEqual(guidance.message, AccessGuidance.refusedKey)
        XCTAssertEqual(guidance.command, "ssh -T git@github.com")
    }

    func testOtherRefusalsQuoteGitsFirstLineThatIsntAWarning() throws {
        let guidance = try refused("""
            Warning: Permanently added 'github.com' (ED25519) to the list of known hosts.
            ERROR: Repository not found.
            fatal: Could not read from remote repository.
            """, overHTTPS: false)

        XCTAssertEqual(guidance.message, "GitHub refused git's request, so nothing was pulled. ERROR: Repository not found.")
        XCTAssertNil(guidance.command)
        XCTAssertEqual(AccessStatusText.header(.refused(detail: "ERROR: Repository not found."), overHTTPS: false), "Refused")
        XCTAssertEqual(AccessStatusText.header(.refused(detail: "git@github.com: Permission denied (publickey)."), overHTTPS: false), "Login refused")
    }

    func testTheHeaderSaysOfflineOnlyWhenTheNetworkIsDown() {
        let unreachable = AccessState.unreachable(detail: "Connection timed out")
        XCTAssertEqual(AccessStatusText.header(unreachable, reachability: .offline), "Offline")
        XCTAssertEqual(AccessStatusText.header(unreachable, reachability: .retrying), "Not reachable")
        XCTAssertEqual(AccessStatusText.settings(unreachable, reachability: .failing), "Not reachable")
    }

    func testChecklistProblemSaysWhatToRun() throws {
        let guidance = try XCTUnwrap(AccessGuidance.make(folderMissing: false, access: .working, problem: .ghLogin, overHTTPS: true))

        XCTAssertEqual(guidance.message, "gh isn't signed in to GitHub, so nothing new is cloned.")
        XCTAssertEqual(guidance.command, "gh auth login")
        XCTAssertTrue(guidance.offersSetup)
        XCTAssertFalse(guidance.syncStopped)
    }

    func testRefusedOverHTTPSWithAPassingChecklistOffersSetupGit() throws {
        let guidance = try XCTUnwrap(AccessGuidance.make(
            folderMissing: false, access: .refused(detail: "Authentication failed"), problem: nil, overHTTPS: true
        ))

        XCTAssertEqual(guidance.command, "gh auth setup-git")
        XCTAssertFalse(guidance.offersSetup)
        XCTAssertTrue(guidance.syncStopped)
    }

    func testRefusedOverSSHSaysToCheckTheKeyOnlyWhenTheKeyWasRefused() throws {
        let key = try XCTUnwrap(AccessGuidance.make(
            folderMissing: false, access: .refused(detail: "git@github.com: Permission denied (publickey)."), problem: nil, overHTTPS: false
        ))
        XCTAssertEqual(
            key.message,
            "GitHub refused git's SSH key, so nothing was pulled. Check that your key is added to GitHub, then sync again."
        )
        XCTAssertEqual(key.command, "ssh -T git@github.com")
        XCTAssertFalse(key.isQuiet)

        let hostKey = try XCTUnwrap(AccessGuidance.make(
            folderMissing: false, access: .refused(detail: "Host key verification failed."), problem: nil, overHTTPS: false
        ))
        XCTAssertEqual(hostKey.message, "GitHub refused git's request, so nothing was pulled. Host key verification failed.")
        XCTAssertNil(hostKey.command)
    }

    func testRefusedOverHTTPSOffersSetupGitOnlyForALoginProblem() throws {
        let gone = try XCTUnwrap(AccessGuidance.make(
            folderMissing: false, access: .refused(detail: "remote: Repository not found."), problem: nil, overHTTPS: true
        ))
        XCTAssertEqual(gone.message, "GitHub refused git's request, so nothing was pulled. remote: Repository not found.")
        XCTAssertNil(gone.command)
    }

    // The account row above already says what to do about gh, so the access row only speaks for git's own login.
    func testSettingsSaysWhatToDoWhenGitsLoginIsRefused() throws {
        let overSSH = try XCTUnwrap(AccessGuidance.settingsNote(
            access: .refused(detail: "git@github.com: Permission denied (publickey)."), setupProblem: nil, overHTTPS: false
        ))
        XCTAssertEqual(
            overSSH.message, "GitHub refused git's SSH key, so nothing was pulled. Check that your key is added to GitHub, then press Check again."
        )
        XCTAssertEqual(overSSH.command, "ssh -T git@github.com")
        let overHTTPS = try XCTUnwrap(AccessGuidance.settingsNote(access: .refused(detail: "Authentication failed"), setupProblem: nil, overHTTPS: true))
        XCTAssertEqual(overHTTPS.message, AccessGuidance.refusedOverHTTPS)
        XCTAssertEqual(overHTTPS.command, "gh auth setup-git")
        let other = try XCTUnwrap(AccessGuidance.settingsNote(access: .refused(detail: "Host key verification failed."), setupProblem: nil, overHTTPS: false))
        XCTAssertEqual(other.message, "GitHub refused git's request, so nothing was pulled. Host key verification failed.")

        XCTAssertNil(AccessGuidance.settingsNote(access: .refused(detail: "Authentication failed"), setupProblem: .ghLogin, overHTTPS: true))
        XCTAssertNil(AccessGuidance.settingsNote(access: .unreachable(detail: "Could not resolve host"), setupProblem: nil, overHTTPS: true))
        XCTAssertNil(AccessGuidance.settingsNote(access: .working, setupProblem: nil, overHTTPS: true))
        XCTAssertNil(AccessGuidance.settingsNote(access: .unknown, setupProblem: nil, overHTTPS: true))
    }

    // Setup's cloning step carries the menu's message and command, in setup's words, and says to try again.
    func testAStoppedFirstCloneSaysWhatToFix() {
        let refused = AccessGuidance.make(folderMissing: false, access: .refused(detail: "Authentication failed"), problem: nil, overHTTPS: true)
        let fix = CloningStopCopy(problem: AppModel.StopReason.accessFailed, guidance: refused)
        XCTAssertEqual(fix.headline, "GitHub refused git's login, so nothing was cloned. This makes git use gh's login:")
        XCTAssertEqual(fix.command, "gh auth setup-git")
        XCTAssertEqual(fix.body, "Nothing was cloned. Fix this, then press Try again.")

        let listing = CloningStopCopy(problem: "GitHub didn't list the repos for acme-web (GitHub answered 502).", guidance: nil)
        XCTAssertEqual(listing.headline, "GitHub didn't list the repos for acme-web (GitHub answered 502).")
        XCTAssertNil(listing.command)
        XCTAssertEqual(listing.body, "Nothing was cloned yet. Wait a minute, then press Try again.")

        let offline = CloningStopCopy(
            problem: AppModel.StopReason.unreachable,
            guidance: AccessGuidance.make(
                folderMissing: false, access: .unreachable(detail: "Could not resolve host"), problem: nil, overHTTPS: true, reachability: .offline
            )
        )
        XCTAssertEqual(offline.headline, AccessGuidance.offline)
        XCTAssertEqual(offline.body, "Nothing was cloned yet. Press Try again once you're online.")

        let retrying = CloningStopCopy(
            problem: AppModel.StopReason.unreachable,
            guidance: AccessGuidance.make(
                folderMissing: false, access: .unreachable(detail: "Connection timed out"), problem: nil, overHTTPS: true, reachability: .retrying
            )
        )
        XCTAssertEqual(retrying.headline, "Couldn't reach GitHub, so nothing was cloned. Repo Sync tries again in a few minutes.")
        XCTAssertEqual(retrying.body, "Nothing was cloned yet. Press Try again to retry now.")

        let failing = CloningStopCopy(
            problem: AppModel.StopReason.unreachable,
            guidance: AccessGuidance.make(
                folderMissing: false, access: .unreachable(detail: "Connection timed out"), problem: nil, overHTTPS: false, reachability: .failing
            )
        )
        XCTAssertEqual(
            failing.headline, "Couldn't reach GitHub, so nothing was cloned. Check your network and GitHub's status page, then press Try again."
        )
        XCTAssertEqual(failing.body, "Nothing was cloned yet. Press Try again once GitHub can be reached.")
        XCTAssertEqual(CloningStopCopy.tryAgain, "Try again")
    }

    func testAFirstRunListingFailureSaysWhatFailedAndWhatToDo() {
        let error = ListingStopCopy.make(owners: ["acme-web"], problems: [.accessRefused("GitHub answered 502")])
        XCTAssertEqual(error.problem, "GitHub didn't list the repos for acme-web (GitHub answered 502).")
        XCTAssertNil(error.nextStep)

        let singleSignOn = ListingStopCopy.make(owners: ["acme-web", "acme-data"], problems: [.ssoRequired(nil), .ssoRequired(nil)])
        XCTAssertEqual(singleSignOn.problem, "GitHub hides 2 organizations' repos until gh's login is approved for their single sign\u{2011}on.")
        XCTAssertEqual(
            CloningStopCopy(problem: singleSignOn.problem, guidance: nil, nextStep: singleSignOn.nextStep).body,
            "Nothing was cloned yet. Sign in through the organization's single sign\u{2011}on on github.com, run gh auth refresh -h github.com, then press Try again."
        )
    }

    // While retrying, Next sync says when; while the network is down it says it waits for it. Never "Due now".
    func testNextSyncSaysWhenARetryIsDue() {
        let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
        XCTAssertEqual(NextSyncText.text(next: now.addingTimeInterval(50), now: now, reachability: .offline), "When online")
        XCTAssertEqual(NextSyncText.text(next: now.addingTimeInterval(50), now: now, reachability: .retrying), "in 1 min")
        XCTAssertEqual(NextSyncText.text(next: now.addingTimeInterval(-5), now: now, reachability: .failing), "in 1 min")
        XCTAssertEqual(NextSyncText.text(next: now.addingTimeInterval(290), now: now, reachability: .retrying), "in 5 min")
        XCTAssertEqual(NextSyncText.text(next: now.addingTimeInterval(30), now: now, reachability: .reachable), "Due now")
    }

    func testNothingToSayWhenEverythingWorks() {
        XCTAssertNil(AccessGuidance.make(folderMissing: false, access: .working, problem: nil, overHTTPS: true))
        XCTAssertEqual(
            AccessGuidance.make(folderMissing: true, access: .working, problem: .ghLogin, overHTTPS: true)?.message,
            "Your repos folder is missing. Choose it again in Settings."
        )
        XCTAssertEqual(
            AccessGuidance.make(folderMissing: true, folderCount: 3, access: .working, problem: nil, overHTTPS: true)?.message,
            "Your repos folders are missing. Choose them again in Settings."
        )
        XCTAssertEqual(AccessGuidance.folderMissing(count: 0), "Your repos folder is missing. Choose it again in Settings.")
        XCTAssertEqual(
            AccessGuidance.make(folderMissing: true, unreadable: ["/Users/me/Desktop/Code"], access: .working, problem: nil, overHTTPS: true)?.message,
            "Repo Sync can't read /Users/me/Desktop/Code. Allow access in System Settings > Privacy & Security > Files and Folders."
        )
        XCTAssertEqual(
            AccessGuidance.make(folderMissing: true, folderCount: 3, unreadable: ["/a", "/b"], access: .working, problem: nil, overHTTPS: true)?.message,
            "Repo Sync can't read 2 folders. Allow access in System Settings > Privacy & Security > Files and Folders."
        )
        XCTAssertEqual(AppModel.StopReason.folderMissing(count: 1, unreadable: ["/a", "/b"]), AccessGuidance.unreadable(["/a", "/b"]))
        XCTAssertEqual(AppModel.StopReason.folderMissing(count: 1), "Your repos folder is missing")
        XCTAssertEqual(AppModel.StopReason.folderMissing(count: 2), "Your repos folders are missing")
    }

    func testTheHeaderAndSettingsUseTheSameWordsForAccess() {
        XCTAssertEqual(AccessStatusText.header(.refused(detail: "Permission denied (publickey)")), "Login refused")
        XCTAssertEqual(AccessStatusText.settings(.refused(detail: "Permission denied (publickey)")), "Login refused")
        XCTAssertEqual(AccessStatusText.header(.unreachable(detail: "Could not resolve host")), "Offline")
        XCTAssertEqual(AccessStatusText.settings(.unreachable(detail: "Could not resolve host")), "Offline")
        XCTAssertEqual(AccessStatusText.header(.working), "Connected")
        XCTAssertEqual(AccessStatusText.settings(.working), "Working")
    }

    func testCredentialOutputNeedsANonEmptyPassword() {
        XCTAssertTrue(GitCredential.containsPassword("protocol=https\nhost=github.com\nusername=jdoe\npassword=gho_abc\n"))
        XCTAssertFalse(GitCredential.containsPassword("protocol=https\nhost=github.com\nusername=\npassword=\n"))
        XCTAssertFalse(GitCredential.containsPassword(""))
    }

    func testTheFolderBoxOffersSettingsWhenMissingAndPrivacyWhenUnreadable() throws {
        let missing = try XCTUnwrap(AccessGuidance.make(folderMissing: true, access: .working, problem: nil, overHTTPS: true))
        XCTAssertEqual(missing.action, .openSettings)
        let unreadable = try XCTUnwrap(AccessGuidance.make(folderMissing: true, unreadable: ["/a"], access: .working, problem: nil, overHTTPS: true))
        XCTAssertEqual(unreadable.action, .openPrivacy)
        XCTAssertNil(AccessGuidance.make(folderMissing: false, access: .refused(detail: "Authentication failed"), problem: nil, overHTTPS: true)?.action)
    }

    func testASingleMissingFolderIsNamed() {
        XCTAssertEqual(
            AccessGuidance.make(folderMissing: true, folder: "/Users/me/Code", access: .working, problem: nil, overHTTPS: true)?.message,
            "/Users/me/Code is missing, so nothing was pulled. Choose it again in Settings."
        )
        XCTAssertEqual(
            AccessGuidance.make(folderMissing: true, folderCount: 2, folder: "/a", access: .working, problem: nil, overHTTPS: true)?.message,
            "Your repos folders are missing. Choose them again in Settings."
        )
    }

    func testTheButtonsOpenSettingsOrThePrivacyPaneWithoutOpeningAnything() {
        var shown = 0
        var opened: [URL] = []
        ProblemAction.openSettings.perform(showSettings: { shown += 1 }, open: { opened.append($0) })
        XCTAssertEqual(shown, 1)
        XCTAssertEqual(opened, [])
        ProblemAction.openPrivacy.perform(showSettings: { shown += 1 }, open: { opened.append($0) })
        XCTAssertEqual(shown, 1)
        XCTAssertEqual(opened.map(\.absoluteString), ["x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders"])
    }

    func testTheGitHubGroupsPullingRowCoversEveryAccessState() {
        func pulling(_ access: AccessState, _ reach: Reachability = .offline, https: Bool = true, checking: Bool = false) -> String {
            GitHubSettingsRows.pulling(access: access, reachability: reach, overHTTPS: https, isChecking: checking, problem: nil).text
        }
        XCTAssertEqual(pulling(.working), "git's login works")
        XCTAssertEqual(pulling(.unknown), "Not checked yet")
        XCTAssertEqual(pulling(.working, checking: true), "Checking…")
        XCTAssertEqual(pulling(.unreachable(detail: "x"), .offline), "Offline")
        XCTAssertEqual(pulling(.unreachable(detail: "x"), .failing), "Not reachable")
        XCTAssertEqual(pulling(.refused(detail: "Authentication failed")), "Login refused")
        XCTAssertEqual(pulling(.refused(detail: "Host key verification failed.")), "Refused")
        XCTAssertEqual(pulling(.refused(detail: "Permission denied (publickey)"), https: false), "Login refused")
        XCTAssertEqual(pulling(.refused(detail: "SAML SSO enforced"), https: false), "Login refused")
        XCTAssertEqual(pulling(.refused(detail: "SAML SSO enforced"), https: true), "Login refused")
    }

    // Each setup problem shows on the row whose tool it is about, and the other row never says it works.
    func testEverySetupProblemShowsOnExactlyOneRow() {
        let expected: [SetupItem: (row: GitHubSettingsRows.Row, value: String)] = [
            .git: (.pulling, "Not installed"), .gh: (.listing, "Not installed"),
            .ghLogin: (.listing, "Signed out"), .gitLogin: (.pulling, "No login")
        ]
        for problem in [SetupItem.git, .gh, .ghLogin, .gitLogin] {
            let listing = GitHubSettingsRows.listing(setupChecked: true, isChecking: false, problem: problem, login: "jdoe")
            let pulling = GitHubSettingsRows.pulling(access: .working, reachability: .reachable, overHTTPS: true, isChecking: false, problem: problem)
            let want = expected[problem]!
            XCTAssertEqual(GitHubSettingsRows.row(of: problem), want.row)
            switch want.row {
            case .listing:
                XCTAssertEqual(listing, GitHubSettingsRows.Value(text: want.value, status: .problem), "\(problem)")
                XCTAssertEqual(pulling.text, "git's login works")
            case .pulling:
                XCTAssertEqual(pulling, GitHubSettingsRows.Value(text: want.value, status: .problem), "\(problem)")
                XCTAssertEqual(listing.status, .none)
                XCTAssertFalse(listing.text.contains(want.value), "\(problem)")
            }
            XCTAssertTrue(GitHubSettingsRows.note(problem).hasPrefix(problem.failedTitle))
        }
    }

    func testTheListingRowOnlySpeaksForGh() {
        func listing(_ problem: SetupItem?, login: String? = "jdoe", checked: Bool = true, checking: Bool = false) -> GitHubSettingsRows.Value {
            GitHubSettingsRows.listing(setupChecked: checked, isChecking: checking, problem: problem, login: login)
        }
        XCTAssertEqual(listing(nil).text, "Signed in as jdoe")
        XCTAssertEqual(listing(nil, login: nil).text, "Signed in")
        XCTAssertEqual(listing(.gitLogin).text, "Signed in as jdoe")
        XCTAssertEqual(listing(.git, login: nil).text, "Not checked yet")
        XCTAssertEqual(listing(.gitLogin, login: nil).text, "Signed in")
        XCTAssertEqual(listing(nil, checked: false).text, "Checking…")
        XCTAssertEqual(listing(nil, checking: true).text, "Checking…")
        XCTAssertEqual(listing(.ghLogin, checking: true).status, .none)
    }

    func testCheckingReplacesTheStalePullingProblem() {
        let value = GitHubSettingsRows.pulling(access: .working, reachability: .reachable, overHTTPS: true, isChecking: true, problem: .gitLogin)
        XCTAssertEqual(value, GitHubSettingsRows.Value(text: "Checking…", status: .none))
    }
}
