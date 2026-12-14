import XCTest
@testable import RepoSync

@MainActor
private final class StepHarness {
    nonisolated static let codeFolder = URL(fileURLWithPath: "/Users/someone/Code")
    nonisolated static let otherFolder = URL(fileURLWithPath: "/Users/someone/Other")

    var folders = [codeFolder.path]
    var targets = [OrgFolder(owner: "test-org", folderPath: codeFolder.path, enabled: true)]
    var known: Set<String>?
    var exclusions: Set<String> = []
    var pending: [String] = []
    var existingFolders: Set<URL> = [codeFolder]
    var entries: Set<String> = []
    var entriesByFolder: [URL: Set<String>] = [:]
    var localRepos: [RepoRef] = []
    var lastSeen: Set<String> = []

    var orgs = ["test-org"]
    var syncedRepos = [RepoRef(name: "here", url: codeFolder.appendingPathComponent("here"), owner: "test-org", folder: codeFolder.path)]
    var accessByOwner: [String: AccessState] = [:]
    var checkedRepos: [String] = []
    var accessChecks: Int { checkedRepos.count }

    var token: String? = "gho_from_gh"
    var tokenReads = 0
    var loginRejections = 0
    var coordinatorTokens: [String] = []

    var orgRepos: [GitHubRepo] = []
    var listError: GitHubError?
    var listErrors: [String: GitHubError] = [:]
    var whileListing: () -> Void = {}
    var listedOrgs: [String] = []
    var cloned: [String] = []
    var clonedInto: [String] = []
    var logs: [String] = []

    var step: CloneStep {
        CloneStep(
            settings: { [unowned self] in
                CloneStepSettings(
                    folders: folders, orgs: orgs, targets: targets, known: known, exclusions: exclusions, pending: pending, resolvedOwners: [:],
                    lastSeen: lastSeen
                )
            },
            folderExists: { [unowned self] in existingFolders.contains($0) },
            folderEntries: { [unowned self] in entriesByFolder[$0] ?? entries },
            localRepos: { [unowned self] in localRepos },
            syncedRepos: { [unowned self] in syncedRepos },
            checkAccess: { [unowned self] repo in
                checkedRepos.append(repo.name)
                return accessByOwner[repo.owner] ?? .working
            },
            readToken: { [unowned self] in
                tokenReads += 1
                return token
            },
            loginRejected: { [unowned self] in loginRejections += 1 },
            makeCoordinator: { [unowned self] token in
                coordinatorTokens.append(token)
                return CloneCoordinator(
                    listRepos: { org in
                        self.listedOrgs.append(org)
                        self.whileListing()
                        if let error = self.listError ?? self.listErrors[org] { throw error }
                        return self.orgRepos.filter { $0.owner.caseInsensitiveCompare(org) == .orderedSame }
                    },
                    clone: { repo, folder in
                        self.cloned.append(repo.name)
                        self.clonedInto.append(folder.appendingPathComponent(repo.name).path)
                        return .cloned
                    }
                )
            },
            log: { [unowned self] in logs.append($0) }
        )
    }

    func repo(_ name: String, owner: String = "test-org") -> GitHubRepo {
        GitHubRepo(name: name, cloneURL: URL(string: "https://github.com/\(owner)/\(name).git")!, sizeKB: 1, archived: false, owner: owner)
    }

    func path(_ name: String, in folder: URL = codeFolder) -> String {
        folder.appendingPathComponent(name).path
    }

    func local(_ name: String, owner: String, in folder: URL = codeFolder) -> RepoRef {
        RepoRef(name: name, url: folder.appendingPathComponent(name), owner: owner, folder: folder.path)
    }

    func useTwoOrgs() {
        orgs = ["eng", "revops"]
        targets = [
            OrgFolder(owner: "eng", folderPath: StepHarness.codeFolder.path, enabled: true),
            OrgFolder(owner: "revops", folderPath: StepHarness.otherFolder.path, enabled: true)
        ]
        existingFolders = [StepHarness.codeFolder, StepHarness.otherFolder]
        entriesByFolder = [StepHarness.codeFolder: ["api"], StepHarness.otherFolder: ["ops"]]
        syncedRepos = [local("api", owner: "eng"), local("ops", owner: "revops", in: StepHarness.otherFolder)]
        localRepos = syncedRepos
        orgRepos = [repo("api", owner: "eng"), repo("web", owner: "eng"), repo("ops", owner: "revops"), repo("crm", owner: "revops")]
    }

    func report() async throws -> AccessReport {
        let preflight = await step.preflight()
        guard case .checked(let report) = preflight else {
            XCTFail("expected a checked preflight, got \(preflight)")
            throw CancellationError()
        }
        return report
    }
}

@MainActor
final class CloneStepTests: XCTestCase {
    private var harness: StepHarness!

    override func setUp() {
        harness = StepHarness()
    }

    // MARK: Missing folder

    func testMissingFolderStopsTheRunBeforeCheckingAccess() async {
        harness.existingFolders = []

        let preflight = await harness.step.preflight()

        XCTAssertEqual(preflight, .folderMissing)
        XCTAssertEqual(harness.accessChecks, 0)
    }

    func testOneMissingFolderDoesNotStopTheOthers() async throws {
        harness.useTwoOrgs()
        harness.folders = [StepHarness.codeFolder.path, StepHarness.otherFolder.path]
        harness.existingFolders = [StepHarness.otherFolder]

        let report = try await harness.report()

        XCTAssertEqual(report.checks.map(\.group), ["eng", "revops"])
    }

    func testNoConfiguredFolderIsAMissingFolder() async {
        harness.folders = []

        let preflight = await harness.step.preflight()

        XCTAssertEqual(preflight, .folderMissing)
    }

    func testMissingFolderClonesNothingAndReportsNoDeletions() async {
        harness.existingFolders = []
        harness.known = [harness.path("a"), harness.path("b")]
        harness.orgRepos = [harness.repo("a"), harness.repo("b"), harness.repo("c")]

        let run = await harness.step.cloneNewRepos()

        XCTAssertNil(run)
        XCTAssertEqual(harness.listedOrgs, [])
        XCTAssertEqual(harness.cloned, [])
    }

    func testFolderWithNoReposHasNothingToCheck() async {
        harness.syncedRepos = []

        let preflight = await harness.step.preflight()

        XCTAssertEqual(preflight, .nothingToCheck)
    }

    // MARK: Access

    func testWorkingAccessIsReported() async throws {
        let report = try await harness.report()

        XCTAssertEqual(report.overall, .working)
        XCTAssertEqual(harness.tokenReads, 0)
    }

    func testRefusedAccessIsReportedAsIsWithoutTouchingGitsLogin() async throws {
        harness.accessByOwner = ["test-org": .refused(detail: "Authentication failed")]

        let report = try await harness.report()

        XCTAssertEqual(report.overall, .refused(detail: "Authentication failed"))
        XCTAssertTrue(report.allFailed)
        XCTAssertEqual(harness.accessChecks, 1)
        XCTAssertEqual(harness.tokenReads, 0)
        XCTAssertEqual(harness.loginRejections, 0)
    }

    func testUnreachableGitHubIsReportedAsIs() async throws {
        harness.accessByOwner = ["test-org": .unreachable(detail: "Could not resolve host")]

        let report = try await harness.report()

        XCTAssertEqual(report.overall, .unreachable(detail: "Could not resolve host"))
    }

    // MARK: Access per org

    func testAccessIsCheckedOncePerOrgWithOneOfItsRepos() async throws {
        harness.useTwoOrgs()
        harness.syncedRepos = [
            harness.local("api", owner: "eng"), harness.local("web", owner: "ENG"),
            harness.local("ops", owner: "revops", in: StepHarness.otherFolder)
        ]

        _ = try await harness.report()

        XCTAssertEqual(harness.checkedRepos.sorted(), ["api", "ops"])
    }

    func testOneOrgRefusedAndOneWorkingClonesTheWorkingOrgAndRecordsOnlyTheRefusedOne() async throws {
        harness.useTwoOrgs()
        harness.accessByOwner = ["eng": .refused(detail: "Permission denied")]

        let report = try await harness.report()
        let cloneRun = await harness.step.cloneNewRepos(access: report)
        let run = try XCTUnwrap(cloneRun)
        let problems = OrgAccess.updated(previous: [:], orgs: harness.orgs, access: report, listing: run.result)

        XCTAssertEqual(report.overall, .working)
        XCTAssertFalse(report.allFailed)
        XCTAssertTrue(report.blocks(harness.local("api", owner: "eng")))
        XCTAssertFalse(report.blocks(harness.local("ops", owner: "revops", in: StepHarness.otherFolder)))
        XCTAssertEqual(harness.listedOrgs, ["revops"])
        XCTAssertEqual(harness.cloned, ["crm"])
        XCTAssertEqual(problems, ["eng": .accessRefused("Permission denied")])
        XCTAssertEqual(run.bookkeeping?.pendingDeletionPaths, [])
    }

    func testEveryOrgFailingReportsTheFirstProblem() async throws {
        harness.useTwoOrgs()
        harness.accessByOwner = ["eng": .unreachable(detail: "Could not resolve host"), "revops": .refused(detail: "Permission denied")]

        let report = try await harness.report()

        XCTAssertTrue(report.allFailed)
        XCTAssertEqual(report.overall, .unreachable(detail: "Could not resolve host"))
        XCTAssertEqual(report.checks.map(\.group), ["eng", "revops"])
        XCTAssertEqual(report.checks.map { OrgAccess.problem(for: $0.state) }, [.unreachable, .accessRefused("Permission denied")])
    }

    func testAnOrgsProblemClearsWhenItNextWorks() async throws {
        harness.useTwoOrgs()

        let report = try await harness.report()
        let previous: [String: OrgProblem] = ["eng": .accessRefused("Permission denied"), "revops": .unreachable]

        XCTAssertEqual(OrgAccess.updated(previous: previous, orgs: harness.orgs, access: report, listing: nil), [:])
    }

    func testProblemsOfOrgsThisRunLearnedNothingAboutAreKeptAndOrgsNoLongerSyncedAreDropped() async throws {
        harness.syncedRepos = []
        let previous: [String: OrgProblem] = ["test-org": .unreachable, "gone-org": .unreachable]

        let problems = OrgAccess.updated(previous: previous, orgs: ["Test-Org"], access: nil, listing: nil)

        XCTAssertEqual(problems, ["test-org": .unreachable])
    }

    func testAnOrgWithNoRepoHereLetsItsListingStandIn() async throws {
        harness.useTwoOrgs()
        harness.syncedRepos = [harness.local("api", owner: "eng")]
        harness.listErrors = ["revops": .http(403)]

        let report = try await harness.report()
        let cloneRun = await harness.step.cloneNewRepos(access: report)
        let run = try XCTUnwrap(cloneRun)

        XCTAssertEqual(harness.checkedRepos, ["api"])
        let problems = OrgAccess.updated(previous: [:], orgs: harness.orgs, access: report, listing: run.result)
        XCTAssertEqual(problems, ["revops": .accessRefused("GitHub answered 403")])

        harness.listErrors = [:]
        let nextRun = await harness.step.cloneNewRepos(access: report)
        let next = try XCTUnwrap(nextRun)
        XCTAssertEqual(OrgAccess.updated(previous: problems, orgs: harness.orgs, access: report, listing: next.result), [:])
    }

    func testListingHiddenBySingleSignOnRecordsItAndReportsNoDeletions() async throws {
        let approval = URL(string: "https://github.com/orgs/revops/sso?authorization_request=EXAMPLE")
        harness.useTwoOrgs()
        harness.known = [harness.path("ops", in: StepHarness.otherFolder), harness.path("old", in: StepHarness.otherFolder)]
        harness.listErrors = ["revops": .ssoRequired(approvalURL: approval)]

        let report = try await harness.report()
        let cloneRun = await harness.step.cloneNewRepos(access: report)
        let run = try XCTUnwrap(cloneRun)
        let problems = OrgAccess.updated(previous: [:], orgs: harness.orgs, access: report, listing: run.result)

        XCTAssertEqual(problems, ["revops": .ssoRequired(approval)])
        XCTAssertEqual(harness.cloned, ["web"])
        XCTAssertEqual(run.bookkeeping?.pendingDeletionPaths, [])
        XCTAssertFalse(report.blocks(harness.local("ops", owner: "revops", in: StepHarness.otherFolder)))
    }

    func testAWorkingGitCheckKeepsASingleSignOnProblemUntilTheListingIsTriedAgain() async throws {
        let approval = URL(string: "https://github.com/orgs/test-org/sso?authorization_request=EXAMPLE")
        let previous: [String: OrgProblem] = ["test-org": .ssoRequired(approval)]

        let report = try await harness.report()
        XCTAssertEqual(OrgAccess.updated(previous: previous, orgs: harness.orgs, access: report, listing: nil), previous)

        harness.orgRepos = [harness.repo("here")]
        let cloneRun = await harness.step.cloneNewRepos(access: report)
        let run = try XCTUnwrap(cloneRun)
        XCTAssertEqual(OrgAccess.updated(previous: previous, orgs: harness.orgs, access: report, listing: run.result), [:])
    }

    func testABlockedOrgKeepsItsPendingDeletions() async throws {
        let gone = harness.path("gone", in: StepHarness.otherFolder)
        for listError in [nil, GitHubError.ssoRequired(approvalURL: nil)] {
            harness.useTwoOrgs()
            harness.known = [harness.path("api"), harness.path("old"), gone]
            harness.pending = [harness.path("old"), gone]
            harness.accessByOwner = listError == nil ? ["revops": .refused(detail: "Permission denied")] : [:]
            harness.listErrors = listError.map { ["revops": $0] } ?? [:]

            let report = try await harness.report()
            let cloneRun = await harness.step.cloneNewRepos(access: report)
            let run = try XCTUnwrap(cloneRun)

            XCTAssertEqual(run.bookkeeping?.pendingDeletionPaths, [gone], "\(String(describing: listError))")
        }
    }

    func testReposOutsideEveryOrgRowAreCheckedTogetherAndNeverRecordedAsAnOrg() async throws {
        harness.syncedRepos = [
            harness.local("here", owner: "test-org"),
            harness.local("dotfiles", owner: "someone"), harness.local("notes", owner: "someone-else")
        ]
        harness.accessByOwner = ["someone": .refused(detail: "Permission denied")]

        let report = try await harness.report()

        XCTAssertEqual(harness.checkedRepos.sorted(), ["dotfiles", "here"])
        XCTAssertEqual(report.overall, .working)
        XCTAssertEqual(report.checks.filter { $0.group != nil }.compactMap { OrgAccess.problem(for: $0.state) }, [])
        XCTAssertTrue(report.blocks(harness.local("notes", owner: "someone-else")))
        XCTAssertFalse(report.blocks(harness.local("here", owner: "Test-Org")))
    }

    // MARK: Cloning and bookkeeping

    func testARepoDeletedWhereItWasLeftIsReportedAndNotClonedIntoTheNewFolder() async throws {
        let left = StepHarness.otherFolder
        harness.targets = [OrgFolder(owner: "test-org", folderPath: StepHarness.codeFolder.path, enabled: true, leftIn: [left.path])]
        harness.existingFolders = [StepHarness.codeFolder, left]
        harness.entriesByFolder = [StepHarness.codeFolder: ["here"], left: ["kept"]]
        harness.localRepos = [harness.local("here", owner: "test-org"), harness.local("kept", owner: "test-org", in: left)]
        harness.known = [harness.path("here"), harness.path("kept", in: left), harness.path("gone", in: left)]
        harness.orgRepos = [harness.repo("here"), harness.repo("kept"), harness.repo("gone")]

        let cloneRun = await harness.step.cloneNewRepos()
        let run = try XCTUnwrap(cloneRun)

        XCTAssertEqual(harness.cloned, [])
        XCTAssertEqual(run.bookkeeping?.pendingDeletionPaths, [harness.path("gone", in: left)])
    }

    private func carried(_ state: MovePathState, disk: [URL: Set<String>]) -> MovePathState {
        FolderChange.carrying(
            from: [StepHarness.codeFolder.path], to: StepHarness.otherFolder.path, state: state,
            entries: { path in disk[URL(fileURLWithPath: path)] }, sharedFolders: []
        )
    }

    func testAfterAFolderChangeTheOrgsExcludedReposAreNeverCloned() async throws {
        let before = MovePathState(
            statuses: [], knownPaths: [harness.path("here")], pendingDeletionPaths: [],
            exclusions: [harness.path("skip-a"), harness.path("skip-b")], resolvedOwners: [:], githubNames: [:], archivedPaths: []
        )
        let after = carried(before, disk: [StepHarness.codeFolder: ["here"], StepHarness.otherFolder: []])
        harness.targets = [OrgFolder(owner: "test-org", folderPath: StepHarness.otherFolder.path, enabled: true, leftIn: [StepHarness.codeFolder.path])]
        harness.existingFolders = [StepHarness.codeFolder, StepHarness.otherFolder]
        harness.entriesByFolder = [StepHarness.codeFolder: ["here"], StepHarness.otherFolder: []]
        harness.localRepos = [harness.local("here", owner: "test-org")]
        harness.known = after.knownPaths
        harness.exclusions = after.exclusions
        harness.orgRepos = [harness.repo("here"), harness.repo("skip-a"), harness.repo("skip-b"), harness.repo("new")]

        _ = await harness.step.cloneNewRepos()

        XCTAssertEqual(harness.cloned, ["new"])
    }

    func testAfterAFolderChangeFromAFolderThatCantBeReadExcludedReposAreNeverCloned() async throws {
        let before = MovePathState(
            statuses: [], knownPaths: [], pendingDeletionPaths: [], exclusions: [harness.path("skip")], resolvedOwners: [:], githubNames: [:],
            archivedPaths: []
        )
        let after = carried(before, disk: [StepHarness.otherFolder: []])
        harness.targets = [OrgFolder(owner: "test-org", folderPath: StepHarness.otherFolder.path, enabled: true, leftIn: [StepHarness.codeFolder.path])]
        harness.existingFolders = [StepHarness.otherFolder]
        harness.entriesByFolder = [StepHarness.otherFolder: []]
        harness.known = after.knownPaths
        harness.exclusions = after.exclusions
        harness.orgRepos = [harness.repo("skip"), harness.repo("new")]

        _ = await harness.step.cloneNewRepos()

        XCTAssertEqual(harness.cloned, ["new"])
    }

    func testAfterEveryRepoMovedAGoneRepoIsStillReportedNotCloned() async throws {
        let moved = MoveBookkeeping.applying(
            [MoveResult(item: MoveItem(repo: harness.local("api", owner: "test-org"), worktreesInside: 0),
                        outcome: .moved(newPath: harness.path("api", in: StepHarness.otherFolder)))],
            to: MovePathState(
                statuses: [], knownPaths: [harness.path("api"), harness.path("gone")], pendingDeletionPaths: [harness.path("gone")],
                exclusions: [], resolvedOwners: [:], githubNames: [:], archivedPaths: []
            )
        )
        let after = carried(moved, disk: [StepHarness.codeFolder: [], StepHarness.otherFolder: ["api"]])
        harness.targets = [OrgFolder(owner: "test-org", folderPath: StepHarness.otherFolder.path, enabled: true)]
        harness.existingFolders = [StepHarness.otherFolder]
        harness.entriesByFolder = [StepHarness.otherFolder: ["api"]]
        harness.localRepos = [harness.local("api", owner: "test-org", in: StepHarness.otherFolder)]
        harness.known = after.knownPaths
        harness.pending = after.pendingDeletionPaths
        harness.orgRepos = [harness.repo("api"), harness.repo("gone")]

        let cloneRun = await harness.step.cloneNewRepos()
        let run = try XCTUnwrap(cloneRun)

        XCTAssertEqual(harness.cloned, [])
        XCTAssertEqual(after.pendingDeletionPaths, [harness.path("gone", in: StepHarness.otherFolder)])
        XCTAssertEqual(run.bookkeeping?.pendingDeletionPaths, [harness.path("gone", in: StepHarness.otherFolder)])
    }

    func testClonesNewReposWithGhsTokenAndRecordsThemAsKnown() async throws {
        harness.entries = ["here"]
        harness.orgRepos = [harness.repo("here"), harness.repo("new")]

        let cloneRun = await harness.step.cloneNewRepos()
        let run = try XCTUnwrap(cloneRun)

        XCTAssertEqual(run.result.cloned, ["new"])
        XCTAssertEqual(run.bookkeeping?.knownPaths, [harness.path("here"), harness.path("new")])
        XCTAssertEqual(harness.coordinatorTokens, ["gho_from_gh"])
    }

    func testWithoutGhsTokenNothingIsListedOrCloned() async {
        harness.token = nil
        harness.orgRepos = [harness.repo("new")]

        let run = await harness.step.cloneNewRepos()

        XCTAssertNil(run)
        XCTAssertEqual(harness.listedOrgs, [])
        XCTAssertEqual(harness.loginRejections, 0)
    }

    func testFolderChangedDuringTheRunDiscardsBookkeeping() async throws {
        harness.known = [harness.path("here")]
        harness.entries = ["here"]
        harness.orgRepos = [harness.repo("here"), harness.repo("new")]
        let harness = harness!
        harness.whileListing = { [unowned harness] in
            harness.targets = [OrgFolder(owner: "test-org", folderPath: StepHarness.otherFolder.path, enabled: true)]
            harness.existingFolders.insert(StepHarness.otherFolder)
            harness.known = nil
        }

        let cloneRun = await harness.step.cloneNewRepos()
        let run = try XCTUnwrap(cloneRun)

        XCTAssertEqual(run.result.cloned, ["new"])
        XCTAssertNil(run.bookkeeping)
    }

    func testFolderVanishingDuringTheRunDiscardsBookkeeping() async throws {
        harness.known = [harness.path("here"), harness.path("gone")]
        harness.entries = ["here"]
        harness.orgRepos = [harness.repo("here"), harness.repo("gone")]
        let harness = harness!
        harness.whileListing = { [unowned harness] in harness.existingFolders = [] }

        let cloneRun = await harness.step.cloneNewRepos()
        let run = try XCTUnwrap(cloneRun)

        XCTAssertNil(run.bookkeeping)
    }

    func testGitHubRejectingGhsLoginWhileListingReportsItAndDiscardsBookkeeping() async throws {
        harness.listError = .unauthorized

        let cloneRun = await harness.step.cloneNewRepos()
        let run = try XCTUnwrap(cloneRun)

        XCTAssertTrue(run.result.tokenRevoked)
        XCTAssertNil(run.bookkeeping)
        XCTAssertEqual(harness.loginRejections, 1)
        XCTAssertTrue(harness.logs.contains("GitHub rejected gh's login, so new repos weren't cloned"), "\(harness.logs)")
    }

    func testFolderDifferingOnlyInCaseIsPresentAndItsDeletionIsDetected() async throws {
        harness.orgRepos = [harness.repo("Foo")]
        harness.entries = ["foo"]

        let firstRun = await harness.step.cloneNewRepos()
        let first = try XCTUnwrap(firstRun)
        XCTAssertEqual(harness.cloned, [])
        XCTAssertEqual(first.bookkeeping?.knownPaths, [harness.path("foo")])

        harness.known = first.bookkeeping?.knownPaths
        harness.entries = []
        let secondRun = await harness.step.cloneNewRepos()
        let second = try XCTUnwrap(secondRun)

        XCTAssertEqual(harness.cloned, [])
        XCTAssertEqual(second.bookkeeping?.pendingDeletionPaths, [harness.path("foo")])
    }

    func testStartsCloningOnlyWhenThereIsSomethingToDo() async {
        var started = 0
        harness.targets = []

        let run = await harness.step.cloneNewRepos(onStart: { started += 1 })

        XCTAssertNil(run)
        XCTAssertEqual(started, 0)
    }

    // MARK: One folder per org

    func testEachOrgClonesIntoItsOwnFolderAndKnownReposArePaths() async throws {
        harness.targets = [
            OrgFolder(owner: "eng", folderPath: StepHarness.codeFolder.path, enabled: true),
            OrgFolder(owner: "revops", folderPath: StepHarness.otherFolder.path, enabled: true)
        ]
        harness.existingFolders = [StepHarness.codeFolder, StepHarness.otherFolder]
        harness.entriesByFolder = [StepHarness.codeFolder: ["here"], StepHarness.otherFolder: []]
        harness.orgRepos = [harness.repo("api", owner: "eng"), harness.repo("ops", owner: "revops")]

        let cloneRun = await harness.step.cloneNewRepos()
        let run = try XCTUnwrap(cloneRun)

        XCTAssertEqual(harness.clonedInto.sorted(), [harness.path("api"), harness.path("ops", in: StepHarness.otherFolder)])
        XCTAssertEqual(run.bookkeeping?.knownPaths, [harness.path("here"), harness.path("api"), harness.path("ops", in: StepHarness.otherFolder)])
    }

    func testRepoLeftInAnotherConfiguredFolderIsNotClonedAgain() async throws {
        harness.targets = [OrgFolder(owner: "eng", folderPath: StepHarness.otherFolder.path, enabled: true)]
        harness.existingFolders = [StepHarness.codeFolder, StepHarness.otherFolder]
        harness.localRepos = [RepoRef(name: "api", url: URL(fileURLWithPath: harness.path("api")), owner: "eng", folder: StepHarness.codeFolder.path)]
        harness.orgRepos = [harness.repo("api", owner: "eng")]

        let cloneRun = await harness.step.cloneNewRepos()
        _ = try XCTUnwrap(cloneRun)

        XCTAssertEqual(harness.cloned, [])
    }

    func testOrgWhoseFolderIsMissingIsSkippedAndItsReposAreNotReportedDeleted() async throws {
        harness.targets = [
            OrgFolder(owner: "eng", folderPath: StepHarness.codeFolder.path, enabled: true),
            OrgFolder(owner: "revops", folderPath: StepHarness.otherFolder.path, enabled: true)
        ]
        harness.known = [harness.path("ops", in: StepHarness.otherFolder)]
        harness.orgRepos = [harness.repo("api", owner: "eng"), harness.repo("ops", owner: "revops")]

        let cloneRun = await harness.step.cloneNewRepos()
        let run = try XCTUnwrap(cloneRun)

        XCTAssertEqual(harness.listedOrgs, ["eng"])
        XCTAssertEqual(harness.cloned, ["api"])
        XCTAssertEqual(run.bookkeeping?.pendingDeletionPaths, [])
        XCTAssertEqual(run.bookkeeping?.knownPaths?.contains(harness.path("ops", in: StepHarness.otherFolder)), true)
    }

    func testARepoInAnotherRowsFolderOnADriveThatIsntPluggedInIsNotCloned() async throws {
        let drive = URL(fileURLWithPath: "/Volumes/Drive/Personal")
        harness.folders = [StepHarness.codeFolder.path, drive.path]
        harness.targets = [OrgFolder(owner: "eng", folderPath: StepHarness.codeFolder.path, enabled: true)]
        harness.known = [harness.path("tools", in: drive)]
        harness.lastSeen = [harness.path("notes", in: drive)]
        harness.orgRepos = [harness.repo("tools", owner: "eng"), harness.repo("notes", owner: "eng"), harness.repo("new", owner: "eng")]

        let cloneRun = await harness.step.cloneNewRepos()
        let run = try XCTUnwrap(cloneRun)

        XCTAssertEqual(harness.cloned, ["new"])
        XCTAssertEqual(run.bookkeeping?.pendingDeletionPaths, [])
    }
}
