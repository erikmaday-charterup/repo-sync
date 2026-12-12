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
        defer { Task { await world.cleanup() } }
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
}
