import XCTest
@testable import RepoSync

@MainActor
final class BranchChecksTests: XCTestCase {
    private let a = String(repeating: "a", count: 40), b = String(repeating: "b", count: 40), c = String(repeating: "c", count: 40)
    private func merged(_ number: Int, _ sha: String) -> PullRequestRef { PullRequestRef(number: number, headSHA: sha, merged: true) }

    func testAMergedPullRequestEndingAtTheTipProvesTheBranch() async {
        let verdict = await BranchChecks.verdict(tip: a, pulls: [merged(88, a)]) { _, _ in XCTFail("not asked when the tip is the head"); return false }
        XCTAssertEqual(verdict, .mergedInPullRequest(88))
    }

    func testABranchBehindItsMergedPullRequestCounts() async {
        let verdict = await BranchChecks.verdict(tip: a, pulls: [merged(88, b)]) { _, _ in true }
        XCTAssertEqual(verdict, .mergedInPullRequest(88))
    }

    func testACommitThePullRequestNeverHadMeansNeverPushed() async {
        let verdict = await BranchChecks.verdict(tip: c, pulls: [merged(88, b)]) { _, _ in false }
        XCTAssertEqual(verdict, .neverPushed)
    }

    func testNoMergedPullRequestMeansNotMerged() async {
        let unmerged = PullRequestRef(number: 12, headSHA: a, merged: false)
        let none = await BranchChecks.verdict(tip: a, pulls: []) { _, _ in true }
        let closed = await BranchChecks.verdict(tip: a, pulls: [unmerged]) { _, _ in true }
        XCTAssertEqual([none, closed], [.notMerged, .notMerged])
    }

    func testAClosedPullRequestEndingAtTheTipProvesNothing() async {
        let unmerged = PullRequestRef(number: 12, headSHA: a, merged: false)
        let verdict = await BranchChecks.verdict(tip: a, pulls: [unmerged, merged(88, b)]) { _, _ in false }
        XCTAssertEqual(verdict, .neverPushed)
    }

    func testTheBranchIsJudgedAgainstThePullRequestItsOwnCommitBelongsTo() async {
        let second = await BranchChecks.verdict(tip: b, pulls: [merged(40, a), merged(57, b)]) { _, _ in false }
        XCTAssertEqual(second, .mergedInPullRequest(57))
        let neither = await BranchChecks.verdict(tip: c, pulls: [merged(40, a), merged(57, b)]) { _, _ in false }
        XCTAssertEqual(neither, .neverPushed)
        let behindFirst = await BranchChecks.verdict(tip: c, pulls: [merged(40, a), merged(57, b)]) { _, head in head == self.a }
        XCTAssertEqual(behindFirst, .mergedInPullRequest(40))
    }

    func testBehindIsTrueForAnAncestorAndFalseForACommitTheCloneLacks() async throws {
        let world = try SandboxWorld()
        addTeardownBlock { await world.cleanup() }
        try world.makeOrigin("acme-web", "api")
        let clone = try world.clone("acme-web", "api", into: "Code")
        let first = try world.git(["rev-parse", "HEAD"], in: clone).trimmingCharacters(in: .whitespacesAndNewlines)
        try world.git(["commit", "-q", "--allow-empty", "-m", "Second"], in: clone)
        let second = try world.git(["rev-parse", "HEAD"], in: clone).trimmingCharacters(in: .whitespacesAndNewlines)
        let behind = await BranchChecks.isBehind(first, second, in: clone)
        let ahead = await BranchChecks.isBehind(second, first, in: clone)
        let missing = await BranchChecks.isBehind(first, c, in: clone)
        XCTAssertEqual([behind, ahead, missing], [true, false, false])
    }

    func testASavedAnswerIsUsedOnlyForTheSameTipAndGoesStaleUnlessMerged() {
        let now = Date(timeIntervalSince1970: 1_797_000_000), tip = String(repeating: "a", count: 40)
        let branch = LeftoverBranch(repoName: "api", repoPath: "/code/api", name: "feature/x", upstream: "feature/x", tip: tip, verdict: .notChecked)
        let key = BranchCheckCache.key(repoPath: "/code/api", branch: "feature/x")
        let saved = { (verdict: SavedVerdict, age: TimeInterval, savedTip: String) in [key: BranchCheck(tip: savedTip, verdict: verdict, checked: now.addingTimeInterval(-age))] }
        let year: TimeInterval = 365 * 86_400

        XCTAssertEqual(BranchCheckCache.verdict(for: branch, in: saved(.merged(88), year, tip), now: now), .mergedInPullRequest(88))
        XCTAssertEqual(BranchCheckCache.verdict(for: branch, in: saved(.notMerged, 3600, tip), now: now), .notMerged)
        XCTAssertNil(BranchCheckCache.verdict(for: branch, in: saved(.notMerged, 86_400, tip), now: now))
        XCTAssertNil(BranchCheckCache.verdict(for: branch, in: saved(.merged(88), 0, String(repeating: "b", count: 40)), now: now))
        XCTAssertEqual(BranchCheckCache.pruned(saved(.merged(88), 0, tip), keeping: []), [:])
    }

    func testOnlyAnswersFromGitHubAreEverSaved() {
        XCTAssertEqual(SavedVerdict(.mergedInPullRequest(88)), .merged(88))
        XCTAssertEqual(SavedVerdict(.neverPushed), .neverPushed)
        XCTAssertEqual(SavedVerdict(.notMerged), .notMerged)
        for verdict in [BranchVerdict.couldNotCheck, .notChecked, .checkedOut, .inWorktree, .hasStash, .mergedIntoDefault("main")] {
            XCTAssertNil(SavedVerdict(verdict))
        }
    }

    func testNothingIsDeletableOrSettledInARepoWhoseWorktreesCouldntBeListed() {
        let now = Date(timeIntervalSince1970: 1_797_000_000)
        let leftover = { (name: String, verdict: BranchVerdict) in
            LeftoverBranch(repoName: "api", repoPath: "/code/api", name: name, upstream: name, tip: self.a, verdict: verdict)
        }
        let branches = [leftover("chore/typos", .mergedIntoDefault("main")), leftover("feature/x", .notChecked), leftover("wip", .hasStash)]
        let cache = [BranchCheckCache.key(repoPath: "/code/api", branch: "feature/x"): BranchCheck(tip: a, verdict: .merged(88), checked: now)]

        let unlisted = BranchCheckCache.settled(branches, worktreesListed: false, cache: cache, failedTips: [:], now: now)
        XCTAssertEqual(unlisted.map(\.verdict), [.notChecked, .notChecked, .hasStash])
        let listed = BranchCheckCache.settled(branches, worktreesListed: true, cache: cache, failedTips: [:], now: now)
        XCTAssertEqual(listed.map(\.verdict), [.mergedIntoDefault("main"), .mergedInPullRequest(88), .hasStash])
    }

    func testAFailedRequestIsRememberedOnlyForTheTipItWasFor() {
        let now = Date(timeIntervalSince1970: 1_797_000_000)
        let branch = LeftoverBranch(repoName: "api", repoPath: "/code/api", name: "feature/x", upstream: "feature/x", tip: a, verdict: .notChecked)
        let key = BranchCheckCache.key(repoPath: "/code/api", branch: "feature/x")
        XCTAssertEqual(BranchCheckCache.settled([branch], worktreesListed: true, cache: [:], failedTips: [key: a], now: now).map(\.verdict), [.couldNotCheck])
        XCTAssertEqual(BranchCheckCache.settled([branch], worktreesListed: true, cache: [:], failedTips: [key: b], now: now).map(\.verdict), [.notChecked])
    }

    func testAnAnswerSavedBeforeMergedHeadsExistedStillLoads() throws {
        let old = #"{"/code/api\nfeature/x":{"tip":"aaaa","verdict":{"merged":{"_0":88}},"checked":0}}"#
        let decoded = try JSONDecoder().decode([String: BranchCheck].self, from: Data(old.utf8))
        XCTAssertEqual(decoded.values.first?.mergedHeads, nil)
        XCTAssertEqual(decoded.values.first?.verdict, .merged(88))
    }

    func testAnAnswerWithMergedHeadsStillLoadsInTheOlderShape() throws {
        struct OlderCheck: Decodable, Equatable { let tip: String; let verdict: SavedVerdict; let checked: Date }
        let saved = BranchCheck(tip: a, verdict: .neverPushed, checked: Date(timeIntervalSinceReferenceDate: 0), mergedHeads: [b])
        let data = try JSONEncoder().encode(["key": saved])
        let older = try JSONDecoder().decode([String: OlderCheck].self, from: data)
        XCTAssertEqual(older["key"], OlderCheck(tip: a, verdict: .neverPushed, checked: Date(timeIntervalSinceReferenceDate: 0)))
    }

    func testMergedHeadsAreTheLastCommitOfEveryMergedPullRequest() {
        let unmerged = PullRequestRef(number: 12, headSHA: c, merged: false)
        XCTAssertEqual(BranchChecks.mergedHeads([merged(40, a), unmerged, merged(57, b)]), [a, b])
        XCTAssertEqual(BranchChecks.mergedHeads([unmerged]), [])
    }
}
