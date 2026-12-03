import XCTest
@testable import RepoSync

final class WhatsNewTests: XCTestCase {
    private let home = FileManager.default.homeDirectoryForCurrentUser.path
    private var code: String { home + "/Code" }
    private var infra: String { home + "/Code/infra" }

    private func local(_ name: String, owner: String, in folder: String) -> RepoRef {
        RepoRef(name: name, url: URL(fileURLWithPath: RepoPaths.path(of: name, in: folder)), owner: owner, folder: folder)
    }

    // MARK: When it shows

    func testShowsOnlyOnceForSomeoneSetUpInTwoOrMoreOrganizations() {
        XCTAssertTrue(WhatsNew.shouldShow(shown: false, hasSources: true, memberships: ["eng", "data"]))
        XCTAssertFalse(WhatsNew.shouldShow(shown: true, hasSources: true, memberships: ["eng", "data"]))
        XCTAssertFalse(WhatsNew.shouldShow(shown: false, hasSources: false, memberships: ["eng", "data"]))
        XCTAssertFalse(WhatsNew.shouldShow(shown: false, hasSources: true, memberships: ["eng"]))
        XCTAssertFalse(WhatsNew.shouldShow(shown: false, hasSources: true, memberships: []))
    }

    func testWaitsForALaunchWhereTheOrganizationListingSucceeds() {
        XCTAssertFalse(WhatsNew.shouldShow(shown: false, hasSources: true, memberships: nil))
    }

    func testOneOrganizationSpelledTwoWaysCountsOnce() {
        XCTAssertFalse(WhatsNew.shouldShow(shown: false, hasSources: true, memberships: ["Eng", "eng"]))
    }

    func testBodyCountsTheOrganizations() {
        XCTAssertEqual(
            WhatsNew.body(organizations: 3),
            "You're in 3 organizations on GitHub. Tick the ones to sync and pick a folder for each. They can all share one folder."
        )
    }

    // MARK: Rows

    private var migrated: RepoSources {
        RepoSources(orgs: [OrgFolder(owner: "eng", folderPath: code, enabled: true)], other: OtherRepos(enabled: true, folderPath: code))
    }

    private let three = Memberships(logins: ["eng", "web", "data"], ssoHidden: [])

    func testMigratedOrgsComeFirstTickedAndNewOnesFollowUntickedOnTheCurrentFolder() {
        let draft = WhatsNew.draft(sources: migrated, memberships: three, defaultFolder: "/elsewhere")

        XCTAssertEqual(draft.orgs, [
            OrgFolder(owner: "eng", folderPath: code, enabled: true),
            OrgFolder(owner: "data", folderPath: code, enabled: false),
            OrgFolder(owner: "web", folderPath: code, enabled: false)
        ])
        XCTAssertEqual(draft.other, migrated.other)
    }

    func testSubtitlesSayWhatSyncsNowAndWhatTheNewOrgsHave() {
        let draft = WhatsNew.draft(sources: migrated, memberships: three, defaultFolder: code)
        let repos = [
            local("api", owner: "eng", in: code), local("web-app", owner: "ENG", in: code),
            local("site", owner: "web", in: code), local("cms", owner: "web", in: code)
        ]

        let rows = WhatsNew.rows(draft: draft, saved: migrated, memberships: three, local: repos, repoCounts: ["web": 14, "data": 31])

        XCTAssertEqual(rows.map(\.owner), ["eng", "data", "web"])
        XCTAssertEqual(rows.map(\.enabled), [true, false, false])
        XCTAssertEqual(rows.map(\.subtitle), ["Syncing 2 repos now", "31 repos", "14 repos, 2 already in ~/Code"])
    }

    func testANewOrgWhoseRepoCountIsntKnownYetStillSaysWhatsOnDisk() {
        let draft = WhatsNew.draft(sources: migrated, memberships: three, defaultFolder: code)
        let repos = [local("site", owner: "web", in: code), local("cms", owner: "web", in: infra)]

        let rows = WhatsNew.rows(draft: draft, saved: migrated, memberships: three, local: repos, repoCounts: [:])

        XCTAssertEqual(rows.map(\.subtitle), [nil, nil, "2 repos already in ~/Code and ~/Code/infra"])
    }

    // What's new comes before anything is said about memberships, so an owner you don't belong to reads like any saved row.
    func testAMigratedOrgThatDoesntCloneAndAnOwnerYouDontBelongToKeepTheirSettingsSubtitles() {
        let saved = RepoSources(
            orgs: [
                OrgFolder(owner: "eng", folderPath: code, enabled: true, clones: false),
                OrgFolder(owner: "jdoe", folderPath: code, enabled: true, clones: false)
            ],
            other: nil
        )
        let memberships = Memberships(logins: ["eng", "web"], ssoHidden: ["data"])
        let draft = WhatsNew.draft(sources: saved, memberships: memberships, defaultFolder: code)

        let rows = WhatsNew.rows(draft: draft, saved: saved, memberships: memberships, local: [], repoCounts: [:])

        XCTAssertEqual(rows.map(\.owner), ["eng", "jdoe", "data", "web"])
        XCTAssertEqual(rows.map(\.subtitle), [OrganizationRows.notCloningSubtitle, OrganizationRows.notCloningSubtitle, nil, nil])
        XCTAssertEqual(rows.map(\.ssoHidden), [false, false, true, false])
    }

    func testOnlyNewOrgsYouCanListHaveTheirReposCounted() {
        let memberships = Memberships(logins: ["eng", "web"], ssoHidden: ["data"])
        let saved = RepoSources(
            orgs: [OrgFolder(owner: "eng", folderPath: code, enabled: true), OrgFolder(owner: "old", folderPath: code, enabled: false)],
            other: nil
        )
        let draft = WhatsNew.draft(sources: saved, memberships: Memberships(logins: ["eng", "web", "old"], ssoHidden: ["data"]), defaultFolder: code)

        XCTAssertEqual(WhatsNew.ownersToCount(draft: draft, saved: saved, memberships: memberships), ["web"])
        XCTAssertEqual(
            WhatsNew.ownersToCount(draft: draft, saved: saved, memberships: Memberships(logins: ["eng", "web", "old"], ssoHidden: [])),
            ["old", "web"]
        )
    }

    // MARK: Continue

    func testUntouchedChoicesChangeNothing() {
        let draft = WhatsNew.draft(sources: migrated, memberships: three, defaultFolder: code)

        let commit = WhatsNew.committing(draft: draft, saved: migrated, memberships: three)

        XCTAssertEqual(commit.sources, migrated)
        XCTAssertEqual(commit.folders, [])
        XCTAssertEqual(commit.choosing, [])
    }

    func testATickedNewOrgIsAddedWithoutCloningUntilItsReposAreChosenAndChecksForReposElsewhere() {
        let draft = OrgDraft.choosingFolder(infra, for: "web", in: OrgDraft.ticking("web", true, in: WhatsNew.draft(
            sources: migrated, memberships: three, defaultFolder: code
        )))

        let commit = WhatsNew.committing(draft: draft, saved: migrated, memberships: three)

        XCTAssertEqual(commit.sources.orgs, [
            OrgFolder(owner: "eng", folderPath: code, enabled: true),
            OrgFolder(owner: "web", folderPath: infra, enabled: true, clones: false)
        ])
        XCTAssertEqual(commit.folders, [FolderTarget(owner: "web", folder: infra, checksMoves: true, changesFolder: false)])
        XCTAssertEqual(commit.choosing, ["web"])
    }

    func testAKeptTickedOrgThatDidntCloneGoesOnToChooseItsRepos() {
        let saved = RepoSources(orgs: [OrgFolder(owner: "eng", folderPath: code, enabled: true, clones: false)], other: nil)
        let draft = WhatsNew.draft(sources: saved, memberships: three, defaultFolder: code)

        let commit = WhatsNew.committing(draft: draft, saved: saved, memberships: three)

        XCTAssertEqual(commit.sources, saved)
        XCTAssertEqual(commit.choosing, ["eng"])
    }

    func testRetickingAnOrgUntickedEarlierHoldsItsCloningUntilItsReposAreChosen() {
        let saved = RepoSources(
            orgs: [OrgFolder(owner: "eng", folderPath: code, enabled: true), OrgFolder(owner: "web", folderPath: code, enabled: false)],
            other: nil
        )
        let draft = OrgDraft.ticking("web", true, in: WhatsNew.draft(sources: saved, memberships: three, defaultFolder: code))

        let commit = WhatsNew.committing(draft: draft, saved: saved, memberships: three)

        XCTAssertEqual(commit.sources.orgs, [
            OrgFolder(owner: "eng", folderPath: code, enabled: true),
            OrgFolder(owner: "web", folderPath: code, enabled: true, clones: false)
        ])
        XCTAssertEqual(commit.choosing, ["web"])
    }

    func testAnOwnerYouDontBelongToNeverStartsCloning() {
        let saved = RepoSources(orgs: [OrgFolder(owner: "jdoe", folderPath: code, enabled: true, clones: false)], other: nil)
        let draft = WhatsNew.draft(sources: saved, memberships: three, defaultFolder: code)

        XCTAssertEqual(WhatsNew.committing(draft: draft, saved: saved, memberships: three).choosing, [])
    }

    func testAFolderChangeOnATickedOrgAsksAboutMovesAndAnUntickedOneJustChanges() {
        let saved = RepoSources(
            orgs: [OrgFolder(owner: "eng", folderPath: code, enabled: true), OrgFolder(owner: "data", folderPath: code, enabled: true)],
            other: nil
        )
        var draft = WhatsNew.draft(sources: saved, memberships: three, defaultFolder: code)
        draft = OrgDraft.choosingFolder(infra, for: "eng", in: draft)
        draft = OrgDraft.choosingFolder(infra, for: "data", in: OrgDraft.ticking("data", false, in: draft))

        let commit = WhatsNew.committing(draft: draft, saved: saved, memberships: three)

        XCTAssertEqual(commit.sources.orgs, [
            OrgFolder(owner: "eng", folderPath: code, enabled: true),
            OrgFolder(owner: "data", folderPath: code, enabled: false)
        ])
        XCTAssertEqual(commit.folders, [
            FolderTarget(owner: "eng", folder: infra, checksMoves: true, changesFolder: true),
            FolderTarget(owner: "data", folder: infra, checksMoves: false, changesFolder: true)
        ])
    }

    // MARK: New installs

    func testWithSeveralOrgsNothingStartsTickedAndEveryRowUsesTheSameFolder() {
        let draft = NewInstall.draft(memberships: Memberships(logins: ["web", "eng"], ssoHidden: ["data"]), folder: code)

        XCTAssertEqual(draft.orgs, [
            OrgFolder(owner: "data", folderPath: code, enabled: false),
            OrgFolder(owner: "eng", folderPath: code, enabled: false),
            OrgFolder(owner: "web", folderPath: code, enabled: false)
        ])
        XCTAssertEqual(draft.other, OtherRepos(enabled: false, folderPath: code))
        XCTAssertFalse(NewInstall.canContinue(draft))
        XCTAssertTrue(NewInstall.canContinue(OrgDraft.ticking("eng", true, in: draft)))
        XCTAssertTrue(NewInstall.canContinue(OrganizationRows.settingOther(enabled: true, folder: code, in: draft)))
    }

    func testSetupExplainsOtherReposWhetherOrNotTheyAreTicked() {
        let line = "Personal repos and forks already in this folder. Kept pulled, never cloned."
        XCTAssertEqual(NewInstall.otherReposLine, line)
    }

    func testSetupAsksWhichOrganizationsAndWhere() {
        XCTAssertEqual(NewInstall.title, "Which organizations, and where?")
        XCTAssertEqual(
            NewInstall.body,
            "Pick the organizations to sync and a folder for each. Repo Sync never moves or deletes repos that are already there."
        )
    }

    func testInOneOrgItStartsTicked() {
        let draft = NewInstall.draft(memberships: Memberships(logins: ["eng"], ssoHidden: []), folder: code)

        XCTAssertEqual(draft.orgs, [OrgFolder(owner: "eng", folderPath: code, enabled: true)])
        XCTAssertTrue(NewInstall.canContinue(draft))
    }

    func testInNoOrgOtherReposStartTicked() {
        let draft = NewInstall.draft(memberships: Memberships(logins: [], ssoHidden: []), folder: code)

        XCTAssertEqual(draft, RepoSources(orgs: [], other: OtherRepos(enabled: true, folderPath: code)))
    }

    func testANewInstallSavesOnlyTickedRowsWhichCloneOnlyOnceTheirReposAreChosen() {
        var draft = NewInstall.draft(memberships: Memberships(logins: ["eng", "web"], ssoHidden: []), folder: code)
        draft = OrgDraft.choosingFolder(infra, for: "web", in: OrgDraft.ticking("web", true, in: draft))

        XCTAssertEqual(
            NewInstall.committing(draft), RepoSources(orgs: [OrgFolder(owner: "web", folderPath: infra, enabled: true, clones: false)], other: nil)
        )
        XCTAssertEqual(
            NewInstall.committing(OrganizationRows.settingOther(enabled: true, folder: code, in: draft)).other,
            OtherRepos(enabled: true, folderPath: code)
        )
    }

    // MARK: Choose repos

    private func choice(_ name: String, selected: Bool = true, here: Bool = false, archived: Bool = false, sizeKB: Int = 100) -> RepoChoice {
        RepoChoice(
            repo: GitHubRepo(name: name, cloneURL: URL(string: "https://github.com/eng/\(name).git")!, sizeKB: sizeKB, archived: archived, owner: "eng"),
            selected: selected, alreadyHere: here, path: "\(code)/\(name)"
        )
    }

    private func org(_ name: String, _ choices: [RepoChoice], state: ReposLoadState = .loaded) -> OrgRepos {
        OrgRepos(org: name, folder: code, state: state, choices: choices, expanded: false)
    }

    func testSelectionIsAllSomeOrNoneOfTheSelectableRepos() {
        XCTAssertEqual(org("eng", [choice("a"), choice("old", selected: false, archived: true)]).selection, .all)
        XCTAssertEqual(org("eng", [choice("a"), choice("b", selected: false)]).selection, .some)
        XCTAssertEqual(org("eng", [choice("a", selected: false)]).selection, .none)
        XCTAssertEqual(org("eng", [], state: .loading).selection, .none)
    }

    func testTogglingAMixedOrgTicksEverySelectableRepoAndTogglingAFullOneClearsIt() {
        let mixed = org("eng", [choice("a"), choice("b", selected: false), choice("old", selected: false, archived: true)])

        let ticked = mixed.toggled()
        XCTAssertEqual(ticked.choices.map(\.selected), [true, true, false])
        XCTAssertEqual(ticked.toggled().choices.map(\.selected), [false, false, false])
        XCTAssertEqual(mixed.toggled().toggled().toggled().selection, .all)
    }

    func testAnArchivedRepoThatIsntHereCanNeverBeTicked() {
        let repos = org("eng", [choice("old", selected: false, archived: true), choice("kept", here: true, archived: true)])

        XCTAssertEqual(repos.setting("old", selected: true).choices.map(\.selected), [false, true])
        XCTAssertEqual(repos.selecting(true).choices.map(\.selected), [false, true])
    }

    func testBulkTickingAndTheOrgCheckboxCoverOnlyReposThatWouldClone() {
        let repos = org("eng", [choice("a"), choice("b", selected: false), choice("here", here: true)])

        XCTAssertEqual(repos.selecting(false).choices.map(\.selected), [false, false, true])
        XCTAssertEqual(repos.selecting(true).choices.map(\.selected), [true, true, true])
        XCTAssertEqual(repos.setting("b", selected: true).setting("here", selected: false).selection, .all)
        XCTAssertEqual(repos.toggled().choices.map(\.selected), [true, true, true])
        XCTAssertFalse(ChooseRepos.offersBulkTicking([org("eng", [choice("here", here: true)])]))
        XCTAssertTrue(ChooseRepos.offersBulkTicking([repos]))
    }

    func testAnUntickedRepoThatsHereSaysItWontSync() {
        let repos = org("eng", [choice("a"), choice("here", selected: false, here: true), choice("kept", here: true)])

        XCTAssertEqual(ChooseRepos.meta(repos), "1 of 1 ticked · 102 KB · 2 already here, 1 won't sync")
        XCTAssertEqual(ChooseRepos.summary([repos]), "1 of 1 ticked · about 102 KB · 2 already here, 1 won't sync")
        XCTAssertEqual(repos.choices.map(ChooseRepos.trailing), ["102 KB", "Won't sync", "Already here"])
        XCTAssertEqual(ChooseRepos.meta(org("eng", [choice("here", selected: false, here: true)])), "Already here, won't sync")
    }

    func testCountsAndSizesCoverOnlyWhatWillClone() {
        let repos = org("eng", [
            choice("a", sizeKB: 100), choice("b", here: true, sizeKB: 20), choice("c", selected: false, sizeKB: 5000),
            choice("old", selected: false, archived: true, sizeKB: 9)
        ])

        XCTAssertEqual(repos.cloneable.map(\.repo.name), ["a", "c"])
        XCTAssertEqual(repos.cloneCount, 1)
        XCTAssertEqual(repos.cloneSize, 100)
        XCTAssertEqual(repos.hereCount, 1)
        XCTAssertEqual(ChooseRepos.meta(repos), "1 of 2 ticked · 102 KB · 1 already here")
    }

    func testTheTopLineCountsEveryLoadedOrgAndSetsReposAlreadyHereApart() {
        let orgs = [
            org("eng", [choice("a", sizeKB: 400_000), choice("b", selected: false)]),
            org("web", [choice("c", sizeKB: 250_000), choice("d", here: true, sizeKB: 900_000)]),
            org("data", [], state: .failed("nope"))
        ]

        XCTAssertEqual(ChooseRepos.summary(orgs), "2 of 3 ticked · about 666 MB · 1 already here")
        XCTAssertEqual(ChooseRepos.summary([org("eng", [choice("a", selected: false)])]), "0 of 1 ticked")
    }

    func testReopeningWithEverythingHereSaysSoInsteadOfCountingIt() {
        let allHere = [org("eng", [choice("a", here: true), choice("b", here: true)]), org("web", [choice("c", here: true)])]

        XCTAssertEqual(ChooseRepos.summary(allHere), "All 3 repos are already here")
        XCTAssertEqual(ChooseRepos.summary([org("web", [choice("c", here: true)])]), "1 repo is already here")
        XCTAssertEqual(ChooseRepos.meta(allHere[0]), "All 2 already here")
        XCTAssertEqual(ChooseRepos.meta(allHere[1]), "Already here")
        XCTAssertEqual(allHere.reduce(0) { $0 + $1.cloneCount }, 0)
    }

    func testEmptyAndUnloadedOrgsHaveNothingToCount() {
        XCTAssertEqual(ChooseRepos.summary([org("eng", [])]), "No repos")
        XCTAssertEqual(ChooseRepos.meta(org("eng", [])), "No repos")
        XCTAssertNil(ChooseRepos.summary([org("eng", [], state: .loading), org("web", [], state: .failed("nope"))]))
    }

    func testTheScreenSaysTickEverywhere() {
        XCTAssertEqual(ChooseRepos.tickAll, "Tick all")
        XCTAssertEqual(ChooseRepos.untickAll, "Untick all")
        XCTAssertEqual(ChooseRepos.introFromSettings, "Untick anything you don't want to clone.")
        XCTAssertEqual(ChooseRepos.nothingTicked(inSettings: true), "No organizations are ticked in Settings, so there's nothing to clone.")
        XCTAssertEqual(ChooseRepos.nothingTicked(inSettings: false), "No organizations are ticked, so there's nothing to clone.")
    }

    func testOrgsThatCouldntLoadAreNamedUnlessTheyCloneAlready() {
        var cloning = org("ops", [], state: .failed("nope"))
        cloning.clonesAlready = true
        let orgs = [org("eng", [choice("a")]), org("data", [], state: .failed("nope")), org("research", [], state: .ssoRequired(nil)), cloning]

        XCTAssertEqual(ChooseRepos.notCloning(orgs), ["data", "research"])
    }

    func testTheDoneStepNotePluralizes() {
        XCTAssertNil(ChooseRepos.notCloningNote([]))
        XCTAssertEqual(
            ChooseRepos.notCloningNote(["acme-data"]),
            "acme-data isn't cloning yet because its repos couldn't load. Choose its repos later in Settings."
        )
        XCTAssertEqual(
            ChooseRepos.notCloningNote(["acme-data", "acme-research"]),
            "acme-data and acme-research aren't cloning yet because their repos couldn't load. Choose their repos later in Settings."
        )
        XCTAssertEqual(
            ChooseRepos.notCloningNote(["a", "b", "c", "d"]),
            "4 organizations aren't cloning yet because their repos couldn't load. Choose their repos later in Settings."
        )
    }

    func testOrgRowsSayWhileTheyLoadOrFail() {
        XCTAssertEqual(ChooseRepos.meta(org("eng", [], state: .loading)), "Loading…")
        XCTAssertNil(ChooseRepos.meta(org("eng", [], state: .failed("nope"))))
        XCTAssertEqual(ChooseRepos.disclosureLabel(org: "acme-engineering", expanded: false), "Show acme-engineering's repos")
        XCTAssertEqual(ChooseRepos.disclosureLabel(org: "acme-engineering", expanded: true), "Hide acme-engineering's repos")
        XCTAssertEqual(ChooseRepos.failed, "Couldn't load these repos")
        XCTAssertEqual(ChooseRepos.tryAgain, "Try again")
    }

    func testTheButtonCountsWhatWillClone() {
        XCTAssertEqual(ChooseRepos.buttonTitle(cloneCount: 0), "Continue without cloning")
        XCTAssertEqual(ChooseRepos.buttonTitle(cloneCount: 1), "Clone 1 repo")
        XCTAssertEqual(ChooseRepos.buttonTitle(cloneCount: 127), "Clone 127 repos")
    }

    func testAStepThatStartedUntickedJustContinues() {
        XCTAssertEqual(ChooseRepos.buttonTitle(cloneCount: 0, startsUnticked: true), "Continue")
        XCTAssertEqual(ChooseRepos.buttonTitle(cloneCount: 3, startsUnticked: true), "Clone 3 repos")
        XCTAssertEqual(ChooseRepos.nothingTickedYet, "Nothing is ticked yet, so nothing will be cloned.")
    }

    func testOnlyAHeldOrgWithNothingTickedAndNoChangeStartsUnticked() {
        var doubtful = choice("a", selected: false)
        doubtful.inDoubt = true
        let held = org("eng", [doubtful, choice("b", selected: false)])
        let ordinary = org("eng", [choice("a", selected: false)])
        let ticked = org("eng", [choice("a")])
        XCTAssertTrue(ChooseRepos.startsUnticked([held], ticksChanged: false))
        XCTAssertFalse(ChooseRepos.startsUnticked([held], ticksChanged: true))
        XCTAssertFalse(ChooseRepos.startsUnticked([ordinary], ticksChanged: false), "a step with no held org keeps its wording")
        XCTAssertFalse(ChooseRepos.startsUnticked([held, ticked], ticksChanged: false))
        XCTAssertFalse(ChooseRepos.startsUnticked([org("eng", [], state: .loading)], ticksChanged: false))
    }
}
