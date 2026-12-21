import Foundation

@MainActor
extension AppModel {
    func hold(at now: Date) -> SyncHold? {
        let conditions = SyncHold.Conditions(
            pause: pause, networkCost: networkCost, isLowPower: isLowPower, waitsOnHotspots: waitsOnHotspots, waitsInLowPower: waitsInLowPower
        )
        return SyncHold.current(conditions, lastSync: lastSync, now: now)
    }

    func activePause(at now: Date) -> SyncPause? {
        hold(at: now)?.pause
    }

    func pauseSyncing(_ pause: SyncPause) {
        self.pause = pause
    }

    func resumeSyncing() {
        pause = nil
        syncIfDue()
    }

    func clearPauseIfOver(at now: Date) {
        if pause?.isOver(at: now) == true { pause = nil }
    }

    func noteLowPower(_ on: Bool) {
        guard isLowPower != on else { return }
        isLowPower = on
        if !on { syncIfDue() }
    }

    func noteNetworkPath(up: Bool, cost: NetworkCost = .normal, at now: Date = Date()) {
        let leftHold = up && cost == .normal && networkCost != .normal
        if up, !networkPathUp { pullClock = pullClock.woke(at: now) }
        if networkPathUp != up { networkPathUp = up }
        noteGitHubReach()
        // With no network the last cost stands, so a hotspot that drops for a moment still holds.
        if up, networkCost != cost { networkCost = cost }
        if up { networkBecameAvailable(at: now) }
        if leftHold { checkSyncDue(after: SyncSchedule.networkSettleDelay) }
    }

    static func savedPause(in defaults: UserDefaults) -> SyncPause? {
        defaults.data(forKey: Key.syncPause).flatMap { try? JSONDecoder().decode(SyncPause.self, from: $0) }
    }

    func savePause() {
        guard !isPreview else { return }
        defaults.set(pause.flatMap { try? JSONEncoder().encode($0) }, forKey: Key.syncPause)
    }
}
