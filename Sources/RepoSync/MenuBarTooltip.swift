import Foundation

enum MenuBarTooltip {
    static let name = "Repo Sync"
    private static let alsoPaused = ", paused"

    // Nil when the button already shows `new`, so a tooltip that's open isn't reset by an unchanged value.
    static func change(current: String?, new: String) -> String? {
        current == new ? nil : new
    }

    static func text(
        isSyncing: Bool, isCloning: Bool, progress: (done: Int, total: Int), attentionCount: Int, needsFix: Bool, updateVersion: String?,
        lastSync: Date?, now: Date, pause: SyncPause? = nil, calendar: Calendar = .current, locale: Locale = .current
    ) -> String {
        if isCloning && progress.total > 0 { return "\(name): cloning \(progress.done) of \(progress.total)" }
        if isSyncing { return "\(name): syncing" }
        let ending = pause == nil ? "" : alsoPaused
        if attentionCount > 0 {
            return "\(name): \(attentionCount) \(attentionCount == 1 ? "repo needs" : "repos need") attention\(ending)"
        }
        if needsFix { return "\(name): needs attention\(ending)" }
        if let pause {
            let text = SyncHoldCopy.paused(pause, now: now, calendar: calendar, locale: locale)
            return "\(name): \(text.prefix(1).lowercased())\(text.dropFirst())"
        }
        if let updateVersion { return "\(name): \(updateVersion) is available" }
        guard let lastSync else { return name }
        let ago = RelativeTime.ago(lastSync, now: now)
        return "\(name): synced \(ago.lowercased())"
    }
}
