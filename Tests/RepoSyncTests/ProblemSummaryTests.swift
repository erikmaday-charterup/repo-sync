import XCTest
@testable import RepoSync

final class ProblemSummaryTests: XCTestCase {
    private func summary(troubledOrgs: [String] = [], missing: [String] = [], unreadable: [String] = [],
                         problems: [String: OrgProblem] = [:], guidance: AccessGuidance? = nil) -> String? {
        let notices = AccessGuidance.noticeItems(troubledOrgs: troubledOrgs, missingFolders: missing, unreadable: unreadable, problems: problems)
        return ProblemSummary.text(notices: notices, guidance: guidance)
    }

    func testNoProblemsNoSummary() {
        XCTAssertNil(summary())
    }

    func testOneProblemIsNamedInShort() {
        XCTAssertEqual(summary(troubledOrgs: ["acme"], problems: ["acme": .ssoRequired(nil)]), "acme needs single sign-on approval")
        XCTAssertEqual(summary(troubledOrgs: ["acme"], problems: ["acme": .accessRefused("403")]), "GitHub refused access to acme")
        XCTAssertEqual(summary(troubledOrgs: ["acme"]), "There's a problem with acme")
        XCTAssertEqual(summary(troubledOrgs: ["acme", "globex"]), "There's a problem with 2 organizations")
        XCTAssertEqual(summary(missing: ["/Volumes/Work/Code"]), "/Volumes/Work/Code is missing")
        XCTAssertEqual(summary(missing: ["/a", "/b"]), "2 folders are missing")
        XCTAssertEqual(summary(missing: ["/Volumes/Work/Code"], unreadable: ["/Volumes/Work/Code"]), "Repo Sync can't read /Volumes/Work/Code")
        XCTAssertEqual(summary(missing: ["/a", "/b"], unreadable: ["/a", "/b"]), "Repo Sync can't read 2 folders")
    }

    func testAFolderInTheHomeFolderIsShownFromTilde() {
        let home = DisplayHome.path
        XCTAssertEqual(summary(missing: [home + "/Code"]), "~/Code is missing")
    }

    func testSeveralProblemsAreCounted() {
        XCTAssertEqual(summary(troubledOrgs: ["acme"], missing: ["/a"]), "2 problems need your attention")
        XCTAssertEqual(summary(troubledOrgs: ["acme"], missing: ["/a", "/b"], unreadable: ["/b"]), "3 problems need your attention")
    }

    // The summary leads to the notices, so it says what each one says, cut short.
    func testEachNoticeStartsWithItsHeadline() {
        let notices = AccessGuidance.noticeItems(
            troubledOrgs: ["acme"], missingFolders: ["/a", "/b"], unreadable: ["/b"], problems: ["acme": .ssoRequired(nil)]
        )
        XCTAssertEqual(notices.count, 3)
        for notice in notices {
            XCTAssertTrue(notice.message.hasPrefix(notice.headline), notice.message)
            XCTAssertFalse(notice.headline.hasSuffix("."))
            XCTAssertFalse(notice.headline.contains("\u{2014}"))
        }
    }

    // A red box above the stats already names the one thing to fix.
    func testAStoppedSyncBoxIsNotRepeated() {
        let stopped = AccessGuidance.make(folderMissing: true, folder: "/Volumes/Work/Code", access: .working, problem: nil, overHTTPS: false)
        XCTAssertEqual(stopped?.syncStopped, true)
        XCTAssertNil(summary(missing: ["/Volumes/Work/Code"], guidance: stopped))
    }

    // Offline is quiet and stops nothing that needs fixing, so the problems still lead.
    func testAQuietBoxDoesNotHideTheProblems() {
        let offline = AccessGuidance.make(folderMissing: false, access: .unreachable(detail: "offline"), problem: nil, overHTTPS: false, reachability: .offline)
        XCTAssertEqual(offline?.isQuiet, true)
        XCTAssertEqual(summary(missing: ["/a"], guidance: offline), "/a is missing")
    }

    @MainActor
    func testEveryBannerCountsOnlyTheRedNotices() {
        let model = AppModel(mode: .preview)
        Headless.showEveryBanner(model)
        XCTAssertEqual(model.menuNoticeItems.count, 3)
        XCTAssertEqual(model.problemSummary, "3 problems need your attention")
    }

    @MainActor
    func testGreyNoticesDoNotCount() {
        let model = AppModel(mode: .preview)
        Headless.showEveryBanner(model)
        model.showPreviewOrganizations(
            model.sources, memberships: model.memberships, problems: [:], repoCount: 117, goneOrganizations: model.goneOrganizations
        )
        XCTAssertNotNil(AccessGuidance.goneNotice(model.goneOrganizations))
        XCTAssertTrue(model.showsCloneHoldNote)
        XCTAssertNotNil(model.accessGuidance)
        XCTAssertTrue(model.menuNoticeItems.isEmpty)
        XCTAssertNil(model.problemSummary)
    }

    @MainActor
    func testOneProblemPreviewNamesIt() {
        let model = AppModel(mode: .preview)
        Headless.showOneProblem(model)
        XCTAssertEqual(model.problemSummary, "acme-infrastructure needs single sign-on approval")
    }
}
