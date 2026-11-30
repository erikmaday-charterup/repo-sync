import Foundation

@MainActor
extension AppModel {
    // MARK: Persistence and logging

    var accessDescription: String { Self.describe(access) }

    static func describe(_ state: AccessState) -> String {
        switch state {
        case .unknown: return "Not checked yet"
        case .working: return "Working"
        case .refused(let detail): return "GitHub refused access (\(detail))"
        case .unreachable(let detail): return "Couldn't reach GitHub (\(detail))"
        }
    }

    func run(id: UUID) -> SyncRun? {
        history.first { $0.id == id }
    }

    func record(_ run: SyncRun) {
        history.insert(run, at: 0)
        if history.count > Self.historyLimit { history.removeLast(history.count - Self.historyLimit) }
        if let data = try? JSONEncoder().encode(history) {
            try? data.write(to: historyURL, options: .atomic)
        }
    }

    func loadHistory() {
        guard let data = try? Data(contentsOf: historyURL),
              let runs = try? JSONDecoder().decode([SyncRun].self, from: data) else { return }
        history = runs
    }

    func loadState() {
        guard let data = try? Data(contentsOf: stateURL) else { return }
        guard let state = try? JSONDecoder().decode(PersistedState.self, from: data) else { return keepUnreadableState(data) }
        lastSync = state.lastSync
        statuses = state.statuses
        access = state.access
        accessChecked = state.accessChecked
        let records = state.cloneRecords(folders: recordFolders)
        knownPaths = records.known
        pendingDeletionPaths = records.pending
        resolvedOwners = state.resolvedOwners
        lastSeen = state.lastSeen
        listedOwners = state.listedOwners
    }

    // The next save overwrites state.json, so a file that can't be read is kept beside it first.
    private func keepUnreadableState(_ data: Data) {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let name = "\(stateURL.lastPathComponent).unreadable-\(formatter.string(from: Date()))"
        let copy = stateURL.deletingLastPathComponent().appendingPathComponent(name)
        let saved = (try? data.write(to: copy, options: .withoutOverwriting)) != nil
        log(saved ? "Couldn't read state.json, so it was kept as \(name) and the app started without it"
            : "Couldn't read state.json, and couldn't keep a copy as \(name)")
    }

    func saveState() {
        let state = PersistedState.saving(
            lastSync: lastSync, statuses: statuses, access: access, accessChecked: accessChecked,
            knownPaths: knownPaths, pendingDeletionPaths: pendingDeletionPaths, legacy: legacyMirror, resolvedOwners: resolvedOwners,
            lastSeen: lastSeen, listedOwners: listedOwners
        )
        if let data = try? JSONEncoder().encode(state) {
            try? data.write(to: stateURL, options: .atomic)
        }
    }

    func logSummary(duration: TimeInterval) {
        let pulled = statuses.filter { if case .pulled = $0.outcome { return true } else { return false } }
        var lines = ["Synced \(statuses.count) repos in \(Int(duration))s: \(pulled.count) pulled, \(needsAttention.count) need attention"]
        for status in pulled {
            if case .pulled(let commits) = status.outcome { lines.append("  pulled \(status.name) (\(commits) commits)") }
        }
        for status in needsAttention {
            switch status.outcome {
            case .skipped(let reason, let behind): lines.append("  skipped \(status.name): \(reason), \(behind) behind")
            case .failed(let reason): lines.append("  failed \(status.name): \(reason)")
            default: break
            }
        }
        lines.forEach(log)
    }

    func log(_ message: String) {
        let stamp = ISO8601DateFormatter.string(from: Date(), timeZone: .current, formatOptions: [.withInternetDateTime])
        let line = "\(stamp) \(message)\n"
        if let handle = try? FileHandle(forWritingTo: logURL) {
            handle.seekToEndOfFile()
            handle.write(Data(line.utf8))
            try? handle.close()
        } else {
            try? Data(line.utf8).write(to: logURL)
        }
    }
}
