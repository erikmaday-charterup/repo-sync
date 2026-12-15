import Foundation

enum SyncHoldCopy {
    static let pauseMenu = "Pause syncing"
    static let oneHour = "For 1 hour"
    static let tomorrow = "Until 8 AM tomorrow"
    static let untilResumed = "Until I resume"
    static let resume = "Resume"
    static let resumeMenu = "Resume syncing"
    static let lowPowerSwitch = "Wait in Low Power Mode"
    static let lowPowerNote = "Still syncs once a day."
    static let hotspotSwitch = "Wait on hotspots"
    static let hotspotNote = "Also on networks in Low Data Mode."
    static let historyPaused = "Scheduled syncs are paused."
    private static let pausedPrefix = "Paused until"
    private static let hotspotReason = "paused on a hotspot"
    private static let lowDataReason = "paused by Low Data Mode"
    private static let lowPowerReason = "paused by Low Power Mode"
    private static let noBreakSpaces = CharacterSet(charactersIn: "\u{202F}\u{00A0}")

    static func paused(_ pause: SyncPause, now: Date, calendar: Calendar, locale: Locale) -> String {
        switch pause {
        case .untilResumed:
            return "\(pausedPrefix) you resume"
        case .until(let end):
            let time = clockTime(end, calendar: calendar, locale: locale)
            return calendar.isDate(end, inSameDayAs: now) ? "\(pausedPrefix) \(time)" : "\(pausedPrefix) \(time) tomorrow"
        }
    }

    private static func clockTime(_ date: Date, calendar: Calendar, locale: Locale) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = locale
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        return formatter.string(from: date).components(separatedBy: noBreakSpaces).joined(separator: " ")
    }

    static func reason(_ hold: SyncHold) -> String? {
        switch hold {
        case .paused: return nil
        case .hotspot: return hotspotReason
        case .lowData: return lowDataReason
        case .lowPower: return lowPowerReason
        }
    }
}
