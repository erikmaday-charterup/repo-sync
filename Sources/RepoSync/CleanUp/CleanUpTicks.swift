import Foundation

// Which rows are ticked, and what each was like when it was, so a tick never carries over to something the person didn't see.
struct CleanUpTicks: Equatable {
    enum Mark { case none, some, all }

    private struct Tick: Equatable {
        let tip: String
        let group: CleanUpGroup
        let needsFolderCheck: Bool
        let refusals: Int?

        init(_ item: CleanUpItem) {
            tip = item.tip
            group = item.reason.group
            needsFolderCheck = item.needsFolderCheck
            refusals = item.refusal?.count
        }

        // The person's own tick asked for its folder to be read, so it outlasts the move that brings.
        func holds(for item: CleanUpItem) -> Bool {
            guard item.canBeTicked, item.tip == tip else { return false }
            if needsFolderCheck { return true }
            return !item.needsFolderCheck && item.reason.group == group && item.refusal?.count == refusals
        }
    }

    private var ticks: [String: Tick] = [:]
    private var isStarted = false
    // True when nothing was ticked for the person as the window opened.
    private(set) var startedEmpty = false

    func reading(_ items: [CleanUpItem], loaded: Bool) -> CleanUpTicks {
        guard loaded else { return self }
        guard isStarted else { return Self.isWaiting(for: items) ? waiting() : starting(items) }
        let byID = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let kept = ticks.compactMap { id, tick in byID[id].flatMap { tick.holds(for: $0) ? (id, Tick($0)) : nil } }
        return with(Dictionary(uniqueKeysWithValues: kept))
    }

    // Before GitHub's first answers nothing starts ticked, so the choice is left until they're here.
    private static func isWaiting(for items: [CleanUpItem]) -> Bool {
        let asked = items.filter { $0.branch != nil && $0.reason.dependsOnGitHub }
        return !asked.isEmpty && !asked.contains(where: \.isAnswered)
    }

    private func waiting() -> CleanUpTicks {
        var copy = self
        copy.startedEmpty = true
        return copy
    }

    // Once the person has ticked or deleted something, no more ticks are chosen for them.
    func fixed() -> CleanUpTicks {
        var copy = self
        copy.isStarted = true
        return copy
    }

    private func starting(_ items: [CleanUpItem]) -> CleanUpTicks {
        var started = adding(items.filter { $0.startsTicked && $0.canBeTicked })
        started.isStarted = true
        started.startedEmpty = started.ticks.isEmpty
        return started
    }

    // With several rows, the ones to look at first are left as they are, so each of those is only ever ticked by itself.
    func toggling(_ ids: Set<String>, in items: [CleanUpItem]) -> CleanUpTicks {
        let chosen = items.filter { ids.contains($0.id) && $0.canBeTicked }
        return turningAround(ids.count > 1 ? chosen.filter { $0.reason.group == .ready } : chosen)
    }

    func togglingGroup(_ items: [CleanUpItem]) -> CleanUpTicks {
        turningAround(items.filter { $0.reason.group == .ready })
    }

    // A folder that couldn't be checked after all would hold up the delete for good.
    func settled(afterChecking ids: Set<String>, in items: [CleanUpItem]) -> CleanUpTicks {
        removing(items.filter { ids.contains($0.id) && $0.needsFolderCheck })
    }

    func contains(_ item: CleanUpItem) -> Bool {
        ticks[item.id] != nil
    }

    func ticked(in items: [CleanUpItem]) -> [CleanUpItem] {
        items.filter(contains)
    }

    func mark(of items: [CleanUpItem]) -> Mark {
        let ticked = ticked(in: items).count
        return ticked == 0 ? .none : ticked == items.count ? .all : .some
    }

    private func turningAround(_ items: [CleanUpItem]) -> CleanUpTicks {
        guard !items.isEmpty else { return self }
        return (mark(of: items) == .all ? removing(items) : adding(items)).fixed()
    }

    private func adding(_ items: [CleanUpItem]) -> CleanUpTicks {
        with(ticks.merging(items.map { ($0.id, Tick($0)) }, uniquingKeysWith: { _, new in new }))
    }

    private func removing(_ items: [CleanUpItem]) -> CleanUpTicks {
        let ids = Set(items.map(\.id))
        return with(ticks.filter { !ids.contains($0.key) })
    }

    private func with(_ ticks: [String: Tick]) -> CleanUpTicks {
        var copy = self
        copy.ticks = ticks
        return copy
    }
}
