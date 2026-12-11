import XCTest
@testable import RepoSync

final class OrgAccessTests: XCTestCase {
    private let code = "/Users/me/Code"
    private let pulled = Date(timeIntervalSince1970: 1_700_000_000)

    private func repo(_ name: String, owner: String) -> RepoRef {
        RepoRef(name: name, url: URL(fileURLWithPath: code + "/" + name), owner: owner, folder: code)
    }

    private func report(_ states: [(group: String?, repo: RepoRef, state: AccessState)], orgs: Set<String>) -> AccessReport {
        AccessReport(orgs: orgs, checks: states.map { AccessCheck(group: $0.group, repo: $0.repo, state: $0.state) })
    }

    func testReposOfABlockedOrgFailWithTheReasonAndKeepWhenTheyWereLastPulled() {
        let api = repo("api", owner: "acme-engineering")
        let vpc = repo("vpc", owner: "Acme-Infrastructure")
        let dns = repo("dns", owner: "acme-infrastructure")
        let access = report(
            [("acme-engineering", api, .working), ("acme-infrastructure", vpc, .refused(detail: "remote: SAML SSO"))],
            orgs: ["acme-engineering", "acme-infrastructure"]
        )
        let previous = [RepoStatus(name: "vpc", path: code + "/vpc", outcome: .current, lastPulled: pulled)]

        let now = Date(timeIntervalSince1970: 1_797_000_000)

        let blocked = OrgAccess.blocked(
            [api, vpc, dns], by: access, orgs: ["acme-engineering", "Acme-Infrastructure"], previous: previous, now: now
        )

        XCTAssertEqual(blocked.statuses, [
            RepoStatus(name: "vpc", path: code + "/vpc", outcome: .failed(reason: "GitHub refused access"), lastPulled: pulled, failingSince: now),
            RepoStatus(name: "dns", path: code + "/dns", outcome: .failed(reason: "GitHub refused access"), lastPulled: nil, failingSince: now)
        ])
        XCTAssertEqual(blocked.failures, [
            FailedRepo(name: "Acme-Infrastructure", reason: "GitHub refused access, so its repos weren't pulled")
        ])
    }

    func testEachBlockedOrgIsListedOnceHoweverManyReposItHas() {
        let repos = (1...5).map { repo("infra-\($0)", owner: "acme-infrastructure") } + [repo("deck", owner: "acme-sales")]
        let access = report(
            [
                ("acme-infrastructure", repos[0], .unreachable(detail: "Could not resolve host")),
                ("acme-sales", repos[5], .refused(detail: "denied"))
            ],
            orgs: ["acme-infrastructure", "acme-sales"]
        )

        let blocked = OrgAccess.blocked(repos, by: access, orgs: ["acme-infrastructure", "acme-sales"], previous: [])

        XCTAssertEqual(blocked.statuses.count, 6)
        XCTAssertEqual(blocked.failures, [
            FailedRepo(name: "acme-infrastructure", reason: "Couldn't reach GitHub, so its repos weren't pulled"),
            FailedRepo(name: "acme-sales", reason: "GitHub refused access, so its repos weren't pulled")
        ])
    }

    func testReposOutsideEveryOrgRowAreBlockedTogether() {
        let fork = repo("dotfiles", owner: "jdoe")
        let api = repo("api", owner: "acme-engineering")
        let access = report([("acme-engineering", api, .working), (nil, fork, .refused(detail: "denied"))], orgs: ["acme-engineering"])

        let blocked = OrgAccess.blocked([api, fork], by: access, orgs: ["acme-engineering"], previous: [])

        XCTAssertEqual(blocked.statuses.map(\.name), ["dotfiles"])
        XCTAssertEqual(blocked.failures, [FailedRepo(name: "Other GitHub repos", reason: "GitHub refused access, so they weren't pulled")])
    }

    func testNothingIsBlockedWhenEveryCheckWorks() {
        let api = repo("api", owner: "acme-engineering")
        let access = report([("acme-engineering", api, .working)], orgs: ["acme-engineering"])

        XCTAssertEqual(OrgAccess.blocked([api], by: access, orgs: ["acme-engineering"], previous: []), BlockedRepos())
    }

    func testBlockedReposAreTheOnesTheReportBlocks() {
        let api = repo("api", owner: "acme-engineering")
        let vpc = repo("vpc", owner: "acme-infrastructure")
        let access = report(
            [("acme-engineering", api, .working), ("acme-infrastructure", vpc, .unknown)], orgs: ["acme-engineering", "acme-infrastructure"]
        )

        let blocked = OrgAccess.blocked([api, vpc], by: access, orgs: ["acme-engineering", "acme-infrastructure"], previous: [])

        XCTAssertEqual(blocked.statuses.map(\.path), [api, vpc].filter(access.blocks).map(\.url.path))
    }

    func testOnlyTickedOrgsWithAProblemAreTroubled() {
        let sources = RepoSources(
            orgs: [
                OrgFolder(owner: "acme-engineering", folderPath: code, enabled: true),
                OrgFolder(owner: "Acme-Infrastructure", folderPath: code, enabled: true),
                OrgFolder(owner: "acme-sales", folderPath: code, enabled: false)
            ],
            other: nil
        )
        let problems: [String: OrgProblem] = ["acme-infrastructure": .ssoRequired(nil), "acme-sales": .unreachable]

        XCTAssertEqual(OrgAccess.troubledOrgs(problems, in: sources), ["Acme-Infrastructure"])
        XCTAssertEqual(OrgAccess.troubledOrgs([:], in: sources), [])
    }

    func testAMissingFolderIsListedInTheRun() {
        XCTAssertEqual(OrgAccess.missingFolderFailures(["/Volumes/Work/Code"]), [
            FailedRepo(name: "/Volumes/Work/Code", reason: "This folder is missing, so its repos weren't pulled")
        ])
    }

    func testTheMenuSaysWhenPartOfWhatsConfiguredIsNotSyncing() {
        XCTAssertEqual(AccessGuidance.notices(troubledOrgs: [], missingFolders: []), [])
        XCTAssertEqual(
            AccessGuidance.notices(troubledOrgs: ["acme-infrastructure"], missingFolders: ["/Volumes/Work/Code"]),
            [
                "There's a problem with acme-infrastructure.",
                "/Volumes/Work/Code is missing, so its repos aren't syncing. Choose it again in Settings."
            ]
        )
        XCTAssertEqual(
            AccessGuidance.notices(troubledOrgs: ["acme-infrastructure", "acme-sales"], missingFolders: ["/Volumes/Work/Code", "/Volumes/Old"]),
            [
                "There's a problem with 2 organizations.",
                "2 folders are missing, so their repos aren't syncing. Choose them again in Settings."
            ]
        )
    }

    func testASingleTroubledOrganizationSaysWhy() {
        func notice(_ problem: OrgProblem?) -> [String] {
            AccessGuidance.notices(troubledOrgs: ["acme-sales"], missingFolders: [], problems: problem.map { ["acme-sales": $0] } ?? [:])
        }
        XCTAssertEqual(notice(.ssoRequired(nil)), ["acme-sales needs single sign\u{2011}on approval."])
        XCTAssertEqual(notice(.ssoRequired(URL(string: "https://github.com/orgs/acme-sales/sso"))), ["acme-sales needs single sign\u{2011}on approval."])
        XCTAssertEqual(notice(.accessRefused("403")), ["GitHub refused access to acme-sales."])
        XCTAssertEqual(notice(nil), ["There's a problem with acme-sales."])
        XCTAssertEqual(
            AccessGuidance.notices(troubledOrgs: ["a", "b"], missingFolders: [], problems: ["a": .ssoRequired(nil), "b": .accessRefused("403")]),
            ["There's a problem with 2 organizations."]
        )
    }

    func testEachMenuNoticeButtonLeadsToWhereItIsFixed() {
        let items = AccessGuidance.noticeItems(
            troubledOrgs: ["acme-sales"], missingFolders: ["/Volumes/Work/Code", "/Users/me/Desktop/Code"], unreadable: ["/Users/me/Desktop/Code"]
        )
        XCTAssertEqual(items.map(\.action), [.openSettings, .openSettings, .openPrivacy])
        XCTAssertEqual(items.map(\.action.title), ["Open Settings", "Open Settings", "Open Privacy & Security"])
    }

    // A folder macOS won't let Repo Sync read exists, so it's told apart from a missing one.
    func testAFolderThatCantBeReadSaysHowToAllowIt() {
        XCTAssertEqual(
            AccessGuidance.notices(troubledOrgs: [], missingFolders: ["/Volumes/Work/Code", "/Users/me/Desktop/Code"], unreadable: ["/Users/me/Desktop/Code"]),
            [
                "/Volumes/Work/Code is missing, so its repos aren't syncing. Choose it again in Settings.",
                "Repo Sync can't read /Users/me/Desktop/Code. Allow access in System Settings > Privacy & Security > Files and Folders."
            ]
        )
        XCTAssertEqual(
            AccessGuidance.notices(troubledOrgs: [], missingFolders: ["/a", "/b"], unreadable: ["/a", "/b"]),
            ["Repo Sync can't read 2 folders. Allow access in System Settings > Privacy & Security > Files and Folders."]
        )
        XCTAssertEqual(OrgAccess.missingFolderFailures(["/a", "/b"], unreadable: ["/b"]), [
            FailedRepo(name: "/a", reason: "This folder is missing, so its repos weren't pulled"),
            FailedRepo(name: "/b", reason: "Repo Sync can't read this folder, so its repos weren't pulled")
        ])
        XCTAssertEqual(OrganizationRows.unreadableFolder("/Users/me/Desktop/Code"),
                       "Repo Sync can't read /Users/me/Desktop/Code. Allow access in System Settings > Privacy & Security > Files and Folders.")
    }

    func testARowSaysWhatHappenedToItsOwnOrganization() {
        XCTAssertNil(OrganizationRows.accessNote(nil, overHTTPS: true, setupProblem: nil))
        XCTAssertNil(OrganizationRows.accessNote(.ssoRequired(nil), overHTTPS: true, setupProblem: nil))

        let refused = OrganizationRows.accessNote(.accessRefused("denied"), overHTTPS: false, setupProblem: nil)
        XCTAssertEqual(refused?.message, "GitHub refused access to this organization, so its repos weren't pulled.")
        XCTAssertNil(refused?.command)

        let unreachable = OrganizationRows.accessNote(.unreachable, overHTTPS: true, setupProblem: nil)
        XCTAssertEqual(unreachable?.message, "Couldn't reach GitHub for this organization, so its repos weren't pulled.")
        XCTAssertNil(unreachable?.command)
    }

    func testARefusedLoginOverHTTPSOffersTheCommandThatMakesGitUseGhsLogin() {
        let note = OrganizationRows.accessNote(.accessRefused("denied"), overHTTPS: true, setupProblem: nil)

        XCTAssertEqual(
            note?.message, "GitHub refused access to this organization, so its repos weren't pulled. This makes git use gh's login:"
        )
        XCTAssertEqual(note?.command, "gh auth setup-git")
        XCTAssertNil(OrganizationRows.accessNote(.accessRefused("denied"), overHTTPS: true, setupProblem: .ghLogin)?.command)
    }
}
