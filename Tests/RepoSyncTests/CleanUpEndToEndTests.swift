import Combine
import XCTest
@testable import RepoSync

// The rows of the Clean up page, read and checked with the stand-in GitHub through a real AppModel in sandbox mode.
@MainActor
final class CleanUpEndToEndTests: XCTestCase {
    private var world: SandboxWorld!
    private var api: URL!

    // In the temp folder, since no repo is around it for git to find by mistake when one of these is deleted from.
    override func setUp() async throws {
        try await super.setUp()
        world = try SandboxWorld(inTemporaryFolder: true)
        try world.makeOrigin("acme-web", "api")
        api = try world.clone("acme-web", "api", into: "Code")
        world.save(RepoSources(orgs: [org(leftIn: [])], other: nil))
    }

    override func tearDown() async throws {
        await world?.cleanup()
        world = nil
        api = nil
        try await super.tearDown()
    }

    // MARK: Building

    private func org(leftIn: [String]) -> OrgFolder {
        OrgFolder(owner: "acme-web", folderPath: world.path("Code"), enabled: true, clones: true, leftIn: leftIn)
    }

    private func sync(_ model: AppModel) async {
        await model.syncNow()?.value
        await world.settle(model)
    }

    // Commits and reflogs get their date from here, so a branch can have stood still for longer than a day.
    private func daysAgo<Result>(_ days: Double, _ work: () throws -> Result) rethrows -> Result {
        Git.environment["GIT_COMMITTER_DATE"] = "@\(Int(Date().timeIntervalSince1970 - days * 86_400)) +0000"
        defer { Git.environment["GIT_COMMITTER_DATE"] = nil }
        return try work()
    }

    private func commit(_ file: String, in folder: URL) throws {
        try Data(file.utf8).write(to: folder.appendingPathComponent(file))
        try world.git(["add", file], in: folder)
        try world.git(["commit", "-q", "-m", "Add \(file)"], in: folder)
    }

    // Cut from main two days ago with one commit for each file, then back on main.
    @discardableResult
    private func makeBranch(_ name: String, files: [String], in clone: URL? = nil) throws -> String {
        let clone = clone ?? api!
        return try daysAgo(2) {
            try world.git(["switch", "-q", "--no-track", "-c", name, "main"], in: clone)
            for file in files { try commit(file, in: clone) }
            try world.git(["switch", "-q", "main"], in: clone)
            return try world.git(["rev-parse", name], in: clone)
        }
    }

    private func push(_ name: String) throws {
        try world.git(["push", "-q", "-u", "origin", name], in: api)
    }

    private func squashIntoMain(_ name: String) throws {
        try world.git(["merge", "-q", "--squash", name], in: api)
        try world.git(["commit", "-q", "-m", "Squash \(name)"], in: api)
        try world.git(["push", "-q", "origin", "main"], in: api)
    }

    // git alone can't settle it: its two commits went in as one.
    private func makeSquashedBranch(_ name: String, number: Int, state: PullRequestRef.State = .merged) throws {
        let file = name.replacingOccurrences(of: "/", with: "-")
        let tip = try makeBranch(name, files: ["\(file)-1.txt", "\(file)-2.txt"])
        try squashIntoMain(name)
        try world.recordPullRequest("acme-web", "api", number: number, head: name, headSHA: tip, state: state)
    }

    private func replacePullRequest(number: Int, head: String, state: PullRequestRef.State) throws {
        try FileManager.default.removeItem(at: world.bare("acme-web", "api").appendingPathComponent(SandboxGitHub.pullsFileName))
        try world.recordPullRequest("acme-web", "api", number: number, head: head, headSHA: world.git(["rev-parse", head], in: api), state: state)
    }

    private func addWorktree(_ name: String, at folder: String) throws -> URL {
        let url = try world.folder(folder).appendingPathComponent("api-" + name.replacingOccurrences(of: "/", with: "-"))
        try world.git(["worktree", "add", "-q", url.path, name], in: api)
        return url
    }

    private func launchedOffline() async throws -> AppModel {
        world.setOffline(true)
        let model = try await world.launch()
        world.setOffline(false)
        return model
    }

    private func reasons(_ model: AppModel) -> [String: CleanUpReason] {
        Dictionary(uniqueKeysWithValues: model.cleanUpItems.map { ($0.branch ?? "", $0.reason) })
    }

    // MARK: Asking GitHub

    func testABranchGitCantSettleIsReadyOnceGitHubHasAnswered() async throws {
        try makeSquashedBranch("feature/login-form", number: 98)
        let model = try await launchedOffline()
        XCTAssertTrue(model.cleanUpLoaded)
        XCTAssertEqual(reasons(model), ["feature/login-form": .notAskedYet])
        XCTAssertEqual(model.readyToCleanUp, 0)

        await sync(model)
        XCTAssertEqual(reasons(model), ["feature/login-form": .mergedInPullRequest(98)])
        XCTAssertEqual(model.readyToCleanUp, 1)
        XCTAssertNil(model.menuBadge)

        let relaunched = try await launchedOffline()
        XCTAssertEqual(reasons(relaunched), ["feature/login-form": .mergedInPullRequest(98)], "the answer was saved")
    }

    // What the window does with the model's rows, from the moment it opens.
    private func openedTicks(_ model: AppModel) -> CleanUpTicks {
        CleanUpTicks().reading(model.cleanUpItems, loaded: model.cleanUpLoaded)
    }

    func testTicksChosenBeforeGitHubsFirstAnswerStartWithThatAnswer() async throws {
        try daysAgo(3) { try makeSquashedBranch("feature/login-form", number: 98) }
        let model = try await launchedOffline()
        let early = openedTicks(model)
        XCTAssertEqual(early.ticked(in: model.cleanUpItems), [])
        await sync(model)
        XCTAssertEqual(model.readyToCleanUp, 1)
        let answered = early.reading(model.cleanUpItems, loaded: true)
        XCTAssertEqual(answered.ticked(in: model.cleanUpItems).map(\.branch), ["feature/login-form"])

        try daysAgo(2) { try makeSquashedBranch("fix/nav-focus", number: 99) }
        await sync(model)
        XCTAssertEqual(model.readyToCleanUp, 2)
        XCTAssertEqual(answered.reading(model.cleanUpItems, loaded: true).ticked(in: model.cleanUpItems).map(\.branch), ["feature/login-form"], "fixed from then on")
    }

    func testNothingIsAskedWhileOffline() async throws {
        try makeSquashedBranch("feature/login-form", number: 98)
        world.setOffline(true)
        let model = try await world.launch()
        await sync(model)
        XCTAssertEqual(world.pullRequestLookups, 0)
        XCTAssertEqual(reasons(model), ["feature/login-form": .notAskedYet])
    }

    // other-org isn't in the sources, so the repo keeps syncing under acme-web and is asked about under other-org.
    func testABranchInARepoMovedOnGitHubIsAskedAboutUnderItsCurrentOwner() async throws {
        try makeSquashedBranch("feature/login-form", number: 98)
        try world.moveOrigin("acme-web", "api", to: "other-org")
        let model = try await world.launch()
        await sync(model)
        XCTAssertEqual(model.repos.map(\.movedTo), ["other-org"])
        XCTAssertEqual(reasons(model), ["feature/login-form": .mergedInPullRequest(98)])
    }

    // After the rename is seen, a new repo takes the old name, so only the current name answers with the pull request.
    func testABranchInARepoRenamedOnGitHubIsAskedAboutUnderItsCurrentName() async throws {
        try world.renameOrigin("acme-web", "api", to: "core-api")
        let model = try await world.launch()
        XCTAssertEqual(model.repos.map(\.renamedTo), ["core-api"])

        try FileManager.default.removeItem(at: world.bare("acme-web", "api"))
        try FileManager.default.removeItem(at: world.folder("seeds/acme-web/api"))
        try world.makeOrigin("acme-web", "api")
        let tip = try makeBranch("feature/login-form", files: ["one.txt", "two.txt"])
        try world.recordPullRequest("acme-web", "core-api", number: 98, head: "feature/login-form", headSHA: tip, state: .merged)
        await sync(model)
        XCTAssertEqual(model.repos.map(\.renamedTo), ["core-api"])
        XCTAssertEqual(reasons(model), ["feature/login-form": .mergedInPullRequest(98)])
    }

    // Its pull request can merge as the branch goes, so the answer from before that isn't used.
    func testABranchDeletedOnGitHubIsReadyInTheSyncThatFetchesIt() async throws {
        let tip = try makeBranch("feature/login-form", files: ["one.txt", "two.txt"])
        try push("feature/login-form")
        let model = try await launchedOffline()
        await sync(model)
        XCTAssertEqual(reasons(model), ["feature/login-form": .notMerged])

        let elsewhere = try world.clone("acme-web", "api", into: "Elsewhere")
        try world.git(["push", "-q", "origin", "--delete", "feature/login-form"], in: elsewhere)
        try world.recordPullRequest("acme-web", "api", number: 98, head: "feature/login-form", headSHA: tip, state: .merged)
        await sync(model)
        XCTAssertEqual(reasons(model), ["feature/login-form": .mergedInPullRequest(98)])
        XCTAssertEqual(model.readyToCleanUp, 1)
    }

    func testABranchMergedByGitWithAnOpenPullRequestIsInUse() async throws {
        let tip = try makeBranch("fix/rate-limits", files: ["limits.txt"])
        try world.git(["merge", "-q", "--no-ff", "-m", "Merge fix/rate-limits", "fix/rate-limits"], in: api)
        try world.git(["push", "-q", "origin", "main"], in: api)
        try world.recordPullRequest("acme-web", "api", number: 420, head: "fix/rate-limits", headSHA: tip, state: .open)
        let model = try await launchedOffline()
        XCTAssertEqual(reasons(model), ["fix/rate-limits": .mergedInto("main")])
        XCTAssertEqual(model.readyToCleanUp, 0)

        await sync(model)
        XCTAssertEqual(reasons(model), ["fix/rate-limits": .openPullRequest(420)])
    }

    func testABranchIsAskedAboutByTheNameItTracks() async throws {
        let tip = try makeBranch("wip", files: ["one.txt", "two.txt"])
        try world.git(["push", "-q", "-u", "origin", "wip:feature/offline"], in: api)
        try world.recordPullRequest("acme-web", "api", number: 64, head: "feature/offline", headSHA: tip, state: .closed)
        let model = try await launchedOffline()
        await sync(model)
        XCTAssertEqual(reasons(model), ["wip": .closedUnmerged(64)])
    }

    func testAFreshAnswerIsNotAskedAgainAndADueOneIs() async throws {
        try makeSquashedBranch("feature/login-form", number: 98)
        try makeBranch("spike/new-cache", files: ["cache.txt"])
        let model = try await launchedOffline()
        await sync(model)
        XCTAssertEqual(world.pullRequestLookups, 2)
        await sync(model)
        XCTAssertEqual(world.pullRequestLookups, 2)

        await model.askAboutBranches(now: Date().addingTimeInterval(BranchCheck.otherAfter + 60))
        XCTAssertEqual(world.pullRequestLookups, 3, "only the branch with no merged pull request is due within the day")
        await model.askAboutBranches(now: Date().addingTimeInterval(BranchCheck.mergedAfter * 2))
        XCTAssertEqual(world.pullRequestLookups, 5)
    }

    func testAnOpenPullRequestMergedSinceMakesItsBranchReady() async throws {
        try makeSquashedBranch("feature/login-form", number: 98, state: .open)
        let model = try await launchedOffline()
        await sync(model)
        XCTAssertEqual(reasons(model), ["feature/login-form": .openPullRequest(98)])

        try replacePullRequest(number: 98, head: "feature/login-form", state: .merged)
        await model.askAboutBranches(now: Date().addingTimeInterval(BranchCheck.otherAfter + 60))
        XCTAssertEqual(reasons(model), ["feature/login-form": .mergedInPullRequest(98)])
        XCTAssertEqual(model.readyToCleanUp, 1)
    }

    func testAFailedLookupSaysSoAndKeepsAnEarlierAnswer() async throws {
        try makeSquashedBranch("feature/login-form", number: 98)
        try push("feature/login-form")
        let model = try await launchedOffline()
        world.setPullsUnreachable(true)
        await sync(model)
        XCTAssertEqual(reasons(model), ["feature/login-form": .couldNotAsk])
        XCTAssertEqual(model.history.first?.failed.count, 0)

        world.setPullsUnreachable(false)
        await sync(model)
        XCTAssertEqual(reasons(model), ["feature/login-form": .mergedInPullRequest(98)])

        world.setPullsUnreachable(true)
        await model.askAboutBranches(now: Date().addingTimeInterval(BranchCheck.mergedAfter * 2))
        XCTAssertEqual(reasons(model), ["feature/login-form": .mergedInPullRequest(98)])
        await model.loadLive()
        XCTAssertEqual(reasons(model), ["feature/login-form": .mergedInPullRequest(98)])
    }

    func testOnceGitHubCantBeReachedNoFurtherBranchIsAskedAbout() async throws {
        for index in 1...10 { try makeBranch("spike/cache-\(index)", files: ["cache-\(index).txt"]) }
        let model = try await launchedOffline()
        world.setPullsUnreachable(true)
        await sync(model)
        XCTAssertGreaterThan(world.pullRequestLookups, 0)
        XCTAssertLessThanOrEqual(world.pullRequestLookups, AppModel.pullRequestConcurrency)
        XCTAssertEqual(model.cleanUpItems.count, 10)

        world.setPullsUnreachable(false)
        await sync(model)
        XCTAssertEqual(model.branchChecks.count, 10)
    }

    func testOnceGitHubRejectsTheLoginNoFurtherBranchIsAskedAbout() async throws {
        for index in 1...10 { try makeBranch("spike/cache-\(index)", files: ["cache-\(index).txt"]) }
        let model = try await launchedOffline()
        world.setGitHubError("401")
        await model.askAboutBranches()
        XCTAssertGreaterThan(world.pullRequestLookups, 0)
        XCTAssertLessThanOrEqual(world.pullRequestLookups, AppModel.pullRequestConcurrency)
    }

    func testOnceGitHubAsksForFewerRequestsNoFurtherBranchIsAskedAbout() async throws {
        for index in 1...10 { try makeBranch("spike/cache-\(index)", files: ["cache-\(index).txt"]) }
        let model = try await launchedOffline()
        world.setGitHubError(SandboxGitHub.rateLimitAnswer)
        await model.askAboutBranches()
        XCTAssertGreaterThan(world.pullRequestLookups, 0)
        XCTAssertLessThanOrEqual(world.pullRequestLookups, AppModel.pullRequestConcurrency)
    }

    func testAnOrganizationThatNeedsApprovalStopsOnlyItsOwnLookups() async throws {
        try world.makeOrigin("other-org", "core-api")
        let other = try world.clone("other-org", "core-api", into: "Other")
        for index in 1...10 {
            try makeBranch("spike/cache-\(index)", files: ["cache-\(index).txt"])
            try makeBranch("spike/cache-\(index)", files: ["cache-\(index).txt"], in: other)
        }
        let otherOrg = OrgFolder(owner: "other-org", folderPath: world.path("Other"), enabled: true, clones: true, leftIn: [])
        world.save(RepoSources(orgs: [org(leftIn: []), otherOrg], other: nil))
        let model = try await launchedOffline()
        world.requirePullsApproval("acme-web")
        await model.askAboutBranches()
        let asked = world.pullRequestURLs
        let refused = asked.filter { $0.contains("/repos/acme-web/") }.count
        XCTAssertGreaterThan(refused, 0)
        XCTAssertLessThanOrEqual(refused, AppModel.pullRequestConcurrency)
        XCTAssertEqual(asked.filter { $0.contains("/repos/other-org/") }.count, 10)

        await model.askAboutBranches()
        XCTAssertGreaterThan(world.pullRequestURLs.filter { $0.contains("/repos/acme-web/") }.count, refused, "it's asked again the next time")
    }

    func testABranchInUseForAReasonGitKnowsIsNotAskedAbout() async throws {
        try makeBranch("fix/rate-limits", files: ["limits.txt"])
        try makeBranch("fix/nav-focus", files: ["focus.txt"])
        let folder = try addWorktree("fix/nav-focus", at: "Code/trees")
        try Data("draft".utf8).write(to: folder.appendingPathComponent("draft.txt"))
        try world.git(["switch", "-q", "fix/rate-limits"], in: api)
        let model = try await launchedOffline()
        await sync(model)
        XCTAssertEqual(reasons(model), ["fix/rate-limits": .checkedOut, "fix/nav-focus": .changedFiles(1)])
        XCTAssertEqual(world.pullRequestLookups, 0)
    }

    func testAnAnswerForABranchThatHasMovedIsDropped() async throws {
        try makeSquashedBranch("feature/login-form", number: 98)
        let model = try await launchedOffline()
        await sync(model)
        try world.git(["switch", "-q", "feature/login-form"], in: api)
        try commit("after.txt", in: api)
        try world.git(["switch", "-q", "main"], in: api)
        world.setOffline(true)
        await model.loadLive()
        XCTAssertEqual(reasons(model), ["feature/login-form": .notAskedYet])
        await model.askAboutBranches()
        XCTAssertEqual(model.branchChecks, [:])
    }

    // MARK: Signed out and offline

    func testSignedOutNothingIsAskedAndOnlyGitsProofsShow() async throws {
        try makeSquashedBranch("feature/login-form", number: 98)
        try push("feature/login-form")
        try makeBranch("chore/typos", files: [])
        world.setSignedOut(true)
        let model = try await world.launch()
        await sync(model)
        XCTAssertEqual(world.pullRequestLookups, 0)
        XCTAssertEqual(reasons(model), ["feature/login-form": .couldNotAsk, "chore/typos": .mergedInto("main")])
        XCTAssertEqual(model.readyToCleanUp, 0)
        XCTAssertEqual(model.failedBranchTips, [:])

        world.setSignedOut(false)
        world.setOffline(true)
        await model.checkSetup()
        await model.loadLive()
        XCTAssertEqual(reasons(model)["feature/login-form"], .notAskedYet)

        world.setOffline(false)
        await sync(model)
        XCTAssertEqual(reasons(model), ["feature/login-form": .mergedInPullRequest(98), "chore/typos": .mergedInto("main")])
        XCTAssertEqual(model.readyToCleanUp, 1, "GitHub still has the other one")
    }

    func testSigningOutKeepsTheAnswersButNothingStartsTicked() async throws {
        try makeSquashedBranch("feature/login-form", number: 98)
        let model = try await launchedOffline()
        await sync(model)
        XCTAssertEqual(model.readyToCleanUp, 1)

        world.setSignedOut(true)
        await sync(model)
        XCTAssertEqual(reasons(model), ["feature/login-form": .mergedInPullRequest(98)])
        XCTAssertEqual(model.readyToCleanUp, 0)
    }

    // The rows were read before the sync found out, so it has to say so itself.
    func testNothingStartsTickedOnceASyncCantReachGitHub() async throws {
        try makeSquashedBranch("feature/login-form", number: 98)
        let model = try await launchedOffline()
        await sync(model)
        XCTAssertEqual(model.readyToCleanUp, 1)

        world.setGitHubDown(true)
        await sync(model)
        XCTAssertEqual(reasons(model), ["feature/login-form": .mergedInPullRequest(98)])
        XCTAssertEqual(model.readyToCleanUp, 0)

        world.setGitHubDown(false)
        await sync(model)
        XCTAssertEqual(model.readyToCleanUp, 1)
    }

    // Only one repo has a new answer, but every row rests on whether GitHub could be asked.
    func testNoRepoKeepsItsTicksWhenTheNetworkDropsWhileAnotherIsAskedAbout() async throws {
        try world.makeOrigin("acme-web", "web-app")
        let web = try world.clone("acme-web", "web-app", into: "Code")
        try makeBranch("chore/typos", files: [], in: web)
        let model = try await launchedOffline()
        await sync(model)
        XCTAssertEqual(model.readyToCleanUp, 1)
        try makeBranch("spike/new-cache", files: ["cache.txt"])
        await model.loadLive()
        XCTAssertEqual(model.readyToCleanUp, 1)

        world.setOffline(true)
        await model.askAboutBranches()
        XCTAssertEqual(world.pullRequestURLs.filter { $0.contains("/web-app/") }.count, 1, "only the other repo was asked about")
        XCTAssertEqual(model.readyToCleanUp, 0)
    }

    // The rows shown before said offline too, so only the rows being made know about the moment in between.
    func testNothingStartsTickedWhenTheNetworkDropsAgainWhileRowsAreMade() async throws {
        for index in 1...5 { try makeBranch("chore/typos-\(index)", files: []) }
        let model = try await launchedOffline()
        await sync(model)
        XCTAssertEqual(model.readyToCleanUp, 5)
        world.setOffline(true)
        await model.loadLive()
        XCTAssertEqual(model.readyToCleanUp, 0)

        world.setOffline(false)
        let trace = try GitTrace(in: world.root)
        let build = model.rebuildCleanUp(in: [api.path])
        await waitUntil("git to start reading") { (try? trace.hasCommands) == true }
        world.setOffline(true)
        model.noteNetworkPath(up: false)
        await build.value
        await model.cleanUpBuild?.value
        XCTAssertEqual(model.readyToCleanUp, 0)
    }

    func testNothingStartsTickedOnceASetupCheckFindsNoLogin() async throws {
        try makeBranch("chore/typos", files: [])
        let model = try await launchedOffline()
        await sync(model)
        XCTAssertEqual(model.readyToCleanUp, 1)
        world.setSignedOut(true)
        await model.checkSetup()
        await model.cleanUpBuild?.value
        XCTAssertEqual(model.readyToCleanUp, 0)
        world.setSignedOut(false)
        await model.checkSetup()
        await model.cleanUpBuild?.value
        XCTAssertEqual(model.readyToCleanUp, 1)
    }

    func testNothingStartsTickedOnceTheNetworkDrops() async throws {
        try makeBranch("chore/typos", files: [])
        let model = try await launchedOffline()
        await sync(model)
        XCTAssertEqual(model.readyToCleanUp, 1)
        world.setOffline(true)
        model.noteNetworkPath(up: false)
        await model.cleanUpBuild?.value
        XCTAssertEqual(model.readyToCleanUp, 0)
    }

    // MARK: Folders outside the repos folders

    private func launchedWithAFolderOutside() async throws -> (model: AppModel, folder: URL, trace: GitTrace) {
        try makeSquashedBranch("feature/login-form", number: 98)
        let folder = try addWorktree("feature/login-form", at: "Elsewhere")
        let trace = try GitTrace(in: world.root)
        let model = try await launchedOffline()
        await sync(model)
        XCTAssertEqual(reasons(model), ["feature/login-form": .folderNotChecked])
        return (model, folder, trace)
    }

    private func commandsRun(in folder: URL, _ trace: GitTrace) throws -> [[String]] {
        try trace.commands().filter { $0.folder.hasPrefix(folder.path) }.map(\.arguments)
    }

    func testAFolderOutsideTheReposFoldersIsReadOnlyWhenAsked() async throws {
        let (model, folder, trace) = try await launchedWithAFolderOutside()
        XCTAssertEqual(try commandsRun(in: folder, trace), [])
        XCTAssertGreaterThan(try trace.commands().count, 0)

        await model.checkFolders(Set(model.cleanUpItems.map(\.id)))
        XCTAssertEqual(reasons(model), ["feature/login-form": .mergedInPullRequest(98)])
        XCTAssertEqual(model.cleanUpItems.first?.folder?.worktree.path, folder.path)
        XCTAssertNotEqual(try commandsRun(in: folder, trace), [])

        try trace.forget()
        await model.loadLive()
        XCTAssertEqual(reasons(model), ["feature/login-form": .mergedInPullRequest(98)])
        await model.checkFolders(Set(model.cleanUpItems.map(\.id)))
        XCTAssertEqual(try commandsRun(in: folder, trace), [])
    }

    func testACheckedFolderWithChangesIsInUse() async throws {
        let (model, folder, _) = try await launchedWithAFolderOutside()
        try Data("draft".utf8).write(to: folder.appendingPathComponent("draft.txt"))
        await model.checkFolders(Set(model.cleanUpItems.map(\.id)))
        XCTAssertEqual(reasons(model), ["feature/login-form": .changedFiles(1)])
        await model.loadLive()
        XCTAssertEqual(reasons(model), ["feature/login-form": .changedFiles(1)])
    }

    func testACheckedFolderIsUncheckedAgainOnceItsCommitMoves() async throws {
        let (model, folder, trace) = try await launchedWithAFolderOutside()
        await model.checkFolders(Set(model.cleanUpItems.map(\.id)))
        try commit("after.txt", in: folder)
        try trace.forget()
        await model.loadLive()
        XCTAssertEqual(reasons(model), ["feature/login-form": .folderNotChecked])
        XCTAssertEqual(try commandsRun(in: folder, trace), [])
    }

    func testACheckedFolderIsUncheckedAgainOnceItsBranchChanges() async throws {
        let (model, folder, _) = try await launchedWithAFolderOutside()
        await model.checkFolders(Set(model.cleanUpItems.map(\.id)))
        try world.git(["switch", "-q", "-c", "fix/nav-focus"], in: folder)
        await model.loadLive()
        XCTAssertEqual(reasons(model), ["feature/login-form": .mergedInPullRequest(98), "fix/nav-focus": .folderNotChecked])
    }

    func testACheckedFolderIsUncheckedAgainOnceItsLockChanges() async throws {
        let (model, folder, _) = try await launchedWithAFolderOutside()
        await model.checkFolders(Set(model.cleanUpItems.map(\.id)))
        try world.git(["worktree", "lock", folder.path], in: api)
        await model.loadLive()
        XCTAssertEqual(reasons(model), ["feature/login-form": .locked])
        try world.git(["worktree", "unlock", folder.path], in: api)
        await model.loadLive()
        XCTAssertEqual(reasons(model), ["feature/login-form": .folderNotChecked])
    }

    // Even one read before counts for nothing about what git lists now.
    func testACheckedFolderStillTakesWhatGitListsFromTheNewestRead() async throws {
        let (model, folder, _) = try await launchedWithAFolderOutside()
        await model.checkFolders(Set(model.cleanUpItems.map(\.id)))
        try world.git(["worktree", "add", "-q", "-b", "fix/nav-focus", folder.appendingPathComponent("inner").path, "main"], in: api)
        await model.loadLive()
        XCTAssertEqual(reasons(model)["feature/login-form"], .holdsRepo)
    }

    func testOpeningAWorktreeChecksItsRowTooAndReadsTheFolderAgainEachTime() async throws {
        let (model, folder, _) = try await launchedWithAFolderOutside()
        let key = try XCTUnwrap(model.worktreeDetails.first?.key)
        await model.inspectWorktree(key)
        XCTAssertEqual(reasons(model), ["feature/login-form": .mergedInPullRequest(98)])

        try Data("draft".utf8).write(to: folder.appendingPathComponent("draft.txt"))
        await model.loadLive()
        await model.inspectWorktree(key)
        XCTAssertEqual(model.worktreeDetails.first?.changes.map(\.path), ["draft.txt"])
        XCTAssertEqual(reasons(model), ["feature/login-form": .changedFiles(1)])
    }

    // Access can be allowed later, so a failure isn't kept past the next read.
    func testAFolderThatCouldntBeReadCanBeCheckedAgain() async throws {
        let (model, folder, _) = try await launchedWithAFolderOutside()
        let index = URL(fileURLWithPath: try world.git(["rev-parse", "--absolute-git-dir"], in: folder)).appendingPathComponent("index")
        let saved = try Data(contentsOf: index)
        try Data("broken".utf8).write(to: index)
        await model.checkFolders(Set(model.cleanUpItems.map(\.id)))
        XCTAssertEqual(reasons(model), ["feature/login-form": .folderUnreadable])

        try saved.write(to: index)
        await model.loadLive()
        XCTAssertEqual(reasons(model), ["feature/login-form": .folderNotChecked])
        await model.checkFolders(Set(model.cleanUpItems.map(\.id)))
        XCTAssertEqual(reasons(model), ["feature/login-form": .mergedInPullRequest(98)])
    }

    // MARK: What is listed

    func testTheSameRepoAndBranchInTwoFoldersAreTwoItems() async throws {
        let work = try world.clone("acme-web", "api", into: "Work")
        try makeBranch("fix/rate-limits", files: ["limits.txt"])
        try makeBranch("fix/rate-limits", files: ["limits.txt"], in: work)
        world.save(RepoSources(orgs: [org(leftIn: [world.path("Work")])], other: nil))
        let model = try await launchedOffline()
        XCTAssertEqual(model.cleanUpItems.map(\.branch), ["fix/rate-limits", "fix/rate-limits"])
        XCTAssertEqual(Set(model.cleanUpItems.map(\.id)).count, 2)
    }

    func testAnExcludedRepoGivesNoItemAndIsNotAskedAbout() async throws {
        try makeBranch("fix/rate-limits", files: ["limits.txt"])
        SourcesStorage.saveExclusions([api.path], defaults: world.defaults)
        let model = try await world.launch()
        await sync(model)
        XCTAssertTrue(model.cleanUpLoaded)
        XCTAssertEqual(model.cleanUpItems, [])
        XCTAssertEqual(world.pullRequestLookups, 0)

        model.unexclude(path: api.path)
        await sync(model)
        XCTAssertEqual(reasons(model), ["fix/rate-limits": .onlyHere(1)])
    }

    // Marked bare, the clone's own worktree is listed with no branch, so its listing can't be trusted.
    func testARepoWhoseWorktreesCantBeListedGivesNoItem() async throws {
        try makeBranch("fix/rate-limits", files: ["limits.txt"])
        try world.git(["config", "core.bare", "true"], in: api)
        let model = try await launchedOffline()
        await sync(model)
        XCTAssertEqual(model.cleanUpItems, [])
        XCTAssertEqual(world.pullRequestLookups, 0)
    }

    // Any of its branches could be the one the stash came from.
    func testARepoWhoseStashesCantBeListedGivesNoItem() async throws {
        try makeBranch("fix/rate-limits", files: ["limits.txt"])
        try Data("1234567890123456789012345678901234567890\n".utf8).write(to: api.appendingPathComponent(".git/refs/stash"))
        let model = try await launchedOffline()
        XCTAssertEqual(model.cleanUpItems, [])
    }

    func testABranchRepoSyncStashedFromIsInUse() async throws {
        try makeBranch("fix/rate-limits", files: ["limits.txt"])
        try Data("draft".utf8).write(to: api.appendingPathComponent("draft.txt"))
        try world.git(["stash", "push", "-q", "-u", "-m", BackToMainRunner.stashMarker + "fix/rate-limits"], in: api)
        let model = try await launchedOffline()
        XCTAssertEqual(reasons(model), ["fix/rate-limits": .stashed])
    }

    func testTheListIsLoadedOnceEveryRepoHasBeenRead() async throws {
        try world.makeOrigin("acme-web", "web-app")
        let web = try world.clone("acme-web", "web-app", into: "Code")
        try makeBranch("fix/rate-limits", files: ["limits.txt"])
        try makeBranch("fix/nav-focus", files: ["focus.txt"], in: web)
        world.setOffline(true)
        var reposWhenLoaded: [String]?
        var watching: AnyCancellable?
        let model = try await world.launch(onCreate: { model in
            XCTAssertFalse(model.cleanUpLoaded)
            watching = model.$cleanUpLoaded.filter { $0 }.first().sink { [unowned model] _ in reposWhenLoaded = model.cleanUpItems.map(\.repoName) }
        })
        XCTAssertTrue(model.cleanUpLoaded)
        XCTAssertEqual(reposWhenLoaded, ["api", "web-app"])
        watching?.cancel()
    }

    // The menu can open, and refresh, before the launch has found any repo.
    func testARefreshBeforeTheFoldersAreScannedIsNotAFullRead() async throws {
        try makeBranch("fix/rate-limits", files: ["limits.txt"])
        world.setOffline(true)
        var branchesWhenLoaded: [String?]?
        var watching: AnyCancellable?
        var early: Task<Void, Never>?
        let model = try await world.launch(onCreate: { model in
            early = Task { await model.loadLive() }
            watching = model.$cleanUpLoaded.filter { $0 }.first().sink { [unowned model] _ in branchesWhenLoaded = model.cleanUpItems.map(\.branch) }
        })
        await early?.value
        XCTAssertTrue(model.cleanUpLoaded)
        XCTAssertEqual(branchesWhenLoaded, ["fix/rate-limits"])
        watching?.cancel()
    }

    func testASlowOlderReadNeverReplacesANewerOne() async throws {
        try makeBranch("fix/rate-limits", files: ["limits.txt"])
        let model = try await launchedOffline()
        let older = model.beginLocalWorkRead()
        let live = model.live, listing = await LocalBranches.list(in: api), stashes = await Stashes.list(in: api)
        try makeBranch("fix/nav-focus", files: ["focus.txt"])
        await model.loadLive()
        XCTAssertEqual(model.cleanUpItems.map(\.branch), ["fix/nav-focus", "fix/rate-limits"])

        await model.loadCleanUp(model.repos, live: live, listings: [listing], stashes: [stashes], folders: [], from: older)
        XCTAssertEqual(model.cleanUpItems.map(\.branch), ["fix/nav-focus", "fix/rate-limits"])
    }

    // MARK: Deleting

    private func item(_ branch: String, _ model: AppModel) throws -> CleanUpItem {
        try XCTUnwrap(model.cleanUpItems.first { $0.branch == branch })
    }

    // As if GitHub had last been asked that long ago.
    private func launched(answered age: TimeInterval) async throws -> AppModel {
        let model = try await launchedOffline()
        await model.askAboutBranches(now: Date().addingTimeInterval(-age))
        return model
    }

    func testAnAnswerUnderAnHourOldIsNotAskedAgain() async throws {
        try makeSquashedBranch("feature/login-form", number: 98)
        let model = try await launched(answered: AppModel.askAgainAfter - 120)
        let asked = world.pullRequestLookups
        await model.cleanUp([try item("feature/login-form", model)])?.value
        XCTAssertEqual(world.pullRequestLookups, asked)
        XCTAssertEqual(try branches(), ["main"])
    }

    // A merged answer is good for a day at a sync, but not here.
    func testOnlyTheChosenBranchesWithOlderAnswersAreAskedAboutAgain() async throws {
        for (index, name) in ["feature/login-form", "fix/nav-focus", "fix/rate-limits"].enumerated() { try makeSquashedBranch(name, number: 90 + index) }
        let model = try await launched(answered: AppModel.askAgainAfter + 120)
        XCTAssertEqual(world.pullRequestLookups, 3)
        await model.cleanUp([try item("feature/login-form", model), try item("fix/nav-focus", model)])?.value
        XCTAssertEqual(world.pullRequestLookups, 5)
        XCTAssertEqual(try branches(), ["fix/rate-limits", "main"])
    }

    func testAPullRequestOpenedSinceKeepsItsBranchAndTheNewAnswerIsSaved() async throws {
        let tip = try makeBranch("spike/new-cache", files: ["cache.txt"])
        let model = try await launched(answered: AppModel.askAgainAfter + 120)
        let shown = try item("spike/new-cache", model)
        XCTAssertEqual(shown.reason, .onlyHere(1))
        try world.recordPullRequest("acme-web", "api", number: 420, head: "spike/new-cache", headSHA: tip, state: .open)
        await model.cleanUp([shown])?.value
        XCTAssertEqual(try branches(), ["main", "spike/new-cache"])
        XCTAssertEqual(try hiddenRefs(), [])
        XCTAssertEqual(model.actionResult, "Kept spike/new-cache in api: it changed since it was checked.")
        XCTAssertEqual(reasons(model), ["spike/new-cache": .openPullRequest(420)])

        world.setOffline(true)
        let relaunched = try await world.launch()
        XCTAssertEqual(reasons(relaunched), ["spike/new-cache": .openPullRequest(420)])
    }

    func testABranchGitHubWasNeverAskedAboutIsAskedAboutFirst() async throws {
        let tip = try makeBranch("chore/typos", files: [])
        try world.recordPullRequest("acme-web", "api", number: 420, head: "chore/typos", headSHA: tip, state: .open)
        let model = try await launchedOffline()
        let shown = try item("chore/typos", model)
        XCTAssertEqual(shown.reason, .mergedInto("main"))
        await model.cleanUp([shown])?.value
        XCTAssertEqual(try branches(), ["chore/typos", "main"])
    }

    func testWhenGitHubCantAnswerTheLastAnswerStands() async throws {
        let outages: [(name: String, set: (Bool) -> Void)] = [
            ("unreachable", world.setPullsUnreachable), ("offline", world.setOffline), ("signed out", world.setSignedOut),
            ("rate limited", { [unowned self] in world.setGitHubError($0 ? SandboxGitHub.rateLimitAnswer : nil) }),
        ]
        for (index, outage) in outages.enumerated() {
            let name = "fix/outage-\(index)"
            try makeSquashedBranch(name, number: 200 + index)
            let model = try await launched(answered: AppModel.askAgainAfter + 120)
            let shown = try item(name, model)
            XCTAssertEqual(shown.reason, .mergedInPullRequest(200 + index), outage.name)
            outage.set(true)
            await model.cleanUp([shown])?.value
            outage.set(false)
            XCTAssertEqual(try branches(), ["main"], outage.name)
            XCTAssertEqual(model.lastDeleted.map(\.branch), [name], outage.name)
        }
    }

    func testDeletedBranchesAreAllPutBackFromTheResult() async throws {
        let names = ["spike/cache-1", "spike/cache-2"]
        let tips = try names.map { try makeBranch($0, files: [$0.replacingOccurrences(of: "/", with: "-")]) }
        let model = try await launched(answered: 0)
        await model.cleanUp(try names.map { try item($0, model) })?.value
        XCTAssertEqual(model.actionResult, "Deleted 2 branches.")
        XCTAssertEqual(offered(model), model.lastDeleted.reversed().map(\.ref))
        await model.putBack(model.lastDeleted)?.value
        XCTAssertEqual(model.actionResult, "Put 2 branches back.")
        XCTAssertEqual(try names.map { try world.git(["rev-parse", $0], in: api) }, tips)
        XCTAssertEqual(model.lastDeleted, [])
        XCTAssertEqual(try hiddenRefs(), [])
    }

    // MARK: Putting branches back

    // Deleted and written into History, as the page will.
    private func deleteKeeping(_ branch: String, in clone: URL? = nil, daysAgo days: Double = 0, _ model: AppModel) async throws -> DeletedBranch {
        let clone = clone ?? api!
        let tip = try world.git(["rev-parse", branch], in: clone)
        let found = await DeletedBranches.keep(
            branch: branch, tip: tip, repoName: "api", repo: clone, now: Date().addingTimeInterval(-days * 86_400)
        )
        let kept = try XCTUnwrap(found)
        try world.git(["branch", "-q", "-D", branch], in: clone)
        model.recordAction(ActionRun(started: kept.deleted, summary: ActionSummary.deletedBranch(branch, repo: "api", commit: tip), deleted: kept))
        return kept
    }

    private func branches(in clone: URL? = nil) throws -> Set<String> {
        Set(try world.git(["for-each-ref", "--format=%(refname:lstrip=2)", "refs/heads"], in: clone ?? api).split(separator: "\n").map(String.init))
    }

    private func hiddenRefs(in clone: URL? = nil) throws -> [String] {
        try world.git(["for-each-ref", "--format=%(refname)", "refs/repo-sync"], in: clone ?? api).split(separator: "\n").map(String.init)
    }

    private func offered(_ model: AppModel) -> [String] {
        let repoKeys = Set(model.repos.map { RepoPaths.key($0.url.path) })
        return model.actionHistory.compactMap { $0.putBackOffer(repoKeys: repoKeys) }.filter(\.isRepoFound).map(\.branch.ref)
    }

    private func savedHistory() -> [ActionRun] {
        ActionHistoryStore(url: world.support.appendingPathComponent("actions.json")).load()
    }

    func testHistoryPutsABranchBackOnce() async throws {
        let tip = try makeBranch("fix/rate-limits", files: ["limits.txt"])
        let model = try await launchedOffline()
        let kept = try await deleteKeeping("fix/rate-limits", model)
        await model.loadLive()
        XCTAssertEqual(model.cleanUpItems, [])
        XCTAssertEqual(offered(model), [kept.ref])

        await model.putBack([kept])?.value
        XCTAssertEqual(try world.git(["rev-parse", "fix/rate-limits"], in: api), tip)
        XCTAssertEqual(try hiddenRefs(), [])
        XCTAssertEqual(model.actionResult, "Put fix/rate-limits back in api.")
        XCTAssertFalse(model.actionResultFailed)
        XCTAssertEqual(model.cleanUpItems.map(\.branch), ["fix/rate-limits"])
        XCTAssertEqual(model.actionHistory.map(\.summary), ["Put fix/rate-limits back in api.", ActionSummary.deletedBranch("fix/rate-limits", repo: "api", commit: tip)])
        XCTAssertEqual(offered(model), [])
        XCTAssertEqual(savedHistory(), model.actionHistory)
    }

    func testTheBranchThatComesBackIsTheOneInItsOwnFolder() async throws {
        let other = try world.clone("acme-web", "api", into: "Work")
        world.save(RepoSources(orgs: [org(leftIn: [world.path("Work")])], other: nil))
        try makeBranch("fix/rate-limits", files: ["limits.txt"])
        let otherTip = try makeBranch("fix/rate-limits", files: ["other.txt"], in: other)
        let model = try await launchedOffline()
        let here = try await deleteKeeping("fix/rate-limits", model)
        let there = try await deleteKeeping("fix/rate-limits", in: other, model)
        XCTAssertEqual(offered(model), [there.ref, here.ref])

        await model.putBack([there])?.value
        XCTAssertEqual(try branches(), ["main"])
        XCTAssertEqual(try world.git(["rev-parse", "fix/rate-limits"], in: other), otherTip)
        XCTAssertEqual(offered(model), [here.ref])
    }

    func testPuttingSeveralBackActsOnEachAndReportsOnce() async throws {
        for name in ["spike/cache-1", "spike/cache-2", "spike/cache-3"] { try makeBranch(name, files: [name.replacingOccurrences(of: "/", with: "-")]) }
        let model = try await launchedOffline()
        let first = try await deleteKeeping("spike/cache-1", model)
        let second = try await deleteKeeping("spike/cache-2", model)
        let third = try await deleteKeeping("spike/cache-3", model)
        try world.git(["branch", "-q", "spike/cache-2", "main"], in: api)

        await model.putBack([first, second, third])?.value
        XCTAssertEqual(try branches(), ["main", "spike/cache-1", "spike/cache-2", "spike/cache-3"])
        XCTAssertEqual(try hiddenRefs(), [second.ref])
        XCTAssertEqual(offered(model), [second.ref])
        XCTAssertEqual(model.actionResult, "Put 2 branches back. Couldn't put spike/cache-2 back in api: a branch with that name is already there.")
        XCTAssertTrue(model.actionResultFailed)
        XCTAssertEqual(model.actionHistory.count, 4)
        XCTAssertNil(model.putBack([]))
    }

    func testTrackingThatCantBeRestoredIsSaidAndLogged() async throws {
        try makeBranch("fix/rate-limits", files: ["limits.txt"])
        try push("fix/rate-limits")
        let model = try await launchedOffline()
        let kept = try await deleteKeeping("fix/rate-limits", model)
        let lock = api.appendingPathComponent(".git/config.lock")
        try Data().write(to: lock)
        await model.putBack([kept])?.value
        try FileManager.default.removeItem(at: lock)
        XCTAssertEqual(try branches(), ["fix/rate-limits", "main"])
        let said = "Put fix/rate-limits back in api, but couldn't restore what it tracks on GitHub"
        XCTAssertEqual(model.actionResult, said + ".")
        XCTAssertTrue(model.actionResultFailed)
        XCTAssertEqual(offered(model), [], "the branch is back, so the line is used")
        XCTAssertTrue(try String(contentsOf: model.logURL, encoding: .utf8).contains(said))
    }

    // Each repo's lines are saved as it lands, so a quit before the next one loses none.
    func testDeletedBranchesFollowAReposMove() async throws {
        try world.makeOrigin("acme-web", "docs-site")
        let docs = try world.clone("acme-web", "docs-site", into: "Code")
        try makeBranch("fix/rate-limits", files: ["limits.txt"])
        try makeBranch("fix/nav-focus", files: ["focus.txt"], in: docs)
        var savedBeforeEach: [[String: String]] = []
        let model = try await world.launch(moveRepo: { item, folder in
            let pairs = self.savedHistory().compactMap(\.deleted).map { ($0.branch, $0.repoPath) }
            savedBeforeEach.append(Dictionary(uniqueKeysWithValues: pairs))
            return await RepoMover.move(item, to: folder)
        })
        let inApi = try await deleteKeeping("fix/rate-limits", model)
        let inDocs = try await deleteKeeping("fix/nav-focus", in: docs, model)

        await model.changeFolder(of: "acme-web", to: world.path("Work/web"))?.value
        let order = try XCTUnwrap(model.pendingMove?.plan.moving.map(\.repo.name))
        await model.moveRepos()?.value
        await world.settle(model)
        XCTAssertEqual(savedBeforeEach.count, 2)
        let firstMoved = order[0] == "api" ? inApi : inDocs, second = order[0] == "api" ? inDocs : inApi
        XCTAssertEqual(savedBeforeEach.last, [
            firstMoved.branch: world.path("Work/web/\(order[0])"), second.branch: world.path("Code/\(order[1])"),
        ])
        XCTAssertEqual(Set(offered(model)), [inApi.ref, inDocs.ref])
        XCTAssertEqual(savedHistory(), model.actionHistory)

        // The copy still names the old folder.
        await model.putBack([inApi])?.value
        XCTAssertEqual(model.actionResult, "Put fix/rate-limits back in api.")
        let moved = URL(fileURLWithPath: world.path("Work/web/api"))
        XCTAssertEqual(try branches(in: moved), ["fix/rate-limits", "main"])
        XCTAssertEqual(offered(model), [inDocs.ref])
    }

    func testAnActionHistoryThatCantBeReadIsKeptAside() async throws {
        try world.folder("support")
        let file = world.support.appendingPathComponent("actions.json"), garbage = Data("not json at all".utf8)
        func keptAside() throws -> [URL] {
            try FileManager.default.contentsOfDirectory(at: world.support, includingPropertiesForKeys: nil)
                .filter { $0.lastPathComponent.hasPrefix("actions.json.unreadable-") }
        }
        try garbage.write(to: file)
        let model = try await launchedOffline()
        XCTAssertEqual(model.actionHistory, [])
        XCTAssertEqual(try keptAside().map { try Data(contentsOf: $0) }, [garbage])
        XCTAssertTrue(try String(contentsOf: model.logURL, encoding: .utf8).contains("Couldn't read actions.json, so it was kept as"))

        for copy in try keptAside() { try FileManager.default.removeItem(at: copy) }
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
        let second = try await launchedOffline()
        XCTAssertEqual(second.actionHistory, [])
        XCTAssertEqual(try keptAside().count, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    func testAnActionHistoryThatCantBeSavedIsLogged() async throws {
        let model = try await launchedOffline()
        try FileManager.default.createDirectory(at: world.support.appendingPathComponent("actions.json/inside"), withIntermediateDirectories: true)
        model.recordAction(ActionRun(started: Date(), summary: "Something"))
        XCTAssertEqual(model.actionHistory.map(\.summary), ["Something"])
        XCTAssertTrue(try String(contentsOf: model.logURL, encoding: .utf8).contains("Couldn't save actions.json: "))
    }

    func testALineWhoseRefHasGoneSaysSo() async throws {
        try makeBranch("fix/rate-limits", files: ["limits.txt"])
        let model = try await launchedOffline()
        let kept = try await deleteKeeping("fix/rate-limits", model)
        try world.git(["update-ref", "-d", kept.ref], in: api)
        await model.putBack([kept])?.value
        XCTAssertEqual(model.actionResult, "Couldn't put fix/rate-limits back in api: its saved commit is gone.")
        XCTAssertTrue(model.actionResultFailed)
        XCTAssertEqual(try branches(), ["main"])
    }

    func testNothingIsPutBackWhileSyncingOrActing() async throws {
        try makeBranch("fix/rate-limits", files: ["limits.txt"])
        let model = try await launchedOffline()
        let kept = try await deleteKeeping("fix/rate-limits", model)
        let syncing = model.syncNow()
        XCTAssertTrue(model.isSyncing)
        XCTAssertNil(model.putBack([kept]))
        XCTAssertEqual(model.actionResult, ActionSummary.waitingForSync)
        await syncing?.value
        await world.settle(model)

        let acting = model.runAction { ("Something else", false) }
        XCTAssertNil(model.putBack([kept]))
        await acting?.value
        XCTAssertEqual(try branches(), ["main"])
        XCTAssertEqual(offered(model), [kept.ref])
    }

    func testASyncDropsSavedCommitsPastThirtyDaysQuietlyAndLeavesExcludedReposAlone() async throws {
        try world.makeOrigin("acme-web", "docs-site")
        let docs = try world.clone("acme-web", "docs-site", into: "Code")
        for name in ["spike/old", "spike/stuck", "spike/recent"] { try makeBranch(name, files: [name.replacingOccurrences(of: "/", with: "-")]) }
        try makeBranch("spike/excluded", files: ["excluded.txt"], in: docs)
        let model = try await launchedOffline()
        model.exclude(path: docs.path)
        _ = try await deleteKeeping("spike/old", daysAgo: 31, model)
        let stuck = try await deleteKeeping("spike/stuck", daysAgo: 31, model)
        let recent = try await deleteKeeping("spike/recent", daysAgo: 29, model)
        let excluded = try await deleteKeeping("spike/excluded", in: docs, daysAgo: 31, model)
        XCTAssertEqual(offered(model), [recent.ref])
        let lock = api.appendingPathComponent(".git/\(stuck.ref).lock")
        try Data().write(to: lock)
        let before = model.actionHistory, resultBefore = model.actionResult

        await sync(model)
        XCTAssertEqual(Set(try hiddenRefs()), [stuck.ref, recent.ref])
        XCTAssertEqual(try hiddenRefs(in: docs), [excluded.ref])
        XCTAssertEqual(model.actionHistory, before)
        XCTAssertEqual(model.actionResult, resultBefore)
        XCTAssertEqual(model.history.first?.failed.count, 0)
        let log = try String(contentsOf: model.logURL, encoding: .utf8)
        XCTAssertTrue(log.contains("Couldn't drop an old deleted branch's commit in api"), log)

        try FileManager.default.removeItem(at: lock)
        await sync(model)
        XCTAssertEqual(try hiddenRefs(), [recent.ref])
    }

    // Local work, the worktrees, the stashes, the way back to main and this page, each read afresh with nothing remembered.
    func testSavedCommitsChangeNothingElseTheAppReads() async throws {
        let tip = try makeBranch("spike/new-cache", files: ["cache.txt", "more.txt"])
        try world.makeBranchDeletedOnGitHub("feature/login-form", in: api, org: "acme-web", name: "api", merged: .none)
        let look = try world.folder("Code").appendingPathComponent("api-look")
        try world.git(["worktree", "add", "-q", "--detach", look.path], in: api)
        try world.git(["commit", "-q", "--allow-empty", "-m", "Only here"], in: look)
        try world.git(["switch", "-q", "spike/new-cache"], in: api)
        try Data("changed".utf8).write(to: api.appendingPathComponent("cache.txt"))
        try world.git(["stash", "push", "-q", "-m", BackToMainRunner.stashMessage(branch: "spike/new-cache", head: tip)], in: api)
        try world.git(["switch", "-q", "--detach", "main"], in: api)
        try world.git(["commit", "-q", "--allow-empty", "-m", "Only here too"], in: api)

        let before = try await launchedOffline()
        for kind in [LocalWorkKind.neverPushed(2), .goneOnGitHub(1), .detached(1), .stashes(1)] {
            XCTAssertTrue(before.localWork.items.contains { $0.kind == kind }, "\(kind)")
        }
        XCTAssertEqual(before.worktreeDetails.map(\.headIsKept), [false])
        XCTAssertEqual(before.stashes.count, 1)
        XCTAssertEqual(before.backToMainPlan?.blocked.count, 1)
        XCTAssertEqual(before.cleanUpItems.map(\.branch), ["feature/login-form", "spike/new-cache"])

        let commits = [tip, "feature/login-form", "stash@{0}", "HEAD"] + [try world.git(["rev-parse", "HEAD"], in: look)]
        for (index, commit) in commits.enumerated() {
            try world.git(["update-ref", DeletedBranches.refPrefix + "\(Int(Date().timeIntervalSince1970))-abcd\(index)/spike", commit], in: api)
        }
        let after = try await launchedOffline()
        XCTAssertEqual(after.localWork, before.localWork)
        XCTAssertEqual(after.worktreeDetails, before.worktreeDetails)
        XCTAssertEqual(after.stashes, before.stashes)
        XCTAssertEqual(after.restoreModes, before.restoreModes)
        XCTAssertEqual(after.backToMainPlan, before.backToMainPlan)
        XCTAssertEqual(after.goneBranches, before.goneBranches)
        XCTAssertEqual(after.cleanUpItems, before.cleanUpItems)
        XCTAssertEqual(try hiddenRefs().count, commits.count)
    }

    // MARK: What stays as it was

    // Its commits are on no remote, whatever a pull request under the same name says.
    func testAnswersAboutBranchesStillOnGitHubChangeNeitherLocalWorkNorTheBackToMainNote() async throws {
        let tip = try makeBranch("fix/rate-limits", files: ["limits.txt"])
        try world.recordPullRequest("acme-web", "api", number: 88, head: "fix/rate-limits", headSHA: tip, state: .merged)
        let model = try await launchedOffline()
        let before = model.localWork
        XCTAssertEqual(before.items.map(\.kind), [.neverPushed(1)])

        await sync(model)
        XCTAssertEqual(reasons(model), ["fix/rate-limits": .mergedInPullRequest(88)])
        XCTAssertEqual(model.localWork, before)
        XCTAssertEqual(model.goneBranches, [api.path: []])

        try world.git(["switch", "-q", "fix/rate-limits"], in: api)
        await model.loadLive()
        XCTAssertEqual(model.localWork, before)
        XCTAssertEqual(model.backToMainPlan?.ready.map(\.unpushedCommits), [1])
    }

    func testARenewedAnswerWithTheSamePullRequestsReadsNothingAgain() async throws {
        try makeSquashedBranch("feature/login-form", number: 98)
        try push("feature/login-form")
        try world.git(["push", "-q", "origin", "--delete", "feature/login-form"], in: api)
        try world.git(["switch", "-q", "feature/login-form"], in: api)
        let model = try await launchedOffline()
        await sync(model)
        XCTAssertEqual(reasons(model), ["feature/login-form": .checkedOut])
        let before = model.branchChecks
        let asked = world.pullRequestLookups
        XCTAssertGreaterThan(asked, 0)

        try world.git(["switch", "-q", "main"], in: api)
        await model.loadLive()
        let trace = try GitTrace(in: world.root)
        await model.askAboutBranches(now: Date().addingTimeInterval(BranchCheck.mergedAfter * 2))
        XCTAssertEqual(world.pullRequestLookups, asked + 1)
        XCTAssertNotEqual(model.branchChecks, before, "the answer's own date is renewed")
        XCTAssertEqual(try trace.commands().map(\.arguments), [])
    }

    func testARefreshWhereNothingChangedReadsNoBranchAgain() async throws {
        for index in 1...5 { try makeBranch("spike/cache-\(index)", files: ["cache-\(index).txt", "more-\(index).txt"]) }
        for index in 1...5 { try push("spike/cache-\(index)") }
        let model = try await launchedOffline()
        await sync(model)
        let before = model.cleanUpItems
        let trace = try GitTrace(in: world.root)
        await model.loadLive()
        XCTAssertEqual(model.cleanUpItems, before)
        XCTAssertEqual(try trace.count(of: "reflog"), 0)
        XCTAssertEqual(try trace.count(of: "rev-list"), 0)
        XCTAssertEqual(try trace.count(of: "cherry"), 0)
    }
}
