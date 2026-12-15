import XCTest
@testable import RepoSync

final class OrganizationRowsTests: XCTestCase {
    private let code = "/Users/someone/Code"
    private let infra = "/Users/someone/Code/infra"
    private let personal = "/Users/someone/Desktop/Code"

    private var sources: RepoSources {
        RepoSources(
            orgs: [
                OrgFolder(owner: "eng-org", folderPath: code, enabled: true),
                OrgFolder(owner: "infra-org", folderPath: infra, enabled: true),
                OrgFolder(owner: "data-org", folderPath: code, enabled: false, clones: false),
                OrgFolder(owner: "someone", folderPath: code, enabled: true, clones: false),
                OrgFolder(owner: "sales-org", folderPath: code, enabled: true, clones: false)
            ],
            other: OtherRepos(enabled: true, folderPath: personal)
        )
    }

    private let memberships = Memberships(logins: ["eng-org", "Infra-Org", "data-org", "sales-org", "web-org"], ssoHidden: ["hidden-org"])

    private func rows(_ sources: RepoSources? = nil, memberships: Memberships? = nil) -> [OrgRow] {
        OrganizationRows.rows(sources: sources ?? self.sources, memberships: memberships ?? self.memberships, defaultFolder: personal)
    }

    private func row(_ owner: String, in rows: [OrgRow]) throws -> OrgRow {
        try XCTUnwrap(rows.first { $0.owner == owner })
    }

    // MARK: Rows to show

    func testSavedRowsComeFirstInOrderThenOrgsYouBelongToUnticked() {
        XCTAssertEqual(rows().map(\.owner), ["eng-org", "infra-org", "data-org", "someone", "sales-org", "hidden-org", "web-org"])
        XCTAssertEqual(rows().map(\.enabled), [true, true, false, true, true, false, false])
    }

    func testOrgsYouBelongToButHaventAddedSitOnTheMostUsedFolder() throws {
        let rows = rows()

        XCTAssertEqual(try row("web-org", in: rows).folderPath, code)
        XCTAssertEqual(try row("hidden-org", in: rows).folderPath, code)
        XCTAssertFalse(try row("web-org", in: rows).isSaved)
        XCTAssertTrue(try row("eng-org", in: rows).isSaved)
    }

    func testMostUsedFolderCountsTickedOrgsAndTheFirstWinsATie() {
        XCTAssertEqual(OrganizationRows.mostUsedFolder(in: sources), code)
        let tie = RepoSources(
            orgs: [
                OrgFolder(owner: "a", folderPath: infra, enabled: true),
                OrgFolder(owner: "b", folderPath: code + "/", enabled: true),
                OrgFolder(owner: "c", folderPath: code, enabled: false),
                OrgFolder(owner: "d", folderPath: code, enabled: false)
            ],
            other: nil
        )
        XCTAssertEqual(OrganizationRows.mostUsedFolder(in: tie), infra)
        XCTAssertNil(OrganizationRows.mostUsedFolder(in: RepoSources(orgs: [], other: OtherRepos(enabled: true, folderPath: personal))))
    }

    func testWithNoOrgFolderNewRowsUseTheDefaultFolder() throws {
        let rows = rows(RepoSources(orgs: [], other: nil))

        XCTAssertEqual(rows.map(\.folderPath), Array(repeating: personal, count: 6))
    }

    func testOrgsHiddenBySingleSignOnAreMarked() throws {
        let rows = rows()

        XCTAssertTrue(try row("hidden-org", in: rows).ssoHidden)
        XCTAssertFalse(try row("web-org", in: rows).ssoHidden)
    }

    func testMembershipIsMatchedWithoutCaseAndRowsAreNotListedTwice() {
        XCTAssertEqual(rows().filter { $0.id == "infra-org" }.count, 1)
    }

    func testWithoutMembershipsOnlySavedRowsShowAndNoneIsCalledAStranger() {
        let rows = OrganizationRows.rows(sources: sources, memberships: nil, defaultFolder: personal)

        XCTAssertEqual(rows.map(\.owner), ["eng-org", "infra-org", "data-org", "someone", "sales-org"])
        XCTAssertFalse(rows.contains { $0.notMember })
    }

    func testCloningIsntOfferedUntilMembershipsAreKnown() throws {
        let unknown = OrganizationRows.rows(sources: sources, memberships: nil, defaultFolder: personal)

        XCTAssertEqual(try row("sales-org", in: unknown).subtitle, "Repos already here keep syncing. Nothing new is cloned.")
        XCTAssertFalse(unknown.contains(where: \.offersChoosingRepos))
        XCTAssertTrue(try row("sales-org", in: rows()).offersChoosingRepos)
    }

    // MARK: Subtitles

    func testOwnersThatArentYourOrgsSayReposKeepSyncingAndNothingIsCloned() throws {
        let rows = OrganizationRows.rows(sources: sources, memberships: memberships, defaultFolder: personal)
        let stranger = try row("someone", in: rows)

        XCTAssertTrue(stranger.notMember)
        XCTAssertEqual(stranger.subtitle, "Not one of your organizations. Repos already here keep syncing. Nothing new is cloned.")
    }

    func testYourOwnAccountSaysItIsntAnOrganization() throws {
        let rows = OrganizationRows.rows(sources: sources, memberships: memberships, defaultFolder: personal, login: "someone")
        let own = try row("someone", in: rows)

        XCTAssertEqual(own.subtitle, "This is your GitHub account, not an organization. Repos already here keep syncing.")
        XCTAssertFalse(own.offersChoosingRepos)
    }

    func testATickedOrgThatDoesntCloneSaysSoAndOffersCloning() throws {
        let sales = try row("sales-org", in: rows())

        XCTAssertEqual(sales.subtitle, "Repos already here keep syncing. Nothing new is cloned.")
        XCTAssertTrue(sales.offersChoosingRepos)
    }

    func testOrdinaryAndUntickedRowsHaveNoSubtitle() throws {
        let rows = rows()

        XCTAssertNil(try row("eng-org", in: rows).subtitle)
        XCTAssertNil(try row("data-org", in: rows).subtitle)
        XCTAssertNil(try row("web-org", in: rows).subtitle)
    }

    func testOtherReposSubtitleShowsOnlyWhenTicked() {
        XCTAssertEqual(OrganizationRows.otherSubtitle(OtherRepos(enabled: true, folderPath: personal)), "Other repos in this folder keep syncing. Nothing is cloned.")
        XCTAssertNil(OrganizationRows.otherSubtitle(OtherRepos(enabled: false, folderPath: personal)))
        XCTAssertNil(OrganizationRows.otherSubtitle(nil))
    }

    // MARK: Leaving repos where they are

    func testLeavingReposKeepsTheirFoldersSyncingForTheOrg() {
        let sources = RepoSources(
            orgs: [OrgFolder(owner: "web-org", folderPath: infra, enabled: true, leftIn: [personal])],
            other: OtherRepos(enabled: true, folderPath: code)
        )

        let kept = OrganizationRows.keepingLeft([code + "/", infra, personal], of: "Web-Org", in: sources)

        XCTAssertEqual(kept.orgs[0].leftIn, [personal, code])
        XCTAssertEqual(kept.folders, [infra, code, personal])
        XCTAssertEqual(OrganizationRows.keepingLeft([code], of: "unknown-org", in: sources), sources)
    }

    // MARK: Ticking

    func testTickingARowSyncsWhatsThereWithoutCloning() throws {
        let updated = OrganizationRows.ticking(try row("data-org", in: rows()), in: sources)

        XCTAssertEqual(updated.orgs[2], OrgFolder(owner: "data-org", folderPath: code, enabled: true, clones: false))
    }

    func testTickingAnOrgYouBelongToAddsItOnItsShownFolderWithoutCloning() throws {
        let updated = OrganizationRows.ticking(try row("web-org", in: rows()), in: sources)

        XCTAssertEqual(updated.orgs.last, OrgFolder(owner: "web-org", folderPath: code, enabled: true, clones: false))
        XCTAssertEqual(updated.orgs.count, sources.orgs.count + 1)
    }

    func testTickingAnOrgThatClonedBeforeItWasUntickedHoldsItsCloning() throws {
        let unticked = OrganizationRows.unticking("infra-org", in: sources)

        let updated = OrganizationRows.ticking(try row("infra-org", in: rows(unticked)), in: unticked)

        XCTAssertEqual(updated.orgs[1], OrgFolder(owner: "infra-org", folderPath: infra, enabled: true, clones: false))
    }

    func testTickingNeverTurnsCloningOnBeforeMembershipsAreKnown() throws {
        let unticked = OrganizationRows.unticking("infra-org", in: sources)
        let rows = OrganizationRows.rows(sources: unticked, memberships: nil, defaultFolder: personal)

        let updated = OrganizationRows.ticking(try row("infra-org", in: rows), in: unticked)

        XCTAssertEqual(updated.cloneTargets().map(\.owner), ["eng-org"])
        XCTAssertFalse(rows.contains(where: OrganizationRows.choosesReposWhenTicked))
    }

    func testTickingOneOfYourOrgsChoosesItsReposNext() throws {
        let rows = rows()

        XCTAssertTrue(OrganizationRows.choosesReposWhenTicked(try row("web-org", in: rows)))
        XCTAssertTrue(OrganizationRows.choosesReposWhenTicked(try row("data-org", in: rows)))
        XCTAssertTrue(OrganizationRows.choosesReposWhenTicked(try row("hidden-org", in: rows)))
        XCTAssertFalse(OrganizationRows.choosesReposWhenTicked(try row("someone", in: rows)))
    }

    func testTickingAnOwnerThatIsntYourOrgNeverStartsCloning() throws {
        let unticked = OrganizationRows.unticking("someone", in: sources)
        let stranger = try row("someone", in: rows(unticked))

        let updated = OrganizationRows.ticking(stranger, in: unticked)

        XCTAssertEqual(updated.orgs[3], OrgFolder(owner: "someone", folderPath: code, enabled: true, clones: false))
    }

    func testUntickingKeepsTheFolderAndTheCloneChoice() {
        let updated = OrganizationRows.unticking("INFRA-ORG", in: sources)

        XCTAssertEqual(updated.orgs[1], OrgFolder(owner: "infra-org", folderPath: infra, enabled: false, clones: true))
        XCTAssertEqual(updated.orgs.filter(\.enabled).count, sources.orgs.filter(\.enabled).count - 1)
    }

    func testCloneNewReposTurnsCloningOn() {
        let updated = OrganizationRows.cloningNewRepos("sales-org", in: sources)

        XCTAssertEqual(updated.orgs[4], OrgFolder(owner: "sales-org", folderPath: code, enabled: true, clones: true))
    }

    // MARK: Folders

    func testOnlyATickedOrgMovingToAnotherFolderNeedsAMovePlan() {
        XCTAssertTrue(OrganizationRows.needsMovePlan(owner: "eng-org", to: infra, in: sources))
        XCTAssertFalse(OrganizationRows.needsMovePlan(owner: "Eng-Org", to: code + "/", in: sources))
        XCTAssertFalse(OrganizationRows.needsMovePlan(owner: "data-org", to: infra, in: sources))
        XCTAssertFalse(OrganizationRows.needsMovePlan(owner: "web-org", to: infra, in: sources))
    }

    func testChangingAFolderRemembersTheOldFoldersButNeverTheNewOne() {
        let withLeft = RepoSources(
            orgs: [OrgFolder(owner: "eng-org", folderPath: code, enabled: true, leftIn: [infra + "/", personal])] + sources.orgs.dropFirst(),
            other: sources.other
        )

        let updated = OrganizationRows.changingFolder(of: "eng-org", to: infra, in: withLeft)

        XCTAssertEqual(updated.orgs[0], OrgFolder(owner: "eng-org", folderPath: infra, enabled: true, leftIn: [code, personal]))
        XCTAssertEqual(Array(updated.orgs.dropFirst()), Array(sources.orgs.dropFirst()))
    }

    func testChangingBackToALeftFolderForgetsItAsLeft() {
        let left = OrganizationRows.changingFolder(of: "eng-org", to: infra, in: sources)

        let back = OrganizationRows.changingFolder(of: "eng-org", to: code, in: left)

        XCTAssertEqual(back.orgs[0], OrgFolder(owner: "eng-org", folderPath: code, enabled: true, leftIn: [infra]))
    }

    func testAnUntickedRowsOldFolderIsRememberedSoTickingItLaterKeepsItsReposThere() throws {
        let moved = OrganizationRows.changingFolder(of: "data-org", to: infra, in: sources)
        XCTAssertEqual(moved.orgs[2].leftIn, [code])

        let ticked = OrganizationRows.ticking(try row("data-org", in: rows(moved)), in: moved)

        XCTAssertTrue(ticked.folders.contains(code))
        XCTAssertEqual(ticked.orgs[2].folderPath, infra)
    }

    func testOldFoldersAreTheFolderThenTheLeftOnes() {
        let withLeft = RepoSources(orgs: [OrgFolder(owner: "eng-org", folderPath: code, enabled: true, leftIn: [personal])], other: nil)

        XCTAssertEqual(OrganizationRows.oldFolders(of: "ENG-ORG", in: withLeft), [code, personal])
        XCTAssertEqual(OrganizationRows.oldFolders(of: "web-org", in: withLeft), [])
    }

    func testFoldersOtherRowsUseLeaveOutTheOrgItself() {
        let withLeft = RepoSources(
            orgs: [
                OrgFolder(owner: "eng-org", folderPath: code, enabled: true),
                OrgFolder(owner: "data-org", folderPath: infra, enabled: false, leftIn: ["/old"])
            ],
            other: OtherRepos(enabled: false, folderPath: personal)
        )

        XCTAssertEqual(OrganizationRows.foldersUsed(byOthersThan: "eng-org", in: withLeft), [infra, "/old", personal])
    }

    // MARK: Missing left folders

    func testARowSaysWhichOfItsLeftFoldersAreMissing() {
        let sources = RepoSources(
            orgs: [
                OrgFolder(owner: "eng-org", folderPath: infra, enabled: true, leftIn: [code, personal]),
                OrgFolder(owner: "data-org", folderPath: infra, enabled: false, leftIn: [code])
            ],
            other: nil
        )
        let missing = Set([code + "/", infra].map(RepoPaths.key))

        XCTAssertEqual(OrganizationRows.missingLeftFolders(of: "Eng-Org", in: sources, missing: missing), [code])
        XCTAssertEqual(OrganizationRows.missingLeftFolders(of: "data-org", in: sources, missing: missing), [])
        XCTAssertEqual(OrganizationRows.missingLeftFolders(of: "eng-org", in: sources, missing: []), [])
        XCTAssertEqual(
            OrganizationRows.leftFolderMissing("/Volumes/Archive/Code"),
            "Some of this organization's repos were left in /Volumes/Archive/Code, which is missing."
        )
        XCTAssertEqual(OrganizationRows.forgetFolder, "Forget this folder")
    }

    // MARK: Removing

    func testOnlyOwnersThatArentYourOrgsCanBeRemoved() throws {
        let rows = rows()
        XCTAssertTrue(try row("someone", in: rows).removable)
        XCTAssertFalse(try row("eng-org", in: rows).removable)
        XCTAssertFalse(try row("web-org", in: rows).removable)
    }

    func testRemovingDropsTheRowAndNothingElse() {
        let updated = OrganizationRows.removing("SOMEONE", in: sources)

        XCTAssertEqual(updated.orgs.map(\.owner), ["eng-org", "infra-org", "data-org", "sales-org"])
        XCTAssertEqual(updated.other, sources.other)
    }

    // MARK: Single sign-on

    func testSingleSignOnStepsPointAtTheCommandBelowInsteadOfRepeatingIt() {
        XCTAssertEqual(OrganizationRows.ssoSteps[2], "3. In Terminal, run the command below (or gh auth login again) so gh's login is approved for the organization.")
        XCTAssertEqual(OrganizationRows.ssoSteps[3], "4. Come back and try again, or wait for the next sync.")
        XCTAssertEqual(OrganizationRows.ssoCommand, "gh auth refresh -h github.com")
        XCTAssertEqual(OrganizationRows.ssoSteps.count, 4)
        XCTAssertFalse(OrganizationRows.ssoSteps[2].contains(OrganizationRows.ssoCommand))
    }

    // MARK: Labels

    func testIconAndMenuControlsSayWhatTheyAreFor() {
        XCTAssertEqual(OrganizationRows.folderMenuLabel("acme-engineering"), "Folder for acme-engineering")
        XCTAssertEqual(OrganizationRows.folderMenuLabel(OrganizationRows.otherReposLabel), "Folder for Other GitHub repos")
        XCTAssertEqual(OrganizationRows.chooseReposToClone, "Choose repos to clone")

        let rows = ExcludedRepos.rows(["/Users/someone/Code/docs", "/Users/someone/Work/infra/docs", "/Users/someone/Code/web"])
        XCTAssertEqual(rows.map(ExcludedRepos.includeLabel), ["Include docs in Code again", "Include docs in infra again", "Include web again"])
    }

    // MARK: Excluded repos

    func testExcludedReposSharingANameShowTheirFolder() {
        let rows = ExcludedRepos.rows([code + "/docs", personal + "/web", infra + "/Docs"])

        XCTAssertEqual(rows.map(\.name), ["docs", "Docs", "web"])
        XCTAssertEqual(rows.map(\.folderHint), ["Code", "infra", nil])
        XCTAssertEqual(rows.map(\.path), [code + "/docs", infra + "/Docs", personal + "/web"])
    }

    func testChangingTheFolderOfAnOrgNotSavedYetAddsItUnticked() {
        let updated = OrganizationRows.changingFolder(of: "web-org", to: infra, in: sources)

        XCTAssertEqual(updated.orgs.last, OrgFolder(owner: "web-org", folderPath: infra, enabled: false))
    }

    func testFolderChoicesAreTheFoldersInUseThenTheRowsOwn() {
        XCTAssertEqual(OrganizationRows.folderChoices(in: sources, current: infra), [code, infra, personal])
        XCTAssertEqual(OrganizationRows.folderChoices(in: sources, current: "/Volumes/Work"), [code, infra, personal, "/Volumes/Work"])
    }

    func testOtherReposCanBeTickedOnAFolderAndUnticked() {
        let off = OrganizationRows.settingOther(enabled: false, folder: personal, in: sources)
        XCTAssertEqual(off.other, OtherRepos(enabled: false, folderPath: personal))

        let moved = OrganizationRows.settingOther(enabled: true, folder: code, in: RepoSources(orgs: [], other: nil))
        XCTAssertEqual(moved.other, OtherRepos(enabled: true, folderPath: code))
    }

    // MARK: Footer

    func testFooterCountsReposAndFolders() {
        XCTAssertEqual(OrganizationRows.footer(repoCount: 117, folderCount: 2), "117 repos in 2 folders.")
        XCTAssertEqual(OrganizationRows.footer(repoCount: 1, folderCount: 1), "1 repo in 1 folder.")
    }

    // MARK: Incomplete list

    func testUntilMembershipsAreKnownTheListSaysItMayBeMissingSome() {
        XCTAssertEqual(OrganizationRows.listNote(memberships: nil, sources: sources, isLoading: true), "Getting your organizations from GitHub…")
        XCTAssertEqual(
            OrganizationRows.listNote(memberships: nil, sources: sources, isLoading: false),
            "Couldn't get your organizations from GitHub, so some may be missing."
        )
        XCTAssertNil(OrganizationRows.listNote(memberships: memberships, sources: sources, isLoading: true))
    }

    // MARK: Planning a move

    func testPlanningAMoveSaysWhichFolderIsBeingChecked() {
        XCTAssertEqual(OrganizationRows.checking(NSHomeDirectory() + "/Code/infra/"), "Looking for repos to move to ~/Code/infra…")
    }

    // MARK: Repos left in old folders

    private func repo(_ owner: String, _ name: String, in folder: String) -> RepoRef {
        RepoRef(name: name, url: URL(fileURLWithPath: folder).appendingPathComponent(name), owner: owner, folder: folder)
    }

    private func reposLeft(
        _ owner: String, in sources: RepoSources, repos: [RepoRef], taken: Set<String> = [], otherDrive: Set<String> = []
    ) -> LeftRepos? {
        OrganizationRows.reposLeft(
            of: owner, in: sources, repos: repos, existingNames: taken, sameVolume: { from, _ in !otherDrive.contains(from) }
        )
    }

    func testARowCountsItsReposStillInTheFoldersItLeft() throws {
        let old = "/Users/someone/Old"
        let sources = RepoSources(
            orgs: [
                OrgFolder(owner: "eng-org", folderPath: infra, enabled: true, leftIn: [code, old]),
                OrgFolder(owner: "data-org", folderPath: infra, enabled: false, leftIn: [code])
            ],
            other: nil
        )
        let repos = [
            repo("Eng-Org", "api", in: code), repo("eng-org", "web", in: code + "/"), repo("eng-org", "docs", in: infra),
            repo("sales-org", "deals", in: code), repo("data-org", "etl", in: code), repo("eng-org", "tools", in: personal)
        ]

        let left = try XCTUnwrap(reposLeft("eng-org", in: sources, repos: repos))
        XCTAssertEqual(left, LeftRepos(folders: [code], count: 2, movable: 2))
        XCTAssertEqual(OrganizationRows.stillIn(left), "2 repos are still in /Users/someone/Code.")
        XCTAssertEqual(OrganizationRows.moveThem(count: left.movable), "Move them")
        XCTAssertNil(reposLeft("data-org", in: sources, repos: repos))
        XCTAssertNil(reposLeft("eng-org", in: sources, repos: [repo("eng-org", "docs", in: infra)]))

        let both = try XCTUnwrap(reposLeft("eng-org", in: sources, repos: [repo("eng-org", "api", in: old), repo("eng-org", "web", in: code)]))
        XCTAssertEqual(OrganizationRows.stillIn(both), "2 repos are still in /Users/someone/Code and /Users/someone/Old.")
        XCTAssertEqual(OrganizationRows.stillIn(LeftRepos(folders: [old], count: 1)), "1 repo is still in /Users/someone/Old.")
        XCTAssertEqual(OrganizationRows.moveThem(count: 1), "Move it")
        XCTAssertEqual(OrganizationRows.leftFolders(of: sources.orgs[0]), [code, old])
    }

    // Move them is offered only for repos that could move: on the same drive, with their names free in the org's folder.
    func testOnlyLeftReposThatCouldMoveAreOfferedToMove() throws {
        let sources = RepoSources(orgs: [OrgFolder(owner: "eng-org", folderPath: infra, enabled: true, leftIn: [code, personal])], other: nil)
        let repos = [repo("eng-org", "api", in: code), repo("eng-org", "web", in: personal)]

        XCTAssertEqual(reposLeft("eng-org", in: sources, repos: repos, taken: ["API"], otherDrive: [personal])?.movable, 0)
        XCTAssertEqual(reposLeft("eng-org", in: sources, repos: repos, taken: ["api"])?.movable, 1)
        XCTAssertEqual(reposLeft("eng-org", in: sources, repos: repos, taken: ["API"], otherDrive: [personal])?.count, 2)
    }

    // MARK: Organizations you're not in

    private let cloning = RepoSources(
        orgs: [
            OrgFolder(owner: "eng-org", folderPath: "/Users/someone/Code", enabled: true),
            OrgFolder(owner: "old-org", folderPath: "/Users/someone/Code", enabled: true)
        ],
        other: nil
    )

    private func leftRow(_ memberships: Memberships, sources: RepoSources? = nil, judging: Bool = true, login: String? = nil) throws -> OrgRow {
        let rows = OrganizationRows.rows(
            sources: sources ?? cloning, memberships: memberships, defaultFolder: personal, judging: judging, login: login
        )
        return try XCTUnwrap(rows.first { $0.owner.lowercased() == "old-org" || $0.owner.lowercased() == login?.lowercased() })
    }

    func testACompleteListingWithoutAnOrgThatClonesSaysSoAndOffersToStop() throws {
        let row = try leftRow(Memberships(logins: ["eng-org"], ssoHidden: []))

        XCTAssertEqual(row.subtitle, "You're not a member of this organization, so only repos you can still see are cloned.")
        XCTAssertTrue(row.offersStoppingCloning)
        XCTAssertTrue(row.clones)
        XCTAssertEqual(OrganizationRows.stopCloning, "Stop cloning")
        XCTAssertNil(OrganizationRows.listNote(memberships: Memberships(logins: ["eng-org"], ssoHidden: []), sources: cloning, isLoading: false))
    }

    func testStoppingCloningTurnsOnlyThatOrgOffAndCanBeChosenAgain() throws {
        let stopped = OrganizationRows.stoppingCloning("Old-Org", in: cloning)

        XCTAssertEqual(stopped.orgs.map(\.clones), [true, false])
        XCTAssertEqual(stopped.orgs.map(\.enabled), [true, true])
        let row = try leftRow(Memberships(logins: ["eng-org"], ssoHidden: []), sources: stopped)
        XCTAssertEqual(row.subtitle, OrganizationRows.notMemberSubtitle)
        XCTAssertFalse(row.offersStoppingCloning)
        XCTAssertTrue(row.offersChoosingRepos)
        XCTAssertTrue(row.removable)
    }

    // A hidden org that couldn't be named, or an empty list while orgs clone, may leave out an org you're in.
    func testAnIncompleteListingSaysNothingAboutAnOrgItLeavesOut() throws {
        for memberships in [Memberships(logins: ["eng-org"], ssoHidden: [], unnamedHidden: 1), Memberships(logins: [], ssoHidden: [])] {
            let row = try leftRow(memberships)
            XCTAssertNil(row.subtitle)
            XCTAssertFalse(row.notMember)
            XCTAssertFalse(row.offersStoppingCloning)
            XCTAssertFalse(row.removable)
            XCTAssertEqual(
                OrganizationRows.listNote(memberships: memberships, sources: cloning, isLoading: false),
                "Couldn't get your organizations from GitHub, so some may be missing."
            )
        }
    }

    // A fine-grained token lists no orgs at all, so an empty list says nothing about the orgs you ticked, cloning or not.
    func testAnEmptyListIsCompleteOnlyWhenNoOrgIsTicked() throws {
        let nothingClones = OrganizationRows.stoppingCloning("old-org", in: OrganizationRows.stoppingCloning("eng-org", in: cloning))
        let empty = Memberships(logins: [], ssoHidden: [])
        let rows = OrganizationRows.rows(sources: nothingClones, memberships: empty, defaultFolder: code)

        XCTAssertFalse(OrganizationRows.isComplete(empty, sources: nothingClones))
        XCTAssertEqual(rows.map(\.notMember), [false, false])
        XCTAssertEqual(rows.map(\.subtitle), [OrganizationRows.notCloningSubtitle, OrganizationRows.notCloningSubtitle])
        XCTAssertTrue(OrganizationRows.isComplete(empty, sources: OrganizationRows.unticking("old-org", in: OrganizationRows.unticking("eng-org", in: cloning))))
    }

    func testNothingIsSaidAboutMembershipsUntilWhatsNewIsDecided() throws {
        let row = try leftRow(Memberships(logins: ["eng-org"], ssoHidden: []), judging: false)

        XCTAssertNil(row.subtitle)
        XCTAssertFalse(row.offersStoppingCloning)
    }

    // Your own GitHub account isn't an org, so there are no org repos to choose for it.
    func testYourOwnAccountNeverOffersChoosingRepos() throws {
        let sources = RepoSources(orgs: [OrgFolder(owner: "jdoe", folderPath: code, enabled: true, clones: false)], other: nil)
        let row = try leftRow(Memberships(logins: ["eng-org"], ssoHidden: []), sources: sources, login: "JDoe")

        XCTAssertTrue(row.isOwnLogin)
        XCTAssertEqual(row.subtitle, OrganizationRows.ownAccountNote)
        XCTAssertFalse(row.offersChoosingRepos)
    }

    // MARK: Owners that aren't organizations

    // A user account typed into 1.0.1's list has no organization repos, so nothing is said about memberships or cloning for it.
    func testAnOwnerGitHubHasNoOrganizationForSaysSoAndOffersNoCloning() throws {
        let sources = RepoSources(
            orgs: [
                OrgFolder(owner: "pat", folderPath: code, enabled: true),
                OrgFolder(owner: "Sam", folderPath: code, enabled: true, clones: false),
                OrgFolder(owner: "eng-org", folderPath: code, enabled: true)
            ],
            other: nil
        )
        let rows = OrganizationRows.rows(
            sources: sources, memberships: Memberships(logins: ["eng-org"], ssoHidden: []), defaultFolder: code, notOrganizations: ["pat", "sam"]
        )

        for owner in ["pat", "Sam"] {
            let row = try row(owner, in: rows)
            XCTAssertTrue(row.notOrganization)
            XCTAssertEqual(row.subtitle, OrganizationRows.notOrganizationNote)
            XCTAssertFalse(row.offersStoppingCloning)
            XCTAssertFalse(row.offersChoosingRepos)
            XCTAssertTrue(row.removable)
        }
        XCTAssertNil(try row("eng-org", in: rows).subtitle)
    }

    func testItSaysSoBeforeMembershipsAreKnownOrJudged() throws {
        let sources = RepoSources(orgs: [OrgFolder(owner: "pat", folderPath: code, enabled: true)], other: nil)

        for judging in [true, false] {
            let rows = OrganizationRows.rows(sources: sources, memberships: nil, defaultFolder: code, judging: judging, notOrganizations: ["pat"])
            XCTAssertEqual(try row("pat", in: rows).subtitle, OrganizationRows.notOrganizationNote)
        }
    }

    // Someone in no organizations whose ticked rows are only accounts has nothing missing from the list.
    func testAnEmptyListIsCompleteWhenOnlyAccountsAreTicked() {
        let accounts = RepoSources(
            orgs: [OrgFolder(owner: "jdoe", folderPath: code, enabled: true), OrgFolder(owner: "pat", folderPath: code, enabled: true)], other: nil
        )
        let empty = Memberships(logins: [], ssoHidden: [])

        XCTAssertTrue(OrganizationRows.isComplete(empty, sources: accounts, login: "JDoe", notOrganizations: ["pat"]))
        XCTAssertNil(OrganizationRows.listNote(memberships: empty, sources: accounts, isLoading: false, login: "jdoe", notOrganizations: ["pat"]))
        XCTAssertFalse(OrganizationRows.isComplete(empty, sources: accounts, login: "jdoe"))
    }

    // GitHub's organization endpoints don't follow a rename, so an org that used to list and now answers 404 says what likely happened.
    func testAnOrganizationThatListedBeforeAndIsGoneNowSaysSo() throws {
        let sources = RepoSources(
            orgs: [OrgFolder(owner: "acme-old", folderPath: code, enabled: true), OrgFolder(owner: "pat", folderPath: code, enabled: true)],
            other: nil
        )
        let rows = OrganizationRows.rows(
            sources: sources, memberships: nil, defaultFolder: code, notOrganizations: ["acme-old", "pat"], listedOwners: ["acme-old"]
        )

        XCTAssertEqual(try row("acme-old", in: rows).subtitle, "GitHub can't find acme-old anymore. If it was renamed, turn on its new name below, then remove this row.")
        XCTAssertEqual(try row("pat", in: rows).subtitle, OrganizationRows.notOrganizationNote)
        XCTAssertEqual(OrganizationRows.gone(sources, notOrganizations: ["acme-old", "pat"], listedOwners: ["acme-old"]), ["acme-old"])
    }

    // The note says to tick the new name below, so a renamed org must show up unticked after the saved rows once memberships load.
    func testARenamedOrganizationShowsUpUntickedBelowTheGoneRow() throws {
        let sources = RepoSources(
            orgs: [OrgFolder(owner: "acme-old", folderPath: code, enabled: true), OrgFolder(owner: "acme-web", folderPath: code, enabled: true)],
            other: nil
        )
        let rows = OrganizationRows.rows(
            sources: sources, memberships: Memberships(logins: ["acme-web", "acme-new"], ssoHidden: []), defaultFolder: code,
            notOrganizations: ["acme-old"], listedOwners: ["acme-old", "acme-web"]
        )

        let gone = try XCTUnwrap(rows.firstIndex { $0.owner == "acme-old" })
        let renamed = try XCTUnwrap(rows.firstIndex { $0.owner == "acme-new" })
        XCTAssertGreaterThan(renamed, gone)
        XCTAssertFalse(rows[renamed].enabled)
        XCTAssertFalse(rows[renamed].isSaved)
        XCTAssertTrue(rows[gone].removable)
    }

    func testTheMenuMentionsGoneOrganizationsWithoutAlarm() {
        XCTAssertEqual(AccessGuidance.goneNotice([]), nil)
        XCTAssertEqual(AccessGuidance.goneNotice(["acme-old"]), "GitHub can't find acme-old anymore. If it was renamed, turn on its new name in Settings.")
        XCTAssertEqual(
            AccessGuidance.goneNotice(["acme-old", "acme-older"]),
            "GitHub can't find 2 organizations anymore. If they were renamed, turn on their new names in Settings."
        )
    }
}
