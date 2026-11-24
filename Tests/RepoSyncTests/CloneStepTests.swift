import XCTest
@testable import RepoSync

@MainActor
private final class StepHarness {
    nonisolated static let codeFolder = URL(fileURLWithPath: "/Users/someone/Code")
    nonisolated static let otherFolder = URL(fileURLWithPath: "/Users/someone/Other")

    var folder: URL? = codeFolder
    var targets = [OrgFolder(owner: "test-org", folderPath: codeFolder.path, enabled: true)]
    var known: Set<String>?
    var exclusions: Set<String> = []
    var pending: [String] = []
    var existingFolders: Set<URL> = [codeFolder]
    var entries: Set<String> = []
    var entriesByFolder: [URL: Set<String>] = [:]
    var localRepos: [RepoRef] = []

    var hasRepoToCheck = true
    var accessResults: [AccessState] = [.working]
    var accessChecks = 0

    var token: String? = "gho_from_gh"
    var tokenReads = 0
    var loginRejections = 0
    var coordinatorTokens: [String] = []

    var orgRepos: [GitHubRepo] = []
    var listError: GitHubError?
    var whileListing: () -> Void = {}
    var listedOrgs: [String] = []
    var cloned: [String] = []
    var clonedInto: [String] = []
    var logs: [String] = []

    var step: CloneStep {
        CloneStep(
            settings: { [unowned self] in
                CloneStepSettings(folder: folder, targets: targets, known: known, exclusions: exclusions, pending: pending, resolvedOwners: [:])
            },
            folderExists: { [unowned self] in existingFolders.contains($0) },
            folderEntries: { [unowned self] in entriesByFolder[$0] ?? entries },
            localRepos: { [unowned self] in localRepos },
            checkAccess: { [unowned self] in
                guard hasRepoToCheck else { return nil }
                accessChecks += 1
                return accessResults.count > 1 ? accessResults.removeFirst() : accessResults[0]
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
                        if let error = self.listError { throw error }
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
        harness.hasRepoToCheck = false

        let preflight = await harness.step.preflight()

        XCTAssertEqual(preflight, .nothingToCheck)
    }

    // MARK: Access

    func testWorkingAccessIsReported() async {
        let preflight = await harness.step.preflight()

        XCTAssertEqual(preflight, .checked(.working))
        XCTAssertEqual(harness.tokenReads, 0)
    }

    func testRefusedAccessIsReportedAsIsWithoutTouchingGitsLogin() async {
        harness.accessResults = [.refused(detail: "Authentication failed"), .working]

        let preflight = await harness.step.preflight()

        XCTAssertEqual(preflight, .checked(.refused(detail: "Authentication failed")))
        XCTAssertEqual(harness.accessChecks, 1)
        XCTAssertEqual(harness.tokenReads, 0)
        XCTAssertEqual(harness.loginRejections, 0)
    }

    func testUnreachableGitHubIsReportedAsIs() async {
        harness.accessResults = [.unreachable(detail: "Could not resolve host")]

        let preflight = await harness.step.preflight()

        XCTAssertEqual(preflight, .checked(.unreachable(detail: "Could not resolve host")))
    }

    // MARK: Cloning and bookkeeping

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
}
