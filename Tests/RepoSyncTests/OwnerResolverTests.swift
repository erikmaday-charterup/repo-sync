import XCTest
@testable import RepoSync

private let code = "/Code"

final class OwnerResolverTests: XCTestCase {
    private let moved = "acme-infrastructure"
    private let old = "acme-engineering"
    private let orgs: Set<String> = ["acme-infrastructure", "acme-engineering", "new-org", "acme-web", "acme", "acme-data", "other-org"]

    private func local(_ name: String, owner: String, in folder: String = code, originName: String? = nil) -> RepoRef {
        RepoRef(name: name, url: URL(fileURLWithPath: "\(folder)/\(name)"), owner: owner, folder: folder, originName: originName)
    }

    private func owners(_ owners: [String: String]) -> [String: ResolvedOwner] {
        owners.mapValues { ResolvedOwner(owner: $0) }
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

    func testATransferIsLookedUpUnderTheGitHubNameNotTheFolderName() async {
        let repo = local("backend", owner: "old-org", in: code, originName: "core-api")
        let listings = ["new-org": [listed("core-api", owner: "new-org")]]
        XCTAssertEqual(OwnerResolver.candidates(local: [repo], listings: listings, cached: [:]), [repo])
        var asked: [String] = []
        let resolved = await OwnerResolver.resolve([repo], listings: listings, configured: orgs) { owner, name in asked.append("\(owner)/\(name)"); return "new-org/core-api" }.resolved
        XCTAssertEqual(asked, ["old-org/core-api"])
        XCTAssertEqual(resolved[RepoPaths.key(repo.url.path)]?.owner, "new-org")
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
            cached: ["/CODE/deploy-tools": ResolvedOwner(owner: moved)]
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
        let resolved = await OwnerResolver.resolve([repo], listings: [moved: [listed("deploy-tools", owner: moved)]], configured: orgs) { owner, name in
            asked.append([owner, name])
            return "acme-infrastructure/deploy-tools"
        }.resolved
        XCTAssertEqual(resolved, [RepoPaths.key(repo.url.path): ResolvedOwner(owner: moved, origin: old, checked: [moved])])
        XCTAssertEqual(asked, [[old, "deploy-tools"]])
    }

    func testAThrowingLookupLeavesTheRepoOut() async {
        let good = local("good", owner: old)
        let bad = local("bad", owner: old)
        let resolved = await OwnerResolver.resolve([bad, good], listings: [:], configured: orgs) { _, name in
            if name == "bad" { throw URLError(.timedOut) }
            return "\(self.moved)/\(name)"
        }.resolved
        XCTAssertEqual(resolved.mapValues(\.owner), [RepoPaths.key(good.url.path): moved])
    }

    func testAMalformedFullNameLeavesTheRepoOut() async {
        let resolved = await OwnerResolver.resolve([local("api", owner: old)], listings: [:], configured: orgs) { _, _ in "api" }.resolved
        XCTAssertEqual(resolved, [:])
    }

    func testMergeKeepsCachedEntriesAndTakesNewOnes() {
        let merged = OwnerResolver.merge(cached: owners(["/a": "one", "/b": "two"]), resolved: owners(["/b": "three", "/c": "four"]))
        XCTAssertEqual(merged, owners(["/a": "one", "/b": "three", "/c": "four"]))
    }

    func testMergeCollapsesPathsThatDifferInCaseOrTrailingSlash() {
        let merged = OwnerResolver.merge(cached: owners(["/CODE/x": "old"]), resolved: owners(["/Code/x/": "new"]))
        XCTAssertEqual(merged, owners(["/code/x": "new"]))
    }

    func testACachedPathStaysSettledWhileTheListingMatchesIt() {
        let repo = local("x", owner: old)
        let found = OwnerResolver.candidates(local: [repo], listings: [moved: [listed("x", owner: moved)]], cached: owners([repo.url.path: moved]))
        XCTAssertEqual(found, [])
    }

    func testACachedRepoNowListedUnderAnotherOwnerIsACandidateAgain() {
        let repo = local("x", owner: old)
        let found = OwnerResolver.candidates(local: [repo], listings: ["third": [listed("x", owner: "third")]], cached: owners([repo.url.path: moved]))
        XCTAssertEqual(found, [repo])
    }

    func testACachedRepoTransferredBackToItsOriginOwnerIsACandidateAgain() {
        let repo = local("x", owner: old)
        let found = OwnerResolver.candidates(local: [repo], listings: [old: [listed("x", owner: old)]], cached: owners([repo.url.path: moved]))
        XCTAssertEqual(found, [repo])
    }

    func testOneFoldersCacheEntryNeverSettlesTheSameNamedRepoInAnotherFolder() {
        let code = local("x", owner: old, in: "/Code")
        let work = local("x", owner: old, in: "/Work")
        let found = OwnerResolver.candidates(
            local: [code, work], listings: [moved: [listed("x", owner: moved)]], cached: owners([code.url.path: moved])
        )
        XCTAssertEqual(found, [work])
    }

    func testReposWithCachedOwnersAppliedGiveTheSameCandidatesAsRawReposWithTheCache() {
        let raw = [local("deploy-tools", owner: old), local("api", owner: old), local("ops", owner: old, in: "/Ops")]
        let cached = owners(["/Code/deploy-tools": moved, "/Ops/ops": "acme-sales"])
        let listings = [
            moved: [listed("deploy-tools", owner: moved), listed("api", owner: moved)],
            "acme-sales": [listed("ops", owner: "acme-sales")]
        ]

        let fromCache = OwnerResolver.candidates(local: raw, listings: listings, cached: cached)
        let applied = OwnerResolver.candidates(local: SyncEngine.applying(cached, to: raw), listings: listings, cached: [:])

        XCTAssertEqual(fromCache.map(\.url.path), ["/Code/api"])
        XCTAssertEqual(applied.map(\.url.path), fromCache.map(\.url.path))
    }

    // MARK: Confirmed answers

    private func confirmedFork() async -> (fork: RepoRef, cache: [String: ResolvedOwner]) {
        let fork = local("api", owner: "jdoe")
        let listings = ["acme": [listed("api", owner: "acme")]]
        let resolved = await OwnerResolver.resolve(
            OwnerResolver.candidates(local: [fork], listings: listings, cached: [:]), listings: listings, configured: orgs
        ) { owner, name in "\(owner)/\(name)" }.resolved
        return (fork, resolved)
    }

    func testAForkConfirmedAgainstTheListingOwnersIsNotLookedUpAgain() async {
        let (fork, cache) = await confirmedFork()

        XCTAssertEqual(cache.values.map(\.owner), ["jdoe"])
        XCTAssertEqual(OwnerResolver.candidates(local: [fork], listings: ["acme": [listed("api", owner: "acme")]], cached: cache), [])
    }

    func testAConfirmedForkIsLookedUpAgainWhenAnotherOwnerListsItsName() async {
        let (fork, cache) = await confirmedFork()
        let listings = ["acme": [listed("api", owner: "acme")], "acme-data": [listed("api", owner: "acme-data")]]

        XCTAssertEqual(OwnerResolver.candidates(local: [fork], listings: listings, cached: cache), [fork])
    }

    func testAnOwnerFoundForOneRepoIsIgnoredForADifferentRepoAtThatPath() {
        let cache = ["/Code/deploy-tools": ResolvedOwner(owner: moved, origin: old, checked: [moved])]
        let fork = local("deploy-tools", owner: "jdoe")

        XCTAssertEqual(SyncEngine.applying(cache, to: [fork]).map(\.owner), ["jdoe"])
        XCTAssertEqual(SyncEngine.applying(cache, to: [local("deploy-tools", owner: "ACME-ENGINEERING")]).map(\.owner), [moved])
        XCTAssertEqual(OwnerResolver.candidates(local: [fork], listings: [moved: [listed("deploy-tools", owner: moved)]], cached: cache), [fork])
    }

    func testAnOwnerSavedBeforeOriginsWereKeptStillApplies() throws {
        let saved = try JSONDecoder().decode([String: ResolvedOwner].self, from: Data(#"{"/Code/deploy-tools":"acme-infrastructure"}"#.utf8))

        XCTAssertEqual(saved, ["/Code/deploy-tools": ResolvedOwner(owner: moved)])
        XCTAssertEqual(SyncEngine.applying(saved, to: [local("deploy-tools", owner: old)]).map(\.owner), [moved])
    }

    // MARK: Renames

    func testARepoMissingFromItsOwnListingIsLookedUpOnce() async {
        let repo = local("api", owner: "acme-web", in: code)
        let listings = ["acme-web": [listed("core-api", owner: "acme-web")]]
        XCTAssertEqual(OwnerResolver.renameCandidates(local: [repo], listings: listings, cached: [:]), [repo])
        XCTAssertEqual(OwnerResolver.renameCandidates(local: [repo], listings: [:], cached: [:]), [])
        XCTAssertEqual(OwnerResolver.renameCandidates(local: [repo], listings: ["acme-web": [listed("API", owner: "acme-web")]], cached: [:]), [])

        let result = await OwnerResolver.resolve([repo], listings: listings, configured: orgs) { _, _ in "acme-web/core-api" }
        let entry = result.resolved[RepoPaths.key(repo.url.path)]
        XCTAssertEqual(entry?.owner, "acme-web")
        XCTAssertEqual(entry?.name, "core-api")
        XCTAssertEqual(OwnerResolver.renameCandidates(local: [repo], listings: listings, cached: result.resolved), [])
        XCTAssertEqual(
            OwnerResolver.renameCandidates(local: [repo], listings: ["acme-web": [listed("api-v2", owner: "acme-web")]], cached: result.resolved), [repo]
        )
    }

    func testALookupThatFailsIsUnconfirmedAndOneGitHubCannotFindIsNot() async {
        let repo = local("api", owner: "acme-web", in: code)
        let failed = await OwnerResolver.resolve([repo], listings: [:], configured: orgs) { _, _ in throw URLError(.timedOut) }
        XCTAssertEqual(failed.unconfirmed, [repo])
        XCTAssertEqual(failed.resolved, [:])
        let listings = ["acme-web": [listed("web-app", owner: "acme-web")]]
        let gone = await OwnerResolver.resolve([repo], listings: listings, configured: orgs) { _, _ in throw GitHubError.notFound }
        XCTAssertEqual(gone.unconfirmed, [])
        XCTAssertNil(gone.resolved[RepoPaths.key(repo.url.path)]?.name)
        XCTAssertEqual(OwnerResolver.renameCandidates(local: [repo], listings: listings, cached: gone.resolved), [])
        XCTAssertEqual(SyncEngine.applying(gone.resolved, to: [repo], configured: ["acme-web"]), [repo])
    }

    func testARepoTransferredAndThenRenamedInItsNewOrgIsLookedUpThere() async {
        let repo = local("api", owner: "old-org")
        let cached = [RepoPaths.key(repo.url.path): ResolvedOwner(owner: "new-org", origin: "old-org", checked: ["new-org"])]
        let listings = ["new-org": [listed("core-api", owner: "new-org")]]
        XCTAssertEqual(OwnerResolver.renameCandidates(local: [repo], listings: listings, cached: cached), [repo])

        let renamed = await OwnerResolver.resolve([repo], listings: listings, cached: cached, configured: orgs) { _, _ in "new-org/core-api" }.resolved
        XCTAssertEqual(renamed[RepoPaths.key(repo.url.path)]?.owner, "new-org")
        XCTAssertEqual(renamed[RepoPaths.key(repo.url.path)]?.name, "core-api")

        let unchanged = await OwnerResolver.resolve([repo], listings: listings, cached: cached, configured: orgs) { _, _ in "new-org/api" }.resolved
        XCTAssertEqual(unchanged[RepoPaths.key(repo.url.path)]?.owner, "new-org")
        XCTAssertEqual(OwnerResolver.renameCandidates(local: [repo], listings: listings, cached: unchanged), [])
    }

    func testARepoConfirmedWhileItsOwnListingHeldItIsLookedUpWhenItLeavesThatListing() async {
        let repo = local("api", owner: "acme-web")
        let both = ["acme-web": [listed("api", owner: "acme-web")], "other-org": [listed("api", owner: "other-org")]]
        let confirmed = await OwnerResolver.resolve([repo], listings: both, configured: orgs) { owner, name in "\(owner)/\(name)" }.resolved
        let renamed = ["acme-web": [listed("core-api", owner: "acme-web")]]
        XCTAssertEqual(OwnerResolver.renameCandidates(local: [repo], listings: renamed, cached: confirmed), [repo])
    }

    func testAMoveToAnOwnerThatIsNotConfiguredIsSavedUnderTheOriginOwner() async {
        let repo = local("api", owner: "acme-web")
        let listings = ["acme-web": [listed("web-app", owner: "acme-web")]]
        let resolved = await OwnerResolver.resolve([repo], listings: listings, configured: ["acme-web"]) { _, _ in "other-org/api" }.resolved
        let entry = resolved[RepoPaths.key(repo.url.path)]
        XCTAssertEqual(entry?.owner, "acme-web")
        XCTAssertEqual(entry?.movedOwner, "other-org")
        XCTAssertFalse(entry?.checked.contains("other-org") ?? true)
        XCTAssertEqual(OwnerResolver.renameCandidates(local: [repo], listings: listings, cached: resolved), [])

        let applied = SyncEngine.applying(resolved, to: [repo], configured: ["acme-web"])
        XCTAssertEqual(applied.map(\.owner), ["acme-web"])
        XCTAssertEqual(applied.map(\.movedTo), ["other-org"])
        XCTAssertEqual(SyncEngine.applying(resolved, to: [repo]).map(\.owner), ["other-org"])
    }

    func testAddingTheOrgARepoMovedToAsksAgainAndSavesAPlainTransfer() async {
        let repo = local("api", owner: "acme-web")
        let before = await OwnerResolver.resolve([repo], listings: [:], configured: ["acme-web"]) { _, _ in "other-org/api" }.resolved
        let listings = ["acme-web": [listed("web-app", owner: "acme-web")], "other-org": [listed("api", owner: "other-org")]]
        XCTAssertEqual(OwnerResolver.candidates(local: [repo], listings: listings, cached: before), [repo])

        let after = await OwnerResolver.resolve(
            [repo], listings: listings, cached: before, configured: ["acme-web", "other-org"]
        ) { _, _ in "other-org/api" }.resolved
        XCTAssertEqual(after[RepoPaths.key(repo.url.path)]?.owner, "other-org")
        XCTAssertNil(after[RepoPaths.key(repo.url.path)]?.movedOwner)
        XCTAssertEqual(OwnerResolver.candidates(local: [repo], listings: listings, cached: after), [])
    }

    private func movedToOtherOrg(_ repo: RepoRef) async -> [String: ResolvedOwner] {
        await OwnerResolver.resolve([repo], listings: [:], configured: ["acme-web"]) { _, _ in "other-org/api" }.resolved
    }

    func testAMovedRepoIsNotLookedUpWhileItStaysInAnOrgThatIsNotConfigured() async {
        let repo = local("api", owner: "acme-web")
        let moved = await movedToOtherOrg(repo)
        let listings = ["acme-web": [listed("web-app", owner: "acme-web")]]
        XCTAssertEqual(OwnerResolver.candidates(local: [repo], listings: listings, cached: moved), [])
        XCTAssertEqual(OwnerResolver.renameCandidates(local: [repo], listings: listings, cached: moved), [])
    }

    func testAMovedRepoListedAgainUnderItsOriginOwnerIsLookedUpOnceAndSavedPlain() async {
        let repo = local("api", owner: "acme-web")
        let moved = await movedToOtherOrg(repo)
        let listings = ["acme-web": [listed("api", owner: "acme-web")]]
        XCTAssertEqual(OwnerResolver.candidates(local: [repo], listings: listings, cached: moved), [repo])

        let back = await OwnerResolver.resolve([repo], listings: listings, cached: moved, configured: ["acme-web"]) { _, _ in "acme-web/api" }.resolved
        let entry = back[RepoPaths.key(repo.url.path)]
        XCTAssertEqual(entry?.owner, "acme-web")
        XCTAssertNil(entry?.movedOwner)
        XCTAssertEqual(SyncEngine.applying(back, to: [repo], configured: ["acme-web"]).map(\.movedTo), [nil])
        XCTAssertEqual(OwnerResolver.candidates(local: [repo], listings: listings, cached: back), [])
        XCTAssertEqual(OwnerResolver.renameCandidates(local: [repo], listings: listings, cached: back), [])
    }

    func testAMovedRepoMovedOnToAConfiguredOrgIsLookedUpAndSavedThere() async {
        let repo = local("api", owner: "acme-web")
        let moved = await movedToOtherOrg(repo)
        let listings = ["acme-web": [listed("web-app", owner: "acme-web")], "acme-data": [listed("api", owner: "acme-data")]]
        XCTAssertEqual(OwnerResolver.candidates(local: [repo], listings: listings, cached: moved), [repo])

        let onward = await OwnerResolver.resolve(
            [repo], listings: listings, cached: moved, configured: ["acme-web", "acme-data"]
        ) { _, _ in "acme-data/api" }.resolved
        XCTAssertEqual(onward[RepoPaths.key(repo.url.path)]?.owner, "acme-data")
        XCTAssertNil(onward[RepoPaths.key(repo.url.path)]?.movedOwner)
        XCTAssertEqual(OwnerResolver.candidates(local: [repo], listings: listings, cached: onward), [])
    }

    func testAMoveBackIsAskedAboutAgainAfterASyncThatCouldNotAsk() async {
        let repo = local("api", owner: "acme-web")
        let moved = await movedToOtherOrg(repo)
        XCTAssertEqual(OwnerResolver.candidates(local: [repo], listings: [:], cached: moved), [])
        let listings = ["acme-web": [listed("api", owner: "acme-web")]]
        let failed = await OwnerResolver.resolve([repo], listings: listings, cached: moved, configured: ["acme-web"]) { _, _ in
            throw URLError(.notConnectedToInternet)
        }
        XCTAssertEqual(failed.unconfirmed, [repo])
        let kept = OwnerResolver.merge(cached: moved, resolved: failed.resolved)
        XCTAssertEqual(kept, moved)
        XCTAssertEqual(SyncEngine.applying(kept, to: [repo], configured: ["acme-web"]).map(\.movedTo), ["other-org"])
        XCTAssertEqual(OwnerResolver.candidates(local: [repo], listings: listings, cached: kept), [repo])
    }

    func testAMovedRepoAskedAboutForAnotherOrgsListingIsStillAskedWhenItMovesBack() async {
        let repo = local("api", owner: "acme-web")
        let moved = await movedToOtherOrg(repo)
        let otherAPI = ["acme-data": [listed("api", owner: "acme-data")]]
        XCTAssertEqual(OwnerResolver.candidates(local: [repo], listings: otherAPI, cached: moved), [repo])
        let stillMoved = await OwnerResolver.resolve(
            [repo], listings: otherAPI, cached: moved, configured: ["acme-web", "acme-data"]
        ) { _, _ in "other-org/api" }.resolved
        XCTAssertEqual(stillMoved[RepoPaths.key(repo.url.path)]?.movedOwner, "other-org")
        XCTAssertEqual(OwnerResolver.candidates(local: [repo], listings: otherAPI, cached: stillMoved), [])

        let back = otherAPI.merging(["acme-web": [listed("api", owner: "acme-web")]]) { first, _ in first }
        XCTAssertEqual(OwnerResolver.candidates(local: [repo], listings: back, cached: stillMoved), [repo])
    }

    func testAMovedRepoWhoseOldNameIsTakenInItsOriginOrgIsAskedOnceAndNeverClonedOver() async {
        let repo = local("api", owner: "acme-web")
        let moved = await movedToOtherOrg(repo)
        let listings = ["acme-web": [listed("api", owner: "acme-web")]]
        let stillMoved = await OwnerResolver.resolve(
            [repo], listings: listings, cached: moved, configured: ["acme-web"]
        ) { _, _ in "other-org/api" }.resolved
        XCTAssertEqual(stillMoved[RepoPaths.key(repo.url.path)]?.owner, "acme-web")
        XCTAssertEqual(stillMoved[RepoPaths.key(repo.url.path)]?.movedOwner, "other-org")
        XCTAssertEqual(OwnerResolver.candidates(local: [repo], listings: listings, cached: stillMoved), [])
        XCTAssertEqual(OwnerResolver.renameCandidates(local: [repo], listings: listings, cached: stillMoved), [])

        let disk = CloneDisk(entries: [code: ["api"]], repos: [repo], resolvedOwners: stillMoved)
        let target = OrgFolder(owner: "acme-web", folderPath: code, enabled: true)
        let plan = ClonePlanner.plan(listings: [(target, listings["acme-web"] ?? [])], disk: disk, known: nil, excluded: [])
        XCTAssertEqual(plan.jobs, [])
        XCTAssertEqual(plan.clashes.map(\.name), ["api"])
    }

    func testAnEntrySavedWithTheUnconfiguredOwnerInOwnerStillReadsAsMoved() throws {
        let saved = try JSONDecoder().decode(
            [String: ResolvedOwner].self, from: Data(#"{"/Code/api":{"owner":"other-org","origin":"acme-web","checked":[]}}"#.utf8)
        )
        let repo = local("api", owner: "acme-web")
        XCTAssertNil(saved["/Code/api"]?.movedOwner)
        let applied = SyncEngine.applying(saved, to: [repo], configured: ["acme-web"])
        XCTAssertEqual(applied.map(\.owner), ["acme-web"])
        XCTAssertEqual(applied.map(\.movedTo), ["other-org"])
    }

    func testAMovedEntrySurvivesARoundTrip() throws {
        let entry = ["/Code/api": ResolvedOwner(owner: "acme-web", origin: "acme-web", checked: ["acme-web"], movedOwner: "other-org")]
        XCTAssertEqual(try JSONDecoder().decode([String: ResolvedOwner].self, from: JSONEncoder().encode(entry)), entry)
    }

    func testALookupRedirectedToAnotherOrgWhoseListingLacksTheRepoIsNotAskedAgain() async {
        let repo = local("api", owner: "acme-web")
        let listings = ["acme-web": [listed("web-app", owner: "acme-web")], "other-org": [listed("docs-site", owner: "other-org")]]
        XCTAssertEqual(OwnerResolver.renameCandidates(local: [repo], listings: listings, cached: [:]), [repo])
        let resolved = await OwnerResolver.resolve([repo], listings: listings, configured: orgs) { _, _ in "other-org/api" }.resolved
        XCTAssertEqual(resolved[RepoPaths.key(repo.url.path)]?.owner, "other-org")
        XCTAssertEqual(OwnerResolver.renameCandidates(local: [repo], listings: listings, cached: resolved), [])
        XCTAssertEqual(OwnerResolver.candidates(local: [repo], listings: listings, cached: resolved), [])
        let renamedThere = ["other-org": [listed("core-api", owner: "other-org")]]
        XCTAssertEqual(OwnerResolver.renameCandidates(local: [repo], listings: renamedThere, cached: resolved), [])
    }

    func testAnEntrySavedBeforeNamesWereKeptStillLoads() throws {
        let old = try JSONDecoder().decode(ResolvedOwner.self, from: Data(#"{"owner":"new-org","origin":"old-org","checked":["new-org"]}"#.utf8))
        XCTAssertNil(old.name)
        XCTAssertEqual(old.owner, "new-org")
    }

    func testAnOwnerWithItsOriginSurvivesARoundTrip() throws {
        let entry = ["/Code/api": ResolvedOwner(owner: "jdoe", origin: "jdoe", checked: ["acme"])]

        XCTAssertEqual(try JSONDecoder().decode([String: ResolvedOwner].self, from: JSONEncoder().encode(entry)), entry)
    }
}
