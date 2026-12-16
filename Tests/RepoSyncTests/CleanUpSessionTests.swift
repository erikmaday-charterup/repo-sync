import XCTest
@testable import RepoSync

final class CleanUpSessionTests: XCTestCase {
    private let merged = CleanUpItem.sample("fix/rate-limits", startsTicked: true)
    private let withFolder = CleanUpItem.sample("fix/login-form", repo: "web-app", folder: .sample(repo: "web-app", branch: "fix/login-form"), startsTicked: true)
    private let unmerged = CleanUpItem.sample("spike/new-cache", repo: "core-api", reason: .onlyHere(2), unmerged: 2, onlyHere: 2)
    private let unchecked = CleanUpItem.sample("fix/nav-focus", folder: .sample(branch: "fix/nav-focus", inspected: false), reason: .folderNotChecked)
    private let checked = CleanUpItem.sample("fix/nav-focus", folder: .sample(branch: "fix/nav-focus"))

    private let start = Date(timeIntervalSinceReferenceDate: 0)
    private var later: Date { start.addingTimeInterval(CleanUpSession.readingTime + 0.1) }
    private let click = Press.click(count: 1)

    private func session(_ items: [CleanUpItem]) -> CleanUpSession {
        var session = CleanUpSession()
        session.ticks = CleanUpTicks().reading(items, loaded: true)
        return session
    }

    private func asked(_ items: [CleanUpItem], isAboutOneRow: Bool = false, at now: Date? = nil) -> CleanUpSession {
        session(items).asking(about: CleanUpQuestion(items: items, isAboutOneRow: isAboutOneRow), by: click, isBusy: false, now: now ?? start).session
    }

    // MARK: Which presses count

    func testAClickCountsAsTheMouseDownThatBeganItDid() {
        for type in [NSEvent.EventType.leftMouseUp, .leftMouseDown] {
            XCTAssertEqual(Press(type, began: 1), .click(count: 1))
            XCTAssertEqual(Press(type, began: 2), .click(count: 2))
            for unknown in [nil, 0] { XCTAssertNil(Press(type, began: unknown), "no one saw how it began") }
        }
        for type in [NSEvent.EventType.keyDown, .keyUp] { XCTAssertEqual(Press(type, began: 2), .key) }
    }

    func testAnEventThatStartsNoPressIsNone() {
        for type in [NSEvent.EventType.mouseMoved, .leftMouseDragged, .rightMouseUp, .scrollWheel, .applicationDefined, nil] {
            XCTAssertNil(Press(type, began: 1))
        }
    }

    func testOnlyTheFirstClickOfSeveralCounts() {
        XCTAssertEqual([Press.click(count: 1), .click(count: 2), .click(count: 3), .key].map(\.isLaterClick), [false, true, true, false])
    }

    // MARK: Asking

    func testMergedBranchesGoAtOnceAndFoldersAskFirst() {
        let atOnce = session([merged]).asking(about: CleanUpQuestion(items: [merged]), by: click, isBusy: false, now: start)
        XCTAssertEqual(atOnce.deletes, [merged])
        XCTAssertNil(atOnce.session.question)
        let asks = session([withFolder]).asking(about: CleanUpQuestion(items: [withFolder]), by: click, isBusy: false, now: start)
        XCTAssertEqual(asks.deletes, [])
        XCTAssertEqual(asks.session.question?.items, [withFolder])
    }

    func testALaterClickNeitherDeletesNorAsks() {
        for items in [[merged], [withFolder]] {
            for count in [2, 3] {
                let step = session(items).asking(about: CleanUpQuestion(items: items), by: .click(count: count), isBusy: false, now: later)
                XCTAssertEqual(step.deletes, [])
                XCTAssertNil(step.session.question)
            }
        }
    }

    func testNothingIsAskedOrDeletedWhileBusyOrWhileATickedFolderIsBeingRead() {
        XCTAssertEqual(session([merged]).asking(about: CleanUpQuestion(items: [merged]), by: .key, isBusy: true, now: start).deletes, [])
        let reading = session([merged]).asking(about: CleanUpQuestion(items: [merged, unchecked]), by: .key, isBusy: false, now: start)
        XCTAssertNil(reading.session.question)
        XCTAssertEqual(reading.deletes, [])
        XCTAssertEqual(asked([withFolder]).confirming(by: .key, in: [withFolder], isBusy: true, now: later).deletes, [])
    }

    // The bar's Delete comes up under the pointer when the question closes.
    func testTheSecondClickOnCancelDeletesNothing() {
        let closed = asked([merged, withFolder]).cancelled()
        XCTAssertNil(closed.question)
        XCTAssertEqual(closed.asking(about: CleanUpQuestion(items: [merged]), by: .click(count: 2), isBusy: false, now: later).deletes, [])
    }

    // MARK: Confirming

    func testConfirmingDeletesExactlyWhatWasAsked() {
        let step = asked([merged, withFolder]).confirming(by: click, in: [merged, withFolder], isBusy: false, now: later)
        XCTAssertEqual(step.deletes, [merged, withFolder])
        XCTAssertNil(step.session.question)
    }

    func testALaterClickNeverConfirmsHoweverLongTheQuestionWasOpen() {
        for count in [2, 3] {
            let step = asked([withFolder]).confirming(by: .click(count: count), in: [withFolder], isBusy: false, now: start.addingTimeInterval(60))
            XCTAssertEqual(step.deletes, [])
            XCTAssertNotNil(step.session.question)
        }
    }

    func testAPressRightAfterTheQuestionAppearsOrChangesIsNotForItUnlessAKeyOpenedIt() {
        let items = [merged, withFolder]
        XCTAssertEqual(asked(items).confirming(by: click, in: items, isBusy: false, now: start.addingTimeInterval(0.1)).deletes, [])
        XCTAssertEqual(asked(items).confirming(by: .key, in: items, isBusy: false, now: start).deletes, items)

        let changed = asked(items).following([withFolder], now: later)
        XCTAssertEqual(changed.question?.items, [withFolder])
        for press in [click, .key] {
            XCTAssertEqual(changed.confirming(by: press, in: [withFolder], isBusy: false, now: later.addingTimeInterval(0.1)).deletes, [])
            XCTAssertEqual(changed.confirming(by: press, in: [withFolder], isBusy: false, now: later.addingTimeInterval(1)).deletes, [withFolder])
        }

        let closedAndAskedAgain = changed.cancelled().asking(about: CleanUpQuestion(items: [withFolder]), by: .key, isBusy: false, now: later).session
        XCTAssertEqual(closedAndAskedAgain.confirming(by: .key, in: [withFolder], isBusy: false, now: later).deletes, [withFolder])
    }

    func testConfirmingAfterSomethingChangedShowsTheQuestionAsItIsNow() {
        let step = asked([merged, withFolder]).confirming(by: click, in: [withFolder], isBusy: false, now: later)
        XCTAssertEqual(step.deletes, [])
        XCTAssertEqual(step.session.question?.items, [withFolder])
        XCTAssertEqual(CleanUpSession().confirming(by: .key, in: [merged], isBusy: false, now: later).deletes, [])
    }

    // MARK: Following

    func testTheQuestionFollowsARefreshAndCloses() {
        let open = asked([merged, withFolder])
        XCTAssertEqual(open.following([merged, withFolder], now: later).question, open.question)
        XCTAssertNil(open.following([merged], now: later).question, "what's left needs no question")
        XCTAssertNil(CleanUpSession().following([withFolder], now: later).question)
    }

    func testAChangedQuestionIsSaidAgain() {
        let items = [merged, withFolder], list = CleanUpList(items: items, query: "")
        let open = asked(items)
        XCTAssertEqual(open.spokenQuestion(under: list)?.hasPrefix("Delete 2 branches and 1 folder?"), true)
        XCTAssertEqual(open.following([withFolder], now: later).spokenQuestion(under: list)?.hasPrefix("Delete 1 branch and 1 folder?"), true)
        XCTAssertNil(open.cancelled().spokenQuestion(under: list))
    }

    func testTheQuestionCountsTheTickedRowsTheFilterHides() throws {
        let items = [merged, withFolder], open = asked(items)
        func hidden(_ query: String) -> String? { open.asking(under: CleanUpList(items: items, query: query))?.hiddenNote }
        XCTAssertNil(hidden(""))
        XCTAssertEqual(hidden("web"), "1 hidden by the filter")
        XCTAssertEqual(hidden("nothing like it"), "2 hidden by the filter")
        let spoken = try XCTUnwrap(open.spokenQuestion(under: CleanUpList(items: items, query: "web")))
        XCTAssertTrue(spoken.contains("1 hidden by the filter."), spoken)
        let one = asked([withFolder], isAboutOneRow: true)
        XCTAssertNil(one.asking(under: CleanUpList(items: items, query: "api"))?.hiddenNote, "it names its row")
    }

    // MARK: Delete on a row whose folder is read first

    func testTheQuestionComesOnceTheFolderIsRead() {
        let waiting = session([unchecked]).awaiting(unchecked)
        XCTAssertNil(waiting.question)
        let step = waiting.asking(afterChecking: unchecked, in: [checked], isBusy: false, now: start)
        XCTAssertEqual(step.session.question, CleanUpQuestion(items: [checked], isAboutOneRow: true))
        XCTAssertEqual(step.deletes, [])
    }

    func testAQuestionThatComesTooLateIsDropped() {
        let waiting = session([unchecked, withFolder]).awaiting(unchecked)
        let left = waiting.cancelled()
        let another = waiting.awaiting(withFolder)
        let asking = waiting.asking(about: CleanUpQuestion(items: [withFolder]), by: click, isBusy: false, now: start).session
        for session in [left, another, asking, CleanUpSession()] {
            let step = session.asking(afterChecking: unchecked, in: [checked], isBusy: false, now: later)
            XCTAssertEqual(step.session.question, session.question)
            XCTAssertEqual(step.deletes, [])
        }
    }

    func testNoQuestionComesWhenTheFolderCouldntBeReadOrTheRowIsGoneOrInUse() {
        let waiting = session([unchecked]).awaiting(unchecked)
        for items in [[unchecked], [], [CleanUpItem.sample("fix/nav-focus", reason: .stashed)]] {
            XCTAssertNil(waiting.asking(afterChecking: unchecked, in: items, isBusy: false, now: start).session.question)
        }
        XCTAssertNil(waiting.asking(afterChecking: unchecked, in: [checked], isBusy: true, now: start).session.question)
    }

    // MARK: The bar

    func testTheHintMakesWayForAResult() {
        let none = session([unmerged]), some = session([merged])
        XCTAssertTrue(none.showsBar([unmerged], hasResult: false))
        XCTAssertFalse(none.showsBar([unmerged], hasResult: true))
        XCTAssertTrue(some.showsBar([merged], hasResult: true))
        XCTAssertFalse(none.showsBar([.sample(reason: .checkedOut)], hasResult: false), "nothing here can be ticked")
        XCTAssertTrue(asked([unmerged], isAboutOneRow: true).showsBar([unmerged], hasResult: true), "a question always shows")
    }
}
