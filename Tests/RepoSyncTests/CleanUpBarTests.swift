import XCTest
@testable import RepoSync

final class CleanUpBarTests: XCTestCase {
    private func content(_ ticked: [CleanUpItem], hidden: Int = 0) -> CleanUpBarContent {
        CleanUpBarContent.make(ticked: ticked, hidden: hidden)
    }

    private func merged(_ count: Int, withFolders folders: Int = 0, ignored: [String] = []) -> [CleanUpItem] {
        (0..<count).map { CleanUpItem.sample("fix/\($0)", folder: $0 < folders ? .sample(branch: "fix/\($0)", ignored: ignored) : nil) }
    }

    private let folderOnly = CleanUpItem.sample(nil, folder: .sample(branch: "detached"), reason: .noBranch)

    // MARK: The bar

    func testNothingTickedSaysWhatToDo() {
        XCTAssertEqual(content([]).hint, "Tick branches to delete them")
        XCTAssertNil(content([]).button)
        XCTAssertNil(content([]).question)
        XCTAssertNil(content(merged(1)).hint)
    }

    func testTheButtonCountsBranchesAndFolders() {
        XCTAssertEqual(content(merged(1)).button, "Delete 1 branch")
        XCTAssertEqual(content(merged(6, withFolders: 2)).button, "Delete 6 branches and 2 folders")
        XCTAssertEqual(content([folderOnly]).button, "Delete 1 folder")
        XCTAssertEqual(content(merged(2) + [folderOnly]).button, "Delete 2 branches and 1 folder")
    }

    func testCommitsOnThisMacAloneAreCountedTogether() {
        let two = CleanUpItem.sample("spike/a", reason: .onlyHere(2), unmerged: 2, onlyHere: 2), one = CleanUpItem.sample("spike/b", reason: .onlyHere(1), unmerged: 3, onlyHere: 1)
        XCTAssertEqual(content([two]).warning, "2 commits exist only on this Mac")
        XCTAssertEqual(content([one]).warning, "1 commit exists only on this Mac")
        XCTAssertEqual(content([two, one] + merged(3)).warning, "3 commits exist only on this Mac")
        XCTAssertNil(content(merged(3, withFolders: 1)).warning)
    }

    // Its changes are on main, so nothing is lost with the commits.
    func testAReadyRowsOwnCommitsNeitherWarnNorAsk() {
        let same = CleanUpItem.sample("fix/a", reason: .sameChanges("main"), onlyHere: 2)
        XCTAssertNil(content([same]).warning)
        XCTAssertNil(content([same]).question)
    }

    func testACountGitCouldntReadIsNeverShownAsANumber() {
        let unread = CleanUpItem.sample("spike/a", reason: .notMerged, unmerged: 1, onlyHere: 1, isUnmergedCounted: false, isOnlyHereCounted: false)
        let two = CleanUpItem.sample("spike/b", reason: .onlyHere(2), unmerged: 2, onlyHere: 2)
        for ticked in [[unread], [unread, two]] {
            XCTAssertEqual(content(ticked).warning, "Some commits may exist only on this Mac")
        }
        let uncounted = CleanUpItem.sample("spike/c", reason: .closedUnmerged(64), unmerged: 1, isUnmergedCounted: false)
        XCTAssertEqual(content([uncounted]).question?.details.first, "Some commits aren't merged.")
    }

    func testRowsTheFilterHidesAreCounted() {
        XCTAssertEqual(content(merged(5), hidden: 3).hiddenNote, "3 hidden by the filter")
        XCTAssertNil(content(merged(5)).hiddenNote)
    }

    // MARK: The question

    func testItAsksAboutAnyFolderOrUnmergedCommitButNotMergedBranchesAlone() {
        XCTAssertNil(content(merged(6)).question)
        XCTAssertNotNil(content(merged(6, withFolders: 1)).question)
        XCTAssertNotNil(content([folderOnly]).question)
        XCTAssertNotNil(content(merged(6) + [CleanUpItem.sample("spike/a", reason: .closedUnmerged(64), unmerged: 1)]).question)
        XCTAssertNotNil(content([CleanUpItem.sample("spike/a", reason: .onlyHere(1), unmerged: 0, onlyHere: 1)]).question)
    }

    func testTheQuestionSaysWhatGoesAndWhatCanComeBack() throws {
        let one = try XCTUnwrap(content(merged(6, withFolders: 1)).question)
        XCTAssertEqual(one.title, "Delete 6 branches and 1 folder?")
        XCTAssertEqual(one.details, ["The folder goes for good.", "Branches can be put back for 30 days."])

        let two = try XCTUnwrap(content(merged(6, withFolders: 2, ignored: [".env", "build/"])).question)
        XCTAssertEqual(two.details, [
            "The folders go for good, with the files git ignores in them, such as .env.", "Branches can be put back for 30 days."
        ])
        XCTAssertEqual(try XCTUnwrap(content([folderOnly]).question).details, ["The folder goes for good."])
    }

    func testTheQuestionNamesOneIgnoredFileWhicheverFolderHasIt() throws {
        let ticked = [CleanUpItem.sample("fix/a", folder: .sample()), CleanUpItem.sample("fix/b", folder: .sample(ignored: ["dist/", ".env"]))]
        XCTAssertTrue(try XCTUnwrap(content(ticked).question).details[0].hasSuffix("such as dist/."))
    }

    func testUnmergedCommitsThatAreElsewhereTooAreSaidOnce() throws {
        let closed = CleanUpItem.sample("spike/a", reason: .closedUnmerged(64), unmerged: 3)
        XCTAssertEqual(try XCTUnwrap(content([closed]).question).details.first, "3 commits aren't merged.")
        XCTAssertNil(content([closed]).warning)
        let one = CleanUpItem.sample("spike/a", reason: .closedUnmerged(64), unmerged: 1)
        XCTAssertEqual(try XCTUnwrap(content([one]).question).details.first, "1 commit isn't merged.")
        let here = CleanUpItem.sample("spike/b", reason: .onlyHere(2), unmerged: 2, onlyHere: 2)
        XCTAssertEqual(try XCTUnwrap(content([here]).question).details, ["Branches can be put back for 30 days."], "the amber line already says it")
        XCTAssertEqual(try XCTUnwrap(content([here, closed]).question).details.first, "5 commits aren't merged.")
    }

    func testAQuestionAboutOneRowNamesIt() {
        func ask(_ item: CleanUpItem) -> String? { CleanUpQuestion(items: [item], isAboutOneRow: true).content(hidden: 0).question?.title }
        XCTAssertEqual(ask(.sample("spike/a", reason: .onlyHere(1), unmerged: 1, onlyHere: 1)), "Delete spike/a from api?")
        XCTAssertEqual(ask(.sample("fix/a", repo: "infra", folder: .sample())), "Delete fix/a and its folder from infra?")
        XCTAssertEqual(ask(folderOnly), "Delete the folder api-worktree from api?")
    }

    // MARK: While the question is open

    func testTheQuestionFollowsWhatIsTickedAndClosesWhenNothingIsLeft() throws {
        let items = merged(2, withFolders: 2)
        let ticks = CleanUpTicks().reading(items, loaded: true).toggling(Set(items.map(\.id)), in: items)
        let asked = CleanUpQuestion(items: items)
        XCTAssertEqual(asked.following(ticks, in: items), asked)

        let one = [items[0]]
        XCTAssertEqual(asked.following(ticks.reading(one, loaded: true), in: one)?.items, one)
        XCTAssertNil(asked.following(ticks.reading([], loaded: true), in: []))
    }

    func testTheQuestionClosesWhenWhatIsLeftNeedsNone() {
        let items = merged(2, withFolders: 1)
        let ticks = CleanUpTicks().reading(items, loaded: true).toggling([items[1].id], in: items)
        XCTAssertNil(CleanUpQuestion(items: items).following(ticks, in: items))
    }

    func testAQuestionAboutOneRowClosesOnceThatRowIsAnotherWhateverIsTicked() {
        let row = CleanUpItem.sample("spike/a", reason: .onlyHere(1), unmerged: 1, onlyHere: 1), other = CleanUpItem.sample("fix/b", folder: .sample())
        let ticks = CleanUpTicks().reading([row, other], loaded: true).toggling([other.id], in: [row, other])
        let asked = CleanUpQuestion(items: [row], isAboutOneRow: true)
        XCTAssertEqual(asked.following(ticks, in: [row, other]), asked)
        let more = CleanUpItem.sample("spike/a", tip: "def", reason: .onlyHere(2), unmerged: 2, onlyHere: 2)
        XCTAssertNil(asked.following(ticks, in: [more, other]), "another last commit")
        let pushed = CleanUpItem.sample("spike/a", reason: .mergedInPullRequest(98), unmerged: 1, onlyHere: 1)
        XCTAssertNil(asked.following(ticks, in: [pushed, other]), "another group")
        let closed = CleanUpItem.sample("spike/a", reason: .closedUnmerged(64), unmerged: 1)
        XCTAssertEqual(asked.following(ticks, in: [closed, other])?.items, [closed])
        XCTAssertNil(asked.following(ticks, in: [other]))
        XCTAssertNil(asked.following(ticks, in: [CleanUpItem.sample("spike/a", reason: .stashed), other]))
    }

    func testDeleteWaitsWhileATickedFolderIsBeingRead() {
        XCTAssertFalse(content(merged(2, withFolders: 1)).isReading)
        XCTAssertTrue(content(merged(1) + [.sample("fix/b", folder: .sample(inspected: false), reason: .folderNotChecked)]).isReading)
    }
}
