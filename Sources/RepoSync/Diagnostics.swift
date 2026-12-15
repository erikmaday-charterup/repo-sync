import Foundation

// Takes every name, path, link and address out of text that will be read in public.
struct Redactor {
    // Square brackets, since GitHub drops a word in angle brackets as an unknown tag.
    static let name = "[name]"
    static let path = "[path]"
    static let link = "[link]"
    static let account = "[account]"
    private static let plainBranches: Set<String> = ["main", "master"]

    private let repos: [String: String]
    private let organizations: [String: String]
    private let branches: [String: String]
    private let known: [String: String]
    private let knownNames: NSRegularExpression?

    // Numbers follow the order given, so the caller picks one that says nothing about the names.
    init(repos: [String], organizations: [String], branches: [String], account: String?) {
        self.repos = Self.numbered(repos, "repo")
        self.organizations = Self.numbered(organizations, "organization")
        self.branches = Self.numbered(branches.filter { !Self.isPlain($0) }, "branch")
        let login = account.map { [$0.lowercased(): Self.account] } ?? [:]
        known = [self.repos, self.organizations, self.branches]
            .reduce(login) { $0.merging($1) { first, _ in first } }
            .filter { !$0.key.isEmpty && !Self.isPlain($0.key) }
        knownNames = Self.pattern(for: known.keys.sorted { $0.count > $1.count })
    }

    func clean(_ text: String) -> String {
        Self.joined(pieces(text))
    }

    // Git and GitHub's own words with everything else cleaned away; nil when none of them is left.
    // A repo called "access" doesn't change "unable to access", since a label there would say what the repo is called.
    func gitText(_ text: String) -> String? {
        // On one line, so no line of the report starts with a placeholder and a colon, which Markdown would hide.
        let line = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let masked = Self.replacing(pieces(line, keeping: GitWords.all), Pattern.word) { GitWords.all.contains($0.lowercased()) ? nil : Self.name }
        let keepsAWord = masked.contains { piece in
            if case .text(let text) = piece { return Pattern.word.firstMatch(in: text, range: Self.range(of: text)) != nil }
            return false
        }
        return keepsAWord ? Self.joined(Self.mergingNames(masked)) : nil
    }

    func repo(_ name: String) -> String {
        repos[name.lowercased()] ?? Self.name
    }

    func organization(_ name: String) -> String {
        organizations[name.lowercased()] ?? repo(name)
    }

    func branch(_ name: String) -> String {
        Self.isPlain(name) ? name : branches[name.lowercased()] ?? Self.name
    }

    static func words(in text: String) -> [String] {
        Pattern.word.matches(in: text, range: range(of: text)).compactMap { Range($0.range, in: text).map { text[$0].lowercased() } }
    }

    private static func isPlain(_ branch: String) -> Bool {
        plainBranches.contains(branch.lowercased())
    }

    private static func numbered(_ names: [String], _ kind: String) -> [String: String] {
        var seen = Set<String>()
        let distinct = names.map { $0.lowercased() }.filter { !$0.isEmpty && seen.insert($0).inserted }
        return Dictionary(uniqueKeysWithValues: distinct.enumerated().map { ($0.element, "\(kind) \($0.offset + 1)") })
    }

    // MARK: Rules

    // A label is never read again by a later rule, so a repo called "name" or "path" can't show itself inside one.
    private enum Piece {
        case text(String), label(String)
    }

    private enum Pattern {
        private static let wordCharacters = #"\p{L}\p{N}_"#
        private static let notInWord = "(?<![\(wordCharacters)])"
        private static let endsWord = "(?![\(wordCharacters)])"
        private static let beforePunctuation = #"(?=[:,.;)]*(?:\s|$))"#

        // An opening quote that never closes hides the rest of the text.
        static let quoted = make([
            "\(notInWord)'.*?(?:'\(endsWord)|$)", #""(?:\\.|[^"\\])*(?:"|$)"#, "`[^`]*(?:`|$)", "“[^”]*(?:”|$)", "‘.*?(?:’\(endsWord)|$)"
        ])
        // Git and ssh write these two without quotes, so the word there is a name even when it reads like one of theirs.
        static let refOrHost = make([#"(?<=\bref |\bhostname |\bhost |\bhost: )\S+?"# + beforePunctuation])
        static let link = make([#"[a-z][a-z0-9+.-]*://\S*?"# + beforePunctuation, #"\S*@\S*?"# + beforePunctuation])
        static let path = make([#"(?<![\p{L}\p{N}_.-])[/~]\S*?"# + beforePunctuation])
        // Also Windows paths, percent-encoded text, host names and IP addresses.
        static let joinedWord = make([#"\S*[/@\\%]\S*"#, #"[\p{L}\p{N}_-]+(?:[.:]+[\p{L}\p{N}_-]+)+"#])
        // Anything but ASCII punctuation counts, so a name in any script or an emoji is a word.
        static let word = make([#"[^\s\x21-\x2F\x3A-\x40\x5B-\x5E\x60\x7B-\x7E][^\s\x21-\x26\x28-\x2C\x2E\x2F\x3A-\x40\x5B-\x5E\x60\x7B-\x7E]*"#])

        // The word a name is part of is matched whole, so what's joined to it goes too.
        static func names(_ names: [String]) -> NSRegularExpression {
            let joined = wordCharacters + #".\-/@"#
            let any = names.map(NSRegularExpression.escapedPattern).joined(separator: "|")
            return make([#"\#(notInWord)(?:[\#(joined)]*[.\-/@])?(?:\#(any))(?:[.\-/@]+[\#(wordCharacters)][\#(joined)]*)?\#(endsWord)"#])
        }

        private static func make(_ alternatives: [String]) -> NSRegularExpression {
            do {
                return try NSRegularExpression(
                    pattern: alternatives.joined(separator: "|"), options: [.caseInsensitive, .dotMatchesLineSeparators]
                )
            } catch {
                preconditionFailure("Not a pattern: \(alternatives)")
            }
        }
    }

    private static func pattern(for names: [String]) -> NSRegularExpression? {
        names.isEmpty ? nil : Pattern.names(names)
    }

    private func pieces(_ text: String, keeping kept: Set<String> = []) -> [Piece] {
        let unquoted = Self.replacing([.text(text)], Pattern.quoted) { _ in Self.name }
        let unhosted = Self.replacing(unquoted, Pattern.refOrHost) { [branches] in Self.isPlain($0) ? nil : branches[$0.lowercased()] ?? Self.name }
        let unlinked = Self.replacing(unhosted, Pattern.link) { _ in Self.link }
        let pathless = Self.replacing(unlinked, Pattern.path) { _ in Self.path }
        let unnamed = knownNames.map { pattern in
            Self.replacing(pathless, pattern) { [known] found in
                let word = found.lowercased()
                return Self.isPlain(word) || kept.contains(word) ? nil : known[word] ?? Self.name
            }
        } ?? pathless
        return Self.replacing(unnamed, Pattern.joinedWord) { _ in Self.name }
    }

    // `label` answers nil for a match that stays.
    private static func replacing(_ pieces: [Piece], _ pattern: NSRegularExpression, with label: (String) -> String?) -> [Piece] {
        pieces.flatMap { piece -> [Piece] in
            guard case .text(let text) = piece else { return [piece] }
            var result: [Piece] = []
            var start = text.startIndex
            for match in pattern.matches(in: text, range: Self.range(of: text)) {
                guard let found = Range(match.range, in: text), let label = label(String(text[found])) else { continue }
                result += [.text(String(text[start..<found.lowerBound])), .label(label)]
                start = found.upperBound
            }
            return result + [.text(String(text[start...]))]
        }
    }

    // Several unknown words in a row read as one name.
    private static func mergingNames(_ pieces: [Piece]) -> [Piece] {
        pieces.reduce(into: [Piece]()) { result, piece in
            if case .label(Self.name) = piece, case .text(let between)? = result.last,
               between.allSatisfy(\.isWhitespace), case .label(Self.name)? = result.dropLast().last {
                result.removeLast()
            } else {
                result.append(piece)
            }
        }
    }

    // With a space between them, Markdown shows both brackets instead of making a link.
    private static let markdownLink = "]("
    private static let plainBrackets = "] ("

    private static func joined(_ pieces: [Piece]) -> String {
        pieces.map { piece in
            switch piece {
            case .text(let text), .label(let text): return text
            }
        }.joined().replacingOccurrences(of: markdownLink, with: plainBrackets)
    }

    private static func range(of text: String) -> NSRange {
        NSRange(text.startIndex..., in: text)
    }
}

// The words git, ssh, curl, GitHub, macOS and Repo Sync use in their own messages. Anything else in a failure may be a name.
enum GitWords {
    private static let messages = [
        "unable to access the requested url returned error 400 401 403 404 429 500 502 503 504",
        "cannot lock ref unable to create file exists is at but expected reference already exists",
        "unable to update local ref unable to resolve reference broken",
        "another git process seems to be running in this repository or the lock file may be stale",
        "could not read from remote repository please make sure you have the correct access rights and the repository exists",
        "does not appear to be a git repository not a git repository or any of the parent directories",
        "couldn't find remote ref does not point to a valid object needs merge key does not contain a section",
        "your local changes to the following files would be overwritten by merge checkout",
        "the following untracked working tree files would be overwritten by merge",
        "rejected fetch first non-fast-forward",
        "not possible to fast-forward aborting refusing to merge unrelated histories",
        "you have not concluded your merge you have unmerged files",
        "detected dubious ownership in repository at unsafe repository",
        "bad object bad revision bad config line in file invalid object corrupt loose object is empty object file",
        "index file corrupt index file smaller than expected bad signature unable to write new index file",
        "failed to read object failed to write failed to connect to port 22 443 after ms",
        "could not resolve host could not resolve hostname nodename nor servname provided or not known",
        "could not resolve proxy temporary failure in name resolution",
        "connect to host port connection timed out connection refused connection reset by peer connection closed by remote host",
        "operation timed out network is unreachable no route to host broken pipe",
        "rpc failed curl http result unexpected disconnect while reading sideband packet early eof the remote end hung up unexpectedly",
        "ssl certificate problem unable to get local issuer certificate self-signed certificate in certificate chain ssl_error_syscall",
        "host key verification failed permission denied publickey password authentication failed for",
        "could not read username could not read password terminal prompts disabled invalid username or token",
        "remote support for password authentication was removed",
        "the organization has enabled or enforced saml sso to access this repository",
        "unable to read askpass no space left on device read-only file system input/output error",
        "no such file or directory is a directory not a directory too many open files",
        "pack has bad object fetch-pack invalid index-pack output index-pack failed protocol error bad pack header",
        "external filter failed smudge filter failed command not found cannot run unable to fork",
        "fatal error warning remote ssh kex_exchange_identification",
        "timed out the operation couldn’t be completed unknown error",
        "you don’t have permission to save the file in the folder couldn’t be moved because you don’t have permission to access",
        "the file doesn’t exist couldn’t be removed couldn’t be opened an item with the same name already exists",
        "the internet connection appears to be offline the request timed out the network connection was lost",
        "a server with the specified hostname could not be found could not connect to the server"
    ]

    // Repo Sync's sentences that hold a name or end in git's own text, with nothing where the name goes.
    private static let ownSentences = [
        SyncEngine.couldNotFastForward(""),
        ClonePlanner.clashReason(name: "", org: "", folder: "/"),
        ListingStopCopy.make(owners: [""], problems: []).problem,
        ListingStopCopy.make(owners: [""], problems: [.ssoRequired(nil)]).problem,
        OrganizationRows.unreadableFolder("/"),
        CloneCoordinator.couldNotList("")
    ] + [GitHubError.unauthorized, .notFound, .ssoRequired(approvalURL: nil), .http(500), .malformed].map(CloneCoordinator.describe)

    static let all = Set((messages + ownSentences).flatMap(Redactor.words))
}

// What the report says for a stored reason, which is only text: a sentence of Repo Sync's own or a line of git's.
enum DiagnosticsReason {
    static let unrecognized = "An error Repo Sync doesn't recognize"

    private static let fixed: Set<String> = [
        SyncEngine.unreachableReason, SyncEngine.repoNotFoundReason, OrgAccess.refusedReason,
        OrgAccess.missingFolderReason, OrgAccess.unreadableFolderReason,
        Cloner.missingFolderMessage, Cloner.timedOutReason,
        AppModel.StopReason.folderMissing(count: 1), AppModel.StopReason.folderMissing(count: 2),
        AppModel.StopReason.accessFailed, AppModel.StopReason.unreachableRepeatedly, AppModel.StopReason.listingFailed,
        AppModel.StopReason.loginRejected, AppModel.StopReason.gitMissing,
        OrgAccess.notPulled(OrgAccess.refusedReason, named: true), OrgAccess.notPulled(OrgAccess.refusedReason, named: false),
        OrgAccess.notPulled(OrgAccess.unreachableReason, named: true), OrgAccess.notPulled(OrgAccess.unreachableReason, named: false)
    ]

    static func text(_ reason: String, redactor: Redactor) -> String {
        if fixed.contains(reason) { return reason }
        if let found = branchSentence(reason) { return found.sentence(redactor.branch(found.branch)) }
        return redactor.gitText(reason) ?? unrecognized
    }

    static func branch(in reason: String) -> String? {
        branchSentence(reason)?.branch
    }

    private static let placeholder = "\u{0}"

    // Whatever stands where the sentence has its branch is the branch, even one nothing else knows or one that reads like a word.
    private static func branchSentence(_ reason: String) -> (sentence: (String) -> String, branch: String)? {
        let commits = reason.split(separator: " ").compactMap { Int($0) }.last ?? 1
        let sentences: [(String) -> String] = [
            SyncEngine.uncommitted, SyncEngine.couldNotCompare, SyncEngine.couldNotRead,
            { SyncEngine.notOnGitHub($0, commits: 1) }, { SyncEngine.notOnGitHub($0, commits: commits) }
        ]
        return sentences.compactMap { sentence in
            let parts = sentence(Self.placeholder).components(separatedBy: Self.placeholder)
            guard parts.count == 2, reason.count > parts[0].count + parts[1].count, reason.hasPrefix(parts[0]), reason.hasSuffix(parts[1]) else { return nil }
            return (sentence, String(reason.dropFirst(parts[0].count).dropLast(parts[1].count)))
        }.first
    }
}

struct DiagnosticsFacts {
    var appVersion: String?
    let macOSVersion: String
    var gitVersion: String?
    var ghVersion: String?

    let setup: SetupReport?
    var access: AccessState = .unknown
    var reachability: Reachability = .reachable
    var overHTTPS = true
    var isNetworkUp = true
    var networkCost = NetworkCost.normal
    var isLowPower = false

    var intervalMinutes = 60
    var waitsOnHotspots = true
    var waitsInLowPower = true
    var hold: SyncHold?
    var opensAtLogin = false
    var notifiesFailures = false
    var notifiesUpdates = true

    var organizations = 0
    var folders = 0
    var missingFolders = 0
    var tally = RepoTally()
    var excluded = 0
    var archived = 0
    var deleted = 0

    var isSyncing = false
    var lastSync: Date?
    var lastSyncHow: (trigger: SyncTrigger, counts: String)?
    // The latest run, when it stopped before pulling anything.
    var lastStop: (date: Date, reason: String)?
    var nextSync: Date?
    var failures: [(repo: String, outcome: RepoOutcome)] = []
    // What the last sync couldn't do for a whole organization or folder.
    var problems: [(name: String, reason: String)] = []
}

enum Diagnostics {
    static let menuTitle = "Copy diagnostics"
    static let copied = "Diagnostics copied. Repo, organization and branch names are left out."
    static let heading = "Repo Sync diagnostics"
    static let logLine = "Copied diagnostics"
    static let failuresShown = 50
    private static let unknown = "unknown"
    private static let no = "No"

    static func text(_ facts: DiagnosticsFacts, redactor: Redactor, now: Date) -> String {
        let blocks = [
            [heading], versions(facts), access(facts, redactor), schedule(facts, now), counts(facts), syncs(facts, redactor, now),
            list("Failed or not pulled", facts.failures.map { Self.failure($0, redactor) }),
            facts.problems.isEmpty ? [] : list("Other problems in the last sync", facts.problems.map { Self.problem($0, redactor) })
        ]
        return blocks.filter { !$0.isEmpty }.map { $0.joined(separator: "\n") }.joined(separator: "\n\n")
    }

    private static func versions(_ facts: DiagnosticsFacts) -> [String] {
        [
            "App: \(facts.appVersion ?? unknown)", "macOS: \(facts.macOSVersion)",
            "git: \(facts.gitVersion ?? unknown)", "gh: \(facts.ghVersion ?? unknown)"
        ]
    }

    private static func access(_ facts: DiagnosticsFacts, _ redactor: Redactor) -> [String] {
        let problem = facts.setup?.firstProblem
        let listing = facts.setup == nil
            ? GitHubSettingsRows.notChecked
            : GitHubSettingsRows.listing(setupChecked: true, isChecking: false, problem: problem, login: nil).text
        let pulling = GitHubSettingsRows.pulling(
            access: facts.access, reachability: facts.reachability, overHTTPS: facts.overHTTPS, isChecking: false, problem: problem
        ).text
        return [
            "Listing repos with gh: \(listing)",
            "Pulling with git: \(pulling)\(accessDetail(facts.access).map { " (\(DiagnosticsReason.text($0, redactor: redactor)))" } ?? "")",
            "Network: \(network(facts))",
            "Low Power Mode: \(onOff(facts.isLowPower))"
        ]
    }

    private static func accessDetail(_ access: AccessState) -> String? {
        switch access {
        case .unknown, .working: return nil
        case .refused(let detail), .unreachable(let detail): return detail
        }
    }

    private static func network(_ facts: DiagnosticsFacts) -> String {
        guard facts.isNetworkUp else { return "Offline" }
        switch facts.networkCost {
        case .normal: return "Connected"
        case .hotspot: return "Connected, on a hotspot"
        case .lowData: return "Connected, in Low Data Mode"
        }
    }

    private static func schedule(_ facts: DiagnosticsFacts, _ now: Date) -> [String] {
        [
            "Schedule: Every \(facts.intervalMinutes) min",
            "\(SyncHoldCopy.hotspotSwitch): \(onOff(facts.waitsOnHotspots))",
            "\(SyncHoldCopy.lowPowerSwitch): \(onOff(facts.waitsInLowPower))",
            "Waiting now: \(facts.hold.map { Self.hold($0, now) } ?? no)",
            "\(LoginItemCopy.title): \(onOff(facts.opensAtLogin))",
            "\(AppSettingsCopy.notify): \(onOff(facts.notifiesFailures))",
            "\(AppSettingsCopy.notifyUpdates): \(onOff(facts.notifiesUpdates))"
        ]
    }

    private static func hold(_ hold: SyncHold, _ now: Date) -> String {
        switch hold {
        case .paused(.until(let end)): return "Paused, ends \(RelativeTime.until(end, now: now))"
        case .paused(.untilResumed): return "Paused until resumed"
        case .hotspot: return "On a hotspot"
        case .lowData: return "In Low Data Mode"
        case .lowPower: return "In Low Power Mode"
        }
    }

    private static func counts(_ facts: DiagnosticsFacts) -> [String] {
        [
            "Organizations: \(facts.organizations)",
            "Folders: \(facts.folders)\(facts.missingFolders > 0 ? ", \(facts.missingFolders) missing" : "")",
            "Repos: \(facts.tally.total)",
            "Up to date: \(facts.tally.current)",
            "Off the default branch: \(facts.tally.offDefault)",
            "Not pulled: \(facts.tally.notPulled)",
            "Failed: \(facts.tally.failed)",
            "Not synced yet: \(facts.tally.waiting)",
            "Excluded: \(facts.excluded)",
            "Archived on GitHub: \(facts.archived)",
            "Deleted from this Mac: \(facts.deleted)"
        ]
    }

    private static func syncs(_ facts: DiagnosticsFacts, _ redactor: Redactor, _ now: Date) -> [String] {
        let how = facts.lastSyncHow.map { ", \($0.trigger == .schedule ? "on schedule" : "by hand"), \($0.counts)" } ?? ""
        let stop = facts.lastStop.map { "Last stop: \(RelativeTime.ago($0.date, now: now)), \(DiagnosticsReason.text($0.reason, redactor: redactor))" }
        return [
            "Syncing now: \(facts.isSyncing ? "Yes" : no)",
            "Last sync: \(RelativeTime.ago(facts.lastSync, now: now))\(how)",
            stop,
            "Next sync: \(RelativeTime.until(facts.nextSync, now: now))"
        ].compactMap { $0 }
    }

    private static func list(_ title: String, _ lines: [String]) -> [String] {
        let hidden = lines.count - failuresShown
        return ["\(title): \(lines.count)"] + lines.prefix(failuresShown) + (hidden > 0 ? ["and \(hidden) more"] : [])
    }

    private static func failure(_ failure: (repo: String, outcome: RepoOutcome), _ redactor: Redactor) -> String {
        let repo = redactor.repo(failure.repo)
        switch failure.outcome {
        case .failed(let reason): return "\(repo), failed: \(DiagnosticsReason.text(reason, redactor: redactor))"
        case .skipped(let reason, let behind):
            return "\(repo), not pulled: \(DiagnosticsReason.text(reason, redactor: redactor))\(behind > 0 ? ", \(behind) behind" : "")"
        case .current, .pulled: return repo
        }
    }

    private static func problem(_ problem: (name: String, reason: String), _ redactor: Redactor) -> String {
        let isOtherRepos = problem.name == OrganizationRows.otherReposLabel
        let name = isOtherRepos ? problem.name : redactor.organization(problem.name)
        return "\(name), failed: \(DiagnosticsReason.text(problem.reason, redactor: redactor))"
    }

    private static func onOff(_ on: Bool) -> String {
        on ? "On" : "Off"
    }
}
