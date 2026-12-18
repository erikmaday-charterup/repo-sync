import Foundation

enum RelativeTime {
    static func ago(_ date: Date?, now: Date) -> String {
        guard let date else { return "Never" }
        return span(date, now: now).map { "\($0) ago" } ?? "Just now"
    }

    // nil under a minute.
    static func span(_ date: Date, now: Date) -> String? {
        let seconds = now.timeIntervalSince(date)
        if seconds < 60 { return nil }
        let minutes = Int(seconds / 60)
        if minutes < 60 { return "\(minutes) min" }
        let hours = minutes / 60
        if hours < 24 { return "\(hours) hr" }
        let days = hours / 24
        return days == 1 ? "1 day" : "\(days) days"
    }

    static func until(_ date: Date?, now: Date) -> String {
        guard let date else { return "Not scheduled" }
        let seconds = date.timeIntervalSince(now)
        if seconds < 60 { return "Due now" }
        let minutes = Int((seconds / 60).rounded(.up))
        if minutes < 60 { return "in \(minutes) min" }
        let hours = Int((Double(minutes) / 60).rounded())
        return "in \(hours) hr"
    }
}

enum DisplayHome {
    // Preview samples live under the preview's own folder, which it shows as ~ so renders read like a real home.
    static var path = FileManager.default.homeDirectoryForCurrentUser.path
}

extension String {
    var abbreviatingHome: String {
        let home = DisplayHome.path
        return hasPrefix(home) ? "~" + dropFirst(home.count) : self
    }
}
