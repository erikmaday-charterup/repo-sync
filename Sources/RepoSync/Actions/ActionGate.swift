import Foundation

struct ActionGate {
    private var deferredSync: SyncTrigger?
    private var deferredDiscovery = false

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

    // A discovery reads every repo too, so one asked for during an action runs when the action ends.
    mutating func requestDiscovery(isActing: Bool) -> Bool {
        if isActing { deferredDiscovery = true }
        return !isActing
    }

    // Returns true when a discovery was held back during the action that just finished.
    mutating func takeDeferredDiscovery() -> Bool {
        defer { deferredDiscovery = false }
        return deferredDiscovery
    }

    // Once the action has ended: the held sync, which scans first, or else a discovery asked for during the action's own last refresh.
    mutating func afterAction() -> (sync: SyncTrigger?, discover: Bool) {
        let sync = actionFinished()
        let discover = takeDeferredDiscovery()
        return (sync, sync == nil && discover)
    }
}
