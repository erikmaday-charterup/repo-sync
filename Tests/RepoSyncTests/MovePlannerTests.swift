import XCTest
@testable import RepoSync

final class MovePlannerTests: XCTestCase {
    private let home = FileManager.default.homeDirectoryForCurrentUser.path
    private var code: String { home + "/Code" }
    private var infra: String { home + "/Code/infra" }

    private func repo(_ name: String, owner: String = "infra-org", in folder: String? = nil) -> RepoRef {
        let folder = folder ?? code
        return RepoRef(name: name, url: URL(fileURLWithPath: folder + "/" + name, isDirectory: true), owner: owner, folder: folder)
    }

    private func plan(
        _ repos: [RepoRef], existingNames: Set<String> = [], sameVolume: @escaping (String, String) -> Bool = { _, _ in true },
        worktreesInside: [String: Int] = [:], blocked: [String: String] = [:]
    ) -> MovePlan {
        MovePlanner.plan(
            org: "infra-org", repos: repos, to: infra, existingNames: existingNames, sameVolume: sameVolume,
            worktreesInside: worktreesInside, blocked: blocked
        )
    }

    func testTakenNameStaysWithTheDestinationInTheReason() {
        let result = plan([repo("shared-ci"), repo("deploy")], existingNames: ["Shared-CI"])

        XCTAssertEqual(result.moving.map(\.repo.name), ["deploy"])
        XCTAssertEqual(result.staying.map(\.name), ["shared-ci"])
        XCTAssertEqual(result.staying.map(\.reason), ["Name taken in ~/Code/infra"])
    }

    func testRepoOnAnotherVolumeStays() {
        let external = "/Volumes/Backup/Code"
        let result = plan([repo("deploy"), repo("archive", in: external)], sameVolume: { from, _ in from != external })

        XCTAssertEqual(result.moving.map(\.repo.name), ["deploy"])
        XCTAssertEqual(result.staying.map(\.name), ["archive"])
        XCTAssertEqual(result.staying.map(\.reason), ["Another drive"])
        XCTAssertEqual(result.from, [code, external])
        XCTAssertEqual(result.stayingFrom, [external])
    }

    func testRepoAlreadyInTheTargetIsLeftOut() {
        let result = plan([repo("deploy"), repo("terraform", in: infra + "/"), repo("Helm", in: home + "/code/INFRA")])

        XCTAssertEqual(result.moving.map(\.repo.name), ["deploy"])
        XCTAssertTrue(result.staying.isEmpty)
        XCTAssertEqual(result.from, [code])
    }

    func testReposOfAnotherOrgAreNeverInThePlan() {
        let result = plan([repo("deploy", owner: "INFRA-ORG"), repo("web", owner: "frontend-org")], existingNames: ["web"])

        XCTAssertEqual(result.moving.map(\.repo.name), ["deploy"])
        XCTAssertTrue(result.staying.isEmpty)
        XCTAssertEqual(result.org, "infra-org")
        XCTAssertEqual(result.to, infra)
    }

    func testSecondRepoWithTheSameNameStaysBecauseTheFirstTakesTheName() {
        let result = plan([repo("deploy"), repo("Deploy", in: home + "/Work")])

        XCTAssertEqual(result.moving.map(\.repo.folder), [code])
        XCTAssertEqual(result.staying.map(\.name), ["Deploy"])
        XCTAssertEqual(result.staying.map(\.reason), ["Name taken in ~/Code/infra"])
        XCTAssertEqual(result.from, [code, home + "/Work"])
    }

    func testMovingItemsCarryTheirInsideWorktreeCount() {
        let deploy = repo("deploy")
        let result = plan([deploy, repo("web")], worktreesInside: [deploy.url.path: 2])

        XCTAssertEqual(result.moving, [MoveItem(repo: deploy, worktreesInside: 2), MoveItem(repo: repo("web"), worktreesInside: 0)])
    }

    func testBlockedRepoStaysWithItsReasonAndFreesItsName() {
        let stuck = repo("deploy")
        let result = plan([stuck, repo("deploy", in: home + "/Work")], blocked: [stuck.url.path + "/": "A worktree's folder is missing"])

        XCTAssertEqual(result.moving.map(\.repo.folder), [home + "/Work"])
        XCTAssertEqual(result.staying.map(\.name), ["deploy"])
        XCTAssertEqual(result.staying.map(\.reason), ["A worktree's folder is missing"])
    }

    func testEmptyPlanWhenNothingToMove() {
        let result = plan([repo("web", owner: "frontend-org")])

        XCTAssertEqual(result, MovePlan(org: "infra-org", from: [], to: infra, moving: [], staying: []))
    }
}
