import Foundation

// What the page holds until the window closes, so a visit to another page loses nothing.
struct CleanUpSession {
    // `subjects` is nil when git couldn't read them.
    struct Commits {
        let tip: String
        let unmerged: Int
        let subjects: [String]?

        func areOf(_ item: CleanUpItem) -> Bool {
            tip == item.tip && unmerged == item.unmergedCommits
        }
    }

    // What a press leads to: the session after it, and what to delete now.
    struct Step {
        let session: CleanUpSession
        var deletes: [CleanUpItem] = []
    }

    // A press this soon after the question changes or closes by itself was made before anyone could read it, and so was a click this soon after it appears.
    static let readingTime: TimeInterval = 0.5

    var ticks = CleanUpTicks()
    // Rows showing their commits.
    var opened = Set<String>()
    var commits: [String: Commits] = [:]
    var showsInUse = false
    private(set) var question: CleanUpQuestion?
    private var askedAt = Date.distantPast
    // Nil while the question is as it first was.
    private var changedAt: Date?
    // The row whose folder is being read before it's asked about.
    private var awaited: String?

    func commits(of item: CleanUpItem) -> OpenedCommits? {
        guard opened.contains(item.id), item.canOpen, let read = commits[item.id], read.areOf(item) else { return nil }
        return OpenedCommits(subjects: read.subjects, of: item)
    }

    // MARK: The bar

    // A result says enough by itself until something is ticked again.
    func showsBar(_ items: [CleanUpItem], hasResult: Bool, isRunning: Bool) -> Bool {
        guard question == nil, !isRunning else { return true }
        return hasResult ? !ticks.ticked(in: items).isEmpty : items.contains(where: \.canBeTicked)
    }

    func asking(under list: CleanUpList) -> CleanUpBarContent? {
        question.map { $0.content(hidden: $0.isAboutOneRow ? 0 : list.hidden(of: $0.items)) }
    }

    func spokenQuestion(under list: CleanUpList) -> String? {
        asking(under: list).flatMap(CleanUpCopy.spokenQuestion)
    }

    // MARK: Deleting

    func asking(about question: CleanUpQuestion, by press: Press, isBusy: Bool, now: Date) -> Step {
        guard !isBusy, !press.isLaterClick, !question.isReading else { return Step(session: self) }
        // A row's own menu was never under the question.
        guard question.isAboutOneRow || hasBeenRead(by: press, now: now) else { return Step(session: self) }
        return question.isNeeded ? Step(session: showing(question, now: now)) : deleting(question.items)
    }

    private func deleting(_ items: [CleanUpItem]) -> Step {
        var copy = self
        copy.ticks = ticks.fixed()
        return Step(session: copy, deletes: items)
    }

    // Deletes only what the question says. When that has changed, the question as it is now takes its place.
    func confirming(by press: Press, in items: [CleanUpItem], isBusy: Bool, now: Date) -> Step {
        guard !isBusy, let question, !press.isLaterClick else { return Step(session: self) }
        guard hasBeenRead(by: press, now: now) else { return Step(session: self) }
        let current = question.following(ticks, in: items)
        return current == question ? cancelled().deleting(question.items) : Step(session: showing(current, now: now))
    }

    // A click was made when the mouse went down. Let go of later, it still belongs to what was there then.
    private func hasBeenRead(by press: Press, now: Date) -> Bool {
        switch press {
        case .click(_, let began): return began.timeIntervalSince(askedAt) > Self.readingTime
        case .key: return changedAt.map { now.timeIntervalSince($0) > Self.readingTime } ?? true
        }
    }

    func following(_ items: [CleanUpItem], now: Date) -> CleanUpSession {
        guard let question else { return self }
        let current = question.following(ticks.reading(items, loaded: true), in: items)
        return current == question ? self : showing(current, now: now)
    }

    // Also when the page goes, so nothing is waiting on the way back.
    func cancelled() -> CleanUpSession {
        var copy = self
        copy.question = nil
        copy.askedAt = .distantPast
        copy.changedAt = nil
        copy.awaited = nil
        return copy
    }

    // For a question that closes without the person's Cancel. The bar's Delete can take the red one's place, so it needs its own time to be read.
    func closed(now: Date) -> CleanUpSession {
        var copy = question == nil ? self : showing(nil, now: now)
        copy.awaited = nil
        return copy
    }

    func awaiting(_ item: CleanUpItem) -> CleanUpSession {
        var copy = self
        copy.awaited = item.id
        return copy
    }

    // Nothing comes of it when the person has left or asked for something else since.
    func asking(afterChecking item: CleanUpItem, in items: [CleanUpItem], isBusy: Bool, now: Date) -> Step {
        guard awaited == item.id else { return Step(session: self) }
        var done = self
        done.awaited = nil
        guard let checked = items.first(where: { $0.id == item.id }), checked.canBeTicked else { return Step(session: done) }
        return done.asking(about: CleanUpQuestion(items: [checked], isAboutOneRow: true), by: .key, isBusy: isBusy, now: now)
    }

    private func showing(_ question: CleanUpQuestion?, now: Date) -> CleanUpSession {
        var copy = cancelled()
        copy.question = question
        copy.askedAt = now
        copy.changedAt = self.question == nil ? nil : now
        return copy
    }
}

extension CleanUpItem {
    var canOpen: Bool { reason.group == .lookFirst && !isSettled }
}
