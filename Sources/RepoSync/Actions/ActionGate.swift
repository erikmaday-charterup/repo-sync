import Foundation

struct ActionGate {
    private var deferredSync: SyncTrigger?

    // Returns true when the action should start now.
    mutating func requestAction(isSyncing: Bool) -> Bool {
        !isSyncing
    }

    // Returns false when an action is running, and remembers to sync once it ends; a person's request outranks the schedule.
    mutating func requestSync(isActing: Bool, trigger: SyncTrigger) -> Bool {
        if isActing {
            if deferredSync != .manual { deferredSync = trigger }
            return false
        }
        return true
    }

    // A background refresh reads every repo, so it waits for the action, which refreshes when it ends.
    func allowsBackgroundRefresh(isActing: Bool) -> Bool {
        !isActing
    }

    // Returns how a sync requested during the action that just finished was triggered, if one was.
    mutating func actionFinished() -> SyncTrigger? {
        defer { deferredSync = nil }
        return deferredSync
    }
}
