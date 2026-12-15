import XCTest
@testable import RepoSync

@MainActor
private final class FakeSettings: OnboardingSettings {
    var sources = RepoSources(orgs: [], other: nil)
    var hasSources: Bool { !sources.orgs.isEmpty || sources.other != nil }
    var defaultFolder = "/Users/someone/Code"
    var exclusions: Set<String> = []
    var knownPaths: Set<String>?
    var setup: SetupReport?
    var memberships: Memberships?
    var githubLogin: String?
    var notOrganizations: Set<String> = []
    var whatsNewShown = false
    var localRepos: [RepoRef] = []
    var plans: [String: MovePlan] = [:]
    // Owners whose plan takes a while, so a test can act while it's worked out.
    var slowPlans: Set<String> = []
    var syncRequests = 0
    var unexcluded: [String] = []
    var inMissingFolders: Set<String> = []
    var folderChanges: [String] = []
    var left: [MovePlan] = []
    var moved: [MovePlan] = []
    // Owners whose plan was asked for, and those whose plan came back, in order.
    var planRequests: [String] = []
    var planReturns: [String] = []

    func exclude(path: String) { exclusions.insert(path) }

    func noteNotOrganization(_ owner: String) { notOrganizations.insert(owner.lowercased()) }

    func namesInMissingFolders() -> Set<String> { inMissingFolders }

    var inUnreadableFolders: Set<String> = []

    func namesInUnreadableFolders() -> Set<String> { inUnreadableFolders }

    func unexclude(path: String) {
        unexcluded.append(path)
        exclusions.remove(path)
        knownPaths?.remove(path)
    }

    func requestSync(clonesAfterStop: Bool) {
        syncRequests += 1
        syncsClonedAfterStop.append(clonesAfterStop)
    }

    var syncsClonedAfterStop: [Bool] = []

    var heldCloneOwners: [String] = []
    var released: [Set<String>] = []
    // How many syncs were asked for when the hold was released, so a test can tell the sync came after.
    var syncRequestsAtRelease: Int?

    func releaseCloneHold(owners: Set<String>) {
        released.append(owners)
        heldCloneOwners.removeAll { owners.contains($0.lowercased()) }
        syncRequestsAtRelease = syncRequests
    }

    func scanRepos() async -> [RepoRef] { localRepos }

    func scanRepos(adding folders: [String]) async -> [RepoRef] { localRepos }

    func movePlan(for owner: String, to folder: String) async -> MovePlan {
        planRequests.append(owner.lowercased())
        // A slow plan lasts until its task is cancelled.
        if slowPlans.contains(owner.lowercased()) { try? await Task.sleep(nanoseconds: 300_000_000_000) }
        planReturns.append(owner.lowercased())
        return plans[owner.lowercased()] ?? MovePlan(org: owner, from: [], to: folder, moving: [], staying: [])
    }

    func setFolder(of owner: String, to folder: String) {
        folderChanges.append("\(owner) → \(folder)")
        sources = RepoSources(
            orgs: sources.orgs.map { org in
                var changed = org
                if org.id == owner.lowercased() { changed.folderPath = folder }
                return changed
            },
            other: sources.other
        )
    }

    func leave(_ plan: MovePlan) { left.append(plan) }

    func move(_ plan: MovePlan) -> Task<Void, Never>? {
        moved.append(plan)
        return Task {}
    }
}

// Orgs load in parallel, so requests arrive from several threads at once.
private final class FixtureTransport {
    private let lock = NSLock()
    private var responses: [String: (status: Int, body: Data, headers: [String: String]?)] = [:]
    private var recorded: [String] = []

    var requests: [String] { lock.withLock { recorded } }

    func respond(_ url: String, status: Int, headers: [String: String]? = nil) {
        lock.withLock { responses[url] = (status, Data("{}".utf8), headers) }
    }

    func respond(_ url: String, body: String, headers: [String: String]? = nil) {
        lock.withLock { responses[url] = (200, Data(body.utf8), headers) }
    }

    var transport: HTTPTransport {
        { [self] request in
            let key = request.url?.absoluteString ?? ""
            let response = lock.withLock {
                recorded.append(key)
                return responses[key]
            }
            guard let response else { throw URLError(.notConnectedToInternet) }
            return (response.body, HTTPURLResponse(url: request.url!, statusCode: response.status, httpVersion: nil, headerFields: response.headers)!)
        }
    }
}

@MainActor
final class OnboardingModelTests: XCTestCase {
    private let membershipsURL = "https://api.github.com/user/memberships/orgs?state=active&per_page=100"

    private var directory: URL!
    private var settings: FakeSettings!

    private var code: String { directory.appendingPathComponent("Code").path }
    private var infra: String { directory.appendingPathComponent("Code/infra").path }

    override func setUp() {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("OnboardingModelTests-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        directory = directory.resolvingSymlinksInPath()
        settings = FakeSettings()
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
    }

    private func makeModel(
        start: OnboardingStep = .welcome,
        checkSetup: @escaping () async -> SetupReport = { .ready },
        requestGitInstall: @escaping () -> Void = {},
        sleep: @escaping (Int) async -> Void = { _ in try? await Task.sleep(nanoseconds: 60_000_000_000) }
    ) -> OnboardingModel {
        OnboardingModel(
            settings: settings,
            start: start,
            checkSetup: checkSetup,
            requestGitInstall: requestGitInstall,
            makeClient: { nil },
            sleep: sleep,
            homeDirectory: directory
        )
    }

    private func makeNetworkedModel(
        start: OnboardingStep, http: FixtureTransport, token: String? = "gho_from_gh", checkSetup: SetupReport = .ready, choosing: [String]? = nil
    ) -> OnboardingModel {
        let transport = http.transport
        return OnboardingModel(
            settings: settings,
            start: start,
            choosing: choosing,
            checkSetup: { checkSetup },
            requestGitInstall: {},
            makeClient: { token.map { GitHubClient(token: $0, transport: transport) } },
            sleep: { _ in try? await Task.sleep(nanoseconds: 60_000_000_000) },
            homeDirectory: directory
        )
    }

    private func reposURL(_ org: String) -> String {
        "https://api.github.com/orgs/\(org)/repos?per_page=100&type=all"
    }

    private func membershipsBody(_ orgs: [String]) -> String {
        "[" + orgs.enumerated().map { #"{"state":"active","organization":{"login":"\#($0.element)","id":\#($0.offset + 10)}}"# }.joined(separator: ",") + "]"
    }

    private func reposBody(_ org: String, _ names: [String], archived: Set<String> = []) -> String {
        "[" + names.map { name in
            #"{"name":"\#(name)","clone_url":"https://github.com/\#(org)/\#(name).git","size":1000,"archived":\#(archived.contains(name)),"owner":{"login":"\#(org)"}}"#
        }.joined(separator: ",") + "]"
    }

    private func repo(_ name: String, owner: String = "test-org", sizeKB: Int = 1000, archived: Bool = false) -> GitHubRepo {
        GitHubRepo(name: name, cloneURL: URL(string: "https://github.com/\(owner)/\(name).git")!, sizeKB: sizeKB, archived: archived, owner: owner)
    }

    private func org(_ id: String, in model: OnboardingModel) throws -> OrgRepos {
        try XCTUnwrap(model.orgRepos.first { $0.id == id })
    }

    // MARK: Launch rule

    func testInitialStepForNewUser() {
        XCTAssertEqual(OnboardingModel.initialStep(folderConfigured: false, setupReady: false), .welcome)
        XCTAssertEqual(OnboardingModel.initialStep(folderConfigured: false, setupReady: true), .welcome)
    }

    func testInitialStepForExistingUserWhoseChecklistFails() {
        XCTAssertEqual(OnboardingModel.initialStep(folderConfigured: true, setupReady: false), .checklist)
    }

    func testInitialStepWhenSetUp() {
        XCTAssertNil(OnboardingModel.initialStep(folderConfigured: true, setupReady: true))
    }

    func testChooseReposWhileTheChecklistFailsStartsAtTheChecklist() {
        XCTAssertEqual(OnboardingModel.resolvedStart(.repos, setupReady: false, folderConfigured: true), .checklist)
        XCTAssertEqual(OnboardingModel.resolvedStart(.repos, setupReady: true, folderConfigured: true), .repos)
        XCTAssertEqual(OnboardingModel.resolvedStart(.checklist, setupReady: true, folderConfigured: true), .checklist)
        XCTAssertEqual(OnboardingModel.resolvedStart(.whatsNew, setupReady: true, folderConfigured: true), .whatsNew)
    }

    func testChooseReposWithoutAFolderStartsAtFolder() {
        XCTAssertEqual(OnboardingModel.resolvedStart(.repos, setupReady: true, folderConfigured: false), .folder)
        XCTAssertEqual(OnboardingModel.resolvedStart(.repos, setupReady: false, folderConfigured: false), .checklist)
    }

    func testEachWayInShowsItsOwnSteps() {
        XCTAssertEqual(makeModel().flow.steps, [.welcome, .checklist, .folder, .repos, .cloning, .done])
        XCTAssertEqual(makeModel(start: .whatsNew).flow.steps, [.whatsNew, .move, .repos, .cloning, .done])
        settings.sources = RepoSources(orgs: [OrgFolder(owner: "eng", folderPath: code, enabled: true)], other: nil)
        XCTAssertEqual(makeModel(start: .checklist).flow.steps, [.checklist, .repos, .cloning, .done])
    }

    // MARK: Navigation

    func testNextFromWelcomeGoesToTheChecklist() {
        let model = makeModel()
        model.next()
        XCTAssertEqual(model.step, .checklist)
        model.close()
    }

    func testBackReturnsToThePreviousStepAndNotBeforeTheFirst() {
        settings.setup = .ready
        let http = FixtureTransport()
        http.respond(membershipsURL, body: membershipsBody(["eng"]))
        let model = makeNetworkedModel(start: .checklist, http: http)
        XCTAssertFalse(model.canGoBack)
        model.back()
        XCTAssertEqual(model.step, .checklist)

        model.next()
        XCTAssertEqual(model.step, .folder)
        XCTAssertTrue(model.canGoBack)
        model.back()
        XCTAssertEqual(model.step, .checklist)
        model.close()
    }

    func testAnExistingInstallGoesFromTheChecklistToChoosingRepos() {
        settings.setup = .ready
        settings.sources = RepoSources(orgs: [], other: OtherRepos(enabled: true, folderPath: code))
        let model = makeModel(start: .checklist)

        model.next()

        XCTAssertEqual(model.step, .repos)
        model.close()
    }

    // MARK: New installs

    private func newInstallModel(_ orgs: [String], http: FixtureTransport = FixtureTransport()) async -> OnboardingModel {
        http.respond(membershipsURL, body: membershipsBody(orgs))
        let model = makeNetworkedModel(start: .folder, http: http)
        model.begin()
        await waitUntil("model.orgsState != .loading") { model.orgsState != .loading }
        return model
    }

    func testANewInstallInSeveralOrgsStartsWithNothingTickedOnCodeAndCantContinueUntilARowIs() async {
        let model = await newInstallModel(["web", "eng", "data"])

        XCTAssertEqual(model.orgsState, .loaded)
        XCTAssertEqual(model.draft.orgs.map(\.owner), ["data", "eng", "web"])
        XCTAssertEqual(model.draft.orgs.map(\.enabled), [false, false, false])
        XCTAssertEqual(Set(model.draft.orgs.map(\.folderPath)), [code])
        XCTAssertEqual(model.draft.other, OtherRepos(enabled: false, folderPath: code))
        XCTAssertFalse(model.canContinueFolder)
        XCTAssertEqual(model.folderHint, "Turn on at least one to continue.")
        model.confirmFolder()
        XCTAssertEqual(model.step, .folder)

        model.setOtherRepos(enabled: true, folder: code)
        XCTAssertTrue(model.canContinueFolder)
        XCTAssertNil(model.folderHint)
        model.setOtherRepos(enabled: false, folder: code)
        XCTAssertEqual(model.folderHint, "Turn on at least one to continue.")
        model.setTicked("eng", true)
        XCTAssertTrue(model.canContinueFolder)
        XCTAssertNil(model.folderHint)
        model.setTicked("eng", false)
        XCTAssertEqual(model.folderHint, "Turn on at least one to continue.")
        model.close()
    }

    func testANewInstallInOneOrgStartsWithItTicked() async {
        let model = await newInstallModel(["eng"])

        XCTAssertEqual(model.draft.orgs, [OrgFolder(owner: "eng", folderPath: code, enabled: true)])
        XCTAssertTrue(model.canContinueFolder)
        XCTAssertNil(model.folderHint)
        model.close()
    }

    func testConfirmingCreatesTheTickedFoldersAndSavesNothingUntilReposAreChosen() async throws {
        let model = await newInstallModel(["eng", "web"])
        model.setTicked("eng", true)
        model.setTicked("web", true)
        model.setFolder(infra, for: "web")

        model.confirmFolder()

        XCTAssertEqual(model.step, .repos)
        var isDirectory: ObjCBool = false
        XCTAssertTrue(FileManager.default.fileExists(atPath: infra, isDirectory: &isDirectory))
        XCTAssertTrue(isDirectory.boolValue)
        XCTAssertEqual(settings.sources, RepoSources(orgs: [], other: nil))
        model.close()
    }

    func testANewInstallThatChoseAmongSeveralOrgsNeverSeesWhatsNew() async {
        let model = await newInstallModel(["eng", "web"])
        model.setTicked("eng", true)
        XCTAssertFalse(settings.whatsNewShown)

        model.confirmFolder()

        XCTAssertTrue(settings.whatsNewShown)
        XCTAssertFalse(WhatsNew.shouldShow(shown: settings.whatsNewShown, hasSources: true, memberships: ["eng", "web"]))
        model.close()
    }

    func testANewInstallInOneOrgSeesWhatsNewOnceItJoinsASecond() async {
        let model = await newInstallModel(["eng"])

        model.confirmFolder()

        XCTAssertEqual(model.step, .repos)
        XCTAssertFalse(settings.whatsNewShown)
        XCTAssertFalse(WhatsNew.shouldShow(shown: settings.whatsNewShown, hasSources: true, memberships: ["eng"]))
        XCTAssertTrue(WhatsNew.shouldShow(shown: settings.whatsNewShown, hasSources: true, memberships: ["eng", "web"]))
        model.close()
    }

    func testInNoOrganizationsOtherReposAreSavedAndNothingIsCloned() async {
        let model = await newInstallModel([])
        XCTAssertEqual(model.draft.other, OtherRepos(enabled: true, folderPath: code))

        model.confirmFolder()
        XCTAssertEqual(model.orgRepos, [])
        model.finishRepos()

        XCTAssertEqual(model.step, .done)
        XCTAssertEqual(settings.sources, RepoSources(orgs: [], other: OtherRepos(enabled: true, folderPath: code)))
        XCTAssertEqual(settings.syncRequests, 0)
    }

    // MARK: Choose repos

    private func chooseReposModel(ticking orgs: [String], http: FixtureTransport, folders: [String: String] = [:]) async -> OnboardingModel {
        let model = await newInstallModel(["data", "eng", "web"], http: http)
        for org in orgs { model.setTicked(org, true) }
        for (org, folder) in folders { model.setFolder(folder, for: org) }
        model.confirmFolder()
        await waitUntil("every org to list its repos") { !model.orgRepos.isEmpty && !model.orgRepos.contains { $0.state == .loading } }
        return model
    }

    private func stubThreeOrgs(_ http: FixtureTransport, failing: String? = nil) {
        if failing != "data" { http.respond(reposURL("data"), body: reposBody("data", ["etl", "warehouse"])) }
        if failing != "eng" { http.respond(reposURL("eng"), body: reposBody("eng", ["api", "docs", "old"], archived: ["old"])) }
        if failing != "web" { http.respond(reposURL("web"), body: reposBody("web", ["site", "cms"])) }
    }

    func testEveryTickedOrgIsListedInOrderCollapsedWithEverythingTicked() async throws {
        let http = FixtureTransport()
        stubThreeOrgs(http)

        let model = await chooseReposModel(ticking: ["data", "eng", "web"], http: http)

        XCTAssertEqual(model.orgRepos.map(\.org), ["data", "eng", "web"])
        XCTAssertEqual(model.orgRepos.map(\.expanded), [false, false, false])
        XCTAssertEqual(model.orgRepos.map(\.selection), [.all, .all, .all])
        XCTAssertEqual(try org("eng", in: model).choices.map(\.selected), [true, true, false])
        XCTAssertEqual(model.cloneCount, 6)
        XCTAssertTrue(model.canFinishRepos)
        model.close()
    }

    func testUntickingOneRepoMakesItsOrgMixedAndTickingTheOrgTicksEverySelectableRepo() async throws {
        let http = FixtureTransport()
        stubThreeOrgs(http)
        let model = await chooseReposModel(ticking: ["data", "eng", "web"], http: http)

        model.setSelected(false, repo: "api", in: "eng")
        XCTAssertEqual(try org("eng", in: model).selection, .some)
        model.toggleOrg("eng")
        XCTAssertEqual(try org("eng", in: model).selection, .all)
        XCTAssertEqual(try org("eng", in: model).choices.map(\.selected), [true, true, false])
        model.toggleOrg("eng")
        XCTAssertEqual(try org("eng", in: model).selection, .none)

        model.setExpanded("web", true)
        XCTAssertEqual(model.orgRepos.map(\.expanded), [false, false, true])
        model.selectNone()
        XCTAssertEqual(model.cloneCount, 0)
        model.selectAll()
        XCTAssertEqual(model.cloneCount, 6)
        model.close()
    }

    func testOneOrgFailingToLoadLeavesTheOthersUsableAndCanBeTriedAgain() async throws {
        let http = FixtureTransport()
        stubThreeOrgs(http, failing: "data")
        let model = await chooseReposModel(ticking: ["data", "eng", "web"], http: http)

        XCTAssertEqual(try org("data", in: model).state, .failed(OnboardingModel.reposUnreachable))
        XCTAssertEqual(try org("eng", in: model).state, .loaded)
        XCTAssertEqual(try org("web", in: model).state, .loaded)
        XCTAssertEqual(model.cloneCount, 4)
        XCTAssertTrue(model.canFinishRepos)

        http.respond(reposURL("data"), body: reposBody("data", ["etl"]))
        model.retry("data")
        await waitUntil("data to load") { (try? self.org("data", in: model).state) == .loaded }
        XCTAssertEqual(model.cloneCount, 5)
        model.close()
    }

    func testAnOrgWhoseReposDidntLoadIsSavedWithoutCloning() async throws {
        let http = FixtureTransport()
        stubThreeOrgs(http, failing: "data")
        let model = await chooseReposModel(ticking: ["data", "eng", "web"], http: http)

        XCTAssertEqual(model.notCloning, [])

        model.finishRepos()

        XCTAssertEqual(settings.sources.orgs, [
            OrgFolder(owner: "data", folderPath: code, enabled: true, clones: false),
            OrgFolder(owner: "eng", folderPath: code, enabled: true),
            OrgFolder(owner: "web", folderPath: code, enabled: true)
        ])
        XCTAssertEqual(model.step, .cloning)
        XCTAssertEqual(model.notCloning, ["data"])
        XCTAssertEqual(try org("data", in: model).clonesAlready, false)
    }

    func testAnOrgWhoseSingleSignOnHidesItsReposSaysSo() async throws {
        let http = FixtureTransport()
        stubThreeOrgs(http, failing: "data")
        // Documented shape (GitHub REST docs, "Personal access tokens and SAML SSO"), not captured.
        http.respond(reposURL("data"), status: 403, headers: ["X-GitHub-SSO": "required; url=https://github.com/orgs/data/sso?authorization_request=abc"])

        let model = await chooseReposModel(ticking: ["data", "eng"], http: http)

        XCTAssertEqual(try org("data", in: model).state, .ssoRequired(URL(string: "https://github.com/orgs/data/sso?authorization_request=abc")))
        model.close()
    }

    func testAnOrgHiddenFromTheMembershipListingGetsTheSingleSignOnNoteWhenItCantBeListed() async throws {
        let http = FixtureTransport()
        // Documented shape (GitHub REST docs, "Personal access tokens and SAML SSO"), not captured.
        http.respond(membershipsURL, body: membershipsBody(["eng"]), headers: ["X-GitHub-SSO": "partial-results; organizations=21955855"])
        http.respond("https://api.github.com/organizations/21955855", body: #"{"login":"data","id":21955855}"#)
        http.respond(reposURL("eng"), body: reposBody("eng", ["api"]))
        let model = makeNetworkedModel(start: .folder, http: http)
        model.begin()
        await waitUntil("model.orgsState != .loading") { model.orgsState != .loading }
        XCTAssertEqual(model.draft.orgs.map(\.owner), ["data", "eng"])
        XCTAssertEqual(model.memberships?.ssoHidden, ["data"])
        model.setTicked("data", true)
        model.setTicked("eng", true)

        model.confirmFolder()
        await waitUntil("every org to finish loading") { !model.orgRepos.contains { $0.state == .loading } }

        XCTAssertEqual(try org("data", in: model).state, .ssoRequired(nil))
        model.close()
    }

    func testWithOneTickedOrgItsRowStartsExpanded() async {
        let http = FixtureTransport()
        stubThreeOrgs(http)

        let model = await chooseReposModel(ticking: ["web"], http: http)

        XCTAssertEqual(model.orgRepos.map(\.org), ["web"])
        XCTAssertEqual(model.orgRepos.map(\.expanded), [true])
        model.close()
    }

    func testReposAlreadyInTheOrgsFolderAreMarkedAndNotCounted() async throws {
        settings.localRepos = [try localRepo("web", "site", in: infra)]
        let http = FixtureTransport()
        stubThreeOrgs(http)

        let model = await chooseReposModel(ticking: ["web"], http: http, folders: ["web": infra])

        XCTAssertEqual(try org("web", in: model).choices.map(\.repo.name), ["cms", "site"])
        XCTAssertEqual(try org("web", in: model).choices.map(\.alreadyHere), [false, true])
        XCTAssertEqual(model.cloneCount, 1)
        model.close()
    }

    private func localRepo(_ owner: String, _ name: String, in folder: String) throws -> RepoRef {
        try FileManager.default.createDirectory(atPath: folder + "/" + name, withIntermediateDirectories: true)
        return RepoRef(name: name, url: URL(fileURLWithPath: folder + "/" + name), owner: owner, folder: folder)
    }

    private func settingsModel(_ sources: RepoSources, http: FixtureTransport, choosing: [String]? = nil) async -> OnboardingModel {
        settings.sources = sources
        let model = makeNetworkedModel(start: .repos, http: http, choosing: choosing)
        model.begin()
        await waitUntil("every org to list its repos") { !model.orgRepos.isEmpty && !model.orgRepos.contains { $0.state == .loading } }
        return model
    }

    func testUntickingARepoLeftInAnOlderFolderExcludesItWhereItIs() async throws {
        settings.localRepos = [try localRepo("web", "site", in: code)]
        let http = FixtureTransport()
        stubThreeOrgs(http)
        let model = await settingsModel(
            RepoSources(orgs: [OrgFolder(owner: "web", folderPath: infra, enabled: true, leftIn: [code])], other: nil), http: http
        )

        XCTAssertEqual(try org("web", in: model).choices.map(\.alreadyHere), [false, true])
        model.setSelected(false, repo: "site", in: "web")
        model.finishRepos()

        XCTAssertEqual(settings.exclusions, [code + "/site"])
    }

    func testARepoExcludedInAnOlderFolderStartsUntickedAndStaysExcludedThere() async throws {
        settings.localRepos = [try localRepo("web", "site", in: code)]
        settings.exclusions = [code + "/site"]
        let http = FixtureTransport()
        stubThreeOrgs(http)
        let model = await settingsModel(
            RepoSources(orgs: [OrgFolder(owner: "web", folderPath: infra, enabled: true, leftIn: [code])], other: nil), http: http
        )

        XCTAssertEqual(try org("web", in: model).choices.map(\.selected), [true, false])
        XCTAssertEqual(try org("web", in: model).choices.map(ChooseRepos.trailing), ["1 MB", "Won't sync"])
        model.finishRepos()

        XCTAssertEqual(settings.exclusions, [code + "/site"])
    }

    func testAnotherOrgsRepoWithTheSameNameIsntAlreadyHereAndSaysWhoseItIs() async throws {
        settings.localRepos = [try localRepo("data", "site", in: code)]
        let http = FixtureTransport()
        stubThreeOrgs(http)
        let model = await settingsModel(
            RepoSources(
                orgs: [OrgFolder(owner: "web", folderPath: code, enabled: true), OrgFolder(owner: "data", folderPath: code, enabled: true)],
                other: nil
            ),
            http: http, choosing: ["web"]
        )

        let web = try org("web", in: model)
        XCTAssertEqual(web.choices.map(\.repo.name), ["cms", "site"])
        XCTAssertEqual(web.choices.map(\.alreadyHere), [false, false])
        XCTAssertEqual(web.choices.map(\.isSelectable), [true, false])
        XCTAssertEqual(web.choices.map(\.selected), [true, false])
        XCTAssertEqual(web.choices.map(ChooseRepos.trailing), ["1 MB", "Name used by data"])
        XCTAssertEqual(web.hereCount, 0)
        XCTAssertEqual(ChooseRepos.summary(model.orgRepos), "1 of 1 ticked, about 1 MB")
        XCTAssertEqual(
            ChooseRepos.clashHelp(try XCTUnwrap(web.choices.last), folder: code),
            "\(code.abbreviatingHome)/site is a different repo with the same name. Give one of them its own folder in Settings."
        )
        model.finishRepos()

        XCTAssertEqual(settings.exclusions, [])
    }

    func testTryingTwoOrgsAgainQuicklyLoadsBoth() async throws {
        let http = FixtureTransport()
        stubThreeOrgs(http, failing: "data")
        let model = await chooseReposModel(ticking: ["data", "web"], http: http, folders: ["web": infra])
        http.respond(reposURL("web"), status: 500)
        model.retry("web")
        await waitUntil("web to fail as unreachable") { (try? self.org("web", in: model).state) == .failed(OnboardingModel.reposUnreachable) }
        stubThreeOrgs(http)

        model.retry("data")
        model.retry("web")
        await waitUntil("every org to load") { model.orgRepos.allSatisfy { $0.state == .loaded } }

        XCTAssertEqual(model.orgRepos.map(\.state), [.loaded, .loaded])
        model.close()
    }

    // An org you're not in can still have its repos chosen, which is how cloning comes back after Stop cloning.
    func testChooseReposListsEveryTickedOrgButYourOwnAccount() async throws {
        settings.memberships = Memberships(logins: ["eng"], ssoHidden: [])
        settings.githubLogin = "JDoe"
        let http = FixtureTransport()
        stubThreeOrgs(http)
        let model = await settingsModel(
            RepoSources(
                orgs: [
                    OrgFolder(owner: "eng", folderPath: code, enabled: true),
                    OrgFolder(owner: "web", folderPath: code, enabled: true, clones: false),
                    OrgFolder(owner: "jdoe", folderPath: code, enabled: true, clones: false),
                    OrgFolder(owner: "data", folderPath: code, enabled: false)
                ],
                other: nil
            ),
            http: http
        )

        XCTAssertEqual(model.orgRepos.map(\.org), ["eng", "web"])
        model.close()
    }

    // A user account typed into an older version's list answers 404, so it's left out here and its Settings row says why.
    func testAnOwnerGitHubHasNoOrganizationForIsLeftOutOfChooseRepos() async throws {
        let http = FixtureTransport()
        stubThreeOrgs(http)
        http.respond(reposURL("pat"), status: 404)
        settings.notOrganizations = ["sam"]
        let model = await settingsModel(
            RepoSources(
                orgs: ["eng", "pat", "sam"].map { OrgFolder(owner: $0, folderPath: code, enabled: true, clones: false) }, other: nil
            ),
            http: http
        )

        XCTAssertEqual(model.orgRepos.map(\.org), ["eng"])
        XCTAssertEqual(settings.notOrganizations, ["pat", "sam"])
        XCTAssertFalse(http.requests.contains(reposURL("sam")))
        model.finishRepos()
        XCTAssertEqual(settings.sources.orgs.map(\.clones), [true, false, false])
        XCTAssertEqual(model.notCloning, [])
    }

    // With nothing left to choose, the step says why rather than that nothing is ticked.
    func testChooseReposWithOnlyANonOrganizationTickedSaysSo() async throws {
        let http = FixtureTransport()
        http.respond(reposURL("pat"), status: 404)
        settings.sources = RepoSources(orgs: [OrgFolder(owner: "pat", folderPath: code, enabled: true, clones: false)], other: nil)
        let model = makeNetworkedModel(start: .repos, http: http)
        model.begin()
        await waitUntil("model.orgRepos.isEmpty && !model.leftOut.isEmpty") { model.orgRepos.isEmpty && !model.leftOut.isEmpty }

        XCTAssertEqual(model.leftOut, ["pat"])
        XCTAssertEqual(
            ChooseRepos.emptyText(noOrganizations: false, leftOut: model.leftOut, inSettings: true),
            "GitHub has no organization named pat, so there's nothing to choose."
        )
        XCTAssertEqual(
            ChooseRepos.emptyText(noOrganizations: false, leftOut: ["pat", "sam"], inSettings: true),
            "GitHub has no organizations named pat and sam, so there's nothing to choose."
        )
        XCTAssertEqual(ChooseRepos.emptyText(noOrganizations: false, leftOut: [], inSettings: true), ChooseRepos.nothingTicked(inSettings: true))
        model.close()
    }

    // Your own account is never named as an organization GitHub doesn't have.
    func testYourOwnAccountIsNotNamedWhenChooseReposIsEmpty() async throws {
        settings.githubLogin = "JDoe"
        settings.sources = RepoSources(orgs: [OrgFolder(owner: "jdoe", folderPath: code, enabled: true, clones: false)], other: nil)
        let model = makeNetworkedModel(start: .repos, http: FixtureTransport())
        model.begin()

        XCTAssertEqual(model.orgRepos, [])
        XCTAssertEqual(model.leftOut, [])
        model.close()
    }

    // Ticking a repo deleted where the org left it clones it, so the deletion is forgotten.
    func testTickingARepoDeletedFromALeftFolderForgetsTheDeletion() async throws {
        settings.knownPaths = [code + "/site"]
        let http = FixtureTransport()
        stubThreeOrgs(http)
        let model = await settingsModel(
            RepoSources(orgs: [OrgFolder(owner: "web", folderPath: infra, enabled: true, clones: false, leftIn: [code])], other: nil), http: http
        )
        XCTAssertEqual(try org("web", in: model).choices.map(\.selected), [true, false])
        XCTAssertEqual(model.cloneCount, 1)

        model.setSelected(true, repo: "site", in: "web")
        model.finishRepos()

        XCTAssertEqual(settings.unexcluded, [infra + "/site"])
    }

    func testTheOrgCheckboxDoesNothingWhenNothingWouldClone() async throws {
        let model = try await everythingHereModel()
        let before = model.orgRepos

        model.toggleOrg("web")
        model.toggleOrg("web")

        XCTAssertEqual(model.orgRepos, before)
        model.finishRepos()
        XCTAssertEqual(settings.exclusions, [])
    }

    private func everythingHereModel() async throws -> OnboardingModel {
        settings.localRepos = try ["site", "cms"].map { try localRepo("web", $0, in: code) }
        settings.sources = RepoSources(orgs: [OrgFolder(owner: "web", folderPath: code, enabled: true)], other: nil)
        let http = FixtureTransport()
        stubThreeOrgs(http)
        let model = makeNetworkedModel(start: .repos, http: http)
        model.begin()
        await waitUntil("every org to list its repos") { !model.orgRepos.isEmpty && !model.orgRepos.contains { $0.state == .loading } }
        return model
    }

    func testUntickAllFromSettingsWithEverythingHereExcludesNothing() async throws {
        let model = try await everythingHereModel()

        model.selectNone()
        XCTAssertEqual(ChooseRepos.summary(model.orgRepos), "All 2 repos are already here")
        model.finishRepos()

        XCTAssertEqual(settings.exclusions, [])
        XCTAssertEqual(model.step, .done)
    }

    func testUntickingOneRepoThatsHereIsCountedAndExcluded() async throws {
        let model = try await everythingHereModel()

        model.setSelected(false, repo: "site", in: "web")
        XCTAssertEqual(ChooseRepos.summary(model.orgRepos), "All 2 repos are already here, 1 won't sync")
        XCTAssertEqual(try org("web", in: model).choices.map(ChooseRepos.trailing), ["Already here", "Won't sync"])
        model.finishRepos()

        XCTAssertEqual(settings.exclusions, [code + "/site"])
    }

    func testFinishingExcludesUntickedReposInTheirOwnOrgsFolderAndEveryOrgClones() async throws {
        let http = FixtureTransport()
        stubThreeOrgs(http)
        let model = await chooseReposModel(ticking: ["data", "eng", "web"], http: http, folders: ["web": infra])
        model.setSelected(false, repo: "docs", in: "eng")
        model.setSelected(false, repo: "cms", in: "web")

        model.finishRepos()

        XCTAssertEqual(settings.exclusions, [code + "/docs", infra + "/cms"])
        XCTAssertEqual(settings.sources, RepoSources(
            orgs: [
                OrgFolder(owner: "data", folderPath: code, enabled: true),
                OrgFolder(owner: "eng", folderPath: code, enabled: true),
                OrgFolder(owner: "web", folderPath: infra, enabled: true)
            ],
            other: nil
        ))
        XCTAssertEqual(settings.syncRequests, 1)
        XCTAssertEqual(settings.syncsClonedAfterStop, [true], "Clone N asks for its clones even right after a Stop")
        XCTAssertEqual(model.step, .cloning)
    }

    func testFinishingWithNothingToCloneSkipsTheCloningStep() async throws {
        try FileManager.default.createDirectory(atPath: code + "/site", withIntermediateDirectories: true)
        let http = FixtureTransport()
        stubThreeOrgs(http)
        let model = await chooseReposModel(ticking: ["web"], http: http)
        model.setSelected(false, repo: "cms", in: "web")

        XCTAssertEqual(model.dotSteps, [.folder, .repos, .cloning, .done])
        model.selectAll()
        model.selectNone()
        XCTAssertEqual(model.dotSteps, [.folder, .repos, .cloning, .done])

        model.finishRepos()

        XCTAssertEqual(model.step, .done)
        XCTAssertEqual(settings.syncRequests, 1)
        XCTAssertEqual(model.dotSteps, [.folder, .repos, .done])
    }

    func testChoosingReposAgainOffersEveryTickedOrgAndIncludesReselectedRepos() async throws {
        settings.sources = RepoSources(
            orgs: [
                OrgFolder(owner: "eng", folderPath: code, enabled: true, clones: false),
                OrgFolder(owner: "web", folderPath: infra, enabled: true),
                OrgFolder(owner: "data", folderPath: code, enabled: false)
            ],
            other: nil
        )
        settings.exclusions = [code + "/was-excluded", infra + "/other-repo"]
        settings.knownPaths = [code + "/was-deleted", code + "/here"]
        settings.localRepos = [try localRepo("eng", "here", in: code)]
        let http = FixtureTransport()
        http.respond(reposURL("eng"), body: reposBody("eng", ["was-excluded", "was-deleted", "here"]))
        http.respond(reposURL("web"), body: reposBody("web", ["site"]))
        let model = makeNetworkedModel(start: .repos, http: http)

        model.begin()
        await waitUntil("every org to finish loading") { !model.orgRepos.contains { $0.state == .loading } }
        XCTAssertEqual(model.orgRepos.map(\.org), ["eng", "web"])
        XCTAssertEqual(try org("eng", in: model).choices.map(\.repo.name), ["here", "was-deleted", "was-excluded"])
        XCTAssertEqual(try org("eng", in: model).choices.map(\.selected), [true, false, false])
        model.selectAll()
        model.finishRepos()

        XCTAssertEqual(settings.exclusions, [infra + "/other-repo"])
        XCTAssertEqual(settings.knownPaths, [code + "/here"])
        XCTAssertEqual(settings.sources.orgs.map(\.clones), [true, true, true])
        XCTAssertEqual(settings.sources.orgs.map(\.enabled), [true, true, false])
    }

    // MARK: Choosing one org's repos from Settings

    private func settingsWithANewlyTickedOrg() {
        settings.sources = RepoSources(
            orgs: [
                OrgFolder(owner: "eng", folderPath: code, enabled: true),
                OrgFolder(owner: "data", folderPath: code, enabled: true, clones: false),
                OrgFolder(owner: "web", folderPath: infra, enabled: true, clones: false)
            ],
            other: nil
        )
    }

    func testChoosingOneOrgsReposFromSettingsShowsOnlyThatOrgAndStartsItCloningWhenFinished() async throws {
        settingsWithANewlyTickedOrg()
        let http = FixtureTransport()
        stubThreeOrgs(http)
        let model = makeNetworkedModel(start: .repos, http: http, choosing: ["Web"])

        model.begin()
        await waitUntil("every org to finish loading") { !model.orgRepos.contains { $0.state == .loading } }
        XCTAssertNil(model.dotSteps)
        XCTAssertEqual(model.orgRepos.map(\.org), ["web"])
        XCTAssertEqual(model.orgRepos.map(\.expanded), [true])
        XCTAssertEqual(settings.sources.orgs.map(\.clones), [true, false, false])
        model.setSelected(false, repo: "cms", in: "web")
        model.finishRepos()

        XCTAssertEqual(settings.sources.orgs.map(\.clones), [true, false, true])
        XCTAssertEqual(settings.exclusions, [infra + "/cms"])
        XCTAssertEqual(settings.syncRequests, 1)
        XCTAssertEqual(model.step, .cloning)
        XCTAssertFalse(http.requests.contains(reposURL("eng")))
        XCTAssertFalse(http.requests.contains(reposURL("data")))
    }

    func testClosingTheWindowBeforeFinishingLeavesTheOrgSyncingWithoutCloning() async {
        settingsWithANewlyTickedOrg()
        let http = FixtureTransport()
        stubThreeOrgs(http)
        let model = makeNetworkedModel(start: .repos, http: http, choosing: ["web"])

        model.begin()
        await waitUntil("every org to finish loading") { !model.orgRepos.contains { $0.state == .loading } }
        model.windowClosed()

        XCTAssertEqual(settings.sources.orgs.map(\.clones), [true, false, false])
        XCTAssertEqual(settings.sources.orgs.map(\.enabled), [true, true, true])
        XCTAssertEqual(settings.exclusions, [])
        XCTAssertEqual(settings.syncRequests, 0)
    }

    func testAnOrgChosenFromSettingsWhoseReposDidntLoadStaysWithoutCloning() async {
        settingsWithANewlyTickedOrg()
        let http = FixtureTransport()
        stubThreeOrgs(http, failing: "web")
        let model = makeNetworkedModel(start: .repos, http: http, choosing: ["web"])

        model.begin()
        await waitUntil("every org to finish loading") { !model.orgRepos.contains { $0.state == .loading } }
        model.finishRepos()

        XCTAssertEqual(settings.sources.orgs.map(\.clones), [true, false, false])
        XCTAssertEqual(model.step, .done)
        XCTAssertEqual(model.notCloning, ["web"])
        XCTAssertNil(model.dotSteps)
    }

    func testAnOrgThatClonesAlreadyKeepsCloningWhenItsReposDontLoadAndIsntCalledOut() async throws {
        settingsWithANewlyTickedOrg()
        let http = FixtureTransport()
        stubThreeOrgs(http, failing: "eng")
        let model = makeNetworkedModel(start: .repos, http: http)

        model.begin()
        await waitUntil("every org to list its repos") { !model.orgRepos.isEmpty && !model.orgRepos.contains { $0.state == .loading } }
        XCTAssertEqual(try org("eng", in: model).clonesAlready, true)
        XCTAssertEqual(try org("web", in: model).clonesAlready, false)
        model.finishRepos()

        XCTAssertEqual(settings.sources.orgs.map(\.clones), [true, true, true])
        XCTAssertEqual(model.notCloning, [])
        model.close()
    }

    // MARK: Cloning held after a lost state file

    private var twoCloningOrgs: RepoSources {
        RepoSources(
            orgs: [OrgFolder(owner: "eng", folderPath: code, enabled: true), OrgFolder(owner: "web", folderPath: infra, enabled: true)], other: nil
        )
    }

    func testFinishingReleasesTheShownOrgsBeforeTheSync() async throws {
        let http = FixtureTransport()
        stubThreeOrgs(http)
        settings.heldCloneOwners = ["eng", "web"]
        let model = await settingsModel(twoCloningOrgs, http: http, choosing: ["eng", "web"])

        model.finishRepos()

        XCTAssertEqual(settings.released, [["eng", "web"]])
        XCTAssertEqual(settings.syncRequestsAtRelease, 0)
        XCTAssertEqual(settings.syncRequests, 1)
        XCTAssertEqual(model.stillHeld, [])
    }

    func testAnOrgWhoseReposDidntLoadStaysHeldAndTheDoneStepSaysSo() async throws {
        let http = FixtureTransport()
        stubThreeOrgs(http, failing: "eng")
        settings.heldCloneOwners = ["eng", "web"]
        let model = await settingsModel(twoCloningOrgs, http: http, choosing: ["eng", "web"])

        model.finishRepos()

        XCTAssertEqual(settings.released, [["web"]])
        XCTAssertEqual(model.stillHeld, ["eng"])
        // web was held too, so nothing of its was ticked and nothing clones.
        XCTAssertEqual(model.step, .done)
        XCTAssertEqual(ChooseRepos.stillHeldNote(model.stillHeld), "eng still isn't cloning new repos until its repos load in Choose repos.")
    }

    func testChoosingOnlyANewlyTickedOrgsReposReleasesOnlyThatOrg() async throws {
        settingsWithANewlyTickedOrg()
        settings.heldCloneOwners = ["eng"]
        let http = FixtureTransport()
        stubThreeOrgs(http)
        let model = makeNetworkedModel(start: .repos, http: http, choosing: ["web"])
        model.begin()
        await waitUntil("every org to finish loading") { !model.orgRepos.contains { $0.state == .loading } }

        model.finishRepos()

        XCTAssertEqual(settings.released, [["web"]])
        XCTAssertEqual(model.stillHeld, ["eng"])
    }

    func testStillHeldOrgsAreNamed() {
        XCTAssertNil(ChooseRepos.stillHeldNote([]))
        XCTAssertEqual(
            ChooseRepos.stillHeldNote(["acme-web", "acme-data"]),
            "acme-web and acme-data still aren't cloning new repos until their repos load in Choose repos."
        )
    }

    // A held org's repo that isn't here and that nothing recorded may be one the person deleted, so it waits to be ticked.
    func testInAHeldOrgReposNothingRecordedStartUnticked() {
        let disk = ChoiceDisk(here: [RepoName.key("api"): code + "/api"], takenBy: [:], inTheWay: [])
        let repos = [repo("api"), repo("gone"), repo("new-tool"), repo("old", archived: true)]

        let held = OnboardingModel.choices(for: repos, folder: code, disk: disk, excluded: [], known: [code + "/api", code + "/gone"], held: true)
        let notHeld = OnboardingModel.choices(for: repos, folder: code, disk: disk, excluded: [], known: [code + "/api", code + "/gone"])

        XCTAssertEqual(held.map(\.selected), [true, false, false, false])
        XCTAssertEqual(held.map(\.inDoubt), [false, false, true, false])
        XCTAssertEqual(held.map(\.removedBefore), [false, true, false, false])
        XCTAssertEqual(notHeld.map(\.selected), [true, false, true, false])
        XCTAssertEqual(notHeld.map(\.inDoubt), [false, false, false, false])
    }

    func testAHeldChooseReposIntroSaysTickInBothFlows() {
        let disk = ChoiceDisk()
        let held = OnboardingModel.choices(for: [repo("new-tool")], folder: code, disk: disk, excluded: [], known: [], held: true)
        let notHeld = OnboardingModel.choices(for: [repo("new-tool")], folder: code, disk: disk, excluded: [], known: [])
        let heldOrg = OrgRepos(org: "web", folder: code, state: .loaded, choices: held, expanded: false)
        let otherOrg = OrgRepos(org: "eng", folder: code, state: .loaded, choices: notHeld, expanded: false)

        XCTAssertEqual(ChooseRepos.introText(newInstall: true, orgs: [otherOrg, heldOrg]), "Tick the repos you want to clone.")
        XCTAssertEqual(ChooseRepos.introText(newInstall: false, orgs: [heldOrg]), "Tick the repos you want to clone.")
        XCTAssertEqual(ChooseRepos.introText(newInstall: true, orgs: [otherOrg]), ChooseRepos.intro)
        XCTAssertEqual(ChooseRepos.introText(newInstall: false, orgs: [otherOrg]), ChooseRepos.introFromSettings)
    }

    func testAHeldOrgsChoicesLoadUnticked() async throws {
        settings.heldCloneOwners = ["web"]
        let http = FixtureTransport()
        stubThreeOrgs(http)
        let model = await settingsModel(twoCloningOrgs, http: http, choosing: ["eng", "web"])

        XCTAssertEqual(try org("web", in: model).choices.map(\.selected), [false, false])
        XCTAssertEqual(try org("web", in: model).choices.map(\.inDoubt), [true, true])
        XCTAssertEqual(try org("eng", in: model).choices.map(\.inDoubt), [false, false, false])
        model.close()
    }

    func testAHeldStepThatStartsUntickedContinuesUntilATickChanges() async throws {
        settings.heldCloneOwners = ["web"]
        let http = FixtureTransport()
        stubThreeOrgs(http)
        let model = await settingsModel(twoCloningOrgs, http: http, choosing: ["web"])
        XCTAssertEqual(model.cloneCount, 0)
        XCTAssertTrue(model.startsUnticked)
        XCTAssertEqual(ChooseRepos.buttonTitle(cloneCount: model.cloneCount, startsUnticked: model.startsUnticked), "Continue")

        let first = try XCTUnwrap(try org("web", in: model).choices.first?.repo.name)
        model.setSelected(true, repo: first, in: "web")
        XCTAssertFalse(model.startsUnticked)
        XCTAssertEqual(ChooseRepos.buttonTitle(cloneCount: model.cloneCount, startsUnticked: model.startsUnticked), "Clone 1 repo")

        model.setSelected(false, repo: first, in: "web")
        XCTAssertEqual(model.cloneCount, 0)
        XCTAssertFalse(model.startsUnticked)
        XCTAssertEqual(ChooseRepos.buttonTitle(cloneCount: model.cloneCount, startsUnticked: model.startsUnticked), "Continue without cloning")
        model.close()
    }

    func testFinishingWaitsWhileAnOrgIsStillLoading() {
        settings.sources = RepoSources(orgs: [OrgFolder(owner: "eng", folderPath: code, enabled: true)], other: nil)
        let model = makeModel(start: .repos)
        model.loadPreview(step: .repos)
        model.showPreview(orgRepos: [OrgRepos(org: "eng", folder: code, state: .loading, choices: [], expanded: true)])

        XCTAssertFalse(model.canFinishRepos)
        model.finishRepos()

        XCTAssertEqual(model.step, .repos)
        XCTAssertEqual(settings.syncRequests, 0)
    }

    func testRepoSizesReadLikeTheMockup() {
        XCTAssertEqual(RepoSize.text(kilobytes: 95_703), "98 MB")
        XCTAssertEqual(RepoSize.text(kilobytes: 2_050_782), "2.1 GB")
        XCTAssertEqual(RepoSize.text(kilobytes: 12), "12 KB")
        XCTAssertEqual(RepoSize.text(kilobytes: 0), "0 KB")
    }

    // MARK: Repo choices

    private func choices(
        _ repos: [GitHubRepo], here: [String] = [], takenBy: [String: String] = [:], excluded: [String] = [], known: [String]? = nil
    ) -> [RepoChoice] {
        let folder = "/f"
        let disk = ChoiceDisk(here: Dictionary(uniqueKeysWithValues: here.map { (RepoName.key($0), "/f/\($0)") }), takenBy: takenBy)
        return OnboardingModel.choices(
            for: repos, folder: folder, disk: disk, excluded: Set(excluded.map { "/f/\($0)" }), known: known.map { Set($0.map { "/f/\($0)" }) }
        )
    }

    func testArchivedStartUnselected() {
        let choices = choices([repo("old-thing", archived: true), repo("pricing")])
        XCTAssertEqual(choices.map(\.repo.name), ["old-thing", "pricing"])
        XCTAssertEqual(choices.map(\.selected), [false, true])
    }

    func testAlreadyHereStartsSelected() {
        let choices = choices([repo("pricing"), repo("legacy", archived: true)], here: ["pricing", "legacy"])
        XCTAssertEqual(choices.map(\.repo.name), ["legacy", "pricing"])
        XCTAssertEqual(choices.map(\.alreadyHere), [true, true])
        XCTAssertEqual(choices.map(\.selected), [true, true])
    }

    func testExcludedAndPreviouslyDeletedStartUnselected() {
        let choices = choices(
            [repo("excluded-here"), repo("deleted"), repo("new-one")], here: ["excluded-here"], excluded: ["excluded-here"],
            known: ["excluded-here", "deleted"]
        )
        XCTAssertEqual(choices.map(\.repo.name), ["deleted", "excluded-here", "new-one"])
        XCTAssertEqual(choices.map(\.selected), [false, false, true])
    }

    func testFolderDifferingOnlyInCaseIsAlreadyHere() {
        let choices = choices([repo("Here"), repo("Gone"), repo("Skipped")], here: ["here"], excluded: ["skipped"], known: ["gone", "here"])

        XCTAssertEqual(choices.map(\.alreadyHere), [false, true, false])
        XCTAssertEqual(choices.map(\.selected), [false, true, false])
        XCTAssertEqual(choices.map(\.path), ["/f/Gone", "/f/here", "/f/Skipped"])
    }

    func testANameAnotherOwnersRepoHoldsCantBeTicked() {
        let choices = choices([repo("site"), repo("cms")], takenBy: ["site": "data"])

        XCTAssertEqual(choices.map(\.takenBy), [nil, "data"])
        XCTAssertEqual(choices.map(\.isSelectable), [true, false])
        XCTAssertEqual(choices.map(\.selected), [true, false])
    }

    // The clone planner's view: the org's repos anywhere count, another owner's repo in its folder clashes, and a plain folder keeps its name.
    func testTheDiskIsReadByOwnerLikeTheClonePlanner() {
        let old = "/Old"
        let repos = [
            RepoRef(name: "api", url: URL(fileURLWithPath: old + "/api"), owner: "Web", folder: old),
            RepoRef(name: "api", url: URL(fileURLWithPath: "/f/api"), owner: "web", folder: "/f"),
            RepoRef(name: "site", url: URL(fileURLWithPath: old + "/site"), owner: "web", folder: old),
            RepoRef(name: "docs", url: URL(fileURLWithPath: "/f/docs"), owner: "data", folder: "/f"),
            RepoRef(name: "tools", url: URL(fileURLWithPath: "/Other/tools"), owner: "web", folder: "/Other")
        ]

        let disk = ChoiceDisk.reading(owner: "web", folders: ["/f", old], repos: repos, entries: ["api", "docs", "notes", "Site"])

        XCTAssertEqual(disk.here, ["api": "/f/api", "site": old + "/site", "tools": "/Other/tools"])
        XCTAssertEqual(disk.takenBy, ["docs": "data"])
        XCTAssertEqual(disk.inTheWay, ["notes"])
    }

    func testARepoInAFolderWithAnotherNameCountsAsHere() {
        let repo = RepoRef(name: "backend", url: URL(fileURLWithPath: "/code/backend"), owner: "acme-web", folder: "/code", originName: "core-api")
        let disk = ChoiceDisk.reading(owner: "acme-web", folders: ["/code"], repos: [repo], entries: ["backend"])
        XCTAssertEqual(disk.here[RepoName.key("core-api")], "/code/backend")
        XCTAssertEqual(disk.inTheWay, [])
    }

    func testARepoUnderItsGitHubNameNeverTakesTheNameOfAnotherReposFolder() {
        let renamed = RepoRef(name: "api", url: URL(fileURLWithPath: "/code/api"), owner: "acme-web", folder: "/code", originName: "web-app")
        let named = RepoRef(name: "web-app", url: URL(fileURLWithPath: "/code/web-app"), owner: "acme-web", folder: "/code", originName: "docs-site")
        let disk = ChoiceDisk.reading(owner: "acme-web", folders: ["/code"], repos: [renamed, named], entries: ["api", "web-app"])
        XCTAssertEqual(disk.here, ["api": "/code/api", "web-app": "/code/web-app", "docs-site": "/code/web-app"])
    }

    // MARK: What the next sync would clone

    // A plain folder with the name keeps it, as in the clone planner, so the repo can't be cloned there and isn't counted.
    func testAFolderInTheWayCantBeTickedAndSaysSo() {
        let choices = OnboardingModel.choices(
            for: [repo("notes"), repo("api")], folder: "/f", disk: ChoiceDisk(inTheWay: ["notes"]), excluded: [], known: nil
        )
        let notes = choices[1]

        XCTAssertFalse(notes.alreadyHere)
        XCTAssertFalse(notes.isSelectable)
        XCTAssertFalse(notes.selected)
        XCTAssertEqual(ChooseRepos.trailing(notes), "Folder in the way")
        XCTAssertEqual(ChooseRepos.trailingLabel(notes, folder: "/f"), "Folder in the way. /f/notes is already there and isn't this repo, so it can't be cloned there.")
    }

    func testARepoOnAFolderThatCantBeReadNowCantBeTicked() {
        let choices = OnboardingModel.choices(
            for: [repo("tools"), repo("api")], folder: "/f", disk: ChoiceDisk(inMissingFolder: ["tools"]), excluded: [], known: nil
        )
        let tools = choices[1]

        XCTAssertFalse(tools.isSelectable)
        XCTAssertFalse(tools.clones)
        XCTAssertEqual(ChooseRepos.trailing(tools), "In a missing folder")

        let unreadable = OnboardingModel.choices(
            for: [repo("tools")], folder: "/f", disk: ChoiceDisk(inMissingFolder: ["tools"], inUnreadableFolder: ["tools"]), excluded: [], known: nil
        )
        XCTAssertFalse(unreadable[0].isSelectable)
        XCTAssertEqual(ChooseRepos.trailing(unreadable[0]), "In a folder Repo Sync can't read")
        XCTAssertEqual(choices[0].selected, true)
    }

    func testARepoDeletedFromAFolderTheOrgLeftStartsUnticked() {
        let choices = OnboardingModel.choices(
            for: [repo("gone"), repo("new")], folder: "/f", disk: ChoiceDisk(), excluded: [], known: ["/Old/gone"], leftIn: ["/Old"]
        )

        XCTAssertEqual(choices.map(\.removedBefore), [true, false])
        XCTAssertEqual(choices.map(\.selected), [false, true])
        XCTAssertEqual(choices.map(\.isSelectable), [true, true])
    }

    private func loaded(_ org: String, folder: String, _ names: [String], unticked: Set<String> = []) -> OrgRepos {
        let choices = OnboardingModel.choices(
            for: names.map { repo($0, owner: org) }, folder: folder, disk: ChoiceDisk(), excluded: Set(unticked.map { "\(folder)/\($0)" }), known: nil
        )
        return OrgRepos(org: org, folder: folder, state: .loaded, choices: choices, expanded: true)
    }

    // The clone planner gives a name to the first org cloning into a folder, so a later org sharing it doesn't count it.
    func testAnEarlierOrgInTheSameFolderGetsTheName() {
        let orgs = ChooseRepos.claiming([loaded("eng", folder: "/f", ["site", "api"]), loaded("web", folder: "/f", ["site", "cms"]),
                                         loaded("data", folder: "/g", ["site"])])

        XCTAssertEqual(orgs.map(\.cloneCount), [2, 1, 1])
        XCTAssertEqual(orgs[1].choices.first { $0.repo.name == "site" }?.claimedBy, "eng")
        XCTAssertEqual(ChooseRepos.trailing(orgs[1].choices[1]), "Name used by eng")
        XCTAssertNil(orgs[2].choices[0].claimedBy)

        // Exclusions are by path, so the earlier org's choice decides the name either way.
        let untickedFirst = ChooseRepos.claiming([orgs[0].setting("site", selected: false), orgs[1], orgs[2]])

        XCTAssertEqual(untickedFirst.map(\.cloneCount), [1, 1, 1])
        XCTAssertEqual(untickedFirst[1].choices[1].claimedBy, "eng")
    }

    // Unticking one org's copy of a name two orgs list in a shared folder clones neither, and nothing reads as a clash.
    func testUntickingASharedNameClonesNothingThere() async throws {
        let http = FixtureTransport()
        http.respond(reposURL("eng"), body: reposBody("eng", ["site", "api"]))
        http.respond(reposURL("web"), body: reposBody("web", ["site", "cms"]))
        let model = await settingsModel(
            RepoSources(orgs: ["eng", "web"].map { OrgFolder(owner: $0, folderPath: code, enabled: true, clones: false) }, other: nil), http: http
        )

        model.setSelected(false, repo: "site", in: "eng")
        XCTAssertEqual(model.orgRepos.map(\.cloneCount), [1, 1])
        model.finishRepos()

        XCTAssertEqual(settings.exclusions, [code + "/site"])
        XCTAssertFalse(settings.unexcluded.contains(code + "/site"))
        let listings = [("eng", ["site", "api"]), ("web", ["site", "cms"])].map { owner, names in
            (target: OrgFolder(owner: owner, folderPath: code, enabled: true), repos: names.map { repo($0, owner: owner) })
        }
        let plan = ClonePlanner.plan(listings: listings, disk: CloneDisk(entries: [code: []], repos: []), known: [], excluded: settings.exclusions)
        XCTAssertEqual(plan.jobs.map(\.path).sorted(), [code + "/api", code + "/cms"])
        XCTAssertEqual(plan.clashes, [])
    }

    func testOrganizationListParses() {
        XCTAssertEqual(OrganizationList.parse(" a, ,b ,"), ["a", "b"])
    }

    // MARK: What's new

    private let memberships = Memberships(logins: ["eng", "web", "data"], ssoHidden: [])

    private func whatsNewModel(saved: RepoSources, http: FixtureTransport = FixtureTransport()) async -> OnboardingModel {
        settings.sources = saved
        settings.memberships = memberships
        settings.defaultFolder = code
        let model = makeNetworkedModel(start: .whatsNew, http: http)
        model.begin()
        await waitUntil("model.orgsState != .loading") { model.orgsState != .loading }
        return model
    }

    private var migrated: RepoSources {
        RepoSources(orgs: [OrgFolder(owner: "eng", folderPath: code, enabled: true)], other: OtherRepos(enabled: true, folderPath: code))
    }

    func testWhatsNewListsSavedOrgsThenNewOnesWithTheirCounts() async {
        let http = FixtureTransport()
        http.respond(reposURL("web"), body: reposBody("web", ["site", "cms", "blog"]))
        settings.localRepos = [
            RepoRef(name: "api", url: URL(fileURLWithPath: code + "/api"), owner: "eng", folder: code),
            RepoRef(name: "site", url: URL(fileURLWithPath: code + "/site"), owner: "web", folder: code)
        ]

        let model = await whatsNewModel(saved: migrated, http: http)
        await waitUntil("web's repo count and the local scan") { model.repoCounts["web"] != nil && !model.localRepos.isEmpty }

        XCTAssertEqual(model.whatsNewRows.map(\.owner), ["eng", "data", "web"])
        XCTAssertEqual(model.whatsNewRows.map(\.enabled), [true, false, false])
        XCTAssertEqual(model.whatsNewRows.map(\.subtitle), ["Syncing 1 repo now", nil, "3 repos, 1 already in \(code.abbreviatingHome)"])
        XCTAssertFalse(http.requests.contains(reposURL("eng")))
        model.close()
    }

    func testNotNowMarksItShownAndChangesNothing() async {
        let model = await whatsNewModel(saved: migrated)
        model.setTicked("web", true)
        model.setFolder(infra, for: "eng")

        model.notNow()

        XCTAssertTrue(settings.whatsNewShown)
        XCTAssertEqual(settings.sources, migrated)
        XCTAssertEqual(settings.folderChanges, [])
        XCTAssertEqual(settings.syncRequests, 0)
    }

    func testNotNowWhileContinueIsPlanningDoesNothing() async {
        let model = await whatsNewModel(saved: migrated)
        model.setFolder(infra, for: "eng")

        model.continueWhatsNew()
        XCTAssertTrue(model.isPlanningMoves)
        model.notNow()
        await waitUntil("model.step != .whatsNew") { model.step != .whatsNew }

        XCTAssertEqual(settings.folderChanges, ["eng → \(infra)"])
        XCTAssertEqual(model.step, .done)
    }

    func testANewInstallOpenedAtTheFolderStepShowsOnlyTheStepsFromThere() async {
        let http = FixtureTransport()
        http.respond(membershipsURL, body: membershipsBody(["data", "eng"]))
        let model = makeNetworkedModel(start: .folder, http: http)
        model.begin()
        await waitUntil("model.orgsState == .loaded") { model.orgsState == .loaded }

        XCTAssertEqual(model.dotSteps, [.folder, .repos, .cloning, .done])
        model.setTicked("eng", true)
        model.setTicked("eng", false)
        XCTAssertEqual(model.dotSteps, [.folder, .repos, .cloning, .done])
        model.close()
    }

    func testTheDoneStepHasNoWayBack() async throws {
        let http = FixtureTransport()
        stubThreeOrgs(http)
        let model = await chooseReposModel(ticking: ["web"], http: http)
        model.selectNone()
        model.finishRepos()

        XCTAssertEqual(model.step, .done)
        XCTAssertFalse(model.canGoBack)
        model.back()
        XCTAssertEqual(model.step, .done)
    }

    func testNothingChangesBeforeContinue() async {
        let model = await whatsNewModel(saved: migrated)

        model.setTicked("web", true)
        model.setFolder(infra, for: "eng")

        XCTAssertEqual(settings.sources, migrated)
        XCTAssertEqual(settings.folderChanges, [])
        model.close()
    }

    func testContinueConfirmsCloningForAKeptTickedOrgOnceItsReposAreChosen() async throws {
        let saved = RepoSources(orgs: [OrgFolder(owner: "eng", folderPath: code, enabled: true, clones: false)], other: nil)
        let http = FixtureTransport()
        http.respond(reposURL("eng"), body: reposBody("eng", ["api", "docs"]))
        let model = await whatsNewModel(saved: saved, http: http)

        model.continueWhatsNew()
        await waitUntil("Choose repos to finish loading") { model.step == .repos && !model.orgRepos.contains { $0.state == .loading } }

        XCTAssertTrue(settings.whatsNewShown)
        XCTAssertEqual(model.orgRepos.map(\.org), ["eng"])
        XCTAssertFalse(model.canGoBack)
        model.setSelected(false, repo: "docs", in: "eng")
        model.finishRepos()

        XCTAssertEqual(settings.sources.orgs, [OrgFolder(owner: "eng", folderPath: code, enabled: true, clones: true)])
        XCTAssertEqual(settings.exclusions, [code + "/docs"])
        XCTAssertEqual(model.step, .cloning)
    }

    func testANewOrgFromWhatsNewWhoseReposDidntLoadStaysWithoutCloning() async {
        let model = await whatsNewModel(saved: migrated)
        model.setTicked("web", true)

        model.continueWhatsNew()
        await waitUntil("Choose repos to finish loading") { model.step == .repos && !model.orgRepos.contains { $0.state == .loading } }
        model.finishRepos()

        XCTAssertEqual(settings.sources.orgs, [
            OrgFolder(owner: "eng", folderPath: code, enabled: true),
            OrgFolder(owner: "web", folderPath: code, enabled: true, clones: false)
        ])
        XCTAssertEqual(model.step, .done)
    }

    // Continue already saved the ticks, so closing keeps the folders chosen with them and moves nothing.
    func testClosingTheWindowWhileContinuePlansKeepsTheChosenFoldersAndMovesNothing() async {
        settings.plans["web"] = webPlan()
        settings.slowPlans = ["eng"]
        let saved = RepoSources(
            orgs: [OrgFolder(owner: "web", folderPath: code, enabled: true), OrgFolder(owner: "eng", folderPath: code, enabled: true)], other: nil
        )
        let model = await whatsNewModel(saved: saved)
        model.setFolder(infra, for: "web")
        model.setFolder(infra, for: "eng")

        model.continueWhatsNew()
        await waitUntil("web's plan to come back and eng's to start") { settings.planRequests == ["web", "eng"] }
        XCTAssertTrue(model.isPlanningMoves)
        model.windowClosed()
        await waitUntil("eng's cancelled plan to come back") { settings.planReturns == ["web", "eng"] }

        XCTAssertEqual(settings.left, [webPlan()])
        XCTAssertEqual(settings.folderChanges, ["eng → \(infra)"])
        XCTAssertEqual(settings.moved, [])
        XCTAssertEqual(model.step, .whatsNew)
        XCTAssertNil(model.planningFolder)
        XCTAssertFalse(model.isPlanningMoves)
    }

    func testClosingTheWindowRightAfterContinueKeepsEveryChosenFolder() async {
        let saved = RepoSources(
            orgs: [OrgFolder(owner: "web", folderPath: code, enabled: true), OrgFolder(owner: "eng", folderPath: code, enabled: true)], other: nil
        )
        let model = await whatsNewModel(saved: saved)
        model.setFolder(infra, for: "web")
        model.setFolder(infra, for: "eng")

        model.continueWhatsNew()
        model.windowClosed()
        try? await Task.sleep(nanoseconds: 100_000_000)

        XCTAssertEqual(settings.folderChanges, ["web → \(infra)", "eng → \(infra)"])
        XCTAssertEqual(model.step, .whatsNew)
    }

    func testClosingTheWindowOnTheMoveStepLeavesTheReposWhereTheyAre() async {
        settings.plans["web"] = webPlan()
        let model = await whatsNewModel(saved: migrated)
        model.setTicked("web", true)
        model.setFolder(infra, for: "web")
        model.continueWhatsNew()
        await waitUntil("model.step == .move") { model.step == .move }

        model.windowClosed()

        XCTAssertEqual(settings.left, [webPlan()])
        XCTAssertEqual(settings.moved, [])
        XCTAssertEqual(model.pendingMoves, [])
    }

    func testWhileContinuePlansItSaysWhichFolderItsChecking() async {
        let model = await whatsNewModel(saved: migrated)
        model.setFolder(infra, for: "eng")
        XCTAssertNil(model.planningFolder)

        model.continueWhatsNew()
        XCTAssertEqual(model.planningFolder, infra)
        await waitUntil("model.step != .whatsNew") { model.step != .whatsNew }

        XCTAssertNil(model.planningFolder)
        XCTAssertFalse(model.isPlanningMoves)
    }

    func testClosingTheWindowDuringAMoveDoesntGoOnToChoosingRepos() async {
        settings.plans["web"] = webPlan()
        let model = await whatsNewModel(saved: migrated)
        model.setTicked("web", true)
        model.continueWhatsNew()
        await waitUntil("model.step == .move") { model.step == .move }

        model.confirmMove()
        model.close()
        try? await Task.sleep(nanoseconds: 100_000_000)

        XCTAssertEqual(settings.moved, [webPlan()])
        XCTAssertEqual(model.step, .move)
        XCTAssertEqual(model.orgRepos, [])
    }

    func testContinueWithNothingNewAndNoMovesIsDone() async {
        let model = await whatsNewModel(saved: migrated)

        model.continueWhatsNew()
        await waitUntil("model.step != .whatsNew") { model.step != .whatsNew }

        XCTAssertEqual(model.step, .done)
        XCTAssertEqual(settings.sources, migrated)
        XCTAssertTrue(settings.whatsNewShown)
        XCTAssertNil(model.dotSteps)
    }

    func testContinueChangesAFolderWithNothingToMoveRightAway() async {
        let model = await whatsNewModel(saved: migrated)
        model.setFolder(infra, for: "eng")

        model.continueWhatsNew()
        await waitUntil("model.step != .whatsNew") { model.step != .whatsNew }

        XCTAssertEqual(settings.folderChanges, ["eng → \(infra)"])
        XCTAssertEqual(model.step, .done)
    }

    private func webPlan() -> MovePlan {
        let repo = RepoRef(name: "site", url: URL(fileURLWithPath: code + "/site"), owner: "web", folder: code)
        return MovePlan(org: "web", from: [code], to: infra, moving: [MoveItem(repo: repo, worktreesInside: 0)], staying: [])
    }

    func testContinueSavesTheChoicesThenAsksToMoveATickedOrgsReposFromElsewhere() async throws {
        settings.plans["web"] = webPlan()
        let http = FixtureTransport()
        http.respond(reposURL("web"), body: reposBody("web", ["site"]))
        let model = await whatsNewModel(saved: migrated, http: http)
        model.setTicked("web", true)
        model.setFolder(infra, for: "web")

        model.continueWhatsNew()
        await waitUntil("model.step != .whatsNew") { model.step != .whatsNew }

        XCTAssertEqual(model.step, .move)
        XCTAssertEqual(model.currentMove, webPlan())
        XCTAssertEqual(settings.sources.orgs, [
            OrgFolder(owner: "eng", folderPath: code, enabled: true),
            OrgFolder(owner: "web", folderPath: infra, enabled: true, clones: false)
        ])

        model.leaveMove()

        XCTAssertEqual(settings.left, [webPlan()])
        XCTAssertEqual(model.step, .repos)
        model.close()
    }

    func testMovingWaitsForTheMoveAndThenChoosesRepos() async {
        settings.plans["web"] = webPlan()
        let model = await whatsNewModel(saved: migrated)
        model.setTicked("web", true)
        XCTAssertNil(model.dotSteps)
        model.setFolder(infra, for: "web")
        model.continueWhatsNew()
        await waitUntil("model.step == .move") { model.step == .move }
        XCTAssertEqual(model.dotSteps, [.whatsNew, .move, .repos, .cloning, .done])

        model.confirmMove()
        await waitUntil("model.step != .move") { model.step != .move }

        XCTAssertEqual(settings.moved, [webPlan()])
        XCTAssertEqual(settings.left, [])
        XCTAssertEqual(model.step, .repos)
        model.close()
    }

    // MARK: Checklist

    func testGitVersionShowsMajorAndMinor() {
        XCTAssertEqual(GitInstall.displayVersion(from: "git version 2.54.0 (Apple Git-157)\n"), "2.54")
        XCTAssertEqual(GitInstall.displayVersion(from: "git version 2.39.5\n"), "2.39")
        XCTAssertNil(GitInstall.displayVersion(from: "something else"))
    }

    func testChecklistChecksEveryThreeSecondsUntilEverythingPasses() async {
        let signedOut = SetupReport(gitInstalled: true, ghInstalled: true)
        var reports = [signedOut, signedOut, SetupReport.ready]
        var checks = 0
        var sleeps: [Int] = []
        let model = makeModel(
            start: .checklist,
            checkSetup: {
                checks += 1
                return reports.count > 1 ? reports.removeFirst() : reports[0]
            },
            sleep: { sleeps.append($0) }
        )

        model.begin()
        await model.waitForChecklist()

        XCTAssertEqual(checks, 3)
        XCTAssertEqual(sleeps, [3, 3])
        XCTAssertEqual(model.setup, .ready)
    }

    func testChecklistStopsCheckingWhenClosed() async {
        var checks = 0
        var model: OnboardingModel?
        model = makeModel(
            start: .checklist,
            checkSetup: {
                checks += 1
                return SetupReport(gitInstalled: true)
            },
            sleep: { _ in await MainActor.run { model?.close() } }
        )

        model?.begin()
        await model?.waitForChecklist()

        XCTAssertEqual(checks, 1)
    }

    func testComingBackToTheChecklistChecksAgain() async {
        var checks = 0
        settings.sources = RepoSources(orgs: [], other: OtherRepos(enabled: true, folderPath: code))
        let model = makeModel(start: .checklist, checkSetup: {
            checks += 1
            return .ready
        })

        model.begin()
        await model.waitForChecklist()
        model.next()
        model.back()
        await model.waitForChecklist()

        XCTAssertEqual(model.step, .checklist)
        XCTAssertEqual(checks, 2)
    }

    func testContinueWaitsUntilEveryItemPasses() async {
        var report = SetupReport(gitInstalled: true, ghInstalled: true, ghSignedIn: true)
        var model: OnboardingModel?
        model = makeModel(start: .checklist, checkSetup: { report }, sleep: { _ in model?.close() })

        model?.begin()
        await model?.waitForChecklist()
        XCTAssertEqual(model?.isSetupReady, false)
        XCTAssertEqual(model.map { SetupItem.allCases.map($0.setup!.state(of:)) }, [.passed, .passed, .passed, .failed])
        model?.next()
        XCTAssertEqual(model?.step, .checklist)

        report = .ready
        model?.begin()
        await model?.waitForChecklist()
        XCTAssertEqual(model?.isSetupReady, true)
        model?.next()
        XCTAssertEqual(model?.step, .folder)
        model?.close()
    }

    func testChecklistShowsCheckingUntilTheFirstResult() {
        let model = makeModel(start: .checklist)
        XCTAssertNil(model.setup)
        XCTAssertFalse(model.isSetupReady)

        settings.setup = .ready
        XCTAssertEqual(makeModel(start: .checklist).setup, .ready)
    }

    func testInstallingGitWaitsUntilGitWorks() async {
        var installRequests = 0
        var report = SetupReport()
        var model: OnboardingModel?
        model = makeModel(
            start: .checklist,
            checkSetup: { report },
            requestGitInstall: { installRequests += 1 },
            sleep: { _ in model?.close() }
        )

        model?.begin()
        await model?.waitForChecklist()
        model?.installGit()
        XCTAssertEqual(installRequests, 1)
        XCTAssertEqual(model?.isInstallingGit, true)

        report = SetupReport(gitInstalled: true)
        model?.begin()
        await model?.waitForChecklist()
        XCTAssertEqual(model?.isInstallingGit, false)
        XCTAssertEqual(model?.setup?.firstProblem, .gh)
    }

    // MARK: gh's login

    func testGitHubRejectingGhsLoginWhileListingOrgsGoesBackToTheChecklist() async throws {
        let http = FixtureTransport()
        http.respond(membershipsURL, status: 401)
        settings.setup = .ready
        let model = makeNetworkedModel(start: .folder, http: http, checkSetup: SetupReport(gitInstalled: true, ghInstalled: true))

        model.begin()
        await waitUntil("model.step == .checklist") { model.step == .checklist }

        XCTAssertEqual(model.step, .checklist)
        XCTAssertEqual(model.setup?.firstProblem, .ghLogin)
        XCTAssertEqual(model.setup?.firstProblem?.command, "gh auth login")
        XCTAssertFalse(model.isSetupReady)
        model.close()
    }

    func testGitHubRejectingGhsLoginWhileLoadingReposGoesBackToTheChecklist() async throws {
        let http = FixtureTransport()
        http.respond(reposURL("eng"), status: 401)
        settings.setup = .ready
        settings.sources = RepoSources(orgs: [OrgFolder(owner: "eng", folderPath: code, enabled: true)], other: nil)
        let model = makeNetworkedModel(start: .repos, http: http)

        model.begin()
        await waitUntil("model.step == .checklist") { model.step == .checklist }

        XCTAssertEqual(model.step, .checklist)
        XCTAssertFalse(model.canGoBack)
        model.close()
    }

    func testNoTokenFromGhGoesBackToTheChecklist() async {
        settings.setup = .ready
        settings.sources = RepoSources(orgs: [OrgFolder(owner: "eng", folderPath: code, enabled: true)], other: nil)
        let model = makeNetworkedModel(start: .repos, http: FixtureTransport(), token: nil)

        model.begin()
        await waitUntil("model.step == .checklist") { model.step == .checklist }

        XCTAssertEqual(model.step, .checklist)
        XCTAssertFalse(model.canGoBack)
        model.close()
    }
}


final class CloneActivityTests: XCTestCase {
    func testTracksCurrentAndFinishedClones() {
        var activity = CloneActivity()
        activity.begin(total: 3)
        activity.started("/Code/a")
        activity.started("/Code/b")
        XCTAssertEqual(activity.current, "b")
        activity.finished("/Code/b", outcome: .cloned)
        XCTAssertEqual(activity.current, "a")
        activity.finished("/Code/a", outcome: .failed("nope"))
        XCTAssertNil(activity.current)
        XCTAssertEqual(activity.items.map(\.state), [.failed, .cloned])
        XCTAssertEqual(activity.items.map(\.name), ["a", "b"])
        XCTAssertEqual(activity.finishedCount, 2)
        XCTAssertEqual(activity.failedCount, 1)
    }

    func testBeginningAgainForgetsTheLastBatch() {
        var activity = CloneActivity()
        activity.begin(total: 1)
        activity.started("/Code/a")
        activity.finished("/Code/a", outcome: .cloned)
        activity.begin(total: 2)
        XCTAssertEqual(activity.items, [])
        XCTAssertEqual(activity.total, 2)
    }

    func testTwoOrgsCloningARepoWithOneNameBothFinish() {
        var activity = CloneActivity()
        activity.begin(total: 2)
        activity.started("/Code/.github")
        activity.started("/Code/infra/.github")
        activity.finished("/Code/.github", outcome: .cloned)
        activity.finished("/Code/infra/.github", outcome: .failed("nope"))

        XCTAssertNil(activity.current)
        XCTAssertEqual(activity.items.map(\.state), [.cloned, .failed])
        XCTAssertEqual(activity.finishedCount, 2)
        XCTAssertEqual(Set(activity.items.map(\.id)).count, 2)
    }
}
