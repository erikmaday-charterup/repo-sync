import XCTest
@testable import RepoSync

private let code = "/Users/someone/Code"

final class ClonePlannerTests: XCTestCase {
    private func target(_ owner: String, folder: String = code) -> OrgFolder {
        OrgFolder(owner: owner, folderPath: folder, enabled: true)
    }

    private func disk(_ entries: Set<String> = [], in folder: String = code, repos: [RepoRef] = []) -> CloneDisk {
        CloneDisk(entries: [folder: entries], repos: repos)
    }

    private func local(_ name: String, owner: String, in folder: String = code, originName: String? = nil) -> RepoRef {
        RepoRef(name: name, url: URL(fileURLWithPath: "\(folder)/\(name)"), owner: owner, folder: folder, originName: originName)
    }

    private func repo(_ name: String, archived: Bool = false, owner: String = "test-org") -> GitHubRepo {
        GitHubRepo(
            name: name,
            cloneURL: URL(string: "https://github.com/\(owner)/\(name).git")!,
            sizeKB: 1,
            archived: archived,
            owner: owner
        )
    }

    func testARepoIsPresentUnderItsGitHubNameOrItsFolderName() {
        let disk = disk(["backend", "api"], repos: [local("backend", owner: "test-org", originName: "core-api"), local("api", owner: "test-org", originName: "legacy-api")])
        let plan = ClonePlanner.plan(listings: [(target("test-org"), [repo("core-api"), repo("api"), repo("web-app")])], disk: disk, known: nil, excluded: [], unconfirmed: [])
        XCTAssertEqual(plan.jobs.map(\.repo.name), ["web-app"])
        XCTAssertEqual(plan.clashes, [])
    }

    func testTheSameRepoInTwoFoldersIsNotClonedAThirdTime() {
        let other = "/Users/someone/Work"
        let disk = CloneDisk(
            entries: [code: ["backend"], other: ["core-api-copy"]],
            repos: [
                local("backend", owner: "acme-web", in: code, originName: "core-api"),
                local("core-api-copy", owner: "acme-web", in: other, originName: "core-api"),
            ]
        )
        let plan = ClonePlanner.plan(listings: [(target("acme-web", folder: other), [repo("core-api", owner: "acme-web")])], disk: disk, known: nil, excluded: [], unconfirmed: [])
        XCTAssertEqual(plan.jobs.map(\.repo.name), [])
    }

    func testRepoWhoseCloneFailedIsPlannedAgainNextSync() {
        let plan = ClonePlanner.plan(orgRepos: [repo("big")], present: [], occupiedBy: [:], known: ["other"], excluded: [])

        XCTAssertEqual(plan.toClone.map(\.name), ["big"])
        XCTAssertEqual(plan.deleted, [])
    }

    func testRepoOfThisOrgAlreadyInAnotherConfiguredFolderIsNotCloned() {
        let plan = ClonePlanner.plan(orgRepos: [repo("left-behind"), repo("new")], present: ["left-behind"], occupiedBy: [:], known: nil, excluded: [])

        XCTAssertEqual(plan.toClone.map(\.name), ["new"])
        XCTAssertEqual(plan.clashes, [])
    }

    func testNameInTheFolderOwnedByAnotherOrgIsAClashNotACloneOrDeletion() {
        let docs = repo("docs", owner: "acme-sales")
        let plan = ClonePlanner.plan(
            orgRepos: [docs, repo("ops", owner: "acme-sales")],
            present: [],
            occupiedBy: ["Docs": "acme-engineering"],
            known: ["docs"],
            excluded: []
        )

        XCTAssertEqual(plan.clashes, [docs])
        XCTAssertEqual(plan.toClone.map(\.name), ["ops"])
        XCTAssertEqual(plan.deleted, [])
    }

    func testNameInTheFolderOwnedByTheSameOrgIsNeitherClonedNorAClash() {
        let plan = ClonePlanner.plan(orgRepos: [repo("docs")], present: [], occupiedBy: ["docs": "Test-Org"], known: nil, excluded: [])

        XCTAssertEqual(plan.toClone, [])
        XCTAssertEqual(plan.clashes, [])
        XCTAssertEqual(plan.deleted, [])
    }

    func testExcludedOrArchivedRepoIsNeverAClash() {
        let plan = ClonePlanner.plan(
            orgRepos: [repo("skip"), repo("old", archived: true)],
            present: [],
            occupiedBy: ["skip": "other-org", "old": "other-org"],
            known: nil,
            excluded: ["skip"]
        )

        XCTAssertEqual(plan.clashes, [])
        XCTAssertEqual(plan.toClone, [])
    }

    func testFirstRunClonesMissingAndDetectsNoDeletions() {
        let plan = ClonePlanner.plan(
            orgRepos: [repo("a"), repo("b"), repo("c")],
            present: ["a"],
            occupiedBy: [:],
            known: nil,
            excluded: []
        )

        XCTAssertEqual(plan.toClone.map(\.name), ["b", "c"])
        XCTAssertEqual(plan.deleted, [])
    }

    func testArchivedRepoIsNotCloned() {
        let plan = ClonePlanner.plan(
            orgRepos: [repo("old", archived: true), repo("live")],
            present: [],
            occupiedBy: [:],
            known: nil,
            excluded: []
        )

        XCTAssertEqual(plan.toClone.map(\.name), ["live"])
    }

    func testExcludedRepoIsNotClonedOrReportedDeleted() {
        let plan = ClonePlanner.plan(
            orgRepos: [repo("skip-me"), repo("keep")],
            present: ["keep"],
            occupiedBy: [:],
            known: ["skip-me", "keep"],
            excluded: ["skip-me"]
        )

        XCTAssertEqual(plan.toClone, [])
        XCTAssertEqual(plan.deleted, [])
    }

    func testDeletedRepoIsReportedNotRecloned() {
        let plan = ClonePlanner.plan(
            orgRepos: [repo("gone"), repo("here")],
            present: ["here"],
            occupiedBy: [:],
            known: ["gone", "here"],
            excluded: []
        )

        XCTAssertEqual(plan.deleted, ["gone"])
        XCTAssertEqual(plan.toClone, [])
    }

    func testRepoRemovedFromGitHubIsNotReportedDeleted() {
        let plan = ClonePlanner.plan(
            orgRepos: [repo("here")],
            present: ["here"],
            occupiedBy: [:],
            known: ["here", "removed-upstream"],
            excluded: []
        )

        XCTAssertEqual(plan.deleted, [])
        XCTAssertEqual(plan.toClone, [])
    }

    func testNewOrgRepoIsCloned() {
        let plan = ClonePlanner.plan(
            orgRepos: [repo("here"), repo("brand-new")],
            present: ["here"],
            occupiedBy: [:],
            known: ["here"],
            excluded: []
        )

        XCTAssertEqual(plan.toClone.map(\.name), ["brand-new"])
        XCTAssertEqual(plan.deleted, [])
    }

    func testSameNameInTwoOrgsIsClonedOnce() {
        let plan = ClonePlanner.plan(
            orgRepos: [repo("shared"), repo("shared")],
            present: [],
            occupiedBy: [:],
            known: nil,
            excluded: []
        )

        XCTAssertEqual(plan.toClone.count, 1)
    }

    func testFolderDifferingOnlyInCaseCountsAsPresent() {
        let plan = ClonePlanner.plan(orgRepos: [repo("Foo")], present: ["foo"], occupiedBy: [:], known: nil, excluded: [])

        XCTAssertEqual(plan.toClone, [])
        XCTAssertEqual(plan.deleted, [])
    }

    func testDeletingFolderDifferingOnlyInCaseIsDetected() {
        let plan = ClonePlanner.plan(orgRepos: [repo("Foo")], present: [], occupiedBy: [:], known: ["foo"], excluded: [])

        XCTAssertEqual(plan.deleted, ["foo"])
        XCTAssertEqual(plan.toClone, [])
    }

    func testExclusionDifferingOnlyInCaseIsHonoured() {
        let plan = ClonePlanner.plan(orgRepos: [repo("Foo")], present: [], occupiedBy: [:], known: ["foo"], excluded: ["FOO"])

        XCTAssertEqual(plan.toClone, [])
        XCTAssertEqual(plan.deleted, [])
    }

    func testNamesDifferingOnlyInCaseAreClonedOnce() {
        let plan = ClonePlanner.plan(orgRepos: [repo("Shared"), repo("shared")], present: [], occupiedBy: [:], known: nil, excluded: [])

        XCTAssertEqual(plan.toClone.map(\.name), ["Shared"])
    }
}
