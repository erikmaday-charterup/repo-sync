import Foundation

// When the next scheduled sync is due. A run that couldn't reach GitHub tries again soon, not an interval later.
struct SyncSchedule: Equatable {
    enum Outcome: Equatable {
        // Pulled or checked something.
        case reached
        // Stopped for something a retry won't fix soon, like a refused login or a missing folder.
        case stopped
        // The network was down.
        case offline
        // The network was up, but GitHub didn't answer.
        case unreachable
    }

    static let offlineRetries: [TimeInterval] = [60, 5 * 60]
    // Online tries in a row that didn't reach GitHub before it counts as a failure: the first and both retries.
    static let failingAfter = 3
    // Wi-Fi is often not back the moment the Mac wakes.
    static let wakeDelay: TimeInterval = 15
    static let networkSettleDelay: TimeInterval = 5

    private(set) var lastAttempt: Date?
    private(set) var lastOutcome: Outcome?
    // Offline tries in a row since the last try of any other kind.
    private(set) var offlineTries = 0
    // Online tries that didn't reach GitHub since it last answered; an offline try in between neither resets nor adds to it.
    private(set) var onlineTries = 0
    private(set) var networkReturned: Date?
    private(set) var heldUntil: Date?
    // Set on sleep and lifted only by the wake, so a run that ends meanwhile can't lift it.
    private(set) var isAsleep = false

    var isRetrying: Bool { lastOutcome == .offline || lastOutcome == .unreachable }
    var reachFailing: Bool { onlineTries >= Self.failingAfter }

    // A retry sooner than the interval is waiting, so "tries again in a few minutes" is true.
    var quickRetryPending: Bool {
        switch lastOutcome {
        case .offline?: return networkReturned != nil || Self.offlineRetries.indices.contains(offlineTries - 1)
        case .unreachable?: return Self.offlineRetries.indices.contains(onlineTries - 1)
        default: return false
        }
    }

    // `lastSync` is the last run that pulled or checked something; a run that stopped only moves `lastAttempt`.
    func next(lastSync: Date?, interval: TimeInterval, now: Date) -> Date {
        if isAsleep { return .distantFuture }
        let due: Date
        if isRetrying, let lastAttempt {
            let tries = lastOutcome == .offline ? offlineTries : onlineTries
            let wait = Self.offlineRetries.indices.contains(tries - 1) ? min(Self.offlineRetries[tries - 1], interval) : interval
            due = min(lastAttempt.addingTimeInterval(wait), networkReturned ?? .distantFuture)
        } else if let last = [lastAttempt, lastSync].compactMap({ $0 }).max() {
            due = last.addingTimeInterval(interval)
        } else {
            due = now
        }
        return max(due, heldUntil ?? .distantPast)
    }

    func attempted(at started: Date, outcome: Outcome) -> SyncSchedule {
        var schedule = self
        schedule.lastAttempt = started
        schedule.lastOutcome = outcome
        switch outcome {
        case .offline:
            schedule.offlineTries = offlineTries + 1
        case .unreachable:
            schedule.offlineTries = 0
            schedule.onlineTries = onlineTries + 1
        case .reached, .stopped:
            schedule.offlineTries = 0
            schedule.onlineTries = 0
        }
        schedule.networkReturned = nil
        schedule.heldUntil = nil
        return schedule
    }

    // Held from sleep until the wake is handled, so a timer tick that comes first can't start a sync before the network.
    func asleep() -> SyncSchedule {
        var schedule = self
        schedule.isAsleep = true
        return schedule
    }

    func woke(at date: Date) -> SyncSchedule {
        var schedule = self
        schedule.isAsleep = false
        schedule.heldUntil = date.addingTimeInterval(Self.wakeDelay)
        return schedule
    }

    // Only a schedule waiting to retry moves sooner.
    func networkCameBack(at date: Date) -> SyncSchedule {
        guard isRetrying else { return self }
        var schedule = self
        schedule.networkReturned = date.addingTimeInterval(Self.networkSettleDelay)
        return schedule
    }
}

// Whether GitHub could be reached on the last try, and how to say it.
enum Reachability: Equatable {
    case reachable
    // The network is down.
    case offline
    // The network is up but GitHub didn't answer; retrying quietly.
    case retrying
    // The retries didn't reach GitHub either.
    case failing
}

enum NextSyncText {
    static let whenOnline = "When online"

    // A pending retry says when it'll try, never "Due now"; with the network down it waits for the network.
    static func text(next: Date?, now: Date, reachability: Reachability) -> String {
        switch reachability {
        case .reachable:
            return RelativeTime.until(next, now: now)
        case .offline:
            return whenOnline
        case .retrying, .failing:
            guard let next else { return RelativeTime.until(nil, now: now) }
            let minutes = max(1, Int((next.timeIntervalSince(now) / 60).rounded(.up)))
            return minutes < 60 ? "in \(minutes) min" : RelativeTime.until(next, now: now)
        }
    }
}
