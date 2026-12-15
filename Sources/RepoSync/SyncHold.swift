import Foundation

// How long the person paused scheduled syncs for.
enum SyncPause: Codable, Equatable {
    case until(Date), untilResumed

    private static let hour: TimeInterval = 60 * 60
    private static let morningHour = 8

    static func oneHour(from now: Date) -> SyncPause {
        .until(now.addingTimeInterval(hour))
    }

    static func tomorrowMorning(from now: Date, calendar: Calendar) -> SyncPause {
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) ?? now.addingTimeInterval(24 * hour)
        return .until(calendar.date(bySettingHour: morningHour, minute: 0, second: 0, of: tomorrow) ?? tomorrow)
    }

    func isOver(at now: Date) -> Bool {
        switch self {
        case .until(let end): return end <= now
        case .untilResumed: return false
        }
    }
}

// What macOS says about using the current network.
enum NetworkCost: Equatable {
    case normal, hotspot, lowData

    static func of(expensive: Bool, constrained: Bool) -> NetworkCost {
        if expensive { return .hotspot }
        return constrained ? .lowData : .normal
    }
}

// Why scheduled syncs are waiting. Syncs a person asks for never wait.
enum SyncHold: Equatable {
    case paused(SyncPause), hotspot, lowData, lowPower

    var pause: SyncPause? {
        if case .paused(let pause) = self { return pause }
        return nil
    }

    static let lowPowerInterval: TimeInterval = 24 * 60 * 60

    struct Conditions {
        var pause: SyncPause?
        var networkCost = NetworkCost.normal
        var isLowPower = false
        var waitsOnHotspots = true
        var waitsInLowPower = true
    }

    static func current(_ conditions: Conditions, lastSync: Date?, now: Date) -> SyncHold? {
        if let pause = conditions.pause, !pause.isOver(at: now) { return .paused(pause) }
        if conditions.waitsOnHotspots {
            switch conditions.networkCost {
            case .hotspot: return .hotspot
            case .lowData: return .lowData
            case .normal: break
            }
        }
        if conditions.waitsInLowPower, conditions.isLowPower, SyncHold.lowPower.earliest(lastSync: lastSync) > now { return .lowPower }
        return nil
    }

    // `.distantFuture` when only the person or a change of network ends it.
    func earliest(lastSync: Date?) -> Date {
        switch self {
        case .paused(.until(let end)): return end
        case .paused(.untilResumed), .hotspot, .lowData: return .distantFuture
        case .lowPower: return lastSync?.addingTimeInterval(Self.lowPowerInterval) ?? .distantPast
        }
    }
}
