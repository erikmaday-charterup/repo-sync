import XCTest
@testable import RepoSync

final class PartialCloneSweepTests: XCTestCase {
    private var root: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        let made = fm.temporaryDirectory.appendingPathComponent("PartialCloneSweepTests-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: made, withIntermediateDirectories: true)
        root = made.resolvingSymlinksInPath()
    }

    override func tearDown() {
        try? fm.removeItem(at: root)
    }

    private func folder(_ relative: String) throws -> URL {
        let url = root.appendingPathComponent(relative, isDirectory: true)
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    // A partial clone as git leaves it, with something inside, so removing it has to remove its contents too.
    private func partial(_ relative: String) throws {
        let url = try folder(relative)
        try fm.createDirectory(at: url.appendingPathComponent(".git"), withIntermediateDirectories: true)
        fm.createFile(atPath: url.appendingPathComponent(".git/HEAD").path, contents: Data("ref: refs/heads/main\n".utf8))
    }

    private func exists(_ relative: String) -> Bool {
        (try? fm.attributesOfItem(atPath: root.appendingPathComponent(relative).path)) != nil
    }

    func testOnlyTheExactNameAClonePutsItsFolderUnderMatches() {
        for name in [".api.reposync-cloning", "..github.reposync-cloning", ".web_app-2.0.reposync-cloning"] {
            XCTAssertTrue(PartialCloneSweep.isPartialClone(name), name)
        }
        for name in [
            "api.reposync-cloning", ".api.reposync-cloning.bak", ".api.reposync-cloning-old", ".reposync-cloning", "..reposync-cloning",
            "...reposync-cloning", ".api.reposync-cloningx", ".api reposync-cloning", ".my api.reposync-cloning", ".api.REPOSYNC-CLONING",
            ".api", "api", ".api.reposync-clone"
        ] {
            XCTAssertFalse(PartialCloneSweep.isPartialClone(name), name)
        }
    }

    func testRemovesPartialClonesInTheFoldersAndNothingElse() throws {
        let code = try folder("Code")
        try partial("Code/.api.reposync-cloning")
        try partial("Code/..github.reposync-cloning")
        try partial("Code/infra/.vpc.reposync-cloning")
        try partial("Code/api.reposync-cloning")
        try partial("Code/.api.reposync-cloning-old")
        try partial("Code/.reposync-cloning")
        try partial("Code/nested/.deep.reposync-cloning")
        try partial("Elsewhere/.stray.reposync-cloning")
        fm.createFile(atPath: code.appendingPathComponent(".notes.reposync-cloning").path, contents: Data("mine".utf8))
        try partial("Outside/target")
        try fm.createSymbolicLink(at: code.appendingPathComponent(".link.reposync-cloning"), withDestinationURL: root.appendingPathComponent("Outside/target"))
        try fm.createSymbolicLink(
            at: code.appendingPathComponent(".dangling.reposync-cloning"), withDestinationURL: root.appendingPathComponent("Nowhere")
        )

        let removed = PartialCloneSweep.sweep(folders: [code.path, root.appendingPathComponent("Code/infra").path])

        XCTAssertEqual(Set(removed), [
            code.appendingPathComponent(".api.reposync-cloning").path, code.appendingPathComponent("..github.reposync-cloning").path,
            root.appendingPathComponent("Code/infra/.vpc.reposync-cloning").path
        ])
        for gone in ["Code/.api.reposync-cloning", "Code/..github.reposync-cloning", "Code/infra/.vpc.reposync-cloning"] {
            XCTAssertFalse(exists(gone), gone)
        }
        for kept in [
            "Code/api.reposync-cloning", "Code/.api.reposync-cloning-old", "Code/.reposync-cloning", "Code/nested/.deep.reposync-cloning",
            "Elsewhere/.stray.reposync-cloning", "Code/.notes.reposync-cloning", "Code/.link.reposync-cloning", "Code/.dangling.reposync-cloning",
            "Outside/target/.git/HEAD"
        ] {
            XCTAssertTrue(exists(kept), kept)
        }
    }

    func testAPartialCloneInProgressIsLeftAlone() throws {
        let code = try folder("Code")
        try partial("Code/.api.reposync-cloning")
        try partial("Code/.web.reposync-cloning")

        let removed = PartialCloneSweep.sweep(folders: [code.path], skipping: [code.appendingPathComponent("api").path])

        XCTAssertEqual(removed, [code.appendingPathComponent(".web.reposync-cloning").path])
        XCTAssertTrue(exists("Code/.api.reposync-cloning"))
    }

    // The configured folder itself may be a link to another drive; what's in it is swept, but never through a link inside it.
    func testAConfiguredFolderThatIsALinkIsSweptWhereItPoints() throws {
        try partial("Drive/Code/.api.reposync-cloning")
        let link = root.appendingPathComponent("Code")
        try fm.createSymbolicLink(at: link, withDestinationURL: root.appendingPathComponent("Drive/Code"))

        let removed = PartialCloneSweep.sweep(folders: [link.path])

        XCTAssertEqual(removed, [link.appendingPathComponent(".api.reposync-cloning").path])
        XCTAssertFalse(exists("Drive/Code/.api.reposync-cloning"))
    }

    func testAMissingFolderIsSkipped() {
        XCTAssertEqual(PartialCloneSweep.sweep(folders: [root.appendingPathComponent("Unplugged").path]), [])
    }
}
