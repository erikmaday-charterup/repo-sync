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
        guard let data = try? Data(contentsOf: historyURL) else { return }
        guard let runs = try? JSONDecoder().decode([SyncRun].self, from: data) else {
            // History helps rebuild lost clone records, and the next run recorded overwrites it, so a file that can't be read is kept first.
            return keepUnreadable(data, of: historyURL, what: "history.json", startedWith: "without it")
        }
        history = runs
    }

    func loadActionHistory() {
        let url = actionHistoryStore.url
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        guard let data = try? Data(contentsOf: url) else { return moveUnopenable(url) }
        guard let runs = ActionHistoryStore.runs(in: data) else {
            return keepUnreadable(data, of: url, what: url.lastPathComponent, startedWith: "without it")
        }
        actionHistory = runs
    }

    func saveActionHistory() {
        do {
            try actionHistoryStore.save(actionHistory)
        } catch {
            log("Couldn't save \(actionHistoryStore.url.lastPathComponent): \(Self.describe(error))")
        }
    }

    // A state.json that's there but can't be read, or whose clone records can't, holds cloning. So does one that's gone while
    // settings saved before this launch say an org clones; a new install or an update from 1.0.1 has none saved yet.
    func loadState(sourcesWereSaved: Bool) {
        guard FileManager.default.fileExists(atPath: stateURL.path) else {
            guard sourcesWereSaved, !sources.cloneTargets().isEmpty else { return }
            log("state.json is missing, though Repo Sync was set up before")
            return holdCloning(salvaging: nil)
        }
        guard let data = try? Data(contentsOf: stateURL) else {
            moveUnopenable(stateURL)
            return holdCloning(salvaging: nil)
        }
        guard let state = try? JSONDecoder().decode(PersistedState.self, from: data) else {
            keepUnreadable(data, of: stateURL, what: "state.json", startedWith: "without it")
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
        githubNames = state.githubNames
        archivedPaths = state.archivedPaths
        cloneHold = state.cloneHold
        // A hold saved before owners were kept holds every org that clones.
        if cloneHold != nil, cloneHold?.heldOwners == nil { cloneHold?.heldOwners = Set(sources.cloneTargets().map(\.id)) }
        pruneCloneHold()
        if state.cloneRecordsLost {
            keepUnreadable(data, of: stateURL, what: "the clone records in state.json", startedWith: "with the rest of it")
            holdCloning(salvaging: data)
        }
    }

    private func unreadableCopy(of url: URL) -> URL {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return url.deletingLastPathComponent().appendingPathComponent("\(url.lastPathComponent).unreadable-\(formatter.string(from: Date()))")
    }

    // The next save overwrites the file, so one that can't be read is kept beside it first.
    private func keepUnreadable(_ data: Data, of url: URL, what: String, startedWith: String) {
        let copy = unreadableCopy(of: url)
        let saved = (try? data.write(to: copy, options: .withoutOverwriting)) != nil
        log(saved ? "Couldn't read \(what), so it was kept as \(copy.lastPathComponent) and the app started \(startedWith)"
            : "Couldn't read \(what), and couldn't keep a copy as \(copy.lastPathComponent)")
    }

    // A file that can't be opened, like one whose permissions changed, may be fine once they're fixed, so it's moved aside, not replaced.
    // Moving needs only the folder to be writable.
    private func moveUnopenable(_ url: URL) {
        let copy = unreadableCopy(of: url)
        let moved = (try? FileManager.default.moveItem(at: url, to: copy)) != nil
        log(moved ? "Couldn't open \(url.lastPathComponent), so it was moved aside as \(copy.lastPathComponent) and the app started without it"
            : "Couldn't open \(url.lastPathComponent) or move it aside, so the next save replaces it")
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
        let keptNames = GitHubNames.kept(githubNames, repos: repos, known: knownPaths, pending: pendingDeletionPaths)
        if keptNames != githubNames { githubNames = keptNames }
        let state = PersistedState.saving(
            lastSync: lastSync, statuses: statuses, access: access, accessChecked: accessChecked,
            knownPaths: knownPaths, pendingDeletionPaths: pendingDeletionPaths, legacy: legacyMirror, resolvedOwners: resolvedOwners,
            lastSeen: lastSeen, listedOwners: listedOwners, cloneHold: cloneHold, githubNames: githubNames,
            archivedPaths: archivedPaths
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
            let size = handle.seekToEndOfFile()
            handle.write(Data(line.utf8))
            try? handle.close()
            if size > LogFile.maxBytes, let data = try? Data(contentsOf: logURL) {
                try? LogFile.tail(of: data, keeping: LogFile.keptBytes).write(to: logURL, options: .atomic)
            }
        } else {
            try? Data(line.utf8).write(to: logURL)
        }
    }

    // One readable line for the log. A system error's own description carries its whole userInfo.
    nonisolated static func describe(_ error: Error) -> String {
        error is GitHubError ? String(describing: error) : error.localizedDescription
    }
}

// The log is trimmed from the front once it passes `maxBytes`, so it never grows without end.
enum LogFile {
    static let maxBytes: UInt64 = 1_000_000
    static let keptBytes = 500_000

    // The newest lines that fit in `limit`, starting at a whole line.
    static func tail(of data: Data, keeping limit: Int) -> Data {
        guard data.count > limit else { return data }
        let tail = data.suffix(limit)
        guard let newline = tail.firstIndex(of: UInt8(ascii: "\n")) else { return Data(tail) }
        return Data(tail[tail.index(after: newline)...])
    }
}
