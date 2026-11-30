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

        XCTAssertEqual(try row("sales-org", in: unknown).subtitle, "Repos already here keep syncing. Nothing else is cloned.")
        XCTAssertFalse(unknown.contains(where: \.offersChoosingRepos))
        XCTAssertTrue(try row("sales-org", in: rows()).offersChoosingRepos)
    }

    // MARK: Subtitles

    func testOwnersThatArentYourOrgsSayReposKeepSyncingAndNothingIsCloned() throws {
        let stranger = try row("someone", in: rows())

        XCTAssertTrue(stranger.notMember)
        XCTAssertEqual(stranger.subtitle, "Not one of your organizations. Repos already here keep syncing. Nothing new is cloned.")
        XCTAssertFalse(stranger.offersChoosingRepos)
    }

    func testATickedOrgThatDoesntCloneSaysSoAndOffersCloning() throws {
        let sales = try row("sales-org", in: rows())

        XCTAssertEqual(sales.subtitle, "Repos already here keep syncing. Nothing else is cloned.")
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
}
