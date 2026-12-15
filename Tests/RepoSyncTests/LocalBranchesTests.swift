import XCTest
@testable import RepoSync

@MainActor
final class LocalBranchesTests: XCTestCase {
    private var world: SandboxWorld!
    private var clone: URL!

    override func setUp() async throws {
        try await super.setUp()
        world = try SandboxWorld()
        try world.makeOrigin("acme-web", "api")
        clone = try world.clone("acme-web", "api", into: "Code")
    }

    override func tearDown() async throws {
        await world?.cleanup()
        world = nil
        try await super.tearDown()
    }

    func testEveryLocalBranchIsListedWithItsUpstreamState() async throws {
        try world.git(["switch", "-c", "feature/login-form"], in: clone)
        try world.git(["commit", "--allow-empty", "-m", "one"], in: clone)
        try world.git(["push", "-u", "origin", "feature/login-form"], in: clone)
        try world.git(["commit", "--allow-empty", "-m", "two"], in: clone)
        try world.git(["switch", "-c", "spike/new-cache", "main"], in: clone)
        try world.git(["switch", "-c", "chore/typos", "--track", "main"], in: clone)
        try world.makeLeftoverBranch("fix/rate-limits", in: clone, org: "acme-web", name: "api", merged: .none)
        try world.advanceOrigin("acme-web", "api")
        try world.git(["fetch", "origin"], in: clone)
        guard case .listed(let branches) = await LocalBranches.list(in: clone) else { return XCTFail("unreadable") }
        let states = Dictionary(uniqueKeysWithValues: branches.map { ($0.name, $0.state) })
        XCTAssertEqual(states, ["main": .behind, "feature/login-form": .ahead, "spike/new-cache": .none, "chore/typos": .local, "fix/rate-limits": .gone])
        XCTAssertEqual(branches.filter { !$0.mayHaveLocalCommits }.map(\.name), ["main"])
        XCTAssertTrue(branches.allSatisfy { $0.tip.count == 40 && $0.tipDate != nil })
    }

    // The default sandbox sits inside this package's own checkout, where git would find the package's repo.
    func testAFolderThatIsNotARepoIsUnreadableNotEmpty() async throws {
        await world.cleanup()
        world = try SandboxWorld(inTemporaryFolder: true)
        let plain = try world.folder("Code/not-a-repo")
        guard case .unreadable(let reason) = await LocalBranches.list(in: plain) else { return XCTFail("listed") }
        XCTAssertFalse(reason.isEmpty)
    }

    func testALineThatCannotBeReadMakesTheListingUnreadable() {
        let fields = ["feature/login-form", String(repeating: "a", count: 40), "", "", "1797000000"]
        let good = fields.joined(separator: "\u{1F}")
        XCTAssertEqual(LocalBranches.listing(from: good + "\n"), .listed([
            LocalBranch(name: "feature/login-form", tip: String(repeating: "a", count: 40), upstream: "", state: .none,
                        tipDate: Date(timeIntervalSince1970: 1_797_000_000))
        ]))
        XCTAssertEqual(LocalBranches.listing(from: good + "\nspike/new-cache\n"), .unreadable(LocalWorkCopy.branchUnreadable))
    }
}
