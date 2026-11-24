import XCTest
@testable import RepoSync

final class FolderChangeTests: XCTestCase {
    private let code = "/Users/someone/Code"
    private let infra = "/Users/someone/Code/infra"
    private let unplugged = "/Volumes/Backup/Code"

    private func state(
        known: Set<String>? = nil, pending: [String] = [], exclusions: Set<String> = []
    ) -> MovePathState {
        MovePathState(statuses: [], knownPaths: known, pendingDeletionPaths: pending, exclusions: exclusions, resolvedOwners: [:])
    }

    private func carry(
        _ state: MovePathState, from old: [String]? = nil, disk: [String: Set<String>], shared: [String] = []
    ) -> MovePathState {
        FolderChange.carrying(
            from: old ?? [code], to: infra, state: state, entries: { disk[$0] }, sharedFolders: shared
        )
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
        enabled: Bool = true, scanned: [String]? = nil
    ) -> [String] {
        let sources = RepoSources(
            orgs: [OrgFolder(owner: "infra-org", folderPath: infra, enabled: enabled, leftIn: [code, unplugged])], other: nil
        )
        let result = LeftFolders.pruned(
            sources, scanned: scanned ?? [infra, code, unplugged], repos: repos, knownPaths: known, pendingDeletionPaths: pending,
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
}
