import XCTest
@testable import RepoSync

final class OpenersTests: XCTestCase {
    func testARepoPageComesFromItsOrigin() {
        let page = URL(string: "https://github.com/acme-web/api")
        XCTAssertEqual(GitHubWeb.page(forRemote: "https://github.com/acme-web/api.git\n"), page)
        XCTAssertEqual(GitHubWeb.page(forRemote: "https://github.com/acme-web/api"), page)
        XCTAssertEqual(GitHubWeb.page(forRemote: "https://github.com/acme-web/api.git/"), page)
        XCTAssertEqual(GitHubWeb.page(forRemote: "git@github.com:acme-web/api.git"), page)
        XCTAssertEqual(GitHubWeb.page(forRemote: "ssh://git@github.com/acme-web/api.git"), page)
        XCTAssertEqual(GitHubWeb.page(forRemote: "git@github.com-work:acme-web/api.git"), page)
        XCTAssertEqual(GitHubWeb.page(forRemote: "https://jdoe@github.com/acme-web/api.git"), page)
        XCTAssertEqual(GitHubWeb.page(forRemote: "https://www.github.com/acme-web/api"), page)
    }

    func testAnOriginThatIsNotAGitHubRepoHasNoPage() {
        XCTAssertNil(GitHubWeb.page(forRemote: "https://gitlab.com/acme-web/api.git"))
        XCTAssertNil(GitHubWeb.page(forRemote: "https://github.com/acme-web"))
        XCTAssertNil(GitHubWeb.page(forRemote: "https://github.com/acme-web/api/extra"))
        XCTAssertNil(GitHubWeb.page(forRemote: "/code/origins/api.git"))
        XCTAssertNil(GitHubWeb.page(forRemote: "git@gitlab.com:acme-web/api.git"))
        XCTAssertNil(GitHubWeb.page(forRemote: "https://github.com.example.org/acme-web/api.git"))
        XCTAssertNil(GitHubWeb.page(forRemote: ""))
    }

    func testTheChosenEditorIsUsedWhileItIsInstalled() {
        let installed = Editor.installed { ["com.microsoft.VSCode", "com.apple.dt.Xcode"].contains($0) ? URL(fileURLWithPath: "/Applications") : nil }

        XCTAssertEqual(installed.map(\.name), ["Visual Studio Code", "Xcode"])
        XCTAssertEqual(Editor.chosen("com.apple.dt.Xcode", installed: installed)?.name, "Xcode")
        XCTAssertEqual(Editor.chosen("dev.zed.Zed", installed: installed)?.name, "Visual Studio Code")
        XCTAssertEqual(Editor.chosen(nil, installed: installed)?.name, "Visual Studio Code")
        XCTAssertNil(Editor.chosen(nil, installed: []))
    }

    func testOpenersSitRightAfterFinder() {
        let titles = { (actions: [MenuRowAction], editor: String?) in MenuRowAction.withOpeners(actions, editor: editor).map(\.title) }

        XCTAssertEqual(
            titles(MenuRowAction.attention(.failed(reason: "x")), "Cursor"),
            ["Open in Terminal", "Show in Finder", "Open in Cursor", "Open on GitHub", "Exclude"]
        )
        XCTAssertEqual(titles(MenuRowAction.notPulled, nil), ["Open in Terminal", "Show in Finder", "Open on GitHub"])
        XCTAssertEqual(
            titles(MenuRowAction.worktree(repoPath: "/code/api"), "Xcode"),
            ["Open in Terminal", "Show in Finder", "Open in Xcode", "Open on GitHub", "Remove worktree…"]
        )
        XCTAssertFalse(MenuRowAction.openOnGitHub.waitsForIdle)
        XCTAssertFalse(MenuRowAction.openInEditor(name: "Cursor").waitsForIdle)
    }

    func testAnUpdateCheckWaitsAfterATryAndComesSoonerFromTheMenu() {
        let now = Date()
        let hours = { (count: Double) in now.addingTimeInterval(-count * 3600) }

        XCTAssertTrue(Updater.isCheckDue(lastCheck: hours(5), now: now, every: Updater.menuOpenInterval))
        XCTAssertFalse(Updater.isCheckDue(lastCheck: hours(3), now: now, every: Updater.menuOpenInterval))
        XCTAssertFalse(Updater.isCheckDue(lastCheck: hours(5), now: now))
        // A try that failed left the last check old; the next try still waits.
        XCTAssertFalse(Updater.isCheckDue(lastCheck: hours(30), lastAttempt: hours(0.5), now: now))
        XCTAssertTrue(Updater.isCheckDue(lastCheck: hours(30), lastAttempt: hours(1), now: now))
        XCTAssertFalse(Updater.isCheckDue(lastCheck: nil, lastAttempt: now, now: now))
    }

    func testTheCheckInSettingsSaysHowItWent() {
        XCTAssertEqual(UpdateCheckStatus.upToDate("1.1.2").text, "1.1.2 is the latest version")
        XCTAssertEqual(UpdateCheckStatus.available("1.2.0").text, "1.2.0 is available. Update from the menu.")
        XCTAssertEqual(UpdateCheckStatus.couldNotCheck(URLError(.timedOut)), "Couldn't check: GitHub didn't answer")
        XCTAssertEqual(UpdateCheckStatus.couldNotCheck(GitHubError.http(500)), "Couldn't check for updates")
    }
}
