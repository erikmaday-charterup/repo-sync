import Foundation

// Takes every name, path, link and address out of text that will be read in public.
struct Redactor {
    // Square brackets, since GitHub drops a word in angle brackets as an unknown tag.
    static let name = "[name]"
    static let path = "[path]"
    static let link = "[link]"
    static let account = "[account]"
    private static let plainBranches: Set<String> = ["main", "master"]
    private static let longestNumber = 5
    private static let space: Character = " "
    // Finding hundreds of names takes time that grows with the square of a word's length.
    static let longestText = 500

    private let repos: [String: String]
    private let organizations: [String: String]
    private let branches: [String: String]
    private let account: String?
    private let known: [String: String]
    private let knownNames: NSRegularExpression?
    private let spacedNames: [String]

    // Numbers follow the order given, so the caller picks one that says nothing about the names.
    init(repos: [String], organizations: [String], branches: [String], account: String?) {
        self.repos = Self.numbered(repos, "repo")
        self.organizations = Self.numbered(organizations, "organization")
        self.branches = Self.numbered(branches.filter { !Self.isPlain($0) }, "branch")
        self.account = account?.lowercased()
        let login = account.map { [$0.lowercased(): Self.account] } ?? [:]
        // Git doesn't say whether it means the repo or the organization when both have one name.
        known = [self.repos, self.organizations, self.branches]
            .reduce([:]) { $0.merging($1) { _, _ in Self.name } }
            .merging(login) { _, login in login }
            .filter { !$0.key.isEmpty && !Self.isPlain($0.key) }
        knownNames = Self.pattern(for: known.keys.sorted { $0.count > $1.count })
        spacedNames = known.keys.filter { $0.contains(Self.space) }
    }

    // Git and GitHub's own words with everything else cleaned away; nil when none of them is left.
    // A repo called "access" doesn't change "unable to access", since a label there would say what the repo is called.
    func gitText(_ text: String) -> String? {
        // On one line, so no line of the report starts with a placeholder and a colon, which Markdown would hide.
        let line = text.split(whereSeparator: \.isWhitespace).joined(separator: String(Self.space))
        let kept = shortened(line)
        let masked = Self.replacing(pieces(kept.text, isCut: kept.isCut), Pattern.word) { Self.stays($0) ? nil : Self.name }
        let keepsAWord = masked.contains { piece in
            if case .text(let text) = piece { return !GitWords.all.isDisjoint(with: Self.words(in: text)) }
            return false
        }
        return keepsAWord ? Self.joined(Self.mergingNames(masked)) : nil
    }

    // Cut at a space, and never inside a name that has one. Nothing is left when the first word alone is too long.
    private func shortened(_ line: String) -> (text: String, isCut: Bool) {
        let limit = line.unicodeScalars.index(line.startIndex, offsetBy: Self.longestText, limitedBy: line.endIndex)
        guard let limit, limit < line.endIndex else { return (line, false) }
        var end = line[...limit].lastIndex(of: Self.space)
        while let cut = end, let name = startOfSpacedName(around: cut, in: line) { end = line[..<name].lastIndex(of: Self.space) }
        return (end.map { String(line[..<$0]) } ?? "", true)
    }

    private func startOfSpacedName(around cut: String.Index, in line: String) -> String.Index? {
        for name in spacedNames {
            for space in name.indices where name[space] == Self.space {
                guard line[cut...].range(of: name[space...], options: [.caseInsensitive, .anchored]) != nil,
                      let start = line[..<cut].range(of: name[..<space], options: [.caseInsensitive, .anchored, .backwards])?.lowerBound else { continue }
                return start
            }
        }
        return nil
    }

    func repo(_ name: String) -> String {
        repos[name.lowercased()] ?? Self.name
    }

    func organization(_ name: String) -> String {
        organizations[name.lowercased()] ?? Self.name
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

    private static func stays(_ word: String) -> Bool {
        GitWords.all.contains(word.lowercased()) || isPlain(word) || isShortNumber(word)
    }

    // A line, milliseconds or an HTTP status; seven digits or more can be a commit.
    private static func isShortNumber(_ word: String) -> Bool {
        word.count <= longestNumber && word.allSatisfy { $0.isASCII && $0.isNumber }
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
        private static let pathStart = #"(?<![\p{L}\p{N}_.-])[/~]"#
        private static let beforePunctuation = #"(?=[:,.;)]*(?:\s|$))"#

        // An opening quote that never closes hides the rest of the text.
        static let quoted = make([
            "\(notInWord)'.*?(?:'\(endsWord)|$)", #""(?:\\.|[^"\\])*(?:"|\\?$)"#, "`[^`]*(?:`|$)", "“[^”]*(?:”|$)", "‘.*?(?:’\(endsWord)|$)"
        ])
        // Git, ssh and curl write these without quotes, so the word there is a name even when it reads like one of theirs.
        // The words before it are matched too, so a host called "ref" isn't read as the start of the next place.
        static let place = make([
            #"\bref (\S+?)"# + beforePunctuation,
            #"\bconnect to host (\S+)(?= port\b)"#,
            #"\b(?:connect to|closed by|reset by|disconnect from|disconnected from) (\S+)(?= port\b)"#,
            #"\b(?:hostname|host:?|proxy:|via|connection to|denied to|key for|key is known for) "#
                + #"(?!key verification failed|key for\b|key is known for\b|could not be found)(\S+?)"# + beforePunctuation
        ])
        static let refGroup = 1
        // What a cut can leave of a path with spaces, whose end wasn't reached, or of a host, which only the port after it gives away.
        static let open = make([
            #"\S*"# + pathStart + "[^:,;()]*$", #"(?<=\b(?:connect to|closed by|reset by|disconnect from|disconnected from)) \S+$"#
        ])
        static let link = make([#"[a-z][a-z0-9+.-]*://\S*?"# + beforePunctuation, #"\S*@\S*?"# + beforePunctuation])
        // A folder's name can hold spaces, so a path runs to the colon after it, or to its last slash.
        static let path = make([pathStart + #"(?:[^:,;()]*(?=:(?:\s|$))|(?:[^:,;()]*/)?\S*?"# + beforePunctuation + ")"])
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

    private func pieces(_ text: String, isCut: Bool) -> [Piece] {
        let unquoted = Self.replacing([.text(text)], Pattern.quoted) { _ in Self.name }
        let closed = isCut ? Self.droppingOpenEnd(unquoted) : unquoted
        let unplaced = Self.replacingPlaces(closed, Pattern.place) { [branches, account] found, group in
            if group == Pattern.refGroup { return Self.isPlain(found) ? nil : branches[found.lowercased()] ?? Self.name }
            return found.lowercased() == account ? Self.account : Self.name
        }
        let unlinked = Self.replacing(unplaced, Pattern.link) { _ in Self.link }
        let pathless = Self.replacing(unlinked, Pattern.path) { _ in Self.path }
        let unnamed = knownNames.map { pattern in
            Self.replacing(pathless, pattern) { [known] in Self.stays($0) ? nil : known[$0.lowercased()] ?? Self.name }
        } ?? pathless
        return Self.replacing(unnamed, Pattern.joinedWord) { _ in Self.name }
    }

    // An open quote needs no dropping, since its rule already hides all that follows it.
    private static func droppingOpenEnd(_ pieces: [Piece]) -> [Piece] {
        guard case .text(var text)? = pieces.last else { return pieces }
        // What's dropped can be where an earlier path ended.
        while let open = Pattern.open.firstMatch(in: text, range: range(of: text)).flatMap({ Range($0.range, in: text) }) {
            text = String(text[..<open.lowerBound])
        }
        return pieces.dropLast() + [.text(text)]
    }

    private static func replacing(_ pieces: [Piece], _ pattern: NSRegularExpression, with label: (String) -> String?) -> [Piece] {
        replacingPlaces(pieces, pattern) { found, _ in label(found) }
    }

    // Replaces the group that matched, or the whole match without one. `label` answers nil for what stays.
    private static func replacingPlaces(_ pieces: [Piece], _ pattern: NSRegularExpression, with label: (String, Int) -> String?) -> [Piece] {
        pieces.flatMap { piece -> [Piece] in
            guard case .text(let text) = piece else { return [piece] }
            var result: [Piece] = []
            var start = text.startIndex
            for match in pattern.matches(in: text, range: Self.range(of: text)) {
                let group = (1..<max(match.numberOfRanges, 1)).first { match.range(at: $0).location != NSNotFound } ?? 0
                guard let found = Range(match.range(at: group), in: text), let label = label(String(text[found]), group) else { continue }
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

    // Markdown makes a link of "](" and drops a tag or a comment. With a space after the first sign, both show as they are.
    private static let hidden = ["](": "] (", "<": "< "]

    private static func joined(_ pieces: [Piece]) -> String {
        let text = pieces.map { piece in
            switch piece {
            case .text(let text), .label(let text): return text
            }
        }.joined()
        return Self.hidden.reduce(text) { $0.replacingOccurrences(of: $1.key, with: $1.value) }
    }

    private static func range(of text: String) -> NSRange {
        NSRange(text.startIndex..., in: text)
    }
}

// The words git, ssh, curl, GitHub and macOS use in their own messages. Anything else in their text may be a name.
enum GitWords {
    private static let messages = [
        "unable to access the requested url returned error",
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
        "failed to read object failed to write failed to connect to port via after ms",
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

    static let all = Set(messages.flatMap(Redactor.words))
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
        OrgAccess.notPulled(OrgAccess.unreachableReason, named: true), OrgAccess.notPulled(OrgAccess.unreachableReason, named: false),
        CloneCoordinator.describe(GitHubError.unauthorized), CloneCoordinator.describe(GitHubError.notFound),
        CloneCoordinator.describe(GitHubError.ssoRequired(approvalURL: nil)), CloneCoordinator.describe(GitHubError.malformed)
    ]

    static func text(_ reason: String, redactor: Redactor) -> String {
        if isFixed(reason) { return reason }
        if let found = match(reason) {
            return found.sentence.make(zip(found.sentence.slots, found.parts).map { Self.label($1, in: $0, redactor: redactor) })
        }
        return redactor.gitText(reason) ?? unrecognized
    }

    static func branch(in reason: String) -> String? {
        guard !isFixed(reason), let found = match(reason), found.sentence.slots == [.branch] else { return nil }
        return found.parts.first
    }

    // A failure that isn't one repo's is filed under an organization, a folder, or the repo another one stood in the way of.
    static func subject(_ name: String, reason: String, redactor: Redactor) -> String {
        if name == OrganizationRows.otherReposLabel { return name }
        if reason == OrgAccess.missingFolderReason || reason == OrgAccess.unreadableFolderReason { return Redactor.path }
        return match(reason)?.sentence.slots.first == .repo ? redactor.repo(name) : redactor.organization(name)
    }

    private static func isFixed(_ reason: String) -> Bool {
        fixed.contains(reason) || lastNumber(in: reason).map { reason == CloneCoordinator.describe(GitHubError.http($0)) } ?? false
    }

    private static func lastNumber(in reason: String) -> Int? {
        reason.split(separator: " ").compactMap { Int($0) }.last
    }

    // MARK: Sentences with a name in them

    private enum Slot {
        case repo, organization, branch, folder, detail
    }

    private struct Sentence {
        let slots: [Slot]
        let make: ([String]) -> String
        private let pattern: NSRegularExpression?

        // Private use characters, which no name has.
        private static let markers = ["\u{E000}", "\u{E001}", "\u{E002}"]

        // The slots come in the order the sentence has them.
        init(_ slots: Slot..., make: @escaping ([String]) -> String) {
            self.slots = slots
            self.make = make
            let template = NSRegularExpression.escapedPattern(for: make(Self.markers))
            let pattern = Self.markers.reduce(template) { $0.replacingOccurrences(of: $1, with: "(.+?)") }
            self.pattern = try? NSRegularExpression(pattern: "^\(pattern)$", options: .dotMatchesLineSeparators)
        }

        func parts(of reason: String) -> [String]? {
            guard let match = pattern?.firstMatch(in: reason, range: NSRange(reason.startIndex..., in: reason)),
                  match.numberOfRanges == slots.count + 1 else { return nil }
            return (1...slots.count).compactMap { Range(match.range(at: $0), in: reason).map { String(reason[$0]) } }
        }
    }

    private static let sentences = [
        Sentence(.branch) { SyncEngine.uncommitted($0[0]) },
        Sentence(.branch) { SyncEngine.couldNotCompare($0[0]) },
        Sentence(.branch) { SyncEngine.couldNotRead($0[0]) },
        Sentence(.branch) { SyncEngine.notOnGitHub($0[0], commits: 1) },
        Sentence(.repo, .organization, .folder) { ClonePlanner.clashReason(name: $0[0], org: $0[1], path: $0[2]) },
        Sentence(.organization, .detail) { ListingStopCopy.notListed($0[0], detail: $0[1]) },
        Sentence(.organization) { ListingStopCopy.notListed($0[0], detail: nil) },
        Sentence(.organization) { ListingStopCopy.needsApproval($0[0], isOne: true) },
        Sentence(.organization) { ListingStopCopy.needsApproval($0[0], isOne: false) },
        Sentence(.folder) { OrganizationRows.unreadable($0[0]) },
        Sentence(.detail) { SyncEngine.couldNotFastForward($0[0]) },
        Sentence(.detail) { CloneCoordinator.couldNotList($0[0]) }
    ]

    private static func match(_ reason: String) -> (sentence: Sentence, parts: [String])? {
        let commits = lastNumber(in: reason).map { count in Sentence(.branch) { SyncEngine.notOnGitHub($0[0], commits: count) } }
        for sentence in sentences + [commits].compactMap({ $0 }) {
            if let parts = sentence.parts(of: reason) { return (sentence, parts) }
        }
        return nil
    }

    // Whatever stands in a name's place is a name, even one nothing else knows or one that reads like a word.
    private static func label(_ part: String, in slot: Slot, redactor: Redactor) -> String {
        switch slot {
        case .repo: return redactor.repo(part)
        case .organization: return isCount(part, ListingStopCopy.organizations) ? part : redactor.organization(part)
        case .branch: return redactor.branch(part)
        case .folder: return isCount(part, AccessGuidance.folders) ? part : Redactor.path
        case .detail: return text(part, redactor: redactor)
        }
    }

    // "3 organizations" stands where one name would, and no name has a space.
    private static func isCount(_ part: String, _ words: (Int) -> String) -> Bool {
        lastNumber(in: part).map { words($0) == part } ?? false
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
        let subject = DiagnosticsReason.subject(problem.name, reason: problem.reason, redactor: redactor)
        return "\(subject), failed: \(DiagnosticsReason.text(problem.reason, redactor: redactor))"
    }

    private static func onOff(_ on: Bool) -> String {
        on ? "On" : "Off"
    }
}
