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

    func testOneProblemHasNoSummaryBecauseItsBoxIsRightBelow() {
        XCTAssertNil(summary(troubledOrgs: ["acme"], problems: ["acme": .ssoRequired(nil)]))
        XCTAssertNil(summary(troubledOrgs: ["acme", "globex"]))
        XCTAssertNil(summary(missing: ["/a", "/b"]))
        XCTAssertNil(summary(missing: ["/Volumes/Work/Code"], unreadable: ["/Volumes/Work/Code"]))
        XCTAssertNil(summary(missing: [DisplayHome.path + "/Code"]))
    }

    func testSeveralProblemsAreCounted() {
        XCTAssertEqual(summary(troubledOrgs: ["acme"], missing: ["/a"]), "2 problems need your attention")
        XCTAssertEqual(summary(troubledOrgs: ["acme"], missing: ["/a", "/b"], unreadable: ["/b"]), "3 problems need your attention")
    }

    // A red box above the stats already names the one thing to fix.
    func testAStoppedSyncBoxIsNotRepeated() {
        let stopped = AccessGuidance.make(folderMissing: true, folder: "/Volumes/Work/Code", access: .working, problem: nil, overHTTPS: false)
        XCTAssertEqual(stopped?.syncStopped, true)
        XCTAssertNil(summary(troubledOrgs: ["acme"], missing: ["/Volumes/Work/Code"], guidance: stopped))
    }

    // Offline is quiet and stops nothing that needs fixing, so the problems still lead.
    func testAQuietBoxDoesNotHideTheProblems() {
        let offline = AccessGuidance.make(folderMissing: false, access: .unreachable(detail: "offline"), problem: nil, overHTTPS: false, reachability: .offline)
        XCTAssertEqual(offline?.isQuiet, true)
        XCTAssertEqual(summary(troubledOrgs: ["acme"], missing: ["/a"], guidance: offline), "2 problems need your attention")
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
    func testOneProblemPreviewHasNoSummary() {
        let model = AppModel(mode: .preview)
        Headless.showOneProblem(model)
        XCTAssertEqual(model.menuNoticeItems.count, 1)
        XCTAssertNil(model.problemSummary)
    }
}
