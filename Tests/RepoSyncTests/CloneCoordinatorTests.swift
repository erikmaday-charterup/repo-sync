import XCTest
@testable import RepoSync

@MainActor
final class CloneCoordinatorTests: XCTestCase {
    nonisolated private static let code = "/Users/someone/Code"
    nonisolated private static let home = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Code").path

    private func target(_ owner: String, folder: String = code) -> OrgFolder {
        OrgFolder(owner: owner, folderPath: folder, enabled: true)
    }

    private func disk(_ entries: Set<String> = [], in folder: String = code, repos: [RepoRef] = []) -> CloneDisk {
        CloneDisk(entries: [folder: entries], repos: repos)
    }

    private func path(_ name: String, in folder: String = code) -> String {
        "\(folder)/\(name)"
    }

    private func local(_ name: String, owner: String, in folder: String) -> RepoRef {
        RepoRef(name: name, url: URL(fileURLWithPath: path(name, in: folder)), owner: owner, folder: folder)
    }

    private func repo(_ name: String, owner: String = "test-org") -> GitHubRepo {
        GitHubRepo(
            name: name,
            cloneURL: URL(string: "https://github.com/\(owner)/\(name).git")!,
            sizeKB: 1,
            archived: false,
            owner: owner
        )
    }

    // The hold is checked against the org it planned for, not the owner GitHub's listing names on a repo.
    func testAHeldOrgStaysHeldWhenTheListingNamesAnotherOwner() async {
        var cloned: [String] = []
        let coordinator = CloneCoordinator(
            listRepos: { _ in [self.repo("a", owner: "renamed-org")] },
            clone: { repo, _ in cloned.append(repo.name); return .cloned }
        )

        let result = await coordinator.run(targets: [target("Acme")], disk: disk(), known: nil, excluded: [], holding: ["acme"]) { _, _ in }

        XCTAssertEqual(cloned, [])
        XCTAssertEqual(result.held, ["a"])
    }

    // A single lost request is common; the next sync is an interval away.
    func testAListingTheNetworkDroppedGetsOneMoreTry() async {
        var tries = 0
        var waited: [TimeInterval] = []
        let coordinator = CloneCoordinator(
            listRepos: { _ in
                tries += 1
                if tries == 1 { throw URLError(.timedOut) }
                return [self.repo("a")]
            },
            clone: { _, _ in .cloned },
            wait: { waited.append($0) }
        )

        let result = await coordinator.run(targets: [target("test-org")], disk: disk(), known: nil, excluded: []) { _, _ in }

        XCTAssertEqual(tries, 2)
        XCTAssertEqual(waited, [CloneCoordinator.listingRetryDelay])
        XCTAssertEqual(result.cloned, ["a"])
        XCTAssertFalse(result.listingFailed)
    }

    func testAListingThatFailsTwiceOrIsRefusedIsReported() async {
        var tries = 0
        let dropped = CloneCoordinator(listRepos: { _ in tries += 1; throw URLError(.timedOut) }, clone: { _, _ in .cloned }, wait: { _ in })
        let droppedResult = await dropped.run(targets: [target("test-org")], disk: disk(), known: nil, excluded: []) { _, _ in }
        XCTAssertEqual(tries, 2)
        XCTAssertTrue(droppedResult.listingFailed)
        XCTAssertEqual(droppedResult.listingProblems["test-org"], .unreachable)

        tries = 0
        let refused = CloneCoordinator(listRepos: { _ in tries += 1; throw GitHubError.http(500) }, clone: { _, _ in .cloned }, wait: { _ in })
        let refusedResult = await refused.run(targets: [target("test-org")], disk: disk(), known: nil, excluded: []) { _, _ in }
        XCTAssertEqual(tries, 1)
        XCTAssertTrue(refusedResult.listingFailed)
    }

    func testClonesPlannedReposAndReportsProgress() async {
        var progressCalls: [[Int]] = []
        let coordinator = CloneCoordinator(
            listRepos: { _ in [self.repo("a"), self.repo("b"), self.repo("present")] },
            clone: { _, _ in .cloned }
        )

        let result = await coordinator.run(targets: [target("test-org")], disk: disk(["present"]), known: nil, excluded: []) { done, total in
            progressCalls.append([done, total])
        }

        XCTAssertEqual(result.cloned.sorted(), ["a", "b"])
        XCTAssertEqual(result.failed, [])
        XCTAssertFalse(result.tokenRevoked)
        XCTAssertFalse(result.listingFailed)
        XCTAssertEqual(progressCalls.last, [2, 2])
        XCTAssertEqual(progressCalls.map { $0[1] }, [2, 2, 2])
    }

    func testResultCarriesEachSuccessfulListingByOrg() async {
        let coordinator = CloneCoordinator(
            listRepos: { org in
                if org == "down" { throw GitHubError.http(503) }
                return [self.repo("a", owner: org)]
            },
            clone: { _, _ in .cloned }
        )

        let result = await coordinator.run(targets: [target("up"), target("down"), target("also")], disk: disk(), known: nil, excluded: []) { _, _ in }

        XCTAssertEqual(Set(result.listings.keys), ["up", "also"])
        XCTAssertEqual(result.listings["up"]?.map(\.name), ["a"])
    }

    func testUnauthorizedListingReportsRevokedAndClonesNothing() async {
        var cloneCalls = 0
        let coordinator = CloneCoordinator(
            listRepos: { org in
                if org == "second" { throw GitHubError.unauthorized }
                return [self.repo("a")]
            },
            clone: { _, _ in cloneCalls += 1; return .cloned }
        )

        let result = await coordinator.run(targets: [target("first"), target("second")], disk: disk(), known: nil, excluded: []) { _, _ in }

        XCTAssertTrue(result.tokenRevoked)
        XCTAssertEqual(result.cloned, [])
        XCTAssertEqual(cloneCalls, 0)
    }

    func testCloneFailureIsReportedNotThrown() async {
        let coordinator = CloneCoordinator(
            listRepos: { _ in [self.repo("good"), self.repo("bad")] },
            clone: { repo, _ in repo.name == "bad" ? .failed("disk full") : .cloned }
        )

        let result = await coordinator.run(targets: [target("test-org")], disk: disk(), known: nil, excluded: []) { _, _ in }

        XCTAssertEqual(result.cloned, ["good"])
        XCTAssertEqual(result.failed, [FailedRepo(name: "bad", reason: "disk full", path: Self.code + "/bad")])
    }

    func testListingFailureIsReportedAndOtherOrgsStillClone() async {
        let coordinator = CloneCoordinator(
            listRepos: { org in
                if org == "down" { throw GitHubError.http(503) }
                return [self.repo("a")]
            },
            clone: { _, _ in .cloned }
        )

        let result = await coordinator.run(targets: [target("down"), target("up")], disk: disk(), known: nil, excluded: []) { _, _ in }

        XCTAssertEqual(result.cloned, ["a"])
        XCTAssertEqual(result.failed.map(\.name), ["down"])
        XCTAssertTrue(result.listed)
        XCTAssertTrue(result.listingFailed)
    }

    // A user account typed in as an org has no organization repos; that's said on its row, not reported as a failure every sync.
    func testAnOwnerGitHubHasNoOrganizationForIsNotedNotFailed() async {
        let coordinator = CloneCoordinator(
            listRepos: { org in
                if org == "Pat" { throw GitHubError.notFound }
                return [self.repo("a")]
            },
            clone: { _, _ in .cloned }
        )

        let result = await coordinator.run(targets: [target("Pat"), target("up")], disk: disk(), known: nil, excluded: []) { _, _ in }

        XCTAssertEqual(result.cloned, ["a"])
        XCTAssertEqual(result.failed, [])
        XCTAssertFalse(result.listingFailed)
        XCTAssertEqual(result.listingProblems, [:])
        XCTAssertEqual(result.notOrganizations, ["pat"])
    }

    func testNothingListedWhenEveryOrgFails() async {
        let coordinator = CloneCoordinator(
            listRepos: { _ in throw GitHubError.http(503) },
            clone: { _, _ in .cloned }
        )

        let result = await coordinator.run(targets: [target("down")], disk: disk(), known: nil, excluded: []) { _, _ in }

        XCTAssertFalse(result.listed)
        XCTAssertEqual(result.deleted, [])
    }

    func testAlreadyExistingFolderIsNeitherClonedNorFailed() async {
        let coordinator = CloneCoordinator(
            listRepos: { _ in [self.repo("racy")] },
            clone: { _, _ in .alreadyExists }
        )

        let result = await coordinator.run(targets: [target("test-org")], disk: disk(), known: nil, excluded: []) { _, _ in }

        XCTAssertEqual(result.cloned, [])
        XCTAssertEqual(result.failed, [])
    }

    func testStoppingStartsNoMoreClonesAndCountsTheStoppedOnesAsNeitherClonedNorFailed() async {
        var started: [String] = []
        var progressCalls: [[Int]] = []
        let coordinator = CloneCoordinator(
            listRepos: { _ in ["docs", "slow-a", "slow-b", "slow-c", "slow-d", "web"].map { self.repo($0) } },
            clone: { repo, _ in
                started.append(repo.name)
                guard repo.name.hasPrefix("slow-") else { return .cloned }
                while !Task.isCancelled { try? await Task.sleep(nanoseconds: 5_000_000) }
                return .stopped
            }
        )

        let run = Task {
            await coordinator.run(targets: [self.target("test-org")], disk: self.disk(), known: nil, excluded: []) { done, total in
                progressCalls.append([done, total])
            }
        }
        await waitUntil("five clones to start") { started.count == 5 }
        run.cancel()
        let result = await run.value

        XCTAssertEqual(Set(started), ["docs", "slow-a", "slow-b", "slow-c", "slow-d"])
        XCTAssertEqual(started.count, 5)
        XCTAssertEqual(result.cloned, ["docs"])
        XCTAssertEqual(result.failed, [])
        XCTAssertTrue(result.stopped)
        XCTAssertEqual([result.cloneDone, result.cloneTotal], [1, 6])
        XCTAssertEqual(progressCalls.last, [1, 6])
    }

    func testARunThatIsntStoppedSaysSo() async {
        let coordinator = CloneCoordinator(listRepos: { _ in [self.repo("a")] }, clone: { _, _ in .cloned })

        let result = await coordinator.run(targets: [target("test-org")], disk: disk(), known: nil, excluded: []) { _, _ in }

        XCTAssertFalse(result.stopped)
    }

    func testReportsDeletedRepos() async {
        let coordinator = CloneCoordinator(
            listRepos: { _ in [self.repo("gone"), self.repo("here")] },
            clone: { _, _ in .cloned }
        )

        let result = await coordinator.run(
            targets: [target("test-org")], disk: disk(["here"]), known: [path("gone"), path("here")], excluded: []
        ) { _, _ in }

        XCTAssertEqual(result.deleted, [path("gone")])
        XCTAssertEqual(result.cloned, [])
    }

    func testClonesFromLocalRemotesThroughCloner() async throws {
        let sandbox = try TestRepos.makeSandbox()
        defer { sandbox.cleanup() }
        try sandbox.makeRemote("alpha", commits: 1)
        try sandbox.makeRemote("beta", commits: 1)
        let coordinator = CloneCoordinator(
            listRepos: { _ in [self.repo("alpha"), self.repo("beta")] },
            clone: { repo, folder in await Cloner.clone(repo, into: folder) }
        )

        let result = await coordinator.run(
            targets: [target("test-org", folder: sandbox.folder.path)], disk: disk(in: sandbox.folder.path), known: nil, excluded: []
        ) { _, _ in }

        XCTAssertEqual(result.cloned, ["alpha", "beta"])
        for name in ["alpha", "beta"] {
            XCTAssertTrue(FileManager.default.fileExists(atPath: sandbox.folder.appendingPathComponent(name).appendingPathComponent(".git").path))
        }
    }

    // MARK: One folder per org

    func testEachOrgClonesIntoItsOwnFolder() async {
        var clonedInto: [String: String] = [:]
        let coordinator = CloneCoordinator(
            listRepos: { org in [self.repo("\(org)-api", owner: org)] },
            clone: { repo, folder in clonedInto[repo.name] = folder.path; return .cloned }
        )

        let result = await coordinator.run(
            targets: [target("eng", folder: "/work/eng"), target("revops", folder: "/work/revops")],
            disk: CloneDisk(entries: ["/work/eng": [], "/work/revops": []], repos: []), known: nil, excluded: []
        ) { _, _ in }

        XCTAssertEqual(clonedInto, ["eng-api": "/work/eng", "revops-api": "/work/revops"])
        XCTAssertEqual(result.cloned, ["eng-api", "revops-api"])
        XCTAssertEqual(Set(result.clonedPaths), ["/work/eng/eng-api", "/work/revops/revops-api"])
    }

    func testRepoOfThisOrgInAnotherConfiguredFolderIsNotClonedAgain() async {
        var cloneCalls: [String] = []
        let coordinator = CloneCoordinator(
            listRepos: { _ in [self.repo("api", owner: "eng"), self.repo("web", owner: "eng")] },
            clone: { repo, _ in cloneCalls.append(repo.name); return .cloned }
        )

        let result = await coordinator.run(
            targets: [target("eng", folder: "/new")],
            disk: CloneDisk(entries: ["/new": []], repos: [local("api", owner: "ENG", in: "/old")]),
            known: ["/old/api"], excluded: []
        ) { _, _ in }

        XCTAssertEqual(cloneCalls, ["web"])
        XCTAssertEqual(result.deleted, [])
        XCTAssertEqual(result.failed, [])
    }

    func testTwoOrgsInOneFolderWithTheSameNameReportTheClash() async {
        var cloneCalls: [String] = []
        let coordinator = CloneCoordinator(
            listRepos: { org in [self.repo("docs", owner: org)] },
            clone: { repo, _ in cloneCalls.append(repo.owner); return .cloned }
        )

        let result = await coordinator.run(
            targets: [target("acme-engineering", folder: Self.home), target("acme-sales", folder: Self.home)],
            disk: disk(in: Self.home), known: nil, excluded: []
        ) { _, _ in }

        XCTAssertEqual(cloneCalls, ["acme-engineering"])
        XCTAssertEqual(result.cloned, ["docs"])
        XCTAssertEqual(result.failed, [
            FailedRepo(name: "docs", reason: "docs from acme-sales wasn't cloned: ~/Code/docs is a different repo with the same name. Give one of them its own folder in Settings.")
        ])
    }

    func testNameAlreadyTakenByAnotherOrgsRepoIsReportedNotCloned() async {
        var cloneCalls = 0
        let coordinator = CloneCoordinator(
            listRepos: { org in [self.repo("docs", owner: org)] },
            clone: { _, _ in cloneCalls += 1; return .cloned }
        )

        let result = await coordinator.run(
            targets: [target("acme-sales", folder: Self.home)],
            disk: disk(["docs"], in: Self.home, repos: [local("docs", owner: "acme-engineering", in: Self.home)]),
            known: [path("docs", in: Self.home)], excluded: []
        ) { _, _ in }

        XCTAssertEqual(cloneCalls, 0)
        XCTAssertEqual(result.deleted, [])
        XCTAssertEqual(result.failed, [
            FailedRepo(name: "docs", reason: "docs from acme-sales wasn't cloned: ~/Code/docs is a different repo with the same name. Give one of them its own folder in Settings.")
        ])
    }

    func testNameInTheFolderThatIsNotAGitHubRepoStillBlocksCloningQuietly() async {
        var cloneCalls = 0
        let coordinator = CloneCoordinator(
            listRepos: { _ in [self.repo("notes")] },
            clone: { _, _ in cloneCalls += 1; return .cloned }
        )

        let result = await coordinator.run(targets: [target("test-org")], disk: disk(["notes"]), known: nil, excluded: []) { _, _ in }

        XCTAssertEqual(cloneCalls, 0)
        XCTAssertEqual(result.failed, [])
    }

    func testExclusionsAndDeletionsAreByPathInTheOrgsFolder() async {
        var cloneCalls: [String] = []
        let coordinator = CloneCoordinator(
            listRepos: { _ in [self.repo("skip"), self.repo("gone"), self.repo("elsewhere")] },
            clone: { repo, _ in cloneCalls.append(repo.name); return .cloned }
        )

        let result = await coordinator.run(
            targets: [target("test-org")], disk: disk(),
            known: [path("gone"), "/other/elsewhere"], excluded: [path("SKIP"), "/other/elsewhere"]
        ) { _, _ in }

        XCTAssertEqual(cloneCalls, ["elsewhere"])
        XCTAssertEqual(result.deleted, [path("gone")])
    }

    func testARepoDeletedFromAFolderTheOrgLeftReposInIsReportedNotClonedIntoTheNewFolder() async {
        var cloneCalls: [String] = []
        let old = "/Users/someone/Old"
        let coordinator = CloneCoordinator(
            listRepos: { _ in [self.repo("gone"), self.repo("kept"), self.repo("new")] },
            clone: { repo, _ in cloneCalls.append(repo.name); return .cloned }
        )
        let target = OrgFolder(owner: "test-org", folderPath: Self.code, enabled: true, leftIn: [old])

        let result = await coordinator.run(
            targets: [target],
            disk: CloneDisk(entries: [Self.code: [], old: ["kept"]], repos: [local("kept", owner: "test-org", in: old)]),
            known: [path("gone", in: old), path("kept", in: old)], excluded: []
        ) { _, _ in }

        XCTAssertEqual(cloneCalls, ["new"])
        XCTAssertEqual(result.deleted, [path("gone", in: old)])
    }

    func testALeftFolderThatIsMissingReportsNoDeletions() async {
        var cloneCalls: [String] = []
        let old = "/Users/someone/Unplugged"
        let coordinator = CloneCoordinator(
            listRepos: { _ in [self.repo("gone")] },
            clone: { repo, _ in cloneCalls.append(repo.name); return .cloned }
        )
        let target = OrgFolder(owner: "test-org", folderPath: Self.code, enabled: true, leftIn: [old])

        let result = await coordinator.run(
            targets: [target], disk: disk(), known: [path("gone", in: old)], excluded: []
        ) { _, _ in }

        XCTAssertEqual(result.deleted, [])
        XCTAssertEqual(cloneCalls, [], "a known repo on a missing drive is never cloned a second time")
    }

    private func runPlanning(
        _ names: [String], disk: CloneDisk, known: Set<String>?, leftIn: [String] = []
    ) async -> (result: CloneStepResult, cloned: [String]) {
        var cloned: [String] = []
        let coordinator = CloneCoordinator(
            listRepos: { _ in names.map { self.repo($0) } },
            clone: { repo, _ in cloned.append(repo.name); return .cloned }
        )
        let target = OrgFolder(owner: "test-org", folderPath: Self.code, enabled: true, leftIn: leftIn)
        let result = await coordinator.run(targets: [target], disk: disk, known: known, excluded: []) { _, _ in }
        return (result, cloned)
    }

    func testAKnownRepoLeftInAFolderWhoseOriginCouldntBeReadIsNeitherClonedNorDeleted() async {
        let old = "/Users/someone/Old"
        let disk = CloneDisk(entries: [Self.code: [], old: ["api"]], repos: [])

        let run = await runPlanning(["api", "new"], disk: disk, known: [path("api", in: old)], leftIn: [old])

        XCTAssertEqual(run.cloned, ["new"])
        XCTAssertEqual(run.result.deleted, [])
    }

    func testAnotherOwnersRepoWithTheNameInALeftFolderDoesntStopTheClone() async {
        let old = "/Users/someone/Old"
        let disk = CloneDisk(entries: [Self.code: [], old: ["site"]], repos: [local("site", owner: "other-org", in: old)])

        let run = await runPlanning(["site"], disk: disk, known: [path("site", in: old)], leftIn: [old])

        XCTAssertEqual(run.cloned, ["site"])
    }

    func testAKnownRepoInAConfiguredFolderThatWasntReadIsNeitherClonedNorDeleted() async {
        let drive = "/Volumes/Drive/Code"
        let disk = CloneDisk(entries: [Self.code: []], repos: [], unread: [drive])

        let run = await runPlanning(["tools", "new"], disk: disk, known: [path("tools", in: drive)])

        XCTAssertEqual(run.cloned, ["new"])
        XCTAssertEqual(run.result.deleted, [])
    }

    func testARepoLastSeenInAFolderThatWasntReadIsNotCloned() async {
        let drive = "/Volumes/Drive/Personal"
        let disk = CloneDisk(entries: [Self.code: []], repos: [], unread: [drive], lastSeen: [path("tools", in: drive)])

        let run = await runPlanning(["tools", "new"], disk: disk, known: [])

        XCTAssertEqual(run.cloned, ["new"])
    }

    private func transferRun(
        folder: String, entries: Set<String> = [], cached: [String: ResolvedOwner] = [:],
        fullName: @escaping (String, String) async throws -> String
    ) async -> (result: CloneStepResult, cloned: [String]) {
        var cloned: [String] = []
        let coordinator = CloneCoordinator(
            listRepos: { org in [self.repo("deploy", owner: org), self.repo("\(org)-new", owner: org)] },
            clone: { repo, _ in cloned.append(repo.name); return .cloned },
            fullName: fullName
        )
        let result = await coordinator.run(
            targets: [target("infra", folder: folder)],
            disk: CloneDisk(entries: [folder: entries], repos: [local("deploy", owner: "eng", in: "/work/eng")], resolvedOwners: cached),
            known: nil, excluded: []
        ) { _, _ in }
        return (result, cloned)
    }

    func testTransferredRepoIsResolvedBeforePlanningSoItIsNeitherClonedAgainNorAClash() async {
        let ownFolder = await transferRun(folder: "/work/infra") { _, name in "infra/\(name)" }
        let sharedFolder = await transferRun(folder: "/work/eng", entries: ["deploy"]) { _, name in "infra/\(name)" }

        XCTAssertEqual(ownFolder.cloned, ["infra-new"])
        XCTAssertEqual(sharedFolder.cloned, ["infra-new"])
        XCTAssertEqual(ownFolder.result.failed, [])
        XCTAssertEqual(sharedFolder.result.failed, [])
        XCTAssertEqual(ownFolder.result.resolvedOwners.mapValues(\.owner), ["/work/eng/deploy": "infra"])
    }

    func testAFailedTransferLookupNeverClonesTheRepoASecondTime() async {
        let ownFolder = await transferRun(folder: "/work/infra") { _, _ in throw GitHubError.http(403) }
        let sharedFolder = await transferRun(folder: "/work/eng", entries: ["deploy"]) { _, _ in throw GitHubError.http(503) }

        XCTAssertEqual(ownFolder.cloned, ["infra-new"])
        XCTAssertEqual(sharedFolder.cloned, ["infra-new"])
        XCTAssertEqual(ownFolder.result.failed, [])
        XCTAssertEqual(sharedFolder.result.failed, [])
        XCTAssertEqual(ownFolder.result.resolvedOwners, [:])
    }

    func testAFailedTransferLookupNeverClonesARepoInAFolderWithAnotherNameASecondTime() async {
        let oldFolder = "/work/old-org"
        let renamed = RepoRef(
            name: "backend", url: URL(fileURLWithPath: path("backend", in: oldFolder)), owner: "old-org", folder: oldFolder, originName: "core-api"
        )
        var cloned: [String] = []
        let coordinator = CloneCoordinator(
            listRepos: { org in org == "acme-web" ? [self.repo("core-api", owner: org), self.repo("docs-site", owner: org)] : [] },
            clone: { repo, _ in cloned.append(repo.name); return .cloned },
            fullName: { _, _ in throw GitHubError.http(503) }
        )

        let result = await coordinator.run(
            targets: [target("old-org", folder: oldFolder), target("acme-web", folder: "/work/acme-web")],
            disk: CloneDisk(entries: [oldFolder: ["backend"], "/work/acme-web": []], repos: [renamed]),
            known: nil, excluded: []
        ) { _, _ in }

        XCTAssertEqual(cloned, ["docs-site"])
        XCTAssertEqual(result.failed, [])
    }

    func testTheTransferLookupAsksForTheOwnerInOriginNotTheCachedOne() async {
        var lookups: [String] = []
        _ = await transferRun(folder: "/work/infra", cached: ["/work/eng/deploy": ResolvedOwner(owner: "data")]) { owner, name in
            lookups.append("\(owner)/\(name)")
            return "infra/\(name)"
        }

        XCTAssertEqual(lookups, ["eng/deploy"])
    }

    func testACachedOwnerCountsWithoutALookup() async {
        var lookups = 0
        let run = await transferRun(folder: "/work/infra", cached: ["/work/eng/deploy": ResolvedOwner(owner: "infra")]) { _, name in
            lookups += 1
            return "infra/\(name)"
        }

        XCTAssertEqual(lookups, 0)
        XCTAssertEqual(run.cloned, ["infra-new"])
    }

    // MARK: Organizations that only sync

    func testAnOrgThatOnlySyncsIsListedForMarksAndNeverClonedFrom() async {
        var cloned: [String] = []
        let coordinator = CloneCoordinator(listRepos: { owner in [self.repo("api", owner: owner)] }, clone: { repo, _ in cloned.append(repo.name); return .cloned })
        let result = await coordinator.run(targets: [], markOnly: [target("acme-infrastructure")], disk: disk(), known: nil, excluded: []) { _, _ in }
        XCTAssertEqual(cloned, [])
        XCTAssertEqual(result.listings, [:])
        XCTAssertEqual(result.markListings.keys.sorted(), ["acme-infrastructure"])
    }

    func testARenameInAnOrgThatOnlySyncsIsFoundFromItsMarkListing() async {
        let coordinator = CloneCoordinator(
            listRepos: { owner in [self.repo("core-api", owner: owner)] }, clone: { _, _ in .cloned },
            fullName: { owner, _ in "\(owner)/core-api" }
        )
        let api = local("api", owner: "acme-infrastructure", in: Self.code)
        let result = await coordinator.run(
            targets: [], markOnly: [target("acme-infrastructure")], disk: disk(["api"], repos: [api]), known: nil, excluded: []
        ) { _, _ in }
        XCTAssertEqual(result.resolvedOwners[RepoPaths.key(api.url.path)]?.name, "core-api")
    }

    func testARepoThatMayBeTransferredOrRenamedIsLookedUpOnce() async {
        var lookups: [String] = []
        let coordinator = CloneCoordinator(
            listRepos: { owner in owner == "infra" ? [self.repo("deploy", owner: owner)] : [self.repo("web-app", owner: owner)] },
            clone: { _, _ in .cloned },
            fullName: { owner, name in lookups.append("\(owner)/\(name)"); return "infra/\(name)" }
        )
        _ = await coordinator.run(
            targets: [target("eng", folder: "/work/eng"), target("infra", folder: "/work/infra")],
            disk: CloneDisk(entries: ["/work/eng": ["deploy"], "/work/infra": []], repos: [local("deploy", owner: "eng", in: "/work/eng")]),
            known: nil, excluded: []
        ) { _, _ in }
        XCTAssertEqual(lookups, ["eng/deploy"])
    }

    func testAFailedMarkListingIsQuiet() async {
        let coordinator = CloneCoordinator(listRepos: { _ in throw URLError(.timedOut) }, clone: { _, _ in .cloned })
        let result = await coordinator.run(targets: [], markOnly: [target("acme-infrastructure")], disk: disk(), known: nil, excluded: []) { _, _ in }
        XCTAssertTrue(result.failed.isEmpty)
        XCTAssertTrue(result.listingProblems.isEmpty)
        XCTAssertFalse(result.tokenRevoked)
        XCTAssertEqual(result.markListingFailures.count, 1)
    }

    func testARefusedMarkListingIsQuietAndTheCloneTargetsStillClone() async {
        var cloned: [String] = []
        let coordinator = CloneCoordinator(
            listRepos: { owner in
                if owner == "acme-infrastructure" { throw GitHubError.unauthorized }
                return [self.repo("web-app", owner: owner)]
            },
            clone: { repo, _ in cloned.append(repo.name); return .cloned }
        )
        let result = await coordinator.run(
            targets: [target("acme-web")], markOnly: [target("acme-infrastructure", folder: "/Users/someone/Infra")], disk: disk(), known: nil, excluded: []
        ) { _, _ in }
        XCTAssertEqual(cloned, ["web-app"])
        XCTAssertFalse(result.tokenRevoked)
        XCTAssertFalse(result.listingFailed)
        XCTAssertEqual(result.listings.keys.sorted(), ["acme-web"])
        XCTAssertEqual(result.markListings, [:])
        XCTAssertEqual(result.markListingFailures, ["acme-infrastructure: GitHub refused the sign-in"])
    }
}
