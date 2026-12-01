import XCTest
@testable import RepoSync

final class OnboardingDotsTests: XCTestCase {
    func testANewInstallShowsEveryStepItVisits() {
        XCTAssertEqual(
            OnboardingDots.steps(flow: .newInstall, from: .welcome, current: .welcome, visitsMove: false, visitsRepos: true, visitsCloning: true),
            [.welcome, .checklist, .folder, .repos, .cloning, .done]
        )
        XCTAssertEqual(
            OnboardingDots.steps(flow: .newInstall, from: .welcome, current: .repos, visitsMove: false, visitsRepos: true, visitsCloning: false),
            [.welcome, .checklist, .folder, .repos, .done]
        )
    }

    func testWhatsNewLeavesOutTheStepsItSkips() {
        XCTAssertEqual(
            OnboardingDots.steps(flow: .whatsNew, from: .whatsNew, current: .move, visitsMove: true, visitsRepos: true, visitsCloning: true),
            [.whatsNew, .move, .repos, .cloning, .done]
        )
        XCTAssertEqual(
            OnboardingDots.steps(flow: .whatsNew, from: .whatsNew, current: .repos, visitsMove: false, visitsRepos: true, visitsCloning: true),
            [.whatsNew, .repos, .cloning, .done]
        )
        XCTAssertEqual(
            OnboardingDots.steps(flow: .whatsNew, from: .whatsNew, current: .move, visitsMove: true, visitsRepos: false, visitsCloning: false),
            [.whatsNew, .move, .done]
        )
    }

    func testTheCurrentStepIsAlwaysADot() {
        XCTAssertEqual(
            OnboardingDots.steps(flow: .whatsNew, from: .whatsNew, current: .move, visitsMove: false, visitsRepos: true, visitsCloning: false),
            [.whatsNew, .move, .repos, .done]
        )
    }

    func testDotsHideForADetourATwoStepRunOrWhatsNewBeforeContinue() {
        XCTAssertNil(OnboardingDots.steps(flow: .existing, from: .repos, current: .repos, visitsMove: false, visitsRepos: true, visitsCloning: true))
        XCTAssertNil(OnboardingDots.steps(flow: .existing, from: .checklist, current: .checklist, visitsMove: false, visitsRepos: true, visitsCloning: true))
        XCTAssertNil(OnboardingDots.steps(flow: .whatsNew, from: .whatsNew, current: .done, visitsMove: false, visitsRepos: false, visitsCloning: false))
        XCTAssertNil(OnboardingDots.steps(flow: .whatsNew, from: .whatsNew, current: .whatsNew, visitsMove: true, visitsRepos: true, visitsCloning: true))
    }

    func testANewInstallStartedPartWayLeavesOutTheStepsBeforeIt() {
        XCTAssertEqual(
            OnboardingDots.steps(flow: .newInstall, from: .folder, current: .folder, visitsMove: false, visitsRepos: true, visitsCloning: true),
            [.folder, .repos, .cloning, .done]
        )
        XCTAssertEqual(
            OnboardingDots.steps(flow: .newInstall, from: .folder, current: .checklist, visitsMove: false, visitsRepos: true, visitsCloning: true),
            [.checklist, .folder, .repos, .cloning, .done]
        )
    }

    func testOnlyTheCurrentDotIsFullAndPassedOnesAreDimmed() {
        XCTAssertEqual(OnboardingDots.fillOpacity(position: 4, current: 4), 1)
        XCTAssertEqual(OnboardingDots.fillOpacity(position: 0, current: 4), 0.4)
        XCTAssertEqual(OnboardingDots.fillOpacity(position: 3, current: 4), 0.4)
        XCTAssertNil(OnboardingDots.fillOpacity(position: 5, current: 4))
        XCTAssertEqual(OnboardingDots.fillOpacity(position: 2, current: 4, dark: true), 0.6)
        XCTAssertEqual(OnboardingDots.fillOpacity(position: 4, current: 4, dark: true), 1)
    }

    func testAListWithANoteIsCappedShorter() {
        XCTAssertEqual(OnboardingLayout.orgListHeight(hasNote: false), 180)
        XCTAssertEqual(OnboardingLayout.orgListHeight(hasNote: true), 160)
    }
}
