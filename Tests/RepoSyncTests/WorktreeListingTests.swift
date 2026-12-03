import XCTest
@testable import RepoSync

final class WorktreeListingTests: XCTestCase {
    private func details(
        repo: String = "api", path: String = "/Users/someone/Code/api-fix", branch: String = "fix/login",
        repoPath: String? = nil, prunable: Bool = false, locked: String? = nil, connected: Bool = true,
        changes: Int = 0, readError: String? = nil, headIsKept: Bool = true, folderCheck: FolderCheck = .gone
    ) -> WorktreeDetails {
        WorktreeDetails(
            repoName: repo, repoPath: repoPath ?? "/Users/someone/Code/\(repo)",
            worktree: Worktree(path: path, branch: branch, locked: locked, prunable: prunable),
            changes: (0..<changes).map { ChangedFile(status: "M", path: "f\($0)") },
            ignoredCount: 0, firstIgnored: nil, hasSubmodules: false, headIsKept: headIsKept,
            lastCommit: nil, driveConnected: connected, readError: readError, folderCheck: prunable ? folderCheck : nil
        )
    }

    func testChangesColumnText() {
        XCTAssertEqual(WorktreeChanges(details()).text, "Clean")
        XCTAssertEqual(WorktreeChanges(details(changes: 1)).text, "1 file")
        XCTAssertEqual(WorktreeChanges(details(changes: 3)).text, "3 files")
        XCTAssertEqual(WorktreeChanges(details(prunable: true)).text, "Folder is gone")
        XCTAssertEqual(WorktreeChanges(details(readError: "Timed out")).text, "Couldn't read")
    }

    func testDisconnectedDriveWinsOverGoneFolder() {
        XCTAssertEqual(WorktreeChanges(details(prunable: true, connected: false)).text, "Drive not connected")
    }

    func testFilterMatchesRepoBranchAndFolder() {
        let entry = details(repo: "billing-service", path: "/Users/someone/Code/billing-totals", branch: "fix/totals")
        XCTAssertTrue(WorktreeListing.matches(entry, query: "BILLING"))
        XCTAssertTrue(WorktreeListing.matches(entry, query: "fix/tot"))
        XCTAssertTrue(WorktreeListing.matches(entry, query: "billing-totals"))
        XCTAssertTrue(WorktreeListing.matches(entry, query: "  "))
        XCTAssertFalse(WorktreeListing.matches(entry, query: "refunds"))
    }

    func testFooterCountsWorktreesAndRepos() {
        let all = [details(repo: "api"), details(repo: "api", path: "/x/2"), details(repo: "web")]
        XCTAssertEqual(WorktreeListing.footer(shown: 3, all: all), "3 worktrees in 2 repos")
        XCTAssertEqual(WorktreeListing.footer(shown: 1, all: all), "Showing 1 of 3 worktrees")
    }

    func testFooterSingular() {
        XCTAssertEqual(WorktreeListing.footer(shown: 1, all: [details()]), "1 worktree in 1 repo")
    }

    func testFooterMentionsGoneFolders() {
        let one = [details(), details(path: "/x/gone", prunable: true)]
        XCTAssertEqual(WorktreeListing.footer(shown: 2, all: one), "2 worktrees in 1 repo · 1 folder is gone")
        let two = one + [details(path: "/x/gone2", prunable: true)]
        XCTAssertEqual(WorktreeListing.footer(shown: 3, all: two), "3 worktrees in 1 repo · 2 folders are gone")
    }

    func testStaleCountSkipsUnmountedDrives() {
        let all = [details(path: "/x/a", prunable: true), details(repo: "web", path: "/Volumes/Off/b", prunable: true, connected: false)]
        XCTAssertEqual(WorktreeListing.staleCount(all), 1)
        XCTAssertEqual(WorktreeListing.footer(shown: 2, all: all), "2 worktrees in 2 repos · 1 folder is gone")
    }

    func testStaleCountCountsEachGoneFolderEvenInARepoWithAnUnmountedEntry() {
        let all = [
            details(path: "/x/a", prunable: true),
            details(repo: "web", path: "/x/b", prunable: true), details(repo: "web", path: "/Volumes/Off/c", prunable: true, connected: false)
        ]
        XCTAssertEqual(WorktreeListing.staleCount(all), 2)
    }

    func testOnlyAGoneFolderCanBeCleared() {
        XCTAssertTrue(WorktreeListing.canClear(details(prunable: true)))
        XCTAssertFalse(WorktreeListing.canClear(details(path: "/Volumes/Off/c", prunable: true, connected: false)))
        XCTAssertFalse(WorktreeListing.canClear(details(prunable: true, locked: "")))
        XCTAssertFalse(WorktreeListing.canClear(details()))
        XCTAssertFalse(WorktreeListing.canClear(details(prunable: true, folderCheck: .unsure)))
        XCTAssertFalse(WorktreeListing.canClear(details(branch: "detached", prunable: true, headIsKept: false)))
        XCTAssertTrue(WorktreeListing.canClear(details(branch: "detached", prunable: true, headIsKept: true)))
    }

    func testAbsenceNamesTheDrive() {
        XCTAssertEqual(WorktreeAbsence(details(path: "/Volumes/Backup/api", prunable: true, connected: false)), .driveNotConnected(drive: "Backup"))
        XCTAssertEqual(WorktreeAbsence(details(prunable: true)), .folderGone)
        XCTAssertEqual(WorktreeAbsence(details(prunable: true, folderCheck: .unsure)), .cantTell)
        XCTAssertEqual(WorktreeChanges(details(prunable: true, folderCheck: .unsure)).text, "Folder not found")
        let unchecked = WorktreeDetails(
            repoName: "api", repoPath: "/r", worktree: Worktree(path: "/x/a", branch: "b", prunable: true), changes: [], ignoredCount: 0,
            firstIgnored: nil, hasSubmodules: false, headIsKept: true, lastCommit: nil, driveConnected: true, readError: nil
        )
        XCTAssertEqual(WorktreeAbsence(unchecked), .cantTell, "an entry nobody checked is never read as gone")
        XCTAssertNil(WorktreeAbsence(details()))
        let all = [details(path: "/Volumes/Backup/api", prunable: true, connected: false), details(path: "/x/gone", prunable: true)]
        let repo = "/Users/someone/Code/api"
        XCTAssertEqual(WorktreeAbsence.of(WorktreeKey(repoPath: repo, path: "/x/gone"), in: all), .folderGone)
        XCTAssertEqual(WorktreeAbsence.of(.inWorktree(branch: "b", path: "/Volumes/Backup/api"), repoPath: repo, in: all), .driveNotConnected(drive: "Backup"))
        XCTAssertNil(WorktreeAbsence.of(.usual(branch: "b"), repoPath: repo, in: all))
        XCTAssertNil(WorktreeAbsence.of(WorktreeKey(repoPath: repo, path: "/x/elsewhere"), in: all))
    }

    func testKeptCountsGoneDetachedEntriesWhoseCommitsNoBranchKeeps() {
        let all = [
            details(path: "/x/a", branch: "detached", prunable: true, headIsKept: false),
            details(path: "/x/b", branch: "detached", prunable: true, headIsKept: true),
            details(path: "/x/c", branch: "detached", prunable: true, locked: "", headIsKept: false),
            details(path: "/Volumes/Off/d", branch: "detached", prunable: true, connected: false, headIsKept: false)
        ]
        XCTAssertEqual(WorktreeListing.keptCount(all), 1)
        XCTAssertEqual(WorktreeListing.staleCount(all), 1)
        XCTAssertEqual(WorktreeListing.footer(shown: 4, all: all), "4 worktrees in 1 repo · 2 folders are gone")
    }

    func testStaleCountLeavesOutLockedEntriesBecausePruneKeepsThem() {
        let all = [details(path: "/x/a", prunable: true), details(path: "/x/b", prunable: true, locked: "on a stick")]
        XCTAssertEqual(WorktreeListing.staleCount(all), 1)
    }

    func testSinglePathNeedsExactlyOne() {
        XCTAssertNil(WorktreeListing.singlePath(Set<String>()))
        XCTAssertEqual(WorktreeListing.singlePath(["/a"]), "/a")
        XCTAssertNil(WorktreeListing.singlePath(["/a", "/b"]))
    }

    func testCleanUpTitleSingular() {
        XCTAssertEqual(WorktreeListing.cleanUpTitle(stale: 1), "Clear 1 entry whose folder is gone")
        XCTAssertEqual(WorktreeListing.cleanUpTitle(stale: 3), "Clear 3 entries whose folders are gone")
    }

    func testASingleWorktreeTargetIgnoresSelectedOnesThatAreHidden() {
        XCTAssertEqual(WorktreeListing.singlePath(["/a", "/b"], among: ["/b", "/c"]), "/b")
        XCTAssertNil(WorktreeListing.singlePath(["/a", "/b"], among: ["/a", "/b"]))
        XCTAssertNil(WorktreeListing.singlePath(["/a"], among: ["/b"]))
    }

    func testEntriesAtTheSamePathInTwoReposAreToldApartByRepo() {
        let first = details(repo: "acme-api", path: "/x/wt", repoPath: "/code/acme-api", prunable: true)
        let second = details(repo: "acme-web", path: "/x/wt", repoPath: "/code/acme-web", prunable: true, connected: false)
        let all = [first, second]

        XCTAssertNotEqual(first.key, second.key)
        XCTAssertEqual(WorktreeListing.entry(second.key, in: all)?.repoName, "acme-web")
        XCTAssertEqual(WorktreeListing.entry(first.key, in: all)?.repoName, "acme-api")
        XCTAssertNil(WorktreeListing.entry(WorktreeKey(repoPath: "/code/other", path: "/x/wt"), in: all))
        let mode = RestoreMode.inWorktree(branch: "b", path: "/x/wt")
        XCTAssertEqual(WorktreeAbsence.of(mode, repoPath: "/code/acme-web", in: all), .driveNotConnected(drive: nil))
        XCTAssertEqual(WorktreeAbsence.of(mode, repoPath: "/code/acme-api", in: all), .folderGone)
    }
}
