import XCTest
@testable import RepoSync

final class MenuNoticeTests: XCTestCase {
    @MainActor
    func testEveryBannerShowsOnlyTheRedNotices() {
        let model = AppModel(mode: .preview)
        Headless.showEveryBanner(model)
        XCTAssertEqual(model.menuNoticeItems.count, 3)
    }

    @MainActor
    func testGreyNoticesAreNotProblems() {
        let model = AppModel(mode: .preview)
        Headless.showEveryBanner(model)
        model.showPreviewOrganizations(
            model.sources, memberships: model.memberships, problems: [:], repoCount: 117, goneOrganizations: model.goneOrganizations
        )
        XCTAssertNotNil(AccessGuidance.goneNotice(model.goneOrganizations))
        XCTAssertTrue(model.showsCloneHoldNote)
        XCTAssertNotNil(model.accessGuidance)
        XCTAssertTrue(model.menuNoticeItems.isEmpty)
    }

    @MainActor
    func testOneProblemPreviewShowsOneNotice() {
        let model = AppModel(mode: .preview)
        Headless.showOneProblem(model)
        XCTAssertEqual(model.menuNoticeItems.count, 1)
    }
}
