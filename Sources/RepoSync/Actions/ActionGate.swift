import Foundation

struct ActionGate {
    private var syncDeferred = false

    // Returns true when the action should start now.
    mutating func requestAction(isSyncing: Bool) -> Bool {
        !isSyncing
    }

    // Returns false when an action is running, and remembers to sync once it ends.
    mutating func requestSync(isActing: Bool) -> Bool {
        if isActing {
            syncDeferred = true
            return false
        }
        return true
    }

    // A background refresh reads every repo, so it waits for the action, which refreshes when it ends.
    func allowsBackgroundRefresh(isActing: Bool) -> Bool {
        !isActing
    }

    // Returns true when a sync was requested during the action that just finished.
    mutating func actionFinished() -> Bool {
        defer { syncDeferred = false }
        return syncDeferred
    }
}
