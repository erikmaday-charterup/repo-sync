import XCTest
@testable import RepoSync

final class NotificationClickTests: XCTestCase {
    private let url = "https://github.com/acme/acme-web/pull/38"

    func testPullOpensItsURL() {
        let action = NotificationClicks.action(identifier: "pull-PR_1-x", userInfo: [NotificationClicks.urlKey: url])
        XCTAssertEqual(action, .open(URL(string: url)!))
    }

    func testPullWithoutURLDoesNothing() {
        XCTAssertEqual(NotificationClicks.action(identifier: "pull-PR_1-x", userInfo: [:]), .none)
        XCTAssertEqual(NotificationClicks.action(identifier: "pull-PR_1-x", userInfo: [NotificationClicks.urlKey: 5]), .none)
        XCTAssertEqual(NotificationClicks.action(identifier: "pull-PR_1-x", userInfo: [NotificationClicks.urlKey: ""]), .none)
    }

    func testOnlyWebLinksOpen() {
        for text in ["file:///etc/hosts", "javascript:x", "not a url", "foo", "x-apple.systempreferences:", "https://"] {
            XCTAssertEqual(NotificationClicks.action(identifier: "pull-PR_1-x", userInfo: [NotificationClicks.urlKey: text]), .none, text)
        }
        XCTAssertEqual(
            NotificationClicks.action(identifier: "pull-PR_1-x", userInfo: [NotificationClicks.urlKey: "HTTP://github.com/a/b/pull/1"]),
            .open(URL(string: "HTTP://github.com/a/b/pull/1")!))
    }

    func testSummaryOpensPullRequests() {
        XCTAssertEqual(NotificationClicks.action(identifier: "pulls-summary-x", userInfo: [:]), .openPullRequests)
    }

    func testUpdateStillOpensMenu() {
        XCTAssertEqual(NotificationClicks.action(identifier: "update-1.4.0", userInfo: [:]), .openMenu)
    }

    func testOtherIsNone() {
        XCTAssertEqual(NotificationClicks.action(identifier: "something", userInfo: [:]), .none)
    }
}
