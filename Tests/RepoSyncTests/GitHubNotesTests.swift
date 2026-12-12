import XCTest
@testable import RepoSync

final class GitHubNotesTests: XCTestCase {
    private func local(_ name: String, owner: String, in folder: String = "/code", originName: String? = nil) -> RepoRef {
        RepoRef(name: name, url: URL(fileURLWithPath: "\(folder)/\(name)"), owner: owner, folder: folder, originName: originName)
    }

    private func github(_ name: String, owner: String, archived: Bool) -> GitHubRepo {
        GitHubRepo(name: name, cloneURL: URL(string: "https://github.com/\(owner)/\(name).git")!, sizeKB: 1, archived: archived, owner: owner)
    }

    func testMarksFollowTheListingAndSurviveARunWithoutOne() {
        let api = local("api", owner: "acme-web"), docs = local("docs-site", owner: "acme-web"), infra = local("infra", owner: "acme-infrastructure")
        let key = { (repo: RepoRef) in RepoPaths.key(repo.url.path) }
        let listed = ["acme-web": [github("api", owner: "acme-web", archived: true), github("docs-site", owner: "acme-web", archived: false)]]
        let after = ArchivedRepos.updated([key(docs), key(infra), "/code/gone"], repos: [api, docs, infra], listings: listed, known: [])
        XCTAssertEqual(after, [key(api), key(infra)])
        XCTAssertEqual(ArchivedRepos.updated(after, repos: [api, docs, infra], listings: [:], known: []), after)
        XCTAssertEqual(ArchivedRepos.newlyArchived(before: [key(infra)], after: after, repos: [api, docs, infra]), ["api"])
    }

    func testBothCopiesOfAnArchivedRepoAreMarked() {
        let one = local("api", owner: "acme-web", in: "/code"), two = local("api-copy", owner: "acme-web", in: "/work", originName: "api")
        let after = ArchivedRepos.updated([], repos: [one, two], listings: ["acme-web": [github("api", owner: "acme-web", archived: true)]], known: [])
        XCTAssertEqual(after.count, 2)
    }

    func testARepoIsFoundInItsOwnersListingWithoutCase() {
        let api = local("API", owner: "Acme-Web")
        let after = ArchivedRepos.updated([], repos: [api], listings: ["acme-web": [github("api", owner: "acme-web", archived: true)]], known: [])
        XCTAssertEqual(after, [RepoPaths.key(api.url.path)])
    }

    func testARepoMissingFromItsOwnersListingKeepsItsMark() {
        let api = local("api", owner: "acme-web")
        let key = RepoPaths.key(api.url.path)
        let after = ArchivedRepos.updated([key], repos: [api], listings: ["acme-web": [github("web-app", owner: "acme-web", archived: false)]], known: [])
        XCTAssertEqual(after, [key])
    }

    func testAKnownRepoMissingForARunKeepsItsMarkAndGetsNoSecondNote() {
        let api = local("api", owner: "acme-web")
        let key = RepoPaths.key(api.url.path)
        let missing = ArchivedRepos.updated([key, "/code/gone"], repos: [], listings: [:], known: [api.url.path])
        XCTAssertEqual(missing, [key])
        let back = ArchivedRepos.updated(missing, repos: [api], listings: ["acme-web": [github("api", owner: "acme-web", archived: true)]], known: [api.url.path])
        XCTAssertEqual(ArchivedRepos.newlyArchived(before: missing, after: back, repos: [api]), [])
    }

    func testAnExcludedRepoIsMarkedButGetsNoNote() {
        var api = local("api", owner: "acme-web")
        api.excluded = true
        let after = ArchivedRepos.updated([], repos: [api], listings: ["acme-web": [github("api", owner: "acme-web", archived: true)]], known: [])
        XCTAssertEqual(after, [RepoPaths.key(api.url.path)])
        XCTAssertEqual(ArchivedRepos.newlyArchived(before: [], after: after, repos: [api]), [])
    }

    func testAnExcludedRepoRenamedOrMovedGetsNoNote() {
        var api = local("api", owner: "acme-web")
        api.excluded = true
        api.renamedTo = "core-api"
        api.movedTo = "other-org"
        XCTAssertEqual(GitHubMoves.notes(before: [local("api", owner: "acme-web")], after: [api]), [])
    }

    func testARenamedOrMovedRepoWhoseFolderChangedGetsNoSecondNote() {
        var before = local("api", owner: "acme-web", in: "/code")
        before.renamedTo = "core-api"
        before.movedTo = "other-org"
        var after = local("api", owner: "acme-web", in: "/code/infra")
        after.renamedTo = "core-api"
        after.movedTo = "other-org"
        XCTAssertEqual(GitHubMoves.notes(before: [before], after: [after]), [])
        var renamedAgain = after
        renamedAgain.renamedTo = "api-v2"
        XCTAssertEqual(GitHubMoves.notes(before: [before], after: [renamedAgain]), ["api was renamed to api-v2 on GitHub."])
    }

    func testTheNoteNamesTheRepo() {
        XCTAssertEqual(GitHubChangeCopy.archivedNote("api"), "api was archived on GitHub.")
    }
}
