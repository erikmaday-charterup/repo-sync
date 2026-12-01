import Foundation

enum MenuBarTooltip {
    static let name = "Repo Sync"

    static func text(
        isCloning: Bool, progress: (done: Int, total: Int), attentionCount: Int, needsFix: Bool, lastSync: Date?, now: Date
    ) -> String {
        if isCloning && progress.total > 0 { return "Cloning \(progress.done) of \(progress.total)" }
        if attentionCount > 0 {
            return "\(name): \(attentionCount) \(attentionCount == 1 ? "repo needs" : "repos need") attention"
        }
        if needsFix { return "\(name): needs attention" }
        guard let lastSync else { return name }
        let ago = RelativeTime.ago(lastSync, now: now)
        return "\(name): synced \(ago == "Just now" ? "just now" : ago)"
    }
}
