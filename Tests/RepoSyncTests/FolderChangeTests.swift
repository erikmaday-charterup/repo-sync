import XCTest
@testable import RepoSync

final class FolderChangeTests: XCTestCase {
    private let code = "/Users/someone/Code"
    private let infra = "/Users/someone/Code/infra"
    private let unplugged = "/Volumes/Backup/Code"

    private func state(
        known: Set<String>? = nil, pending: [String] = [], exclusions: Set<String> = [], githubNames: [String: String] = [:],
        archived: Set<String> = []
    ) -> MovePathState {
        MovePathState(
            statuses: [], knownPaths: known, pendingDeletionPaths: pending, exclusions: exclusions, resolvedOwners: [:], githubNames: githubNames,
            archivedPaths: archived
        )
    }

    private func carry(
        _ state: MovePathState, from old: [String]? = nil, disk: [String: Set<String>], shared: [String] = []
    ) -> MovePathState {
        FolderChange.carrying(
            from: old ?? [code], to: infra, state: state, entries: { disk[$0] }, sharedFolders: shared
        )
    }

    func testAGoneRepoWhoseFolderHadAnotherNameFollowsTheOrgUnderItsGitHubName() {
        let before = state(known: [code + "/backend", code + "/gone"], pending: [code + "/backend"], githubNames: [code + "/backend": "core-api"])

        let after = carry(before, disk: [code: [], infra: []])

        XCTAssertEqual(after.knownPaths, [infra + "/core-api", infra + "/gone"])
        XCTAssertEqual(after.pendingDeletionPaths, [infra + "/core-api"])
    }

    func testARecordNeverLandsOnAWorkingCloneHeldInTheNewFolderUnderItsGitHubName() {
        let before = state(
            known: [code + "/backend"], pending: [code + "/backend"], exclusions: [code + "/backend"], githubNames: [code + "/backend": "core-api"]
        )

        let after = carry(before, disk: [code: [], infra: ["core-api"]])

        XCTAssertEqual(after.exclusions, [code + "/backend"])
        XCTAssertEqual(after.pendingDeletionPaths, [code + "/backend"])
        XCTAssertEqual(after.knownPaths, [code + "/backend"])
    }

    // A repo still on disk keeps its archived mark until it moves; marks of repos that are gone drop at the next sync.
    func testArchivedMarksStayAsTheyAreWhenAFolderChangesOrIsForgotten() {
        let marks: Set<String> = [RepoPaths.key(code + "/web"), RepoPaths.key(unplugged + "/deploy")]

        XCTAssertEqual(carry(state(archived: marks), disk: [code: ["web"], infra: []]).archivedPaths, marks)
        XCTAssertEqual(LeftFolders.forgetting(unplugged, of: "infra-org", in: leftSources(), state: state(archived: marks)).state.archivedPaths, marks)
    }

    // MARK: Exclusions

    func testExclusionsOfReposNotClonedFollowTheOrgAndStayBehindToo() {
        let before = state(exclusions: [code + "/skip-a", code + "/skip-b", code + "/here"])

        let after = carry(before, disk: [code: ["here"], infra: []])

        XCTAssertEqual(after.exclusions, [code + "/skip-a", code + "/skip-b", code + "/here", infra + "/skip-a", infra + "/skip-b"])
    }

    func testAFolderThatCantBeReadStillHasEveryExclusionCopiedAndLosesNothing() {
        let before = state(known: [unplugged + "/gone"], pending: [unplugged + "/gone"], exclusions: [unplugged + "/skip", unplugged + "/here"])

        let after = carry(before, from: [unplugged], disk: [infra: []])

        XCTAssertEqual(after.exclusions, [unplugged + "/skip", unplugged + "/here", infra + "/skip", infra + "/here"])
        XCTAssertEqual(after.knownPaths, before.knownPaths)
        XCTAssertEqual(after.pendingDeletionPaths, before.pendingDeletionPaths)
    }

    // MARK: Known and pending deletions

    func testGoneReposAndPendingDeletionsMoveToTheNewFolder() {
        let before = state(known: [code + "/gone", code + "/here", code + "/asked"], pending: [code + "/asked"])

        let after = carry(before, disk: [code: ["here"], infra: []])

        XCTAssertEqual(after.knownPaths, [code + "/here", infra + "/gone", infra + "/asked"])
        XCTAssertEqual(after.pendingDeletionPaths, [infra + "/asked"])
    }

    func testAKnownRepoStaysKnownInAnOldFolderAnotherRowStillUses() {
        let before = state(known: [code + "/gone"])

        let after = carry(before, disk: [code: [], infra: []], shared: [code + "/"])

        XCTAssertEqual(after.knownPaths, [code + "/gone", infra + "/gone"])
    }

    func testAPendingDeletionInAnOldFolderAnotherRowUsesStaysThere() {
        let before = state(known: [code + "/gone"], pending: [code + "/gone"])

        let after = carry(before, disk: [code: [], infra: []], shared: [code])

        XCTAssertEqual(after.pendingDeletionPaths, [code + "/gone"])
    }

    func testANameAlreadyInTheNewFolderIsLeftAlone() {
        let before = state(known: [code + "/docs"], pending: [code + "/docs"], exclusions: [code + "/docs"])

        let after = carry(before, disk: [code: [], infra: ["docs"]])

        XCTAssertEqual(after.knownPaths, [code + "/docs"])
        XCTAssertEqual(after.pendingDeletionPaths, [code + "/docs"])
        XCTAssertEqual(after.exclusions, [code + "/docs"])
    }

    func testNothingKnownStaysNothingKnown() {
        XCTAssertNil(carry(state(pending: [code + "/x"]), disk: [code: [], infra: []]).knownPaths)
    }

    // MARK: Left folders

    private func repo(_ name: String, owner: String, in folder: String) -> RepoRef {
        RepoRef(name: name, url: URL(fileURLWithPath: folder + "/" + name), owner: owner, folder: folder)
    }

    private func pruned(
        repos: [RepoRef] = [], known: Set<String>? = nil, pending: [String] = [], existing: Set<String> = [], readable: Set<String>? = nil,
        enabled: Bool = true, scanned: [String]? = nil, busy: Bool = false
    ) -> [String] {
        let sources = RepoSources(
            orgs: [OrgFolder(owner: "infra-org", folderPath: infra, enabled: enabled, leftIn: [code, unplugged])], other: nil
        )
        let result = LeftFolders.pruned(
            sources, scanned: scanned ?? [infra, code, unplugged], repos: repos, knownPaths: known, pendingDeletionPaths: pending, busy: busy,
            exists: { existing.contains($0) }, readable: { (readable ?? [code]).contains($0) }
        )
        return result.orgs[0].leftIn
    }

    func testALeftFolderWithNothingOfTheOrgsIsDroppedButOneThatCantBeReadStays() {
        XCTAssertEqual(pruned(repos: [repo("api", owner: "other-org", in: code)], known: [code + "/api"], existing: [code + "/api"]), [unplugged])
    }

    func testALeftFolderStaysWhileItHoldsTheOrgsRepoAGoneRepoOrAPendingDeletion() {
        XCTAssertEqual(pruned(repos: [repo("deploy", owner: "Infra-Org", in: code)]), [code, unplugged])
        XCTAssertEqual(pruned(known: [code + "/gone"]), [code, unplugged])
        XCTAssertEqual(pruned(pending: [code + "/gone"]), [code, unplugged])
    }

    func testALeftFolderThatWasntScannedIsNeverDropped() {
        XCTAssertEqual(pruned(scanned: [infra, code + "/elsewhere"]), [code, unplugged])
        XCTAssertEqual(pruned(scanned: [infra, code + "/"]), [unplugged])
    }

    func testAnUntickedOrgKeepsItsLeftFoldersForWhenItsTickedAgain() {
        XCTAssertEqual(pruned(enabled: false), [code, unplugged])
    }

    func testNothingIsDroppedWhileASyncOrAMoveRunsSoClonesInFlightKeepTheirFolder() {
        XCTAssertEqual(pruned(), [unplugged])
        XCTAssertEqual(pruned(busy: true), [code, unplugged])
    }

    // MARK: Clone it again

    private func gh(_ name: String) -> GitHubRepo {
        GitHubRepo(name: name, cloneURL: URL(string: "https://github.com/infra-org/\(name).git")!, sizeKB: 1, archived: false, owner: "infra-org")
    }

    func testCloneItAgainWorksTheFirstTimeAfterAFolderChangeThatLeftASharedFolder() {
        let before = RepoSources(orgs: [OrgFolder(owner: "infra-org", folderPath: code, enabled: true)], other: OtherRepos(enabled: true, folderPath: code))
        let carried = FolderChange.carrying(
            from: OrganizationRows.oldFolders(of: "infra-org", in: before), to: infra,
            state: MovePathState(
                statuses: [], knownPaths: [code + "/deploy", code + "/gone"], pendingDeletionPaths: [code + "/gone"], exclusions: [],
                resolvedOwners: [:], githubNames: [:], archivedPaths: []
            ),
            entries: { $0 == self.code ? ["deploy"] : [] }, sharedFolders: OrganizationRows.foldersUsed(byOthersThan: "infra-org", in: before)
        )
        let sources = OrganizationRows.changingFolder(of: "infra-org", to: infra, in: before)
        let disk = CloneDisk(entries: [infra: [], code: ["deploy"]], repos: [repo("deploy", owner: "infra-org", in: code)])
        let listing = [(target: sources.orgs[0], repos: [gh("deploy"), gh("gone")])]
        let asked = ClonePlanner.plan(listings: listing, disk: disk, known: carried.knownPaths, excluded: [])
        XCTAssertEqual(asked.jobs, [])
        XCTAssertEqual(asked.deleted, [infra + "/gone"])

        let forgotten = LeftFolders.remembered(with: infra + "/gone", in: sources)
        let known = forgotten.reduce(carried.knownPaths ?? []) { Set(RepoPaths.removing($1, from: $0)) }
        let next = ClonePlanner.plan(listings: listing, disk: disk, known: known, excluded: [])

        XCTAssertEqual(forgotten, [infra + "/gone", code + "/gone"])
        XCTAssertEqual(next.deleted, [])
        XCTAssertEqual(next.jobs.map(\.path), [infra + "/gone"])
    }

    func testForgettingARepoLeavesOtherOrgsFoldersAlone() {
        let sources = RepoSources(
            orgs: [
                OrgFolder(owner: "eng-org", folderPath: code, enabled: true),
                OrgFolder(owner: "infra-org", folderPath: infra, enabled: true, leftIn: [code])
            ],
            other: nil
        )

        XCTAssertEqual(LeftFolders.remembered(with: code + "/api", in: sources), [code + "/api"])
    }

    // MARK: Forgetting a left folder

    private func leftSources(shared: Bool = false) -> RepoSources {
        RepoSources(
            orgs: [OrgFolder(owner: "infra-org", folderPath: infra, enabled: true, leftIn: [unplugged, code])],
            other: shared ? OtherRepos(enabled: true, folderPath: unplugged) : nil
        )
    }

    private var leftState: MovePathState {
        state(
            known: [infra + "/vpc", unplugged + "/deploy", unplugged + "/dns", code + "/web"],
            pending: [unplugged + "/dns", code + "/gone"], exclusions: [unplugged + "/secrets", code + "/skip"]
        )
    }

    func testForgettingALeftFolderMakesItsReposKnownButGoneInTheOrgsOwnFolder() {
        let forgotten = LeftFolders.forgetting(unplugged + "/", of: "Infra-Org", in: leftSources(), state: leftState)

        XCTAssertEqual(forgotten.sources.orgs[0].leftIn, [code])
        XCTAssertEqual(forgotten.state.knownPaths, [infra + "/vpc", infra + "/deploy", infra + "/dns", code + "/web"])
        XCTAssertEqual(forgotten.state.pendingDeletionPaths, [infra + "/dns", code + "/gone"])
        XCTAssertEqual(forgotten.state.exclusions, [unplugged + "/secrets", infra + "/secrets", code + "/skip"])
    }

    func testAfterForgettingTheNextSyncAsksAboutThoseReposAndClonesNothing() {
        let forgotten = LeftFolders.forgetting(unplugged, of: "infra-org", in: leftSources(), state: leftState)
        let disk = CloneDisk(
            entries: [infra: ["vpc"], code: ["web"]],
            repos: [repo("vpc", owner: "infra-org", in: infra), repo("web", owner: "infra-org", in: code)]
        )
        let listing = [(target: forgotten.sources.orgs[0], repos: [gh("vpc"), gh("deploy"), gh("dns"), gh("secrets"), gh("web")])]

        let plan = ClonePlanner.plan(listings: listing, disk: disk, known: forgotten.state.knownPaths, excluded: forgotten.state.exclusions)

        XCTAssertEqual(plan.jobs, [])
        XCTAssertEqual(plan.deleted, [infra + "/deploy", infra + "/dns"])
    }

    func testForgettingAFolderAnotherRowStillUsesKeepsThatRowsRecords() {
        let forgotten = LeftFolders.forgetting(unplugged, of: "infra-org", in: leftSources(shared: true), state: leftState)

        XCTAssertEqual(forgotten.sources.orgs[0].leftIn, [code])
        XCTAssertEqual(forgotten.sources.other, OtherRepos(enabled: true, folderPath: unplugged))
        XCTAssertEqual(
            forgotten.state.knownPaths,
            [infra + "/vpc", unplugged + "/deploy", unplugged + "/dns", infra + "/deploy", infra + "/dns", code + "/web"]
        )
        XCTAssertEqual(forgotten.state.pendingDeletionPaths, [unplugged + "/dns", code + "/gone"])
    }

    func testForgettingAFolderTheOrgNeverLeftChangesNothing() {
        let forgotten = LeftFolders.forgetting("/Users/someone/Elsewhere", of: "infra-org", in: leftSources(), state: leftState)

        XCTAssertEqual(forgotten.sources, leftSources())
        XCTAssertEqual(forgotten.state.knownPaths, leftState.knownPaths)
        XCTAssertEqual(forgotten.state.exclusions, leftState.exclusions)
    }

    func testForgettingKeepsOnlyTheNamesTheOrgListsWhenItsListingIsKnown() {
        let forgotten = LeftFolders.forgetting(unplugged, of: "infra-org", in: leftSources(), state: leftState, listed: ["Deploy", "vpc"])

        XCTAssertEqual(forgotten.state.knownPaths, [infra + "/vpc", infra + "/deploy", code + "/web"])
    }

    func testForgettingAFolderAnotherRowUsesCopiesOnlyTheNamesTheOrgLists() {
        let forgotten = LeftFolders.forgetting(unplugged, of: "infra-org", in: leftSources(shared: true), state: leftState, listed: ["deploy"])

        XCTAssertEqual(
            forgotten.state.knownPaths, [infra + "/vpc", unplugged + "/deploy", unplugged + "/dns", infra + "/deploy", code + "/web"]
        )
    }

    func testForgettingCarriesARepoWhoseFolderHadAnotherNameUnderItsListedGitHubName() {
        let before = state(known: [unplugged + "/backend"], githubNames: [unplugged + "/backend": "core-api"])

        let forgotten = LeftFolders.forgetting(unplugged, of: "infra-org", in: leftSources(), state: before, listed: ["core-api"])

        XCTAssertEqual(forgotten.state.knownPaths, [infra + "/core-api"])
        XCTAssertEqual(forgotten.state.githubNames, [:])
    }

    func testForgettingWithoutAListingCarriesARepoWhoseFolderHadAnotherNameUnderItsGitHubName() {
        let before = state(known: [unplugged + "/backend"], githubNames: [unplugged + "/backend": "core-api"])

        let forgotten = LeftFolders.forgetting(unplugged, of: "infra-org", in: leftSources(), state: before)

        XCTAssertEqual(forgotten.state.knownPaths, [infra + "/core-api"])
        XCTAssertEqual(forgotten.state.githubNames, [:])
    }

    func testForgettingCarriesARepoWithNoGitHubNameEntryUnderItsFolderName() {
        let before = state(known: [unplugged + "/web-app"], githubNames: [code + "/backend": "core-api"])

        let forgotten = LeftFolders.forgetting(unplugged, of: "infra-org", in: leftSources(), state: before, listed: ["web-app"])

        XCTAssertEqual(forgotten.state.knownPaths, [infra + "/web-app"])
        XCTAssertEqual(forgotten.state.githubNames, [code + "/backend": "core-api"])
    }
}
