import XCTest
@testable import RepoSync

final class CleanUpListTests: XCTestCase {
    private let ready = CleanUpItem.sample("fix/rate-limits")
    private let unmerged = CleanUpItem.sample("spike/new-cache", repo: "billing-service", reason: .onlyHere(2), unmerged: 2, onlyHere: 2)
    private let inUse = CleanUpItem.sample("feature/login-form", repo: "web-app", reason: .checkedOut)

    func testGroupsComeInOrderAndOnesWithNoRowsAreLeftOut() {
        let all = CleanUpList(items: [inUse, unmerged, ready], query: "")
        XCTAssertEqual(all.groups.map(\.group), [.ready, .lookFirst, .inUse])
        XCTAssertEqual(all.groups.map { $0.items.map(\.branch) }, [["fix/rate-limits"], ["spike/new-cache"], ["feature/login-form"]])
        XCTAssertEqual(CleanUpList(items: [inUse, ready], query: "").groups.map(\.group), [.ready, .inUse])
        XCTAssertTrue(CleanUpList(items: [], query: "").groups.isEmpty)
    }

    func testTheFilterMatchesReposBranchesAndAFolderOnNoBranch() {
        let folder = CleanUpItem.sample(nil, repo: "infra", folder: .sample(repo: "infra", branch: "detached"), reason: .noBranch)
        let items = [ready, unmerged, inUse, folder]
        func shown(_ query: String) -> [String?] { CleanUpList(items: items, query: query).shown.map(\.repoName) }
        XCTAssertEqual(shown("LIMITS"), ["api"])
        XCTAssertEqual(shown(" billing "), ["billing-service"])
        XCTAssertEqual(shown("infra-worktree"), ["infra"])
        XCTAssertEqual(shown(""), ["api", "billing-service", "web-app", "infra"])
        XCTAssertEqual(shown("zzz"), [])
    }

    func testTickedRowsTheFilterHidesAreCounted() {
        let items = [ready, unmerged]
        let ticks = CleanUpTicks().reading(items, loaded: true).toggling([ready.id], in: items).toggling([unmerged.id], in: items)
        XCTAssertEqual(CleanUpList(items: items, query: "").hidden(of: ticks.ticked(in: items)), 0)
        XCTAssertEqual(CleanUpList(items: items, query: "billing").hidden(of: ticks.ticked(in: items)), 1)
    }

    func testTheCheckButtonNeedsSeveralUncheckedFolders() {
        func unchecked(_ name: String) -> CleanUpItem { .sample(name, folder: .sample(branch: name, inspected: false), reason: .folderNotChecked) }
        XCTAssertNil(CleanUpCopy.checkFolders(CleanUpList(items: [unchecked("a"), unmerged], query: "").uncheckedIDs.count))
        XCTAssertEqual(CleanUpCopy.checkFolders(CleanUpList(items: [unchecked("a"), unchecked("b"), unmerged], query: "").uncheckedIDs.count), "Check 2 folders")
    }

    // MARK: Columns

    func testTheNarrowestWindowKeepsReasonsWholeAndLeavesNamesTheRest() {
        let narrow = CleanUpColumns(width: 471, longestName: 200), usual = CleanUpColumns(width: 597, longestName: 200)
        XCTAssertTrue(narrow.isCompact)
        XCTAssertFalse(usual.isCompact)
        for columns in [narrow, usual, CleanUpColumns(width: 576, longestName: 200), CleanUpColumns(width: 900, longestName: 200)] {
            XCTAssertGreaterThanOrEqual(columns.reason - columns.gutter, 165)
        }
        XCTAssertGreaterThanOrEqual(narrow.repo - narrow.gutter, 129)
        XCTAssertGreaterThanOrEqual(narrow.branch - narrow.gutter, 74)
        XCTAssertLessThanOrEqual(TickBox.width + narrow.repo + narrow.branch + narrow.reason + narrow.folder + narrow.age, 471)
        XCTAssertGreaterThanOrEqual(CleanUpColumns(width: 0, longestName: 200).branch, 0)
    }

    func testShortNamesInTheNarrowestWindowLeaveRoomForAWholeBranch() {
        func columns(_ names: [String], width: CGFloat = 471) -> CleanUpColumns {
            CleanUpColumns(width: width, longestName: names.map { RepoLabel.width($0, hint: nil) }.max() ?? 0)
        }
        let branch = ("fix/nav-focus" as NSString).size(withAttributes: [.font: NSFont.monospacedSystemFont(ofSize: TextSize.mono.rawValue, weight: .regular)]).width
        let short = columns(["web-app", "billing-service"]), long = columns(["web-app", "acme-web-storefront-checkout"])
        XCTAssertGreaterThanOrEqual(short.branch - short.gutter, branch)
        XCTAssertGreaterThanOrEqual(short.repo - short.gutter, RepoLabel.width("billing-service", hint: nil))
        XCTAssertEqual(short.repo + short.branch, long.repo + long.branch)
        XCTAssertEqual(short.reason, long.reason)
        XCTAssertEqual(long.repo - long.gutter, 129, "never wider than it was")
        XCTAssertGreaterThanOrEqual(columns(["a"]).repo - short.gutter, RepoLabel.width(CleanUpCopy.repoHead, hint: nil), "its head shows whole")
        XCTAssertEqual(columns(["a"], width: 597).repo, columns(["acme-web-storefront"], width: 597).repo, "a wider window has room for both")
        XCTAssertGreaterThan(RepoLabel.width("api", hint: "work"), RepoLabel.width("api", hint: nil))
    }

    // MARK: Words

    func testTheQuietLineAboveTheList() {
        func note(_ items: [CleanUpItem], canAsk: Bool = true, startedEmpty: Bool = true, hasTicks: Bool = false) -> String? {
            CleanUpCopy.note(items, canAskGitHub: canAsk, startedEmpty: startedEmpty, hasTicks: hasTicks)
        }
        XCTAssertNil(note([ready, inUse]))
        XCTAssertEqual(note([unmerged, inUse]), "Nothing is ready to delete.")
        XCTAssertEqual(note([ready], canAsk: false), "Pull requests weren't checked, so nothing is ticked.")
        XCTAssertEqual(note([unmerged], canAsk: false), "Pull requests weren't checked, so nothing is ticked.")
        XCTAssertEqual(note([ready], canAsk: false, hasTicks: true), "Pull requests weren't checked.")
        XCTAssertNil(note([ready], canAsk: false, startedEmpty: false), "rows ticked before the connection went stay ticked")
        XCTAssertNil(note([]))
        XCTAssertNil(note([], canAsk: false))
    }

    func testVoiceOverReadsTheWholeRow() {
        let item = CleanUpItem.sample("fix/nav-focus", repo: "web-app", folder: .sample(), reason: .mergedInPullRequest(91))
        XCTAssertEqual(CleanUpCopy.spoken(item, repo: "web-app", isTicked: true), "web-app, fix/nav-focus, Merged in #91, has a folder, ticked")
        XCTAssertEqual(CleanUpCopy.spoken(ready, repo: "api · work", isTicked: false), "api · work, fix/rate-limits, Merged into main, not ticked")
        XCTAssertEqual(CleanUpCopy.spoken(inUse, repo: "web-app", isTicked: false), "web-app, feature/login-form, Checked out in its main folder")
        let folder = CleanUpItem.sample(nil, repo: "infra", folder: .sample(repo: "infra", branch: "detached"), reason: .noBranch)
        XCTAssertEqual(CleanUpCopy.spoken(folder, repo: "infra", isTicked: false), "infra, infra-worktree, No branch, has a folder, not ticked")
    }

    func testTheMenuTip() {
        XCTAssertNil(CleanUpCopy.menuRow(0))
        XCTAssertEqual(CleanUpCopy.menuRow(1), "1 branch ready to clean up")
        XCTAssertEqual(CleanUpCopy.menuRow(6), "6 branches ready to clean up")
    }

    // MARK: An opened row

    func testAnOpenedRowListsItsCommitsThenHowManyMore() {
        let twelve = CleanUpItem.sample(reason: .onlyHere(12), unmerged: 12, onlyHere: 12)
        let six = ["one", "two", "three", "four", "five", "six"]
        XCTAssertEqual(OpenedCommits(subjects: six, of: twelve).lines, ["one", "two", "three", "four", "five"])
        XCTAssertEqual(OpenedCommits(subjects: six, of: twelve).note, "and 7 more")
        let five = CleanUpItem.sample(reason: .onlyHere(5), unmerged: 5, onlyHere: 5)
        XCTAssertNil(OpenedCommits(subjects: Array(six.prefix(5)), of: five).note)
        let uncounted = CleanUpItem.sample(reason: .notMerged, unmerged: 1, isUnmergedCounted: false)
        XCTAssertEqual(OpenedCommits(subjects: six, of: uncounted).note, "and more")
        XCTAssertNil(OpenedCommits(subjects: ["one"], of: uncounted).note)
    }

    func testAnOpenedRowWithNothingToShowSaysNothingUnlessItCouldntBeRead() {
        XCTAssertEqual(OpenedCommits(subjects: [], of: unmerged), OpenedCommits(lines: [], note: nil))
        XCTAssertEqual(OpenedCommits(subjects: nil, of: unmerged), OpenedCommits(lines: [], note: "Couldn't read its commits."))
    }
}
