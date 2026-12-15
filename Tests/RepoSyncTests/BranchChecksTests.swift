import XCTest
@testable import RepoSync

@MainActor
final class BranchChecksTests: XCTestCase {
    private let a = String(repeating: "a", count: 40), b = String(repeating: "b", count: 40), c = String(repeating: "c", count: 40)
    private let now = Date(timeIntervalSince1970: 1_797_000_000)

    private func pull(
        _ number: Int, _ state: PullRequestRef.State, into base: String = "main", head: String? = nil, containsTip: Bool = true
    ) -> BranchCheck.Pull {
        BranchCheck.Pull(ref: PullRequestRef(number: number, headSHA: head ?? a, state: state, base: base), containsTip: containsTip)
    }

    private func check(_ pulls: [BranchCheck.Pull], tip: String? = nil, askedAs: String = "feature/x", wasGone: Bool = true, age: TimeInterval = 0) -> BranchCheck {
        BranchCheck(tip: tip ?? a, askedAs: askedAs, wasGone: wasGone, checked: now.addingTimeInterval(-age), pulls: pulls)
    }

    private func leftover(tip: String? = nil, name: String = "feature/x", askName: String = "feature/x", verdict: BranchVerdict = .notChecked) -> LeftoverBranch {
        LeftoverBranch(repoName: "api", repoPath: "/code/api", name: name, askName: askName, tip: tip ?? a, verdict: verdict)
    }

    private let key = BranchCheckCache.key(repoPath: "/code/api", branch: "feature/x")

    func testAMergedPullRequestIntoTheDefaultBranchThatHasTheTipProvesTheBranch() {
        XCTAssertEqual(BranchChecks.verdict(pulls: [pull(88, .merged)], defaultBranch: "main"), .mergedInPullRequest(88))
    }

    func testAMergedPullRequestWithoutTheTipMeansNeverPushed() {
        XCTAssertEqual(BranchChecks.verdict(pulls: [pull(88, .merged, containsTip: false)], defaultBranch: "main"), .neverPushed)
    }

    func testNoMergedPullRequestMeansNotMerged() {
        XCTAssertEqual(BranchChecks.verdict(pulls: [], defaultBranch: "main"), .notMerged)
        XCTAssertEqual(BranchChecks.verdict(pulls: [pull(12, .closed), pull(13, .open)], defaultBranch: "main"), .notMerged)
    }

    func testAnOpenOrClosedPullRequestEndingAtTheTipProvesNothing() {
        let pulls = [pull(12, .closed), pull(13, .open), pull(88, .merged, containsTip: false)]
        XCTAssertEqual(BranchChecks.verdict(pulls: pulls, defaultBranch: "main"), .neverPushed)
    }

    func testAPullRequestMergedIntoAnotherBranchDoesNotCount() {
        XCTAssertEqual(BranchChecks.verdict(pulls: [pull(88, .merged, into: "release/2.4")], defaultBranch: "main"), .notMerged)
    }

    func testTheBaseIsComparedWithTheDefaultBranchExactly() {
        XCTAssertEqual(BranchChecks.verdict(pulls: [pull(88, .merged, into: "Main")], defaultBranch: "main"), .notMerged)
        XCTAssertEqual(BranchChecks.verdict(pulls: [pull(88, .merged, into: "develop")], defaultBranch: "develop"), .mergedInPullRequest(88))
    }

    func testTheBranchIsJudgedAgainstThePullRequestItsOwnCommitBelongsTo() {
        let pulls = [pull(40, .merged, head: a, containsTip: false), pull(57, .merged, head: b, containsTip: true)]
        XCTAssertEqual(BranchChecks.verdict(pulls: pulls, defaultBranch: "main"), .mergedInPullRequest(57))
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

    func testContainsTipIsTrueForTheHeadItselfAndForACommitBehindIt() async throws {
        let world = try SandboxWorld()
        addTeardownBlock { await world.cleanup() }
        try world.makeOrigin("acme-web", "api")
        let clone = try world.clone("acme-web", "api", into: "Code")
        let first = try world.git(["rev-parse", "HEAD"], in: clone).trimmingCharacters(in: .whitespacesAndNewlines)
        try world.git(["commit", "-q", "--allow-empty", "-m", "Second"], in: clone)
        let second = try world.git(["rev-parse", "HEAD"], in: clone).trimmingCharacters(in: .whitespacesAndNewlines)
        let refs = [
            PullRequestRef(number: 1, headSHA: first, state: .merged, base: "main"),
            PullRequestRef(number: 2, headSHA: second, state: .open, base: "main"),
            PullRequestRef(number: 3, headSHA: c, state: .closed, base: "main"),
        ]
        let pulls = await BranchChecks.pulls(refs, tip: first, in: clone)
        XCTAssertEqual(pulls.map(\.containsTip), [true, true, false])
        XCTAssertEqual(pulls.map(\.ref), refs)
    }

    func testAMergedAnswerIsDueAfterADayAndAnyOtherAfterAboutAnHour() {
        let merged = [pull(88, .merged)], open = [pull(13, .open)]
        XCTAssertFalse(check(merged, age: 23 * 3600).isDue(now: now))
        XCTAssertTrue(check(merged, age: 25 * 3600).isDue(now: now))
        XCTAssertFalse(check(open, age: 49 * 60).isDue(now: now))
        XCTAssertTrue(check(open, age: 51 * 60).isDue(now: now))
        XCTAssertFalse(check([], age: 49 * 60).isDue(now: now))
        XCTAssertTrue(check([], age: 51 * 60).isDue(now: now))
    }

    func testAnAnswerWithAnOpenPullRequestIsDueWithinTheHourWhateverElseMerged() {
        let both = [pull(88, .merged), pull(90, .open)]
        XCTAssertFalse(check(both, age: 49 * 60).isDue(now: now))
        XCTAssertTrue(check(both, age: 51 * 60).isDue(now: now))
        let saved = [key: check(both, wasGone: false)]
        XCTAssertNotNil(answer(for: "refs/remotes/origin/feature/x", .inStep, in: saved))
        XCTAssertNil(answer(for: "refs/remotes/origin/feature/x", in: saved), "it can have closed as the branch went")
    }

    func testAMergedPullRequestWithoutTheTipFollowsTheShorterTime() {
        let lacking = [pull(88, .merged, containsTip: false)]
        XCTAssertFalse(check(lacking, age: 49 * 60).isDue(now: now))
        XCTAssertTrue(check(lacking, age: 51 * 60).isDue(now: now))
    }

    func testASavedAnswerIsFoundOnlyForTheSameTipAndAPastDueOneIsStillReturned() {
        let stale = check([pull(88, .merged)], age: 365 * 86_400)
        XCTAssertEqual(BranchCheckCache.check(repoPath: "/code/api", branch: "feature/x", tip: a, in: [key: stale]), stale)
        XCTAssertNil(BranchCheckCache.check(repoPath: "/code/api", branch: "feature/x", tip: b, in: [key: stale]))
        XCTAssertNil(BranchCheckCache.check(repoPath: "/code/api", branch: "feature/y", tip: a, in: [key: stale]))
    }

    func testAnAnswerIsKeptOnlyWhileItsBranchIsListedAtTheSameCommit() {
        let saved = [key: check([pull(88, .merged)])]
        let listed = { (tip: String) in [LocalBranch(name: "feature/x", tip: tip, upstream: "", state: .none, tipDate: nil)] }
        XCTAssertEqual(BranchCheckCache.pruned(saved, keeping: BranchCheckCache.tips(of: listed(a), repoPath: "/code/api")), saved)
        XCTAssertEqual(BranchCheckCache.pruned(saved, keeping: BranchCheckCache.tips(of: listed(b), repoPath: "/code/api")), [:])
        XCTAssertEqual(BranchCheckCache.pruned(saved, keeping: BranchCheckCache.tips(of: listed(a), repoPath: "/code/web-app")), [:])
        XCTAssertEqual(BranchCheckCache.pruned(saved, keeping: [:]), [:])
    }

    func testAnAnswerAskedUnderAnotherNameCountsAsNoAnswer() {
        let saved = [key: check([pull(88, .merged)], askedAs: "feature/old-name")]
        XCTAssertNil(answer(for: "refs/remotes/origin/feature/x", in: saved))
        XCTAssertNotNil(answer(for: "refs/remotes/origin/feature/old-name", in: saved))
        let branches = [leftover(), leftover(askName: "feature/old-name")]
        let settled = BranchCheckCache.settled(branches, defaultBranch: "main", worktreesListed: true, cache: saved, failedTips: [:])
        XCTAssertEqual(settled.map(\.verdict), [.notChecked, .mergedInPullRequest(88)])
    }

    private func answer(for upstream: String, _ state: UpstreamState = .gone, in saved: [String: BranchCheck]) -> BranchCheck? {
        let branch = LocalBranch(name: "feature/x", tip: a, upstream: upstream, state: state, tipDate: nil)
        return BranchCheckCache.check(repoPath: "/code/api", for: branch, defaultBranch: "main", in: saved)
    }

    // Its pull request can have merged as the branch went, so only a merge already seen still counts.
    func testAnAnswerFromBeforeTheBranchWentFromGitHubCountsAsNoAnswer() {
        let upstream = "refs/remotes/origin/feature/x"
        for pulls in [[], [pull(13, .open)], [pull(88, .merged, containsTip: false)]] {
            let saved = [key: check(pulls, wasGone: false)]
            XCTAssertNotNil(answer(for: upstream, .inStep, in: saved))
            XCTAssertNil(answer(for: upstream, in: saved))
            let settled = BranchCheckCache.settled([leftover()], defaultBranch: "main", worktreesListed: true, cache: saved, failedTips: [:])
            XCTAssertEqual(settled.map(\.verdict), [.notChecked])
        }
        let merged = [key: check([pull(88, .merged)], wasGone: false)]
        XCTAssertNotNil(answer(for: upstream, in: merged))
    }

    func testBranchAskNameIsTheTrackedNameOnOriginElseTheBranchsOwn() {
        let branch = { (upstream: String) in LocalBranch(name: "wip", tip: self.a, upstream: upstream, state: .inStep, tipDate: nil) }
        XCTAssertEqual(BranchAskName.name(for: branch("refs/remotes/origin/fix/x"), defaultBranch: "main"), "fix/x")
        XCTAssertEqual(BranchAskName.name(for: branch(""), defaultBranch: "main"), "wip")
        XCTAssertEqual(BranchAskName.name(for: branch("refs/remotes/fork/fix/x"), defaultBranch: "main"), "wip")
        XCTAssertEqual(BranchAskName.name(for: branch("refs/remotes/origin/main"), defaultBranch: "main"), "wip")
        XCTAssertEqual(BranchAskName.name(for: branch("refs/heads/other"), defaultBranch: "main"), "wip")
    }

    func testNothingIsDeletableOrSettledInARepoWhoseWorktreesCouldntBeListed() {
        let branches = [
            leftover(name: "chore/typos", askName: "chore/typos", verdict: .mergedIntoDefault("main")),
            leftover(), leftover(name: "wip", askName: "wip", verdict: .hasStash),
        ]
        let cache = [key: check([pull(88, .merged)])]

        let unlisted = BranchCheckCache.settled(branches, defaultBranch: "main", worktreesListed: false, cache: cache, failedTips: [:])
        XCTAssertEqual(unlisted.map(\.verdict), [.notChecked, .notChecked, .hasStash])
        let listed = BranchCheckCache.settled(branches, defaultBranch: "main", worktreesListed: true, cache: cache, failedTips: [:])
        XCTAssertEqual(listed.map(\.verdict), [.mergedIntoDefault("main"), .mergedInPullRequest(88), .hasStash])
    }

    func testADueAnswerStillSettlesTheBranch() {
        let cache = [key: check([pull(13, .open)], age: 86_400)]
        let settled = BranchCheckCache.settled([leftover()], defaultBranch: "main", worktreesListed: true, cache: cache, failedTips: [:])
        XCTAssertEqual(settled.map(\.verdict), [.notMerged])
    }

    func testAFailedRequestIsRememberedOnlyForTheTipItWasFor() {
        XCTAssertEqual(BranchCheckCache.settled([leftover()], defaultBranch: "main", worktreesListed: true, cache: [:], failedTips: [key: a]).map(\.verdict), [.couldNotCheck])
        XCTAssertEqual(BranchCheckCache.settled([leftover()], defaultBranch: "main", worktreesListed: true, cache: [:], failedTips: [key: b]).map(\.verdict), [.notChecked])
    }

    func testAnAnswerKeepsEveryPullRequestWhenSavedAndLoaded() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("BranchChecksTests-\(UUID().uuidString).json")
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        let store = BranchCheckStore(url: url)
        let saved = [key: check([pull(61, .open), pull(57, .merged, into: "release/2.4", head: b, containsTip: false)])]
        store.save(saved)
        XCTAssertEqual(store.load(), saved)
    }

    func testAnAnswerSavedByTheLastReleaseLoadsAsEmptyAndIsReplacedAtTheNextSave() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("BranchChecksTests-\(UUID().uuidString).json")
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        let old = #"{"/code/api\nfeature/x":{"tip":"aaaa","verdict":{"merged":{"_0":88}},"checked":0,"mergedHeads":["bbbb"]}}"#
        try Data(old.utf8).write(to: url)
        let store = BranchCheckStore(url: url)
        XCTAssertEqual(store.load(), [:])

        let fresh = [key: check([pull(88, .merged)])]
        store.save(fresh)
        XCTAssertEqual(store.load(), fresh)
    }
}
