import Foundation

// A non-breaking hyphen keeps the phrase from wrapping as "sign-" and "on".
enum SSOText {
    static let phrase = "single sign\u{2011}on"
}

enum GitCredential {
    private static let githubRequest = "protocol=https\nhost=github.com\n\n"
    private static let passwordField = "password="

    // Prompts are disabled in Git.environment, so this only reports a login git already has, such as gh's helper or a saved one.
    static func hasStoredLogin() async -> Bool {
        let result = await Git.run(["credential", "fill"], in: FileManager.default.temporaryDirectory, timeout: 15, input: githubRequest)
        return result.ok && containsPassword(result.stdout)
    }

    // GIT_ASKPASS=/usr/bin/true answers prompts with an empty string, so an empty password means nothing is stored.
    static func containsPassword(_ output: String) -> Bool {
        output.split(whereSeparator: \.isNewline).contains { $0.hasPrefix(passwordField) && $0.count > passwordField.count }
    }
}

enum SetupItem: Int, CaseIterable, Identifiable {
    case git, gh, ghLogin, gitLogin

    var id: Int { rawValue }

    var command: String? {
        switch self {
        case .git: return nil
        case .gh: return "brew install gh"
        case .ghLogin: return "gh auth login"
        case .gitLogin: return "gh auth setup-git"
        }
    }

    var waitingTitle: String {
        switch self {
        case .git: return "git installed"
        case .gh: return "gh installed"
        case .ghLogin: return "gh signed in to GitHub"
        case .gitLogin: return "git using that login"
        }
    }

    var passedTitle: String {
        switch self {
        case .git: return "git is installed"
        case .gh: return "gh is installed"
        case .ghLogin: return "gh is signed in to GitHub"
        case .gitLogin: return "git has a GitHub login"
        }
    }

    var failedTitle: String {
        switch self {
        case .git: return "git isn't installed"
        case .gh: return "gh isn't installed"
        case .ghLogin: return "gh isn't signed in to GitHub"
        case .gitLogin: return "git doesn't have a GitHub login"
        }
    }

    var failedDetail: String {
        switch self {
        case .git: return "macOS can install it for you with Apple's command line tools."
        case .gh: return "Install GitHub's gh tool with Homebrew, or download it from its site."
        case .ghLogin: return "Run this in Terminal and follow the prompts."
        case .gitLogin: return "Run this in Terminal so git uses gh's login."
        }
    }

    func panelMessage(syncStopped: Bool) -> String {
        "\(failedTitle), so \(syncStopped ? "nothing was pulled" : "nothing new is cloned")."
    }
}

enum SetupItemState: Equatable {
    case passed, failed, waiting
}

struct SetupReport: Equatable {
    var gitVersion: String?
    var gitInstalled = false
    var ghInstalled = false
    var ghSignedIn = false
    // nil when only git's access check was run, which background syncs rely on instead.
    var gitUsesLogin: Bool? = false

    static let ready = SetupReport(gitInstalled: true, ghInstalled: true, ghSignedIn: true, gitUsesLogin: true)

    var isReady: Bool { firstProblem == nil }

    var firstProblem: SetupItem? {
        SetupItem.allCases.first { !passed($0) }
    }

    func state(of item: SetupItem) -> SetupItemState {
        if let problem = firstProblem, problem.rawValue < item.rawValue { return .waiting }
        return passed(item) ? .passed : .failed
    }

    // GitHub answered 401 to gh's token, so gh's login is no longer good even if gh still has it saved.
    func rejectingGitHubLogin() -> SetupReport {
        var report = self
        report.ghSignedIn = false
        return report
    }

    private func passed(_ item: SetupItem) -> Bool {
        switch item {
        case .git: return gitInstalled
        case .gh: return ghInstalled
        case .ghLogin: return ghSignedIn
        case .gitLogin: return gitUsesLogin != false
        }
    }
}

// Answers whether git and gh are ready, and borrows gh's token, without ever prompting or changing their setup.
struct GhStatus {
    typealias Runner = (_ arguments: [String]) async -> CommandResult

    private static let host = "github.com"
    private static let timeout: TimeInterval = 20
    private static let env = URL(fileURLWithPath: "/usr/bin/env")
    private static let executableName = "gh"
    private static let versionFlag = "--version"
    private static let versionPrefix = "gh version "

    static let environment: [String: String] = Git.environment.merging(
        ["GH_PROMPT_DISABLED": "1", "GH_NO_UPDATE_NOTIFIER": "1"]
    ) { _, override in override }

    static let live = GhStatus(runGh: runInstalledGh, gitInstallation: GitInstall.installation, gitHasLogin: GitCredential.hasStoredLogin)

    let runGh: Runner
    let gitInstallation: () async -> GitInstallation?
    let gitHasLogin: () async -> Bool

    // Each check needs the one before it; asking git for a login without git installed pops the install dialog.
    // gh counts as signed in from its saved token alone, so offline never looks signed out; GitHub's 401 catches a revoked one.
    // git's login is probed only in the foreground, since a keychain helper may prompt.
    func check(probingGitLogin: Bool) async -> SetupReport {
        var report = SetupReport()
        guard let git = await gitInstallation() else { return report }
        report.gitInstalled = true
        report.gitVersion = git.version
        guard await runGh([Self.versionFlag]).ok else { return report }
        report.ghInstalled = true
        guard await token() != nil else { return report }
        report.ghSignedIn = true
        report.gitUsesLogin = probingGitLogin ? await gitHasLogin() : nil
        return report
    }

    // nil when gh isn't there or its answer holds no version, like the sandbox's.
    func version() async -> String? {
        let result = await runGh([Self.versionFlag])
        guard result.ok, result.stdout.hasPrefix(Self.versionPrefix) else { return nil }
        let number = result.stdout.dropFirst(Self.versionPrefix.count).prefix { $0.isASCII && ($0.isNumber || $0 == ".") }
        return Version(String(number))?.description
    }

    func token() async -> String? {
        let result = await runGh(["auth", "token", "--hostname", Self.host])
        guard result.ok, !result.trimmed.isEmpty else { return nil }
        return result.trimmed
    }

    private static func runInstalledGh(_ arguments: [String]) async -> CommandResult {
        await Subprocess.run(env, [executableName] + arguments, environment: environment, timeout: timeout)
    }
}

// What kind of refusal git reported, from the words git and GitHub use (checked against captured errors).
enum RefusalKind: Equatable {
    case key, singleSignOn, login, other

    private static let keyMarker = "permission denied (publickey)"
    private static let singleSignOnMarker = "saml sso"
    private static let loginMarkers = [
        "authentication failed", "invalid username or token", "invalid username or password", "could not read username",
        "could not read password", "terminal prompts disabled", "returned error: 401", "returned error: 403"
    ]

    static func of(_ text: String) -> RefusalKind {
        let lowered = text.lowercased()
        if lowered.contains(keyMarker) { return .key }
        if lowered.contains(singleSignOnMarker) { return .singleSignOn }
        if loginMarkers.contains(where: lowered.contains) { return .login }
        return .other
    }

    // Over SSH, only the key is a login; over HTTPS, the token git sent is.
    static func isLogin(_ detail: String, overHTTPS: Bool) -> Bool {
        switch of(detail) {
        case .key, .singleSignOn: return true
        case .login: return overHTTPS
        case .other: return false
        }
    }
}

// One word or two for git's access to GitHub, the same in the menu's header and in Settings.
enum AccessStatusText {
    static let refused = "Login refused"
    static let refusedRequest = "Refused"
    static let offline = "Offline"
    static let notReachable = "Not reachable"

    static func header(_ access: AccessState, reachability: Reachability = .offline, overHTTPS: Bool = true) -> String {
        switch access {
        case .unknown: return "Not checked"
        case .working: return "Connected"
        case .refused(let detail): return RefusalKind.isLogin(detail, overHTTPS: overHTTPS) ? refused : refusedRequest
        case .unreachable: return reachability == .offline ? offline : notReachable
        }
    }

    static func settings(_ access: AccessState, reachability: Reachability = .offline, overHTTPS: Bool = true) -> String {
        switch access {
        case .unknown: return "Not checked yet"
        case .working: return "Working"
        case .refused(let detail): return RefusalKind.isLogin(detail, overHTTPS: overHTTPS) ? refused : refusedRequest
        case .unreachable: return reachability == .offline ? offline : notReachable
        }
    }
}

// The rows of Settings' GitHub group: gh lists the repos, git pulls them.
enum GitHubSettingsRows {
    static let title = "GitHub"
    static let listingLabel = "Listing repos"
    static let pullingLabel = "Pulling"
    static let checkAgain = "Check again"
    static let footer = "Repo Sync borrows gh's login to list repos and uses git's own login to pull. It never changes either."
    static let checking = "Checking…"
    static let notChecked = "Not checked yet"
    static let notCheckedNote = "Checked once git is installed."
    static let signedIn = "Signed in"
    static let pullingWorks = "git's login works"

    enum Status: Equatable {
        case none, problem
    }

    struct Value: Equatable {
        let text: String
        let status: Status
    }

    enum Row: Equatable {
        case listing, pulling
    }

    struct Mark: Equatable {
        enum Tone: Equatable {
            case good, problem, unknown
        }

        let symbol: String
        let tone: Tone

        var isProblem: Bool { tone == .problem }

        static let works = Mark(symbol: "checkmark.circle.fill", tone: .good)
        static let broken = Mark(symbol: "xmark.circle.fill", tone: .problem)
        static let unknown = Mark(symbol: "questionmark.circle", tone: .unknown)
    }

    // gh lists the repos, git pulls them; each problem shows on the row whose tool it is about.
    static func row(of problem: SetupItem) -> Row {
        switch problem {
        case .gh, .ghLogin: return .listing
        case .git, .gitLogin: return .pulling
        }
    }

    static func shortTitle(_ problem: SetupItem) -> String {
        switch problem {
        case .git, .gh: return "Not installed"
        case .ghLogin: return "Signed out"
        case .gitLogin: return "No login"
        }
    }

    // The full sentence under the row whose value is the short title.
    static func note(_ problem: SetupItem) -> String {
        "\(problem.failedTitle). \(problem.failedDetail)"
    }

    // git missing stops the check before gh is looked at, so gh's state is unknown then.
    static func listing(setupChecked: Bool, isChecking: Bool, problem: SetupItem?, login: String?) -> Value {
        if isChecking || !setupChecked { return Value(text: checking, status: .none) }
        if let problem {
            switch row(of: problem) {
            case .listing: return Value(text: shortTitle(problem), status: .problem)
            case .pulling where problem == .git: return Value(text: notChecked, status: .none)
            case .pulling: break
            }
        }
        return Value(text: login.map { "\(signedIn) as \($0)" } ?? signedIn, status: .none)
    }

    // The listing row waits behind git, so its "Not checked yet" says why.
    static func listingNote(setupChecked: Bool, isChecking: Bool, problem: SetupItem?, login: String?) -> String? {
        listing(setupChecked: setupChecked, isChecking: isChecking, problem: problem, login: login).text == notChecked ? notCheckedNote : nil
    }

    // nil while checking, when the row shows a spinner instead.
    static func listingMark(setupChecked: Bool, isChecking: Bool, problem: SetupItem?) -> Mark? {
        if isChecking || !setupChecked { return nil }
        guard let problem else { return .works }
        switch row(of: problem) {
        case .listing: return .broken
        case .pulling: return problem == .git ? .unknown : .works
        }
    }

    static func pullingMark(access: AccessState, reachability: Reachability, isChecking: Bool, problem: SetupItem?) -> Mark? {
        if isChecking { return nil }
        if let problem, row(of: problem) == .pulling { return .broken }
        switch access {
        case .working: return .works
        case .unknown: return .unknown
        case .refused: return .broken
        case .unreachable: return reachability == .offline ? .unknown : .broken
        }
    }

    static func pulling(access: AccessState, reachability: Reachability, overHTTPS: Bool, isChecking: Bool, problem: SetupItem?) -> Value {
        if isChecking { return Value(text: checking, status: .none) }
        if let problem, row(of: problem) == .pulling { return Value(text: shortTitle(problem), status: .problem) }
        let text = access.isWorking ? pullingWorks : AccessStatusText.settings(access, reachability: reachability, overHTTPS: overHTTPS)
        return Value(text: text, status: .none)
    }
}

// The one place a folder or organization problem in the menu sends the person.
enum ProblemAction: Equatable {
    case openSettings, openPrivacy

    static let openSettingsTitle = "Open Settings"
    static let openPrivacyTitle = "Open Privacy & Security"
    static let privacyURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders")!

    var title: String {
        switch self {
        case .openSettings: return Self.openSettingsTitle
        case .openPrivacy: return Self.openPrivacyTitle
        }
    }

    // The opener is passed in so tests can see the URL without opening anything.
    func perform(showSettings: () -> Void, open: (URL) -> Void) {
        switch self {
        case .openSettings: showSettings()
        case .openPrivacy: open(Self.privacyURL)
        }
    }
}

// One line in the menu's box for part of what's configured not syncing, with where to fix it.
struct MenuNotice: Equatable, Hashable {
    let message: String
    let action: ProblemAction
}

// What the panel says above the repo list when something keeps Repo Sync from syncing or cloning.
struct AccessGuidance: Equatable {
    static let stoppedPulling = "so nothing was pulled"
    static let stoppedCloning = "so nothing was cloned"
    static let thenSync = "then sync again"
    static let thenTryAgain = "then press Try again"
    static let offline = "Offline. Repo Sync will sync when it can reach GitHub."
    static let offlinePaused = "Offline. Scheduled syncs are paused."
    static let unreachableRetrying = "Couldn't reach GitHub, \(stoppedPulling). Repo Sync tries again in a few minutes."
    static let unreachableHeld = "Couldn't reach GitHub, \(stoppedPulling). Repo Sync tries again when scheduled syncs resume."
    static let unreachableFailing = "Couldn't reach GitHub, \(stoppedPulling). Check your network and GitHub's status page, then sync again."
    static let refusedKey = "GitHub refused git's SSH key, \(stoppedPulling). Check that your key is added to GitHub, then sync again."
    static let refusedKeyInSettings = "GitHub refused git's SSH key, \(stoppedPulling). Check that your key is added to GitHub, then press Check again."
    static let refusedRequest = "GitHub refused git's request, \(stoppedPulling)."
    static let sshCheckCommand = "ssh -T git@github.com"
    static let refusedSingleSignOn = "GitHub refused git's login for an organization with \(SSOText.phrase), \(stoppedPulling). This approves gh's login for it:"
    static let refusedSingleSignOnKey = "GitHub refused git's SSH key for an organization with \(SSOText.phrase), \(stoppedPulling). Authorize the key for it on github.com under Settings, SSH and GPG keys, Configure SSO, then sync again."
    static let refusedSingleSignOnKeyInSettings = "GitHub refused git's SSH key for an organization with \(SSOText.phrase), \(stoppedPulling). Authorize the key for it on github.com under Settings, SSH and GPG keys, Configure SSO, then press Check again."
    static let refusedOverHTTPS = "GitHub refused git's login, \(stoppedPulling). This makes git use gh's login:"


    let message: String
    let command: String?
    let offersSetup: Bool
    let syncStopped: Bool
    // A button to the place that fixes a folder problem.
    var action: ProblemAction?
    // Not a failure: shown without alarm, and the sync tries again by itself.
    var isQuiet = false
    // The network is down, as opposed to GitHub not answering.
    var isOffline = false
    // GitHub hasn't answered through the quick retries.
    var isReachFailure = false

    // Setup's cloning step says what wasn't cloned rather than what wasn't pulled.
    var forCloning: AccessGuidance {
        AccessGuidance(
            message: message.replacingOccurrences(of: Self.stoppedPulling, with: Self.stoppedCloning)
                .replacingOccurrences(of: Self.thenSync, with: Self.thenTryAgain),
            command: command, offersSetup: offersSetup, syncStopped: syncStopped, action: action, isQuiet: isQuiet, isOffline: isOffline,
            isReachFailure: isReachFailure
        )
    }

    // With one folder, it's named: "~/Code is missing, so nothing was pulled."
    static func folderMissing(count: Int, folder: String? = nil) -> String {
        if count > 1 { return "Your repos folders are missing. Choose them again in Settings." }
        guard let folder else { return "Your repos folder is missing. Choose it again in Settings." }
        return "\(RepoPaths.normalized(folder).abbreviatingHome) is missing, \(stoppedPulling). Choose it again in Settings."
    }

    // One folder that can't be read, or several, with how to allow it.
    static func unreadable(_ folders: [String]) -> String {
        folders.count == 1 ? OrganizationRows.unreadableFolder(folders[0]) : OrganizationRows.unreadable(Self.folders(folders.count))
    }

    static func folders(_ count: Int) -> String {
        "\(count) folders"
    }

    // `unreadable` are configured folders that are there but can't be read; when none of the folders can be read, how to allow them is said.
    // `reachability` says what unreachable access means: offline, retrying quietly, or failing after the retries.
    // `isHeld` means scheduled syncs are waiting, so no retry is minutes away; `isPaused` is the person's own pause.
    static func make(
        folderMissing: Bool, folderCount: Int = 1, folder: String? = nil, unreadable: [String] = [], access: AccessState, problem: SetupItem?,
        overHTTPS: Bool, reachability: Reachability = .offline, isHeld: Bool = false, isPaused: Bool = false
    ) -> AccessGuidance? {
        if folderMissing {
            let message = unreadable.isEmpty ? Self.folderMissing(count: folderCount, folder: folder) : Self.unreadable(unreadable)
            return AccessGuidance(
                message: message, command: nil, offersSetup: false, syncStopped: true, action: unreadable.isEmpty ? .openSettings : .openPrivacy
            )
        }
        if problem == .git {
            return AccessGuidance(message: SetupItem.git.panelMessage(syncStopped: true), command: nil, offersSetup: true, syncStopped: true)
        }
        switch access {
        case .unreachable:
            switch reachability {
            case .offline, .reachable:
                return AccessGuidance(message: isPaused ? offlinePaused : offline, command: nil, offersSetup: false, syncStopped: true, isQuiet: true, isOffline: true)
            case .retrying:
                return AccessGuidance(message: isHeld ? unreachableHeld : unreachableRetrying, command: nil, offersSetup: false, syncStopped: true, isQuiet: true)
            case .failing:
                return AccessGuidance(
                    message: unreachableFailing, command: overHTTPS ? nil : sshCheckCommand, offersSetup: false, syncStopped: true, isReachFailure: true
                )
            }
        case .refused(let detail):
            if let problem {
                return AccessGuidance(message: problem.panelMessage(syncStopped: true), command: problem.command, offersSetup: true, syncStopped: true)
            }
            return refusedByGit(detail: detail, overHTTPS: overHTTPS, keyMessage: refusedKey, singleSignOnKeyMessage: refusedSingleSignOnKey)
        case .working, .unknown:
            guard let problem else { return nil }
            return AccessGuidance(message: problem.panelMessage(syncStopped: false), command: problem.command, offersSetup: true, syncStopped: false)
        }
    }

    // The key sentence only when git said the key was refused, the gh login fix only for a login git was asked for; otherwise what git said.
    private static func refusedByGit(detail: String, overHTTPS: Bool, keyMessage: String, singleSignOnKeyMessage: String) -> AccessGuidance {
        switch RefusalKind.of(detail) {
        case .key:
            return AccessGuidance(message: keyMessage, command: sshCheckCommand, offersSetup: false, syncStopped: true)
        case .singleSignOn where !overHTTPS:
            return AccessGuidance(message: singleSignOnKeyMessage, command: nil, offersSetup: false, syncStopped: true)
        case .singleSignOn:
            return AccessGuidance(message: refusedSingleSignOn, command: OrganizationRows.ssoCommand, offersSetup: false, syncStopped: true)
        // A login git saved earlier, for example in the keychain, can outlive the GitHub token behind it.
        case .login where overHTTPS:
            return AccessGuidance(message: refusedOverHTTPS, command: SetupItem.gitLogin.command, offersSetup: false, syncStopped: true)
        case .login, .other:
            return AccessGuidance(message: "\(refusedRequest) \(detail)", command: nil, offersSetup: false, syncStopped: true)
        }
    }

    // Under Settings' access row; the account row above says what to do about gh, so this only speaks for git's own login.
    static func settingsNote(access: AccessState, setupProblem: SetupItem?, overHTTPS: Bool) -> AccessGuidance? {
        guard setupProblem == nil, case .refused(let detail) = access else { return nil }
        return refusedByGit(detail: detail, overHTTPS: overHTTPS, keyMessage: refusedKeyInSettings, singleSignOnKeyMessage: refusedSingleSignOnKeyInSettings)
    }

    // One line each for the menu when only part of what's configured isn't syncing; the rows in Settings say why.
    // Not a problem to fix right away, so it's shown without alarm.
    static func goneNotice(_ owners: [String]) -> String? {
        guard let owner = owners.first else { return nil }
        return owners.count == 1
            ? "GitHub can't find \(owner) anymore. If it was renamed, turn on its new name in Settings."
            : "GitHub can't find \(owners.count) organizations anymore. If they were renamed, turn on their new names in Settings."
    }

    // The short reason an organization isn't syncing, in the owner's name; `problem` nil when it isn't known.
    static func orgNotice(_ org: String, problem: OrgProblem?) -> String {
        "\(orgHeadline(org, problem: problem))."
    }

    static func orgHeadline(_ org: String, problem: OrgProblem?) -> String {
        switch problem {
        case .ssoRequired?: return "\(org) needs \(SSOText.phrase) approval"
        case .accessRefused?: return "GitHub refused access to \(org)"
        case .unreachable?, nil: return "There's a problem with \(org)"
        }
    }

    // `unreadable` are the folders among `missingFolders` that are there but can't be read.
    // `problems` are keyed by owner, for the reason when one organization is troubled.
    static func noticeItems(
        troubledOrgs: [String], missingFolders: [String], unreadable: [String] = [], problems: [String: OrgProblem] = [:]
    ) -> [MenuNotice] {
        var items: [MenuNotice] = []
        if let org = troubledOrgs.first {
            let headline = troubledOrgs.count == 1 ? orgHeadline(org, problem: problems[org]) : "There's a problem with \(troubledOrgs.count) organizations"
            items.append(MenuNotice(message: "\(headline).", action: .openSettings))
        }
        let missing = missingFolders.filter { !RepoPaths.contains(unreadable, $0) }
        if let folder = missing.first {
            let one = missing.count == 1
            let headline = one ? "\(RepoPaths.normalized(folder).abbreviatingHome) is missing" : "\(missing.count) folders are missing"
            let message = one
                ? "\(headline), so its repos aren't syncing. Choose it again in Settings."
                : "\(headline), so their repos aren't syncing. Choose them again in Settings."
            items.append(MenuNotice(message: message, action: .openSettings))
        }
        if !unreadable.isEmpty {
            items.append(MenuNotice(message: Self.unreadable(unreadable), action: .openPrivacy))
        }
        return items
    }

    static func notices(troubledOrgs: [String], missingFolders: [String], unreadable: [String] = [], problems: [String: OrgProblem] = [:]) -> [String] {
        noticeItems(troubledOrgs: troubledOrgs, missingFolders: missingFolders, unreadable: unreadable, problems: problems).map(\.message)
    }
}

// What setup's cloning step says when the first sync stopped before cloning anything: the menu's message and command in setup's words,
// then Try again. "Fix this" only when there's something on this Mac to fix.
struct CloningStopCopy: Equatable {
    static let tryAgain = "Try again"
    static let fixBody = "Nothing was cloned. Fix this, then press Try again."
    static let offlineBody = "Nothing was cloned yet. Press Try again once you're online."
    static let retryBody = "Nothing was cloned yet. Press Try again to retry now."
    static let reachFailureBody = "Nothing was cloned yet. Press Try again once GitHub can be reached."
    static let waitBody = "Nothing was cloned yet. Wait a minute, then press Try again."

    let headline: String
    let command: String?
    let body: String
    // The quiet states read like the menu's grey boxes, without a warning mark.
    let showsMark: Bool

    // `nextStep` is what to do when the access guidance doesn't say, like approving single sign-on.
    init(problem: String, guidance: AccessGuidance?, nextStep: String? = nil) {
        let cloning = guidance?.forCloning
        headline = cloning?.message ?? problem
        command = cloning?.command
        showsMark = guidance?.isQuiet != true
        if let nextStep {
            body = nextStep
            return
        }
        switch (guidance?.isOffline, guidance?.isQuiet) {
        case (true?, _): body = Self.offlineBody
        case (_, true?): body = Self.retryBody
        case _ where guidance?.isReachFailure == true: body = Self.reachFailureBody
        case (_, false?): body = Self.fixBody
        default: body = Self.waitBody
        }
    }
}

// What a first run says when GitHub answered but listed no organization's repos, and the step to take.
enum ListingStopCopy {
    struct Copy: Equatable {
        let problem: String
        let nextStep: String?
    }

    static let singleSignOnStep = "Nothing was cloned yet. Sign in through the organization's \(SSOText.phrase) on github.com, run gh auth refresh -h github.com, then press Try again."

    static func make(owners: [String], problems: [OrgProblem]) -> Copy {
        let who = owners.count == 1 ? owners[0] : organizations(owners.count)
        let singleSignOn = !problems.isEmpty && problems.allSatisfy { if case .ssoRequired = $0 { return true } else { return false } }
        if singleSignOn {
            return Copy(problem: needsApproval(who, isOne: owners.count == 1), nextStep: singleSignOnStep)
        }
        let reason = problems.lazy.compactMap { problem -> String? in
            if case .accessRefused(let description) = problem { return description }
            return nil
        }.first
        return Copy(problem: notListed(who, detail: reason), nextStep: nil)
    }

    static func organizations(_ count: Int) -> String {
        "\(count) organizations"
    }

    static func needsApproval(_ who: String, isOne: Bool) -> String {
        "GitHub hides \(who)\(isOne ? "'s" : "'") repos until gh's login is approved for \(isOne ? "its" : "their") \(SSOText.phrase)."
    }

    static func notListed(_ who: String, detail: String?) -> String {
        "GitHub didn't list the repos for \(who)\(detail.map { " (\($0))" } ?? "")."
    }
}
