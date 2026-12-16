import Foundation

// How the synced repos stand, counted once each with the most pressing state first.
struct RepoTally: Equatable {
    var current = 0
    var offDefault = 0
    var notPulled = 0
    var failed = 0
    var waiting = 0

    var total: Int { current + offDefault + notPulled + failed + waiting }
    // A repo parked on another branch still has its default branch pulled.
    var upToDate: Int { current + offDefault }

    static func count(paths: [String], statuses: [RepoStatus], live: [RepoLive]) -> RepoTally {
        let outcomes = RepoStatuses.byPath(statuses)
        let parked = Set(live.filter(\.isOffDefault).map { RepoPaths.key($0.path) })
        var tally = RepoTally()
        for key in paths.map(RepoPaths.key) {
            switch outcomes[key]?.outcome {
            case nil: tally.waiting += 1
            case .failed: tally.failed += 1
            case .skipped: tally.notPulled += 1
            case .current, .pulled: if parked.contains(key) { tally.offDefault += 1 } else { tally.current += 1 }
            }
        }
        return tally
    }
}

// The headline, the sentence under it and the bar, shown by the menu and the window's sidebar.
enum StatusLine {
    struct Part: Equatable {
        enum Kind: Hashable { case upToDate, offDefault, notPulled, failed, waiting, unknown }

        let kind: Kind
        let count: Int
    }

    struct State {
        var isSyncing = false
        var isCloning = false
        var isStoppingClones = false
        var done = 0
        var total = 0
        var tally = RepoTally()
        var access: AccessState = .working
        var reachability: Reachability = .reachable
        var overHTTPS = true
        var lastSync: Date?
        var nextSync: Date?
        var hold: SyncHold?

        // Only the person's pause has a Resume; a sync running shows its progress instead.
        var isPaused: Bool { !isSyncing && hold?.pause != nil }
    }

    static let checkingGitHub = "Checking GitHub"
    static let notSynced = "Not synced yet"
    static let offline = "Offline"
    static let firstSync = "First sync"
    // The bar's filled share while a sync doesn't know its total yet, out of 100.
    static let unknownTotalShare = 15

    static func headline(_ state: State) -> String {
        if state.isSyncing {
            let verb = state.isCloning ? "Cloning" : "Syncing"
            return state.total == 0 ? verb : "\(verb) \(state.done) of \(state.total)"
        }
        if state.reachability == .offline { return offline }
        if hasGitHubProblem(state) {
            return "GitHub \(lowercasingFirst(AccessStatusText.header(state.access, reachability: state.reachability, overHTTPS: state.overHTTPS)))"
        }
        guard state.lastSync != nil, state.tally.waiting < state.tally.total || state.tally.total == 0 else { return notSynced }
        return counts(state.tally)
    }

    static func detail(_ state: State, now: Date, calendar: Calendar = .current, locale: Locale = .current) -> String {
        if state.isSyncing {
            if state.isStoppingClones { return StoppedCloningCopy.stopping }
            if state.total == 0 { return checkingGitHub }
            return state.lastSync == nil ? firstSync : "Last synced \(ago(state, now: now))"
        }
        if let pause = state.hold?.pause {
            return SyncHoldCopy.paused(pause, now: now, calendar: calendar, locale: locale)
        }
        if state.reachability == .offline {
            return state.lastSync == nil ? "Waiting for a connection" : "Synced \(ago(state, now: now)), waiting for a connection"
        }
        if let reason = state.hold.flatMap(SyncHoldCopy.reason) {
            guard state.lastSync != nil else { return reason.prefix(1).uppercased() + reason.dropFirst() }
            return "Synced \(ago(state, now: now)), \(reason)"
        }
        let next = NextSyncText.text(next: state.nextSync, now: now, reachability: state.reachability)
        let phrase = state.nextSync == nil ? lowercasingFirst(next) : "next \(lowercasingFirst(next))"
        guard state.lastSync != nil else { return phrase.prefix(1).uppercased() + phrase.dropFirst() }
        return "Synced \(ago(state, now: now)), \(phrase)"
    }

    // The sidebar has room for when it last synced, not for when it will again.
    static func shortDetail(_ state: State, now: Date, calendar: Calendar = .current, locale: Locale = .current) -> String {
        if state.isPaused, let pause = state.hold?.pause {
            return SyncHoldCopy.pausedShort(pause, now: now, calendar: calendar, locale: locale)
        }
        let whole = detail(state, now: now, calendar: calendar, locale: locale)
        return whole.range(of: ", ").map { String(whole[..<$0.lowerBound]) } ?? whole
    }

    static func parts(_ state: State) -> [Part] {
        if state.isSyncing {
            return progress(done: state.done, total: state.total)
        }
        if state.reachability == .offline || hasGitHubProblem(state) { return [Part(kind: .unknown, count: 1)] }
        let tally = state.tally
        let parts = filled([
            (.upToDate, tally.current), (.offDefault, tally.offDefault), (.notPulled, tally.notPulled), (.failed, tally.failed), (.waiting, tally.waiting)
        ])
        return parts.isEmpty ? [Part(kind: .waiting, count: 1)] : parts
    }

    // A total of 0 isn't known yet; none at all means there's nothing left to do.
    static func progress(done: Int, total: Int?) -> [Part] {
        guard let total else { return [Part(kind: .upToDate, count: 1)] }
        guard total > 0 else { return filled([(.upToDate, unknownTotalShare), (.waiting, 100 - unknownTotalShare)]) }
        let finished = min(max(done, 0), total)
        return filled([(.upToDate, finished), (.waiting, total - finished)])
    }

    static func hasGitHubProblem(_ state: State) -> Bool {
        switch state.access {
        case .refused, .unreachable: return true
        case .unknown, .working: return false
        }
    }

    private static func counts(_ tally: RepoTally) -> String {
        if tally.total == 0 { return "No repos yet" }
        if tally.upToDate == tally.total { return tally.total == 1 ? "Up to date" : "All \(tally.total) up to date" }
        return "\(tally.upToDate) of \(tally.total) up to date"
    }

    private static func filled(_ parts: [(Part.Kind, Int)]) -> [Part] {
        parts.filter { $0.1 > 0 }.map { Part(kind: $0.0, count: $0.1) }
    }

    private static func ago(_ state: State, now: Date) -> String {
        lowercasingFirst(RelativeTime.ago(state.lastSync, now: now))
    }

    private static func lowercasingFirst(_ text: String) -> String {
        text.prefix(1).lowercased() + text.dropFirst()
    }
}
