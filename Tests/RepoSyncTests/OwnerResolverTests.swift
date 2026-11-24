import XCTest
@testable import RepoSync

final class OwnerResolverTests: XCTestCase {
    private let moved = "acme-infrastructure"
    private let old = "acme-engineering"

    private func local(_ name: String, owner: String, in folder: String = "/Code") -> RepoRef {
        RepoRef(name: name, url: URL(fileURLWithPath: "\(folder)/\(name)"), owner: owner, folder: folder)
    }

    private func listed(_ name: String, owner: String) -> GitHubRepo {
        GitHubRepo(name: name, cloneURL: URL(string: "https://github.com/\(owner)/\(name).git")!, sizeKB: 1, archived: false, owner: owner)
    }

    func testARepoListedUnderAnotherOwnerIsACandidate() {
        let repo = local("deploy-tools", owner: old)
        let found = OwnerResolver.candidates(
            local: [repo], listings: [moved: [listed("deploy-tools", owner: moved)]], cached: [:]
        )
        XCTAssertEqual(found, [repo])
    }

    func testARepoWhoseOwnerMatchesItsListingIsNotACandidate() {
        let found = OwnerResolver.candidates(
            local: [local("api", owner: "Eng")], listings: ["eng": [listed("api", owner: "eng")]], cached: [:]
        )
        XCTAssertEqual(found, [])
    }

    func testARepoInNoListingIsNotACandidate() {
        let found = OwnerResolver.candidates(
            local: [local("mine", owner: "someone")], listings: [moved: [listed("other", owner: moved)]], cached: [:]
        )
        XCTAssertEqual(found, [])
    }

    func testACachedPathIsSettled() {
        let repo = local("deploy-tools", owner: old)
        let found = OwnerResolver.candidates(
            local: [repo],
            listings: [moved: [listed("deploy-tools", owner: moved)]],
            cached: ["/CODE/deploy-tools": moved]
        )
        XCTAssertEqual(found, [])
    }

    func testNamesMatchWithoutCase() {
        let repo = local("Deploy-Tools", owner: old)
        let found = OwnerResolver.candidates(
            local: [repo], listings: [moved: [listed("deploy-tools", owner: moved)]], cached: [:]
        )
        XCTAssertEqual(found, [repo])
    }

    func testResolveMapsThePathToTheOwnerPartOfFullName() async {
        let repo = local("deploy-tools", owner: old)
        var asked: [[String]] = []
        let resolved = await OwnerResolver.resolve([repo]) { owner, name in
            asked.append([owner, name])
            return "acme-infrastructure/deploy-tools"
        }
        XCTAssertEqual(resolved, [RepoPaths.key(repo.url.path): moved])
        XCTAssertEqual(asked, [[old, "deploy-tools"]])
    }

    func testAThrowingLookupLeavesTheRepoOut() async {
        let good = local("good", owner: old)
        let bad = local("bad", owner: old)
        let resolved = await OwnerResolver.resolve([bad, good]) { _, name in
            if name == "bad" { throw GitHubError.notFound }
            return "\(self.moved)/\(name)"
        }
        XCTAssertEqual(resolved, [RepoPaths.key(good.url.path): moved])
    }

    func testAMalformedFullNameLeavesTheRepoOut() async {
        let resolved = await OwnerResolver.resolve([local("api", owner: old)]) { _, _ in "api" }
        XCTAssertEqual(resolved, [:])
    }

    func testMergeKeepsCachedEntriesAndTakesNewOnes() {
        let merged = OwnerResolver.merge(cached: ["/a": "one", "/b": "two"], resolved: ["/b": "three", "/c": "four"])
        XCTAssertEqual(merged, ["/a": "one", "/b": "three", "/c": "four"])
    }

    func testMergeCollapsesPathsThatDifferInCaseOrTrailingSlash() {
        let merged = OwnerResolver.merge(cached: ["/CODE/x": "old"], resolved: ["/Code/x/": "new"])
        XCTAssertEqual(merged, ["/code/x": "new"])
    }

    func testACachedPathStaysSettledWhileTheListingMatchesIt() {
        let repo = local("x", owner: old)
        let found = OwnerResolver.candidates(local: [repo], listings: [moved: [listed("x", owner: moved)]], cached: [repo.url.path: moved])
        XCTAssertEqual(found, [])
    }

    func testACachedRepoNowListedUnderAnotherOwnerIsACandidateAgain() {
        let repo = local("x", owner: old)
        let found = OwnerResolver.candidates(local: [repo], listings: ["third": [listed("x", owner: "third")]], cached: [repo.url.path: moved])
        XCTAssertEqual(found, [repo])
    }

    func testACachedRepoTransferredBackToItsOriginOwnerIsACandidateAgain() {
        let repo = local("x", owner: old)
        let found = OwnerResolver.candidates(local: [repo], listings: [old: [listed("x", owner: old)]], cached: [repo.url.path: moved])
        XCTAssertEqual(found, [repo])
    }

    func testOneFoldersCacheEntryNeverSettlesTheSameNamedRepoInAnotherFolder() {
        let code = local("x", owner: old, in: "/Code")
        let work = local("x", owner: old, in: "/Work")
        let found = OwnerResolver.candidates(
            local: [code, work], listings: [moved: [listed("x", owner: moved)]], cached: [code.url.path: moved]
        )
        XCTAssertEqual(found, [work])
    }

    func testReposWithCachedOwnersAppliedGiveTheSameCandidatesAsRawReposWithTheCache() {
        let raw = [local("deploy-tools", owner: old), local("api", owner: old), local("ops", owner: old, in: "/Ops")]
        let cached = ["/Code/deploy-tools": moved, "/Ops/ops": "acme-sales"]
        let listings = [
            moved: [listed("deploy-tools", owner: moved), listed("api", owner: moved)],
            "acme-sales": [listed("ops", owner: "acme-sales")]
        ]

        let fromCache = OwnerResolver.candidates(local: raw, listings: listings, cached: cached)
        let applied = OwnerResolver.candidates(local: SyncEngine.applying(cached, to: raw), listings: listings, cached: [:])

        XCTAssertEqual(fromCache.map(\.url.path), ["/Code/api"])
        XCTAssertEqual(applied.map(\.url.path), fromCache.map(\.url.path))
    }
}
