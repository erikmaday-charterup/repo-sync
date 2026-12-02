import Foundation

@MainActor
extension AppModel {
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

    // A state.json that's there but can't be read, or whose clone records can't, holds cloning; a missing one is a new install.
    func loadState() {
        guard FileManager.default.fileExists(atPath: stateURL.path) else { return }
        guard let data = try? Data(contentsOf: stateURL) else {
            log("Couldn't open state.json, so the app started without it")
            return holdCloning(salvaging: nil)
        }
        guard let state = try? JSONDecoder().decode(PersistedState.self, from: data) else {
            keepUnreadableState(data, what: "state.json")
            return holdCloning(salvaging: data)
        }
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
        cloneHold = state.cloneHold
        // A hold saved before owners were kept holds every org that clones.
        if cloneHold != nil, cloneHold?.heldOwners == nil { cloneHold?.heldOwners = Set(sources.cloneTargets().map(\.id)) }
        pruneCloneHold()
        if state.cloneRecordsLost {
            keepUnreadableState(data, what: "the clone records in state.json")
            holdCloning(salvaging: data)
        }
    }

    // The next save overwrites state.json, so a file that can't be read is kept beside it first.
    private func keepUnreadableState(_ data: Data, what: String) {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let name = "\(stateURL.lastPathComponent).unreadable-\(formatter.string(from: Date()))"
        let copy = stateURL.deletingLastPathComponent().appendingPathComponent(name)
        let saved = (try? data.write(to: copy, options: .withoutOverwriting)) != nil
        log(saved ? "Couldn't read \(what), so it was kept as \(name) and the app started without it"
            : "Couldn't read \(what), and couldn't keep a copy as \(name)")
    }

    // Without the clone records a deleted repo looks new, so the orgs that clone wait for Choose repos. Meanwhile every repo the
    // file, history and the folders still name counts as known, so one that's gone is asked about rather than ticked.
    private func holdCloning(salvaging data: Data?) {
        let folders = recordFolders
        let onDisk = sources.folders.flatMap { folder in
            Self.folderEntries(in: URL(fileURLWithPath: folder, isDirectory: true)).map { RepoPaths.path(of: $0, in: folder) }
        }
        let recovered = RepoPaths.union(
            RepoPaths.union(data.map { CloneRecovery.paths(inState: $0, folders: folders) } ?? [], CloneRecovery.paths(in: history, folders: folders)),
            onDisk
        )
        knownPaths = RepoPaths.union(knownPaths ?? [], recovered)
        let owners = sources.cloneTargets()
        if !owners.isEmpty {
            var hold = cloneHold ?? CloneHold()
            hold.heldOwners = (hold.heldOwners ?? []).union(owners.map(\.id))
            cloneHold = hold
            log("Cloning for \(MoveSummary.names(owners.map(\.owner))) is held until its repos are chosen again; "
                + "\(RepoCount.text(recovered.count)) known from state.json, history and the repos folders")
        }
        saveState()
    }

    func saveState() {
        let state = PersistedState.saving(
            lastSync: lastSync, statuses: statuses, access: access, accessChecked: accessChecked,
            knownPaths: knownPaths, pendingDeletionPaths: pendingDeletionPaths, legacy: legacyMirror, resolvedOwners: resolvedOwners,
            lastSeen: lastSeen, listedOwners: listedOwners, cloneHold: cloneHold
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
