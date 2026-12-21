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

    // The network needs a moment after wake, and a rate-limit wait still holds.
    func woke(at now: Date) -> PullClock {
        let soon = now.addingTimeInterval(SyncSchedule.wakeDelay)
        return PullClock(next: next.map { max($0, soon) } ?? soon)
    }
}
