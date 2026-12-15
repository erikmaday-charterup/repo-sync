import XCTest
@testable import RepoSync

final class RedactorTests: XCTestCase {
    private let redactor = Redactor(
        repos: ["acme-web", "web-app", "web", "api", "path"], organizations: ["acme"], branches: ["fix/rate-limits", "main", "master", "develop"],
        account: "sam"
    )

    func testANameAlwaysGetsTheSameNumber() {
        XCTAssertEqual(redactor.clean("api then ACME-WEB then Api"), "repo 4 then repo 1 then repo 4")
        XCTAssertEqual(redactor.repo("API"), "repo 4")
        XCTAssertEqual(redactor.clean("Acme on fix/rate-limits by sam"), "organization 1 on branch 1 by [account]")
        XCTAssertEqual(redactor.branch("Fix/Rate-Limits"), "branch 1")
    }

    func testANameListedTwiceCountsOnce() {
        let twice = Redactor(repos: ["api", "API", "", "docs-site"], organizations: [], branches: [], account: nil)
        XCTAssertEqual(twice.repo("docs-site"), "repo 2")
    }

    func testOnlyWholeWordsAreNames() {
        XCTAssertEqual(redactor.clean("rapid"), "rapid")
        XCTAssertEqual(redactor.clean("web-app and web."), "repo 2 and repo 3.")
    }

    // "repo 4-secret" would still say "secret".
    func testAKnownNameInsideALongerOneTakesTheWholeWordWithIt() {
        XCTAssertEqual(redactor.clean("api-secret secret-api acme/secret api.secret"), "[name] [name] [name] [name]")
    }

    func testPlainSentencesStayAsTheyAre() {
        for sentence in ["Uncommitted changes on main", "Couldn't compare master with GitHub", "Your branch isn't up to date"] {
            XCTAssertEqual(redactor.clean(sentence), sentence)
        }
    }

    // A repo called "path" must not be recognisable from the words of a placeholder.
    func testPlaceholdersAreNeverReadAsNames() {
        XCTAssertEqual(redactor.clean("at /Users/sam/x path"), "at [path] repo 5")
    }

    func testARepoNamedLikeAPlaceholderIsStillFoundAndNeverRereadInsideOne() {
        let named = Redactor(repos: ["name", "path", "link", "account"], organizations: [], branches: [], account: "sam")
        XCTAssertEqual(
            named.clean("'x' /Users/sam/x https://example.com sam then name, path, link and account"),
            "[name] [path] [link] [account] then repo 1, repo 2, repo 3 and repo 4"
        )
        XCTAssertEqual(named.clean("[name] [link]"), "[repo 1] [repo 3]")
    }

    func testBracketsAlreadyInTheTextHideNothingAndLeakNothing() {
        XCTAssertEqual(redactor.clean("[rejected] feature/x -> feature/x (fetch first)"), "[rejected] [name] -> [name] (fetch first)")
        XCTAssertEqual(redactor.clean("[feature/secret] [/Users/sam/secret]"), "[name] [[path]")
    }

    // "](" would make a link of what follows.
    func testAPlaceholderIsNeverTheTextOfALink() {
        XCTAssertEqual(redactor.clean("'secret'(denied) [rejected](denied)"), "[name] (denied) [rejected] (denied)")
    }

    func testQuotedPartsGo() {
        XCTAssertEqual(redactor.clean("couldn't find 'it's secret' here"), "couldn't find [name] here")
        XCTAssertEqual(redactor.clean("“secret” isn't \"secret two\" or `secret`"), "[name] isn't [name] or [name]")
        XCTAssertEqual(redactor.clean("cut short 'secret and more"), "cut short [name]")
    }

    func testUnknownNamesInGitTextAreRemoved() {
        let texts = [
            "fatal: unable to access 'https://github.com/acme/secret.git/'",
            "git@github.com:acme/secret.git: denied",
            "/Users/sam/Code/secret",
            "sam@example.com",
            "feature/secret",
            "ssh://git@github.com/acme/secret.git",
            "https://sam:secret@github.com/acme/secret",
            "work:acme/secret.git",
            "~/Code/secret",
            "C:\\Users\\sam\\secret",
            "%2FUsers%2Fsam%2Fsecret",
            "secret.acme.example.com",
            "stash@{0} secret/sam"
        ]
        let unaware = Redactor(repos: [], organizations: [], branches: [], account: nil)
        for text in texts {
            for cleaned in [redactor.clean(text), unaware.clean(text)] {
                for name in ["secret", "acme", "sam", "example.com"] {
                    XCTAssertFalse(cleaned.lowercased().contains(name), "\(text) became \(cleaned)")
                }
            }
        }
        XCTAssertEqual(unaware.clean("git@github.com:acme/secret.git: denied"), "[link]: denied")
        XCTAssertEqual(unaware.clean("connect to 10.20.30.40 or fe80::1"), "connect to [name] or [name]")
    }
}

final class DiagnosticsReasonTests: XCTestCase {
    private let redactor = Redactor(
        repos: ["acme-web", "changes", "git", "access"], organizations: ["acme", "github"], branches: ["fix/rate-limits"], account: "sam"
    )

    private func text(_ reason: String) -> String {
        DiagnosticsReason.text(reason, redactor: redactor)
    }

    func testTheAppsOwnSentencesKeepTheirWords() {
        for reason in [
            SyncEngine.unreachableReason, SyncEngine.repoNotFoundReason, OrgAccess.refusedReason, OrgAccess.missingFolderReason,
            Cloner.timedOutReason, AppModel.StopReason.loginRejected, SyncEngine.uncommitted("main")
        ] {
            XCTAssertEqual(text(reason), reason)
        }
        XCTAssertEqual(text(SyncEngine.uncommitted("fix/rate-limits")), "Uncommitted changes on branch 1")
        XCTAssertEqual(text(SyncEngine.notOnGitHub("fix/rate-limits", commits: 12)), "branch 1 has 12 commits not on GitHub")
        XCTAssertEqual(text(SyncEngine.notOnGitHub("master", commits: 1)), "master has a commit not on GitHub")
        XCTAssertEqual(text(SyncEngine.notOnGitHub("2026", commits: 1)), "[name] has a commit not on GitHub")
    }

    // Renamed or deleted since, so nothing knows them, and some read like ordinary words.
    func testABranchNothingKnowsIsNotShown() {
        for branch in ["secret", "commit", "feature/secret", "has 3 commits"] {
            XCTAssertEqual(text(SyncEngine.couldNotCompare(branch)), "Couldn't compare [name] with GitHub")
            XCTAssertEqual(text(SyncEngine.couldNotRead(branch)), "Couldn't read [name]")
            XCTAssertEqual(text(SyncEngine.notOnGitHub(branch, commits: 3)), "[name] has 3 commits not on GitHub")
        }
    }

    func testTheBranchInAReasonIsFound() {
        XCTAssertEqual(DiagnosticsReason.branch(in: SyncEngine.uncommitted("feature/login-form")), "feature/login-form")
        XCTAssertEqual(DiagnosticsReason.branch(in: SyncEngine.notOnGitHub("develop", commits: 2)), "develop")
        XCTAssertNil(DiagnosticsReason.branch(in: SyncEngine.unreachableReason))
    }

    func testGitsOwnWordsStayAndEverythingElseGoes() {
        let cases = [
            "cannot lock ref 'refs/remotes/origin/feature/secret': Unable to create '/Users/sam/My Code/secret/.git/refs/x.lock': File exists.":
                "cannot lock ref [name]: Unable to create [name]: File exists.",
            "ssh: Could not resolve hostname secret: nodename nor servname provided, or not known":
                "ssh: Could not resolve hostname [name]: nodename nor servname provided, or not known",
            "couldn't find remote ref secret": "couldn't find remote ref [name]",
            "couldn't find remote ref fix/rate-limits": "couldn't find remote ref branch 1",
            "connect to host proxy port 22: Connection refused": "connect to host [name] port 22: Connection refused",
            "unable to access 'https://github.com/acme/secret.git/': Could not resolve host: proxy":
                "unable to access [name]: Could not resolve host: [name]",
            "'../secret' does not appear to be a git repository": "[name] does not appear to be a git repository",
            "Couldn't fast-forward: Your local changes to the following files would be overwritten by merge:":
                "Couldn't fast-forward: Your local changes to the following files would be overwritten by merge:",
            "Couldn't list repos: GitHub answered 502": "Couldn't list repos: GitHub answered 502",
            "unable to read askpass response from secret tool of Sam": "unable to read askpass [name] from [name] of [account]",
            "You don’t have permission to save the file “secret” in the folder “Code”.":
                "You don’t have permission to save the file [name] in the folder [name]."
        ]
        for (reason, expected) in cases { XCTAssertEqual(text(reason), expected) }
    }

    // "unable to repo 4" would say that repo 4 is called "access".
    func testANameThatIsAGitWordIsNotGivenAwayByItsLabel() {
        XCTAssertEqual(text("unable to access acme-web changes"), "unable to access repo 1 changes")
        XCTAssertEqual(text("couldn't find remote ref access"), "couldn't find remote ref [name]")
    }

    func testBracketsInGitTextComeOutSafe() {
        XCTAssertEqual(
            text("! [rejected] feature/x -> feature/x (fetch first)"), "! [rejected] [name] -> [name] (fetch first)"
        )
        XCTAssertEqual(text("error [secret](secret) 'secret'(failed)"), "error [[name]] ([name]) [name] (failed)")
    }

    // A line of its own could start with a placeholder and a colon.
    func testAReasonIsAlwaysOneLine() {
        XCTAssertEqual(text("failed\n'secret': error\r\n  denied"), "failed [name]: error denied")
    }

    func testTextWithNoWordOfGitsIsOnlyDescribed() {
        for reason in ["secret", "sécrët proxy-host-7 🚀", "/Users/sam/secret", "", "acme"] {
            XCTAssertEqual(text(reason), DiagnosticsReason.unrecognized)
        }
    }

    func testGitsWordsHoldNoLikelyNames() {
        let likely = ["api", "app", "web", "docs", "core", "site", "feature", "fix", "release", "develop", "infra", "data", "service", "test"]
        XCTAssertEqual(GitWords.all.intersection(likely), [])
    }
}

final class DiagnosticsTextTests: XCTestCase {
    private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private let minute: TimeInterval = 60

    private var freshInstall: DiagnosticsFacts {
        DiagnosticsFacts(macOSVersion: "15.6.1", setup: nil)
    }

    private var working: DiagnosticsFacts {
        var facts = DiagnosticsFacts(macOSVersion: "15.6.1", setup: .ready)
        facts.appVersion = "1.3.0"
        facts.gitVersion = "2.50"
        facts.ghVersion = "2.62.0"
        facts.access = .working
        facts.networkCost = .hotspot
        facts.hold = .paused(.until(now.addingTimeInterval(45 * minute)))
        facts.opensAtLogin = true
        facts.organizations = 2
        facts.folders = 3
        facts.missingFolders = 1
        facts.tally = RepoTally(current: 9, offDefault: 2, notPulled: 1, failed: 50, waiting: 4)
        facts.excluded = 3
        facts.archived = 1
        facts.deleted = 2
        facts.failures = (1...50).map { ("repo-\($0)", .failed(reason: OrgAccess.refusedReason)) }
            + [("docs-site", .skipped(reason: SyncEngine.uncommitted("fix/rate-limits"), behind: 3))]
        return facts
    }

    private func text(_ facts: DiagnosticsFacts) -> String {
        let redactor = Redactor(
            repos: facts.failures.map(\.repo), organizations: ["acme"], branches: ["fix/rate-limits"], account: nil
        )
        return Diagnostics.text(facts, redactor: redactor, now: now)
    }

    func testTheWholeText() {
        let failures = (1...50).map { "repo \($0), failed: GitHub refused access" }.joined(separator: "\n")
        XCTAssertEqual(text(working), """
        Repo Sync diagnostics

        App: 1.3.0
        macOS: 15.6.1
        git: 2.50
        gh: 2.62.0

        Listing repos with gh: Signed in
        Pulling with git: git's login works
        Network: Connected, on a hotspot
        Low Power Mode: Off

        Schedule: Every 60 min
        Wait on hotspots: On
        Wait in Low Power Mode: On
        Waiting now: Paused, ends in 45 min
        Open at login: On
        Notify when a repo stops syncing: Off
        Notify about new versions: On

        Organizations: 2
        Folders: 3, 1 missing
        Repos: 66
        Up to date: 9
        Off the default branch: 2
        Not pulled: 1
        Failed: 50
        Not synced yet: 4
        Excluded: 3
        Archived on GitHub: 1
        Deleted from this Mac: 2

        Syncing now: No
        Last sync: Never
        Next sync: Not scheduled

        Failed or not pulled: 51
        \(failures)
        and 1 more
        """)
    }

    func testAFreshInstallHasALineForEverything() {
        let fresh = text(freshInstall)
        for line in ["App: unknown", "git: unknown", "gh: unknown", "Listing repos with gh: Not checked yet", "Pulling with git: Not checked yet",
                     "Waiting now: No", "Failed or not pulled: 0"] {
            XCTAssertTrue(fresh.components(separatedBy: "\n").contains(line), "\(line) is missing from:\n\(fresh)")
        }
        XCTAssertFalse(fresh.contains("more"))
    }

    func testEachHoldSaysWhatItIs() {
        let holds: [(SyncHold, String)] = [
            (.paused(.untilResumed), "Paused until resumed"), (.hotspot, "On a hotspot"), (.lowData, "In Low Data Mode"), (.lowPower, "In Low Power Mode")
        ]
        for (hold, expected) in holds {
            var facts = working
            facts.hold = hold
            XCTAssertTrue(text(facts).contains("\nWaiting now: \(expected)\n"))
        }
    }

    func testASyncAStopAndOtherProblemsAreCleaned() {
        var facts = working
        facts.lastSync = now.addingTimeInterval(-12 * minute)
        facts.lastSyncHow = (.schedule, "3 pulled, 1 failed")
        facts.lastStop = (now.addingTimeInterval(-2 * minute), "GitHub didn't list the repos for acme (GitHub answered 500).")
        facts.access = .refused(detail: "remote: secret policy denied access to acme/secret.git.")
        facts.failures = []
        facts.problems = [
            ("acme", "Couldn't list repos: GitHub answered 500"), ("~/secret", OrgAccess.missingFolderReason),
            (OrganizationRows.otherReposLabel, OrgAccess.notPulled(OrgAccess.refusedReason, named: false))
        ]
        let cleaned = text(facts)

        XCTAssertTrue(cleaned.contains("Last sync: 12 min ago, on schedule, 3 pulled, 1 failed\n"))
        XCTAssertTrue(cleaned.contains("Last stop: 2 min ago, GitHub didn't list the repos for organization 1 (GitHub answered 500).\n"))
        XCTAssertTrue(cleaned.contains("Pulling with git: Refused (remote: [name] denied access to [name])\n"), cleaned)
        XCTAssertTrue(cleaned.hasSuffix("""
        Other problems in the last sync: 3
        organization 1, failed: Couldn't list repos: GitHub answered 500
        [name], failed: This folder is missing, so its repos weren't pulled
        Other GitHub repos, failed: GitHub refused access, so they weren't pulled
        """), cleaned)
        XCTAssertFalse(cleaned.contains("secret"))
    }
}

// What GitHub shows for a pasted report, read with the same kind of Markdown.
final class DiagnosticsMarkdownTests: XCTestCase {
    func testNothingIsHiddenWhenPastedInAnIssue() throws {
        let raw = [
            "'secret': error", "[secret]: failed", "'secret'(failed)", "[secret](failed)", "! [rejected] feature/x -> feature/x (fetch first)",
            "unable to access 'https://github.com/acme/secret.git/': failed", "failed\n\n'secret': error", "/Users/sam/secret: denied", "sam@example.com denied"
        ]
        var facts = DiagnosticsFacts(macOSVersion: "15.6.1", setup: .ready)
        facts.failures = raw.map { ("secret", .failed(reason: $0)) }
        facts.problems = raw.map { ("~/secret", $0) } + [("~/secret", "error")]
        let redactor = Redactor(repos: [], organizations: [], branches: [], account: nil)
        let text = Diagnostics.text(facts, redactor: redactor, now: Date())

        let shown = try AttributedString(markdown: text)

        XCTAssertFalse(text.contains("secret"), text)
        let words = { (text: String) in text.components(separatedBy: .whitespacesAndNewlines).joined() }
        XCTAssertEqual(words(String(shown.characters)), words(text))
        XCTAssertTrue(shown.runs.allSatisfy { $0.link == nil && $0.imageURL == nil })
    }
}

final class GhVersionTests: XCTestCase {
    private func version(_ stdout: String, status: Int32 = 0) async -> String? {
        let gh = GhStatus(
            runGh: { arguments in
                XCTAssertEqual(arguments, ["--version"])
                return CommandResult(status: status, stdout: stdout, stderr: "", timedOut: false)
            },
            gitInstallation: { nil }, gitHasLogin: { false }
        )
        return await gh.version()
    }

    func testTheVersionIsReadFromTheFirstLine() async {
        let released = await version("gh version 2.62.0 (2026-11-14)\nhttps://github.com/cli/cli/releases/tag/v2.62.0\n")
        XCTAssertEqual(released, "2.62.0")
        let preview = await version("gh version 2.63.0-rc.1 (2026-11-20)\n")
        XCTAssertEqual(preview, "2.63.0")
    }

    func testAnythingElseIsNoVersion() async {
        for output in ["gh version sandbox\n", "gh version DEV\n", "sam's gh 2.1\n", ""] {
            let read = await version(output)
            XCTAssertNil(read, output)
        }
        let failed = await version("gh version 2.62.0\n", status: 127)
        XCTAssertNil(failed)
    }
}

@MainActor
final class CopyDiagnosticsTests: XCTestCase {
    private static let org = "plantedowner"
    private static let repo = "plantedrepo"
    private static let excluded = "plantedexcluded"
    private static let branch = "plantedbranch"
    private static let worktreeBranch = "plantedwork/tree"
    private static let worktreeFolder = "plantedworktree"
    private static let folder = "plantedfolder"
    private static let unknown = "plantedunknown"

    private var world: SandboxWorld!
    private let script = SyncScript()

    override func setUp() async throws {
        try await super.setUp()
        world = try SandboxWorld()
    }

    override func tearDown() async throws {
        await world?.cleanup()
        world = nil
        try await super.tearDown()
    }

    private static var hostName: String {
        var buffer = [CChar](repeating: 0, count: 256)
        gethostname(&buffer, buffer.count)
        return String(cString: buffer)
    }

    private func launched() async throws -> AppModel {
        for name in [Self.repo, Self.excluded] {
            try world.makeOrigin(Self.org, name)
            try world.clone(Self.org, name, into: Self.folder)
        }
        let clone = URL(fileURLWithPath: world.path("\(Self.folder)/\(Self.repo)"))
        try world.git(["switch", "-q", "-c", Self.branch], in: clone)
        try world.git(["worktree", "add", "-q", "-b", Self.worktreeBranch, world.path(Self.worktreeFolder)], in: clone)
        world.save(RepoSources(orgs: [OrgFolder(owner: Self.org, folderPath: world.path(Self.folder), enabled: true)], other: nil))
        let script = script
        return try await world.launch(syncRepo: { await script.result(for: $0) })
    }

    private func copied(from model: AppModel) async throws -> String {
        var copies: [String] = []
        await model.copyDiagnostics { copies.append($0) }.value
        XCTAssertEqual(copies.count, 1)
        return try XCTUnwrap(copies.first)
    }

    func testNoNameIsCopied() async throws {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let planted = [
            Self.org, Self.repo, Self.excluded, Self.branch, Self.worktreeBranch, Self.worktreeFolder, Self.folder, Self.unknown,
            SandboxGitHub.login, home, world.root.path, NSUserName()
        ]
        let reason = "unable to access \((planted + [Self.hostName]).joined(separator: " and "))"
        script.set { repo in repo.name == Self.repo ? .failed(reason: reason) : .skipped(reason: SyncEngine.uncommitted(Self.unknown), behind: 1) }
        let model = try await launched()
        XCTAssertEqual(model.githubLogin, SandboxGitHub.login)
        XCTAssertEqual(model.needsAttention.count, 2)

        let text = try await copied(from: model)

        for name in planted { XCTAssertFalse(text.lowercased().contains(name.lowercased()), "\(name) is in:\n\(text)") }
        // A Mac can be called just "Mac", which the report's own words hold too.
        let failure = try XCTUnwrap(text.components(separatedBy: "\n").first { $0.hasPrefix("repo 1, failed: ") })
        XCTAssertFalse(failure.lowercased().contains(Self.hostName.lowercased()), failure)
        // Names that aren't in a failure's own line are numbered in an order that differs each time the app runs.
        XCTAssertNotNil(failure.range(of: #"unable to access organization \d and repo 1 and repo 2 and branch \d and"#, options: .regularExpression), failure)
        XCTAssertTrue(text.contains("repo 2, not pulled: Uncommitted changes on branch 1, 1 behind"), text)
        XCTAssertTrue(text.contains("\ngh: unknown\n"), text)
        XCTAssertEqual(model.actionResult, Diagnostics.copied)
        XCTAssertFalse(model.actionResultFailed)
        XCTAssertEqual(model.actionHistory, [])
        let log = try String(contentsOf: model.logURL, encoding: .utf8)
        XCTAssertTrue(log.contains(Diagnostics.logLine))
        XCTAssertFalse(log.contains(Diagnostics.heading))
    }

    // Names from the folders, then ones that are only in what the app saved: deleted, archived, renamed, moved and never cloned.
    func testEveryNameTheAppKnowsIsGathered() async throws {
        let clone = URL(fileURLWithPath: world.path("\(Self.folder)/\(Self.repo)"))
        let first = try await launched()
        let stashed = "plantedstash"
        try Data("change".utf8).write(to: clone.appendingPathComponent("notes.txt"))
        try world.git(["stash", "push", "-q", "-u", "-m", BackToMainRunner.stashMarker + stashed], in: clone)
        var state = try JSONDecoder().decode(PersistedState.self, from: Data(contentsOf: first.stateURL))
        let inFolder = { (name: String) in self.world.path("\(Self.folder)/\(name)") }
        state.pendingDeletionPaths = [inFolder("planteddeleted")]
        state.knownPaths = [inFolder("plantedknown"), inFolder("plantedalias")]
        state.archivedPaths = [inFolder("plantedarchived")]
        state.githubNames = [inFolder("plantedalias"): "plantedongithub"]
        state.resolvedOwners = [
            inFolder("plantedmoved"): ResolvedOwner(owner: "plantedowner2", origin: "plantedorigin", name: "plantedrename", movedOwner: "plantednewowner")
        ]
        state.listedOwners = ["plantedlisted"]
        state.cloneHold = CloneHold(heldOwners: [Self.org], listedNames: ["plantednotcloned"])
        try JSONEncoder().encode(state).write(to: first.stateURL)
        let model = try await world.launch(syncRepo: { [script] in await script.result(for: $0) })
        await model.checkSetup()
        model.exclude(path: inFolder("plantedchosenout"))

        let names = model.diagnosticsNames()

        let missing = { (wanted: [String], found: [String]) in wanted.filter { !found.map { $0.lowercased() }.contains($0) } }
        XCTAssertEqual(missing([
            Self.repo, Self.excluded, Self.worktreeFolder, "plantedchosenout", "planteddeleted", "plantedknown", "plantedarchived", "plantedalias",
            "plantedongithub", "plantedmoved", "plantedrename", "plantednotcloned"
        ], names.repos), [])
        XCTAssertEqual(missing([
            Self.org, SandboxGitHub.login, "plantedowner2", "plantedorigin", "plantednewowner", "plantedlisted"
        ], names.organizations), [])
        XCTAssertEqual(missing([Self.branch, Self.worktreeBranch, stashed], names.branches), [])
    }

    func testTwoClicksCopyOnce() async throws {
        let model = try await launched()
        var copies = 0
        let first = model.copyDiagnostics { _ in copies += 1 }
        let second = model.copyDiagnostics { _ in copies += 1 }
        await first.value
        await second.value
        XCTAssertEqual(copies, 1)
        await model.copyDiagnostics { _ in copies += 1 }.value
        XCTAssertEqual(copies, 2)
    }

    func testItWorksOfflineAndPausedWithoutASync() async throws {
        let model = try await launched()
        world.setOffline(true)
        model.pauseSyncing(.untilResumed)
        let before = (calls: script.calls, runs: model.history.map(\.id), lastSync: model.lastSync)

        let text = try await copied(from: model)

        XCTAssertTrue(text.contains("\nNetwork: Offline\n"), text)
        XCTAssertTrue(text.contains("\nWaiting now: Paused until resumed\n"), text)
        XCTAssertTrue(text.contains("\nLast sync: Just now, on schedule, No changes\n"), text)
        XCTAssertEqual(script.calls, before.calls)
        XCTAssertEqual(model.history.map(\.id), before.runs)
        XCTAssertEqual(model.lastSync, before.lastSync)
    }

    // The action's own result shows while its lists reload, before it counts as over.
    func testARunningActionKeepsItsResultAndProgress() async throws {
        let model = try await launched()
        let gate = Gate()
        let action = model.runAction(total: 3) {
            await gate.wait()
            return ("Moved", false)
        }
        model.advanceActionProgress(done: 1, total: 3)
        _ = try await copied(from: model)
        XCTAssertTrue(model.isActing)
        XCTAssertEqual(model.actionProgress.done, 1)
        XCTAssertEqual(model.actionResult, Diagnostics.copied)

        model.showResult("Moved", failed: false)
        _ = try await copied(from: model)
        XCTAssertEqual(model.actionResult, "Moved")

        gate.open()
        await action?.value
        XCTAssertEqual(model.actionResult, "Moved")
        XCTAssertEqual(model.actionHistory.map(\.summary), ["Moved"])
    }
}
