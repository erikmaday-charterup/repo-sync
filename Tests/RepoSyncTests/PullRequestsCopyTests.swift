import XCTest
@testable import RepoSync

final class PullRequestsCopyTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private func ago(_ seconds: TimeInterval) -> Date { now.addingTimeInterval(-seconds) }

    func testTabLabel() {
        XCTAssertEqual(PullRequestsCopy.tabLabel(count: 4), "Pull requests 4")
        XCTAssertEqual(PullRequestsCopy.tabLabel(count: 0), "Pull requests")
    }

    func testStateNames() {
        XCTAssertEqual(PullRequestsCopy.state(.reviewRequested), "Review requested")
        XCTAssertEqual(PullRequestsCopy.state(.newCommits), "New commits")
        XCTAssertEqual(PullRequestsCopy.state(.changesRequested), "Changes requested")
        XCTAssertEqual(PullRequestsCopy.state(.checksFailed), "Checks failed")
        XCTAssertEqual(PullRequestsCopy.state(.mergeConflict), "Merge conflict")
        XCTAssertEqual(PullRequestsCopy.state(.readyToMerge), "Ready to merge")
        XCTAssertEqual(PullRequestsCopy.state(.waiting), "Waiting")
        XCTAssertEqual(PullRequestsCopy.state(.teamReview), "Team review")
        XCTAssertEqual(PullRequestsCopy.state(.draft), "Draft")
        XCTAssertEqual(PullRequestsCopy.state(.reviewed), "Reviewed")
    }

    func testPlace() {
        XCTAssertEqual(PullRequestsCopy.place(PullSamples.row(id: "PR_1")), "acme-web #38")
        XCTAssertEqual(PullRequestsCopy.place(PullSamples.row(id: "PR_2", repo: "core-api", number: 68)), "core-api #68")
    }

    func testMoreOpen() {
        XCTAssertEqual(PullRequestsCopy.moreOpen(15), "15 more open")
        XCTAssertEqual(PullRequestsCopy.moreOpen(1), "1 more open")
    }

    func testChecked() {
        XCTAssertEqual(PullRequestsCopy.checked(nil, now: now), "Not checked yet")
        XCTAssertEqual(PullRequestsCopy.checked(ago(20), now: now), "Checked just now")
        XCTAssertEqual(PullRequestsCopy.checked(ago(60), now: now), "Checked 1 minute ago")
        XCTAssertEqual(PullRequestsCopy.checked(ago(150), now: now), "Checked 2 minutes ago")
        XCTAssertEqual(PullRequestsCopy.checked(ago(3 * 3600), now: now), "Checked 3 hours ago")
        XCTAssertEqual(PullRequestsCopy.checked(ago(26 * 3600), now: now), "Checked 1 day ago")
    }

    func testUpdatedUsesTheWindowsShortAges() {
        XCTAssertEqual(PullRequestsCopy.updated(ago(12 * 60), now: now), "Updated 12 min")
        XCTAssertEqual(PullRequestsCopy.updated(ago(3 * 3600 + 60), now: now), "Updated 3 hr")
        XCTAssertEqual(PullRequestsCopy.updated(ago(10), now: now), "Updated just now")
        XCTAssertEqual(RelativeTime.ago(ago(12 * 60), now: now), "12 min ago")
    }

    func testFixedCopy() {
        XCTAssertEqual(PullRequestsCopy.reposTab, "Repos")
        XCTAssertEqual(PullRequestsCopy.tabTitle, "Pull requests")
        XCTAssertEqual(PullRequestsCopy.needsYou, "Needs you")
        XCTAssertEqual(PullRequestsCopy.readyToMerge, "Ready to merge")
        XCTAssertEqual(PullRequestsCopy.waiting, "Waiting")
        XCTAssertEqual(PullRequestsCopy.teamReview, "Your teams' review")
        XCTAssertEqual(PullRequestsCopy.drafts, "Drafts")
        XCTAssertEqual(PullRequestsCopy.setAside, "Set aside")
        XCTAssertEqual(PullRequestsCopy.showAll, "Show in window")
        XCTAssertEqual(PullRequestsCopy.setAsideAction, "Set aside")
        XCTAssertEqual(PullRequestsCopy.bringBack, "Bring back")
        XCTAssertEqual(PullRequestsCopy.openOnGitHub, "Open on GitHub")
        XCTAssertEqual(PullRequestsCopy.menuEmptyTitle, "Nothing needs you")
        XCTAssertEqual(PullRequestsCopy.menuEmptyNote, "Review requests and pull requests ready to merge show up here.")
        XCTAssertEqual(PullRequestsCopy.pageEmptyTitle, "Nothing open")
        XCTAssertEqual(PullRequestsCopy.pageEmptyNote, "Pull requests you open or are asked to review show up here.")
    }
}
