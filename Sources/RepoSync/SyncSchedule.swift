import Foundation

// When the next scheduled sync is due. Being offline isn't a failure: a run that couldn't reach GitHub tries again soon, not an interval later.
struct SyncSchedule: Equatable {
    static let offlineRetries: [TimeInterval] = [60, 5 * 60]
    // Wi-Fi is often not back the moment the Mac wakes.
    static let wakeDelay: TimeInterval = 15
    static let networkSettleDelay: TimeInterval = 5

    private(set) var lastAttempt: Date?
    // Runs in a row that stopped because GitHub couldn't be reached.
    private(set) var offlineAttempts = 0
    private(set) var networkReturned: Date?
    private(set) var heldUntil: Date?

    var isOffline: Bool { offlineAttempts > 0 }

    // `lastSync` is the last run that pulled or checked something; a run that stopped only moves `lastAttempt`.
    func next(lastSync: Date?, interval: TimeInterval, now: Date) -> Date {
        let due: Date
        if isOffline, let lastAttempt {
            let index = offlineAttempts - 1
            let wait = Self.offlineRetries.indices.contains(index) ? min(Self.offlineRetries[index], interval) : interval
            due = min(lastAttempt.addingTimeInterval(wait), networkReturned ?? .distantFuture)
        } else if let last = [lastAttempt, lastSync].compactMap({ $0 }).max() {
            due = last.addingTimeInterval(interval)
        } else {
            due = now
        }
        return max(due, heldUntil ?? .distantPast)
    }

    func attempted(at started: Date, offline: Bool) -> SyncSchedule {
        var schedule = self
        schedule.lastAttempt = started
        schedule.offlineAttempts = offline ? offlineAttempts + 1 : 0
        schedule.networkReturned = nil
        schedule.heldUntil = nil
        return schedule
    }

    func woke(at date: Date) -> SyncSchedule {
        var schedule = self
        schedule.heldUntil = date.addingTimeInterval(Self.wakeDelay)
        return schedule
    }

    // Only a schedule waiting to retry an offline run moves sooner.
    func networkCameBack(at date: Date) -> SyncSchedule {
        guard isOffline else { return self }
        var schedule = self
        schedule.networkReturned = date.addingTimeInterval(Self.networkSettleDelay)
        return schedule
    }
}
