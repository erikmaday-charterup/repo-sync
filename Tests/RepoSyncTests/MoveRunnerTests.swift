import XCTest
@testable import RepoSync

@MainActor
final class MoveRunnerTests: XCTestCase {
    private let code = "/Users/me/Code"
    private let infraFolder = "/Users/me/Code/infra"
    private let infraNames = ["vpc", "dns", "ci"]

    private func repo(_ name: String, owner: String, at path: String) -> RepoRef {
        RepoRef(name: name, url: URL(fileURLWithPath: path, isDirectory: true), owner: owner, folder: RepoPaths.folder(of: path))
    }

    private func gh(_ name: String, owner: String) -> GitHubRepo {
        GitHubRepo(name: name, cloneURL: URL(string: "https://github.com/\(owner)/\(name).git")!, sizeKB: 1, archived: false, owner: owner)
    }

    private var before: RepoSources {
        RepoSources(
            orgs: [
                OrgFolder(owner: "acme-engineering", folderPath: code, enabled: true),
                OrgFolder(owner: "acme-infrastructure", folderPath: code, enabled: true)
            ],
            other: nil
        )
    }

    private var plan: MovePlan {
        MovePlan(
            org: "acme-infrastructure", from: [code], to: infraFolder,
            moving: infraNames.map { MoveItem(repo: repo($0, owner: "acme-infrastructure", at: code + "/" + $0), worktreesInside: 0) },
            staying: []
        )
    }

    // What a relaunch would find: the saved settings and state, and where each repo is on disk.
    private struct Saved {
        let sources: RepoSources
        let state: MovePathState
        let paths: [String: String]
    }

    private func savedAtEveryStep(failing: Set<String> = []) async -> (snapshots: [Saved], results: [MoveResult]) {
        var sources = before
        var state = MovePathState(
            statuses: [], knownPaths: Set((["api"] + infraNames).map { code + "/" + $0 }), pendingDeletionPaths: [], exclusions: [],
            resolvedOwners: [:], githubNames: [:], archivedPaths: []
        )
        var paths = Dictionary(uniqueKeysWithValues: (["api"] + infraNames).map { ($0, code + "/" + $0) })
        var snapshots: [Saved] = []
        let plan = plan

        let results = await MoveRunner.run(
            plan,
            commitIntent: {
                sources = OrganizationRows.keepingLeft(
                    plan.from, of: plan.org, in: OrganizationRows.changingFolder(of: plan.org, to: plan.to, in: sources)
                )
            },
            move: { item in
                snapshots.append(Saved(sources: sources, state: state, paths: paths))
                guard !failing.contains(item.repo.name) else { return .failed(reason: "Permission denied") }
                let newPath = self.infraFolder + "/" + item.repo.name
                paths[item.repo.name] = newPath
                snapshots.append(Saved(sources: sources, state: state, paths: paths))
                return .moved(newPath: newPath)
            },
            record: { state = MoveBookkeeping.applying([$0], to: state) }
        )
        snapshots.append(Saved(sources: sources, state: state, paths: paths))
        return (snapshots, results)
    }

    private func clonePlan(for saved: Saved) -> FolderClonePlan {
        let repos = saved.paths.map { name, path in
            repo(name, owner: name == "api" ? "acme-engineering" : "acme-infrastructure", at: path)
        }
        let entries = Dictionary(grouping: saved.paths.values, by: RepoPaths.folder(of:)).mapValues { paths in
            Set(paths.map { URL(fileURLWithPath: $0).lastPathComponent })
        }
        let scanned = repos.filter { repo in saved.sources.folders.contains { RepoPaths.key($0) == RepoPaths.key(repo.folder) } }
        let listings = saved.sources.cloneTargets().map { target in
            (target: target, repos: target.owner == "acme-engineering"
                ? [gh("api", owner: target.owner)] : infraNames.map { gh($0, owner: target.owner) })
        }
        return ClonePlanner.plan(
            listings: listings,
            disk: CloneDisk(entries: entries.filter { folder, _ in saved.sources.folders.contains { RepoPaths.key($0) == RepoPaths.key(folder) } }, repos: scanned),
            known: saved.state.knownPaths, excluded: saved.state.exclusions
        )
    }

    func testAQuitAtAnyPointLeavesEveryRepoInAConfiguredFolder() async {
        let (snapshots, _) = await savedAtEveryStep()

        XCTAssertEqual(snapshots.count, infraNames.count * 2 + 1)
        for (step, saved) in snapshots.enumerated() {
            let configured = Set(saved.sources.folders.map(RepoPaths.key))
            let stray = saved.paths.values.filter { !configured.contains(RepoPaths.key(RepoPaths.folder(of: $0))) }
            XCTAssertEqual(stray, [], "step \(step)")
        }
    }

    func testAQuitAtAnyPointReportsNothingDeletedAndClonesNothing() async {
        let (snapshots, _) = await savedAtEveryStep()

        for (step, saved) in snapshots.enumerated() {
            let plan = clonePlan(for: saved)
            XCTAssertEqual(plan.deleted, [], "step \(step)")
            XCTAssertEqual(plan.jobs, [], "step \(step)")
        }
    }

    // Quit cancels the run: the repo being moved finishes and is recorded, and no other starts.
    func testACancelledRunFinishesTheRepoBeingMovedAndStartsNoMore() async {
        var moved: [String] = []
        var recorded: [String] = []
        let plan = plan
        let run = Task {
            await MoveRunner.run(
                plan,
                commitIntent: {},
                move: { item in
                    moved.append(item.repo.name)
                    withUnsafeCurrentTask { $0?.cancel() }
                    return .moved(newPath: self.infraFolder + "/" + item.repo.name)
                },
                record: { recorded.append($0.item.repo.name) }
            )
        }
        let results = await run.value

        XCTAssertEqual(moved, ["vpc"])
        XCTAssertEqual(recorded, ["vpc"])
        XCTAssertEqual(results.map(\.item.repo.name), ["vpc"])
    }

    func testEachResultIsRecordedBeforeTheNextRepoMoves() async {
        let (snapshots, results) = await savedAtEveryStep()

        XCTAssertEqual(results.map(\.item.repo.name), infraNames)
        let beforeThird = snapshots[4]
        XCTAssertEqual(beforeThird.state.knownPaths, [code + "/api", infraFolder + "/vpc", infraFolder + "/dns", code + "/ci"])
        XCTAssertEqual(beforeThird.sources.orgs[1].folderPath, infraFolder)
        XCTAssertEqual(beforeThird.sources.orgs[1].leftIn, [code])
    }

    func testARepoThatFailsToMoveStaysKnownWhereItIsAndTheRestGoOn() async {
        let (snapshots, results) = await savedAtEveryStep(failing: ["dns"])

        XCTAssertEqual(results.map(\.outcome), [
            .moved(newPath: infraFolder + "/vpc"), .failed(reason: "Permission denied"), .moved(newPath: infraFolder + "/ci")
        ])
        let last = snapshots[snapshots.count - 1]
        XCTAssertEqual(last.state.knownPaths, [code + "/api", infraFolder + "/vpc", code + "/dns", infraFolder + "/ci"])
        XCTAssertEqual(clonePlan(for: last).deleted, [])
        XCTAssertEqual(clonePlan(for: last).jobs, [])
    }
}
