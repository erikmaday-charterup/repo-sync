import XCTest
@testable import RepoSync

final class StashesTests: XCTestCase {
    private var sandbox: TestRepos!

    override func setUpWithError() throws {
        sandbox = try TestRepos.makeSandbox()
    }

    override func tearDown() {
        sandbox.cleanup()
    }

    private func makeRepo() throws -> URL {
        try sandbox.makeRemote("app", commits: 2)
        let url = try sandbox.clone("app")
        try "base\n".write(to: url.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        try sandbox.git(["add", "a.txt"], in: url)
        try sandbox.git(["commit", "-q", "-m", "add a"], in: url)
        return url
    }

    private func stash(_ url: URL, message: String, content: String) throws -> String {
        try content.write(to: url.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        try sandbox.git(["stash", "push", "-m", message], in: url)
        return try sandbox.git(["rev-parse", "refs/stash"], in: url)
    }

    func testBranchFromSubject() {
        XCTAssertEqual(Stashes.branch(fromSubject: "On feature/x: repo-sync: from feature/x"), .some("feature/x"))
        guard case .some(.none) = Stashes.branch(fromSubject: "On (no branch): repo-sync: from detached 1a2b3c4") else {
            return XCTFail("expected ours and detached")
        }
        guard case .none = Stashes.branch(fromSubject: "WIP on main: 123 fix") else { return XCTFail("expected not ours") }
        guard case .none = Stashes.branch(fromSubject: "On main: my own stash") else { return XCTFail("expected not ours") }
    }

    func testMarkerMustOpenTheMessage() {
        guard case .none = Stashes.branch(fromSubject: "On main: notes on repo-sync: from feature/x") else {
            return XCTFail("a person's stash that mentions the marker isn't ours")
        }
        guard case .none = Stashes.branch(fromSubject: "repo-sync: from feature/x") else { return XCTFail("expected git's prefix") }
        XCTAssertEqual(Stashes.branch(fromSubject: "On detached: repo-sync: from detached"), .some("detached"))
    }

    func testLoadIgnoresAPersonsStashThatMentionsTheMarker() async throws {
        let url = try makeRepo()
        try sandbox.git(["switch", "-q", "-c", "feature/x"], in: url)
        _ = try stash(url, message: "before repo-sync: from feature/x", content: "one\n")

        let stashes = await Stashes.load(repoName: "app", repo: url)

        XCTAssertEqual(stashes, [])
    }

    func testParseList() {
        let parsed = Stashes.parseList("abc123\tOn x: repo-sync: from x\t1700000000\n\nbad line\n")
        XCTAssertEqual(parsed.count, 1)
        XCTAssertEqual(parsed[0].hash, "abc123")
        XCTAssertEqual(parsed[0].subject, "On x: repo-sync: from x")
        XCTAssertEqual(parsed[0].created, Date(timeIntervalSince1970: 1_700_000_000))
    }

    func testLoadIgnoresForeignStashes() async throws {
        let url = try makeRepo()
        try sandbox.git(["switch", "-q", "-c", "feature/x"], in: url)
        let ours = try stash(url, message: "repo-sync: from feature/x", content: "one\n")
        _ = try stash(url, message: "mine", content: "two\n")

        let stashes = await Stashes.load(repoName: "app", repo: url)

        XCTAssertEqual(stashes.count, 1)
        XCTAssertEqual(stashes[0].hash, ours)
        XCTAssertEqual(stashes[0].branch, "feature/x")
        XCTAssertEqual(stashes[0].repoName, "app")
        XCTAssertEqual(stashes[0].repoPath, url.path)
        XCTAssertEqual(stashes[0].files, [ChangedFile(status: "M", path: "a.txt")])
        XCTAssertEqual(stashes[0].base, try sandbox.git(["rev-parse", "\(ours)^1"], in: url))
    }

    func testLoadReturnsEmptyWithoutStashesAndKeepsDetached() async throws {
        let url = try makeRepo()
        let none = await Stashes.load(repoName: "app", repo: url)
        XCTAssertEqual(none, [])

        let hash = try stash(url, message: "repo-sync: from detached 1a2b3c4", content: "x\n")
        let loaded = await Stashes.load(repoName: "app", repo: url)
        XCTAssertEqual(loaded.map(\.hash), [hash])
        XCTAssertNil(loaded[0].branch)
    }

    func testPositionFollowsHashAfterNewStash() async throws {
        let url = try makeRepo()
        let ours = try stash(url, message: "repo-sync: from feature/x", content: "one\n")
        _ = try stash(url, message: "mine", content: "two\n")

        let moved = await Stashes.position(of: ours, in: url)
        XCTAssertEqual(moved, "stash@{1}")

        try sandbox.git(["stash", "drop", "stash@{1}"], in: url)
        let gone = await Stashes.position(of: ours, in: url)
        XCTAssertNil(gone)
    }

    func testNewestFirstAcrossRepos() {
        func stash(_ repo: String, _ hash: String, _ seconds: TimeInterval) -> RepoSyncStash {
            RepoSyncStash(repoName: repo, repoPath: "/\(repo)", hash: hash, base: "b", branch: "x", created: Date(timeIntervalSince1970: seconds), files: [])
        }
        let loaded = [stash("api", "a1", 10), stash("api", "a2", 40), stash("web", "w1", 30), stash("web", "w2", 20), stash("docs", "d1", 30)]

        XCTAssertEqual(Stashes.newestFirst(loaded).map(\.hash), ["a2", "d1", "w1", "w2", "a1"])
    }
}
