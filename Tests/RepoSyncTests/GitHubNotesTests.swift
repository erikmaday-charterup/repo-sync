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
        let after = ArchivedRepos.updated([key(docs), key(infra), "/code/gone"], repos: [api, docs, infra], listings: listed)
        XCTAssertEqual(after, [key(api), key(infra)])
        XCTAssertEqual(ArchivedRepos.updated(after, repos: [api, docs, infra], listings: [:]), after)
        XCTAssertEqual(ArchivedRepos.newlyArchived(before: [key(infra)], after: after, repos: [api, docs, infra]), ["api"])
    }

    // Review Focus 4
    func testBothCopiesOfAnArchivedRepoAreMarked() {
        let one = local("api", owner: "acme-web", in: "/code"), two = local("api-copy", owner: "acme-web", in: "/work", originName: "api")
        let after = ArchivedRepos.updated([], repos: [one, two], listings: ["acme-web": [github("api", owner: "acme-web", archived: true)]])
        XCTAssertEqual(after.count, 2)
    }

    func testARepoIsFoundInItsOwnersListingWithoutCase() {
        let api = local("API", owner: "Acme-Web")
        let after = ArchivedRepos.updated([], repos: [api], listings: ["acme-web": [github("api", owner: "acme-web", archived: true)]])
        XCTAssertEqual(after, [RepoPaths.key(api.url.path)])
    }

    func testARepoMissingFromItsOwnersListingKeepsItsMark() {
        let api = local("api", owner: "acme-web")
        let key = RepoPaths.key(api.url.path)
        let after = ArchivedRepos.updated([key], repos: [api], listings: ["acme-web": [github("web-app", owner: "acme-web", archived: false)]])
        XCTAssertEqual(after, [key])
    }

    func testTheNoteNamesTheRepo() {
        XCTAssertEqual(GitHubChangeCopy.archivedNote("api"), "api was archived on GitHub.")
    }
}
