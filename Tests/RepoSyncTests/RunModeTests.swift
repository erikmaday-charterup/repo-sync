import XCTest
@testable import RepoSync

final class RunModeTests: XCTestCase {
    private let support = URL(fileURLWithPath: "/Users/me/Library/Application Support", isDirectory: true)
    private let home = URL(fileURLWithPath: "/Users/me", isDirectory: true)
    private let temporary = URL(fileURLWithPath: "/private/tmp/scratch", isDirectory: true)

    func testNoFlagRunsLive() {
        XCTAssertEqual(RunMode.from(arguments: ["/Applications/Repo Sync.app/Contents/MacOS/RepoSync"]), .live)
    }

    func testSandboxFlagTakesTheFolder() {
        let mode = RunMode.from(arguments: ["RepoSync", "--sandbox", "/tmp/sandbox/../box"])
        XCTAssertEqual(mode, .sandbox(root: URL(fileURLWithPath: "/tmp/box", isDirectory: true)))
    }

    func testSandboxFlagWithoutAFolderIsRefusedRatherThanRunningLive() {
        XCTAssertNil(RunMode.from(arguments: ["RepoSync", "--sandbox"]))
        XCTAssertNil(RunMode.from(arguments: ["RepoSync", "--sandbox", "-NSDocumentRevisionsDebugMode"]))
    }

    func testLiveUsesTheRealSupportFolderLogAndSettingsFolder() {
        let folders = RunMode.live.folders(applicationSupport: support, home: home, temporary: temporary)
        XCTAssertEqual(folders.support.path, "/Users/me/Library/Application Support/RepoSync")
        XCTAssertEqual(folders.log.path, "/Users/me/Library/Logs/RepoSync.log")
        XCTAssertEqual(folders.home.path, "/Users/me")
        XCTAssertNil(folders.repos)
    }

    func testSandboxKeepsEverythingInsideItsFolderAndLeavesTheReposFolderToOnboarding() {
        let root = URL(fileURLWithPath: "/tmp/box", isDirectory: true)
        let folders = RunMode.sandbox(root: root).folders(applicationSupport: support, home: home, temporary: temporary)
        XCTAssertEqual(folders.support.path, "/tmp/box/support")
        XCTAssertEqual(folders.log.path, "/tmp/box/support/RepoSync.log")
        XCTAssertEqual(folders.home.path, "/tmp/box")
        XCTAssertNil(folders.repos)
    }

    func testPreviewUsesAScratchFolder() {
        let folders = RunMode.preview.folders(applicationSupport: support, home: home, temporary: temporary)
        XCTAssertEqual(folders.support.path, "/private/tmp/scratch/RepoSyncPreview")
        XCTAssertEqual(folders.log.path, "/private/tmp/scratch/RepoSyncPreview/RepoSync.log")
        XCTAssertEqual(folders.repos?.path, "/private/tmp/scratch/RepoSyncPreview/Code")
    }

    func testOnlyLiveIsLiveAndOnlyPreviewNeverSyncs() {
        XCTAssertTrue(RunMode.live.isLive)
        XCTAssertFalse(RunMode.preview.isLive)
        XCTAssertFalse(RunMode.sandbox(root: temporary).isLive)
        XCTAssertTrue(RunMode.live.syncs)
        XCTAssertFalse(RunMode.preview.syncs)
        XCTAssertTrue(RunMode.sandbox(root: temporary).syncs)
    }

    func testSandboxRefusesFoldersOutsideItself() {
        let sandbox = RunMode.sandbox(root: URL(fileURLWithPath: "/tmp/box", isDirectory: true))
        XCTAssertTrue(sandbox.allowsFolder("/tmp/box/Code"))
        XCTAssertTrue(sandbox.allowsFolder("/tmp/box"))
        XCTAssertFalse(sandbox.allowsFolder("/Users/me/Code"))
        XCTAssertFalse(sandbox.allowsFolder("/tmp/boxes/Code"))
        XCTAssertFalse(sandbox.allowsFolder("/tmp/box/../Code"))
        XCTAssertTrue(RunMode.live.allowsFolder("/Users/me/Code"))
    }

    func testSandboxRefusesSourcesWithAnyFolderOutsideItself() {
        let sandbox = RunMode.sandbox(root: URL(fileURLWithPath: "/tmp/box", isDirectory: true))
        let inside = RepoSources(
            orgs: [OrgFolder(owner: "eng", folderPath: "/tmp/box/Code", enabled: true)],
            other: OtherRepos(enabled: true, folderPath: "/tmp/box/Other")
        )
        var unticked = inside
        unticked.orgs.append(OrgFolder(owner: "infra", folderPath: "/Users/me/Code", enabled: false))
        var other = inside
        other.other = OtherRepos(enabled: true, folderPath: "/Users/me/Code")

        XCTAssertTrue(sandbox.allowsSources(inside))
        XCTAssertFalse(sandbox.allowsSources(unticked))
        XCTAssertFalse(sandbox.allowsSources(other))
        XCTAssertTrue(RunMode.live.allowsSources(other))
    }
}
