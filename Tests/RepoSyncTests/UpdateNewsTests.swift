import XCTest
@testable import RepoSync

@MainActor
final class UpdateNewsTests: XCTestCase {
    private var world: SandboxWorld!
    private var asked = 0
    private var posted: [UpdateNotice] = []
    private var allows = true

    override func setUp() async throws { world = try SandboxWorld() }
    override func tearDown() async throws { await world.cleanup() }

    private var notifier: Notifier {
        Notifier(requestPermission: { self.asked += 1; return self.allows }, post: { _ in }, postUpdate: { self.posted.append($0) })
    }

    // Saved sources are what a finished setup leaves behind.
    private func launchSetUp() async throws -> AppModel {
        world.save(RepoSources(orgs: [OrgFolder(owner: "acme-web", folderPath: world.path("code"), enabled: true)], other: nil))
        return try await world.launch(notifier: notifier)
    }

    func testTheNoticeNamesTheVersion() {
        let notice = UpdateNotice(version: Version("1.2.1")!)
        XCTAssertEqual(notice.title, "Repo Sync 1.2.1 is available")
        XCTAssertEqual(notice.body, "Open the menu to update.")
        XCTAssertEqual(notice.identifier, "update-1.2.1")
        XCTAssertTrue(NotificationClicks.opensMenu(identifier: notice.identifier))
        XCTAssertFalse(NotificationClicks.opensMenu(identifier: UUID().uuidString))
    }

    func testOnlyANewerVersionThanTheLastNotifiedIsNews() {
        XCTAssertTrue(UpdateNews.isNews(Version("1.2.1")!, lastNotified: nil))
        XCTAssertFalse(UpdateNews.isNews(Version("1.2.1")!, lastNotified: "1.2.1"))
        XCTAssertTrue(UpdateNews.isNews(Version("1.2.2")!, lastNotified: "1.2.1"))
        XCTAssertFalse(UpdateNews.isNews(Version("1.2.0")!, lastNotified: "1.2.1"))
        XCTAssertTrue(UpdateNews.isNews(Version("1.2.1")!, lastNotified: "not a version"))
    }

    func testAVersionIsNotifiedOnceEvenAcrossARelaunch() async throws {
        let model = try await launchSetUp()
        await model.announceUpdate(Version("1.2.1")!)
        await model.announceUpdate(Version("1.2.1")!)
        let relaunched = try await world.launch(notifier: notifier)
        await relaunched.announceUpdate(Version("1.2.1")!)
        XCTAssertEqual(posted, [UpdateNotice(version: Version("1.2.1")!)])
        await relaunched.announceUpdate(Version("1.2.2")!)
        XCTAssertEqual(posted.map(\.identifier), ["update-1.2.1", "update-1.2.2"])
    }

    func testTheToggleIsOnUntilSwitchedOffAndThenNothingIsAsked() async throws {
        let model = try await launchSetUp()
        XCTAssertTrue(model.notifiesUpdates)
        model.setNotifiesUpdates(false)
        await model.announceUpdate(Version("1.2.1")!)
        XCTAssertEqual(asked, 0)
        XCTAssertEqual(posted, [])
        let relaunched = try await world.launch(notifier: notifier)
        XCTAssertFalse(relaunched.notifiesUpdates)
    }

    func testSwitchingTheToggleOnAsksNothing() async throws {
        let model = try await launchSetUp()
        model.setNotifiesUpdates(false)
        model.setNotifiesUpdates(true)
        XCTAssertEqual(asked, 0)
    }

    func testARefusalTurnsTheToggleOffAndSaysWhereToAllowIt() async throws {
        allows = false
        let model = try await launchSetUp()
        await model.announceUpdate(Version("1.2.1")!)
        XCTAssertEqual(posted, [])
        XCTAssertFalse(model.notifiesUpdates)
        XCTAssertTrue(model.updateNotificationsRefused)
        allows = true
        model.setNotifiesUpdates(true)
        XCTAssertFalse(model.updateNotificationsRefused)
        await model.announceUpdate(Version("1.2.1")!)
        XCTAssertEqual(posted.count, 1)
    }

    func testNothingIsAskedOrPostedBeforeSetupIsFinished() async throws {
        let fresh = try await world.launch(notifier: notifier)
        await fresh.announceUpdate(Version("1.2.1")!)
        XCTAssertEqual(asked, 0)
        let model = try await launchSetUp()
        model.setOnboardingOpen(true)
        await model.announceUpdate(Version("1.2.1")!)
        XCTAssertEqual(asked, 0)
        XCTAssertEqual(posted, [])
        model.setOnboardingOpen(false)
        await model.announceUpdate(Version("1.2.1")!)
        XCTAssertEqual(posted.count, 1)
    }
}
