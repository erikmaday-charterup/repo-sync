import XCTest
@testable import RepoSync

@MainActor
final class LocalWorkReaderBranchTests: XCTestCase {
    private var world: SandboxWorld!
    private var clone: URL!

    override func setUp() async throws {
        try await super.setUp()
        world = try SandboxWorld()
        try world.makeOrigin("acme-web", "api")
        clone = try world.clone("acme-web", "api", into: "Code")
    }

    override func tearDown() async throws {
        await world?.cleanup()
        world = nil
        try await super.tearDown()
    }

    private func work(proofs: [String: MergedProof] = [:]) async -> LocalWork {
        let listing = await LocalBranches.list(in: clone)
        return await LocalWorkReader.branchWork(repoName: "api", repo: clone, listing: listing, proofs: proofs)
    }

    private func kinds(_ work: LocalWork) -> [String: LocalWorkKind] {
        Dictionary(uniqueKeysWithValues: work.items.compactMap { item in item.branch.map { ($0, item.kind) } })
    }

    func testABranchAheadOfGitHubIsListedWithItsOwnCommitsOnly() async throws {
        try world.git(["switch", "-c", "feature/login-form"], in: clone)
        try world.git(["commit", "--allow-empty", "-m", "one"], in: clone)
        try world.git(["push", "-u", "origin", "feature/login-form"], in: clone)
        try world.advanceOrigin("acme-web", "api")
        try world.git(["fetch", "origin"], in: clone)
        try world.git(["merge", "--no-edit", "origin/main"], in: clone)   // one local merge commit; main's commits are on GitHub
        try world.git(["commit", "--allow-empty", "-m", "two"], in: clone)
        let found = await work()
        XCTAssertEqual(kinds(found), ["feature/login-form": .commits(2)])
    }

    func testNeverPushedAndPushedWithoutTrackingAreToldApart() async throws {
        try world.git(["switch", "-c", "spike/new-cache"], in: clone)
        try world.git(["commit", "--allow-empty", "-m", "one"], in: clone)
        try world.git(["switch", "-c", "chore/typos", "main"], in: clone)
        try world.git(["commit", "--allow-empty", "-m", "typos"], in: clone)   // a different message, or both branches would share one commit
        try world.git(["push", "origin", "chore/typos"], in: clone)        // no -u
        let before = await work()
        XCTAssertEqual(kinds(before), ["spike/new-cache": .neverPushed(1)])
        try world.git(["commit", "--allow-empty", "-m", "more typos"], in: clone)
        let after = await work()
        XCTAssertEqual(kinds(after), ["spike/new-cache": .neverPushed(1), "chore/typos": .commits(1)])
    }

    func testTheDefaultBranchAheadIsListedAndABranchInStepIsNot() async throws {
        try world.git(["commit", "--allow-empty", "-m", "local"], in: clone)
        try world.git(["switch", "-c", "old/experiment", "origin/main"], in: clone)   // tracks origin/main and is in step with it
        try world.git(["switch", "main"], in: clone)
        let found = await work()
        XCTAssertEqual(kinds(found), ["main": .commits(1)])
        XCTAssertEqual(found.items.first?.lastTouched != nil, true)
    }

    func testAGoneBranchIsListedUntilItHasMergedProof() async throws {
        let tip = try world.makeBranchDeletedOnGitHub("feature/login-form", in: clone, org: "acme-web", name: "api", merged: .squash)
        let found = await work()
        XCTAssertEqual(found.items.map(\.branch), ["feature/login-form"])
        if case .goneOnGitHub = found.items[0].kind {} else { XCTFail("not gone") }
        let proven = await work(proofs: ["feature/login-form": MergedProof(merged: true, mergedHeads: [tip])])
        XCTAssertEqual(proven.items, [])
    }

    func testCommitsAddedAfterAMergedPullRequestAreCountedAlone() async throws {
        let merged = try world.makeBranchDeletedOnGitHub("feature/login-form", in: clone, org: "acme-web", name: "api", merged: .squash)
        try world.git(["switch", "feature/login-form"], in: clone)
        try world.git(["commit", "--allow-empty", "-m", "after the merge"], in: clone)
        let proof = MergedProof(merged: false, mergedHeads: [merged, String(repeating: "f", count: 40)])  // the second head isn't in the clone
        let found = await work(proofs: ["feature/login-form": proof])
        XCTAssertEqual(kinds(found), ["feature/login-form": .goneOnGitHub(1)])
    }

    func testACommitOnAnyRemoteCountsAsPushed() async throws {
        try world.makeOrigin("other-org", "api")
        try world.git(["remote", "add", "fork", world.bare("other-org", "api").path], in: clone)
        try world.git(["switch", "-c", "fix/rate-limits"], in: clone)
        try world.git(["commit", "--allow-empty", "-m", "one"], in: clone)
        try world.git(["push", "-u", "fork", "fix/rate-limits"], in: clone)
        let found = await work()
        XCTAssertEqual(found.items, [])
    }

    func testARepoWithNoRemoteRefsListsEverythingAsNeverPushed() async throws {
        let personal = try world.folder("Code/notes")
        try world.git(["init", "-b", "main"], in: personal)
        try world.git(["commit", "--allow-empty", "-m", "one"], in: personal)
        try world.git(["commit", "--allow-empty", "-m", "two"], in: personal)
        let listing = await LocalBranches.list(in: personal)
        let found = await LocalWorkReader.branchWork(repoName: "notes", repo: personal, listing: listing, proofs: [:])
        XCTAssertEqual(found.items.map(\.kind), [.neverPushed(2)])
        XCTAssertEqual(found.failures, [])
    }

    func testABranchAndATagWithTheSameNameCountTheBranch() async throws {
        try world.git(["tag", "release", "main"], in: clone)
        try world.git(["switch", "-c", "release"], in: clone)
        try world.git(["commit", "--allow-empty", "-m", "one"], in: clone)
        let found = await work()
        XCTAssertEqual(kinds(found), ["release": .neverPushed(1)])
    }

    func testALocalBranchIsNotPushedJustBecauseAnotherNameEndsWithIt() async throws {
        try world.git(["switch", "-c", "chore/typos"], in: clone)
        try world.git(["commit", "--allow-empty", "-m", "typos"], in: clone)
        try world.git(["push", "origin", "chore/typos"], in: clone)
        try world.git(["switch", "-c", "typos", "main"], in: clone)
        try world.git(["commit", "--allow-empty", "-m", "more typos"], in: clone)
        let found = await work()
        XCTAssertEqual(kinds(found), ["typos": .neverPushed(1)])
    }

    func testAnUnreadableListingIsAFailureNotAnEmptyList() async throws {
        let found = await LocalWorkReader.branchWork(repoName: "api", repo: clone, listing: .unreadable("fatal: not a git repository"), proofs: [:])
        XCTAssertEqual(found, LocalWork(items: [], failures: [
            LocalWorkFailure(name: "api", path: clone.path, part: .branches, reason: "fatal: not a git repository")
        ]))
    }

    func testUnreadableRemotesAreTheirOwnFailureOncePerRepo() async throws {
        for branch in ["spike/new-cache", "old/experiment"] {
            try world.git(["switch", "-c", branch, "main"], in: clone)
            try world.git(["commit", "--allow-empty", "-m", branch], in: clone)
        }
        let listing = await LocalBranches.list(in: clone)
        try world.git(["config", "--add", "remote.origin.fetch", "::"], in: clone)   // an invalid refspec stops `git remote` but not the count
        let found = await LocalWorkReader.branchWork(repoName: "api", repo: clone, listing: listing, proofs: [:])
        XCTAssertEqual(found.items, [])
        XCTAssertEqual(found.failures, [LocalWorkFailure(name: "api", path: clone.path, part: .branches, reason: LocalWorkCopy.remotesUnread)])
    }

    func testACommitCountThatCannotBeReadIsABranchesFailure() async throws {
        let missing = LocalBranch(name: "spike/new-cache", tip: String(repeating: "f", count: 40), upstream: "", state: .none, tipDate: nil)
        let found = await LocalWorkReader.branchWork(repoName: "api", repo: clone, listing: .listed([missing, missing]), proofs: [:])
        XCTAssertEqual(found.items, [])
        XCTAssertEqual(found.failures, [LocalWorkFailure(name: "api", path: clone.path, part: .branches, reason: LocalWorkCopy.commitsUncounted)])
    }
}
