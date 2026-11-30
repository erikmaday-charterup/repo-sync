import XCTest
@testable import RepoSync

final class OnboardingDotsTests: XCTestCase {
    private let home = FileManager.default.homeDirectoryForCurrentUser.path
    private var code: String { home + "/Code" }
    private var infra: String { home + "/Code/infra" }

    func testANewInstallShowsEveryStepItVisits() {
        XCTAssertEqual(
            OnboardingDots.steps(flow: .newInstall, current: .welcome, visitsMove: false, visitsRepos: true, visitsCloning: true),
            [.welcome, .checklist, .folder, .repos, .cloning, .done]
        )
        XCTAssertEqual(
            OnboardingDots.steps(flow: .newInstall, current: .repos, visitsMove: false, visitsRepos: true, visitsCloning: false),
            [.welcome, .checklist, .folder, .repos, .done]
        )
    }

    func testWhatsNewLeavesOutTheStepsItSkips() {
        XCTAssertEqual(
            OnboardingDots.steps(flow: .whatsNew, current: .whatsNew, visitsMove: true, visitsRepos: true, visitsCloning: true),
            [.whatsNew, .move, .repos, .cloning, .done]
        )
        XCTAssertEqual(
            OnboardingDots.steps(flow: .whatsNew, current: .whatsNew, visitsMove: false, visitsRepos: true, visitsCloning: true),
            [.whatsNew, .repos, .cloning, .done]
        )
        XCTAssertEqual(
            OnboardingDots.steps(flow: .whatsNew, current: .move, visitsMove: true, visitsRepos: false, visitsCloning: false),
            [.whatsNew, .move, .done]
        )
    }

    func testTheCurrentStepIsAlwaysADot() {
        XCTAssertEqual(
            OnboardingDots.steps(flow: .whatsNew, current: .move, visitsMove: false, visitsRepos: true, visitsCloning: false),
            [.whatsNew, .move, .repos, .done]
        )
    }

    func testDotsHideForADetourOrATwoStepRun() {
        XCTAssertNil(OnboardingDots.steps(flow: .existing, current: .repos, visitsMove: false, visitsRepos: true, visitsCloning: true))
        XCTAssertNil(OnboardingDots.steps(flow: .existing, current: .checklist, visitsMove: false, visitsRepos: true, visitsCloning: true))
        XCTAssertNil(OnboardingDots.steps(flow: .whatsNew, current: .whatsNew, visitsMove: false, visitsRepos: false, visitsCloning: false))
    }

    func testAMoveIsExpectedOnlyForAnOrgWithReposOutsideTheFolderItWillUse() {
        let target = FolderTarget(owner: "web", folder: infra, checksMoves: true, changesFolder: true)
        let commit = WhatsNewCommit(sources: RepoSources(orgs: [], other: nil), folders: [target], choosing: [])
        let site = RepoRef(name: "site", url: URL(fileURLWithPath: code + "/site"), owner: "Web", folder: code)
        let inPlace = RepoRef(name: "site", url: URL(fileURLWithPath: infra + "/site"), owner: "web", folder: infra + "/")
        let other = RepoRef(name: "api", url: URL(fileURLWithPath: code + "/api"), owner: "eng", folder: code)

        XCTAssertTrue(WhatsNew.expectsMoves(commit, local: [site]))
        XCTAssertFalse(WhatsNew.expectsMoves(commit, local: [inPlace, other]))
        let unticked = WhatsNewCommit(
            sources: commit.sources, folders: [FolderTarget(owner: "web", folder: infra, checksMoves: false, changesFolder: true)], choosing: []
        )
        XCTAssertFalse(WhatsNew.expectsMoves(unticked, local: [site]))
    }
}
