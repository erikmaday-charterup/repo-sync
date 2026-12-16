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
    private var click: Press { click(at: later) }

    private func click(_ count: Int = 1, at began: Date) -> Press { .click(count: count, began: began) }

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
            for count in [1, 2] { XCTAssertEqual(Press(type, began: MouseDown(clicks: count, at: start)), click(count, at: start)) }
            for unknown in [nil, MouseDown(clicks: 0, at: start)] { XCTAssertNil(Press(type, began: unknown), "no one saw how it began") }
        }
        for type in [NSEvent.EventType.keyDown, .keyUp] { XCTAssertEqual(Press(type, began: MouseDown(clicks: 2, at: start)), .key) }
    }

    func testAnEventThatStartsNoPressIsNone() {
        for type in [NSEvent.EventType.mouseMoved, .leftMouseDragged, .rightMouseUp, .scrollWheel, .applicationDefined, nil] {
            XCTAssertNil(Press(type, began: MouseDown(clicks: 1, at: start)))
        }
    }

    func testOnlyTheFirstClickOfSeveralCounts() {
        let presses = [click(1, at: start), click(2, at: start), click(3, at: start), .key]
        XCTAssertEqual(presses.map(\.isLaterClick), [false, true, true, false])
        XCTAssertEqual(presses.map(\.isFirstClick), [true, false, false, false])
    }

    func testAMouseDownIsTimedFromItsEventNotFromWhenItWasSeen() throws {
        func down(at timestamp: TimeInterval) throws -> MouseDown {
            let event = try XCTUnwrap(NSEvent.mouseEvent(
                with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: timestamp, windowNumber: 0, context: nil, eventNumber: 0,
                clickCount: 2, pressure: 1
            ))
            return MouseDown(event, now: later, uptime: 100)
        }
        XCTAssertEqual(try down(at: 98), MouseDown(clicks: 2, at: later.addingTimeInterval(-2)), "it waited in the queue")
        XCTAssertEqual(try down(at: 101), MouseDown(clicks: 2, at: later), "never ahead of now")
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

    func testADeleteEndsTheWaitForTheStartingTicksAndAQuestionAloneDoesnt() {
        let early = CleanUpItem.sample("fix/rate-limits", isAnswered: false), folder = CleanUpItem.sample("fix/login-form", folder: .sample(), isAnswered: false)
        let open = session([early, folder])
        func ticked(_ session: CleanUpSession) -> [CleanUpItem] { session.ticks.reading([merged], loaded: true).ticked(in: [merged]) }
        XCTAssertEqual(ticked(open.asking(about: CleanUpQuestion(items: [early], isAboutOneRow: true), by: .key, isBusy: false, now: start).session), [])
        let asks = open.asking(about: CleanUpQuestion(items: [folder], isAboutOneRow: true), by: .key, isBusy: false, now: start).session
        XCTAssertEqual(ticked(asks.cancelled()), [merged], "nothing was deleted")
        let step = asks.confirming(by: .key, in: [early, folder], isBusy: false, now: later)
        XCTAssertEqual(step.deletes, [folder])
        XCTAssertEqual(ticked(step.session), [])
    }

    func testALaterClickNeitherDeletesNorAsks() {
        for items in [[merged], [withFolder]] {
            for count in [2, 3] {
                let step = session(items).asking(about: CleanUpQuestion(items: items), by: click(count, at: later), isBusy: false, now: later)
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
        XCTAssertEqual(closed.asking(about: CleanUpQuestion(items: [merged]), by: click(2, at: later), isBusy: false, now: later).deletes, [])
    }

    // MARK: Confirming

    func testConfirmingDeletesExactlyWhatWasAsked() {
        let step = asked([merged, withFolder]).confirming(by: click, in: [merged, withFolder], isBusy: false, now: later)
        XCTAssertEqual(step.deletes, [merged, withFolder])
        XCTAssertNil(step.session.question)
    }

    func testALaterClickNeverConfirmsHoweverLongTheQuestionWasOpen() {
        for count in [2, 3] {
            let step = asked([withFolder]).confirming(by: click(count, at: later), in: [withFolder], isBusy: false, now: start.addingTimeInterval(60))
            XCTAssertEqual(step.deletes, [])
            XCTAssertNotNil(step.session.question)
        }
    }

    func testAPressRightAfterTheQuestionAppearsOrChangesIsNotForItUnlessAKeyOpenedIt() {
        let items = [merged, withFolder]
        let long = start.addingTimeInterval(60)
        for began in [-1, 0, 0.1, CleanUpSession.readingTime] {
            let press = click(at: start.addingTimeInterval(began))
            XCTAssertEqual(asked(items).confirming(by: press, in: items, isBusy: false, now: long).deletes, [], "down at \(began), let go much later")
        }
        XCTAssertEqual(asked(items).confirming(by: click(at: later), in: items, isBusy: false, now: long).deletes, items)
        XCTAssertEqual(asked(items).confirming(by: .key, in: items, isBusy: false, now: start).deletes, items)

        let changed = asked(items).following([withFolder], now: later)
        XCTAssertEqual(changed.question?.items, [withFolder])
        let soon = later.addingTimeInterval(0.1), read = later.addingTimeInterval(1)
        for (early, late) in [(click(at: soon), click(at: read)), (.key, .key)] {
            XCTAssertEqual(changed.confirming(by: early, in: [withFolder], isBusy: false, now: soon).deletes, [])
            XCTAssertEqual(changed.confirming(by: late, in: [withFolder], isBusy: false, now: read).deletes, [withFolder])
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

    func testAPressRightAfterTheQuestionClosesByItselfIsNotForTheBarsDelete() {
        let closed = asked([withFolder], isAboutOneRow: true, at: start).following([merged], now: start + 10)
        XCTAssertNil(closed.question)
        let bar = CleanUpQuestion(items: [merged])
        for press in [click(at: start + 9.9), click(at: start + 10.4), .key] {
            XCTAssertEqual(closed.asking(about: bar, by: press, isBusy: false, now: start + 10.4).deletes, [], "\(press)")
        }
        XCTAssertEqual(closed.asking(about: bar, by: click(at: start + 10.4), isBusy: false, now: start + 12).deletes, [], "held until it could be read")
        for press in [click(at: start + 10.6), .key] {
            XCTAssertEqual(closed.asking(about: bar, by: press, isBusy: false, now: start + 10.6).deletes, [merged], "\(press)")
        }
        let row = CleanUpQuestion(items: [merged], isAboutOneRow: true)
        XCTAssertEqual(closed.asking(about: row, by: .key, isBusy: false, now: start + 10.1).deletes, [merged], "a row's own menu was never under the question")
    }

    func testARunThatClosesTheQuestionLeavesTheSameTime() {
        let closed = asked([withFolder], at: start).closed(now: start + 10), bar = CleanUpQuestion(items: [merged])
        XCTAssertNil(closed.question)
        XCTAssertEqual(closed.asking(about: bar, by: click(at: start + 10.4), isBusy: false, now: start + 10.4).deletes, [])
        XCTAssertEqual(session([merged]).closed(now: start + 10).asking(about: bar, by: click(at: start + 10.1), isBusy: false, now: start + 10.1).deletes, [merged], "nothing was open")
    }

    func testARunDropsTheFolderCheckThatWasAboutToAsk() {
        let ran = session([unchecked]).awaiting(unchecked).closed(now: start)
        XCTAssertNil(ran.asking(afterChecking: unchecked, in: [checked], isBusy: false, now: later).session.question)
    }

    func testCancelLeavesNoWait() {
        let cancelled = asked([withFolder], at: start).cancelled()
        XCTAssertEqual(cancelled.asking(about: CleanUpQuestion(items: [merged]), by: click(at: start + 0.2), isBusy: false, now: start + 0.2).deletes, [merged])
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
        XCTAssertTrue(none.showsBar([unmerged], hasResult: false, isRunning: false))
        XCTAssertFalse(none.showsBar([unmerged], hasResult: true, isRunning: false))
        XCTAssertTrue(some.showsBar([merged], hasResult: true, isRunning: false))
        XCTAssertFalse(none.showsBar([.sample(reason: .checkedOut)], hasResult: false, isRunning: false), "nothing here can be ticked")
        XCTAssertTrue(asked([unmerged], isAboutOneRow: true).showsBar([unmerged], hasResult: true, isRunning: false), "a question always shows")
        XCTAssertTrue(none.showsBar([], hasResult: false, isRunning: true), "a run keeps the bar, even once every row has gone")
    }
}
