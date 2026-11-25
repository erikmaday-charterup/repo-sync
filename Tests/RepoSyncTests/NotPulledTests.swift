import XCTest
@testable import RepoSync

final class NotPulledTests: XCTestCase {
    private let code = "/Users/me/Code"
    private let pulled = Date(timeIntervalSince1970: 1_700_000_000)

    private func status(_ name: String, _ outcome: RepoOutcome) -> RepoStatus {
        RepoStatus(name: name, path: code + "/" + name, outcome: outcome, lastPulled: pulled)
    }

    private func owners(_ byName: [String: String]) -> [String: String] {
        Dictionary(uniqueKeysWithValues: byName.map { (RepoPaths.key(code + "/" + $0.key), $0.value) })
    }

    private let orgs = ["acme-engineering", "Acme-Infrastructure"]

    func testABlockedOrgIsOneLineHoweverManyReposItHas() {
        let infra = (1...14).map { status("infra-\($0)", .failed(reason: OrgAccess.refusedReason)) }
        let dirty = status("api", .skipped(reason: "Uncommitted changes on main", behind: 2))
        let owners = owners(Dictionary(uniqueKeysWithValues: infra.map { ($0.name, "acme-infrastructure") }).merging(["api": "acme-engineering", "web": "acme-engineering"]) { first, _ in first })

        let rows = NotPulled.rows(infra + [dirty, status("web", .current)], owners: owners, orgs: orgs)

        XCTAssertEqual(rows, [.org(owner: "Acme-Infrastructure", count: 14, reason: "GitHub refused access"), .repo(dirty)])
        XCTAssertEqual(NotPulled.count(14), "14 repos not pulled")
        XCTAssertEqual(NotPulled.count(1), "1 repo not pulled")
    }

    func testAnOrgThatCouldntBeReachedIsOneLineToo() {
        let statuses = ["vpc", "dns"].map { status($0, .failed(reason: OrgAccess.unreachableReason)) }

        let rows = NotPulled.rows(statuses, owners: owners(["vpc": "acme-infrastructure", "dns": "acme-infrastructure"]), orgs: orgs)

        XCTAssertEqual(rows, [.org(owner: "Acme-Infrastructure", count: 2, reason: "Couldn't reach GitHub")])
    }

    func testOneRepoRefusedWhileTheRestOfItsOrgPulledStaysARow() {
        let refused = status("vpc", .failed(reason: OrgAccess.refusedReason))

        let rows = NotPulled.rows(
            [refused, status("dns", .current)], owners: owners(["vpc": "acme-infrastructure", "dns": "acme-infrastructure"]), orgs: orgs
        )

        XCTAssertEqual(rows, [.repo(refused)])
    }

    func testReposThatFailedForOtherReasonsStayRows() {
        let statuses = [status("vpc", .failed(reason: "Timed out")), status("dns", .failed(reason: "Timed out"))]

        let rows = NotPulled.rows(statuses, owners: owners(["vpc": "acme-infrastructure", "dns": "acme-infrastructure"]), orgs: orgs)

        XCTAssertEqual(rows, statuses.map(NotPulledRow.repo))
    }

    func testReposOutsideEveryOrgRowStayRows() {
        let fork = status("dotfiles", .failed(reason: OrgAccess.refusedReason))

        XCTAssertEqual(NotPulled.rows([fork], owners: owners(["dotfiles": "jdoe"]), orgs: orgs), [.repo(fork)])
    }
}
