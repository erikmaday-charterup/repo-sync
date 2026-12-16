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

    // Syncing one of its repos answers for that repo only, so the rest still wait behind the refusal together.
    func testARefusedOrgStaysOneLineWhenOneOfItsReposWasSyncedAlone() {
        let held = ["vpc", "dns"].map { status($0, .failed(reason: OrgAccess.refusedReason)) }
        let owners = owners(Dictionary(uniqueKeysWithValues: ["vpc", "dns", "edge"].map { ($0, "acme-infrastructure") }))
        let line = NotPulledRow.org(owner: "Acme-Infrastructure", count: 2, reason: "GitHub refused access")
        func rows(_ alone: RepoOutcome) -> [NotPulledRow] {
            NotPulled.rows(held + [status("edge", alone)], owners: owners, orgs: orgs, refused: ["acme-infrastructure"])
        }

        XCTAssertEqual(rows(.current), [line])
        for outcome in [RepoOutcome.failed(reason: SyncEngine.repoNotFoundReason), .skipped(reason: "Uncommitted changes on main", behind: 1)] {
            XCTAssertEqual(rows(outcome), [line, .repo(status("edge", outcome))])
        }
    }

    // The login was found refused before any repo was judged again, so the older reasons still stand.
    func testARefusedOrgIsOneLineWhateverAccessReasonItsReposHave() {
        let statuses = [status("vpc", .failed(reason: OrgAccess.refusedReason)), status("dns", .failed(reason: OrgAccess.unreachableReason))]

        let rows = NotPulled.rows(
            statuses, owners: owners(["vpc": "acme-infrastructure", "dns": "acme-infrastructure"]), orgs: orgs, refused: ["acme-infrastructure"]
        )

        XCTAssertEqual(rows, [.org(owner: "Acme-Infrastructure", count: 2, reason: "GitHub refused access")])
    }

    func testARefusedOrgWithNoRepoWaitingHasNoLine() {
        let statuses = [status("vpc", .current), status("dns", .failed(reason: "Timed out"))]

        let rows = NotPulled.rows(
            statuses, owners: owners(["vpc": "acme-infrastructure", "dns": "acme-infrastructure"]), orgs: orgs, refused: ["acme-infrastructure"]
        )

        XCTAssertEqual(rows, [.repo(statuses[1])])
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
