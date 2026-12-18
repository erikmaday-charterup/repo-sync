import Foundation

struct PullClock: Equatable {
    static let interval: TimeInterval = 180
    static let rateLimitWait: TimeInterval = 900

    // nil means due now.
    var next: Date?

    func isDue(at now: Date) -> Bool {
        guard let next else { return true }
        return now >= next
    }

    func checked(at now: Date) -> PullClock {
        PullClock(next: now.addingTimeInterval(Self.interval))
    }

    func rateLimited(at now: Date, retryAfter: TimeInterval?) -> PullClock {
        PullClock(next: now.addingTimeInterval(retryAfter ?? Self.rateLimitWait))
    }

    func woke(at now: Date) -> PullClock {
        let soon = now.addingTimeInterval(SyncSchedule.wakeDelay)
        guard let next else { return self }
        return PullClock(next: min(next, soon))
    }
}
