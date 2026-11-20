import Foundation

struct ActionRun: Codable, Identifiable, Equatable {
    var id = UUID()
    let started: Date
    let summary: String
}

enum HistoryEntry: Identifiable {
    case sync(SyncRun)
    case action(ActionRun)

    var id: UUID {
        switch self {
        case .sync(let run): return run.id
        case .action(let run): return run.id
        }
    }

    var started: Date {
        switch self {
        case .sync(let run): return run.started
        case .action(let run): return run.started
        }
    }
}

enum ActionSummary {
    static func backToMain(
        moved: [String], stashed: [String], skipped: [String],
        notPulled: [String], failed: [String], defaultBranch: String
    ) -> String {
        var sentences: [String] = []
        let failedSentence = failed.isEmpty ? nil : "\(failed.joined(separator: ", ")) failed."

        if moved.count == 1 {
            let suffix = notPulled.isEmpty ? "" : ", not pulled"
            sentences.append("Moved \(moved[0]) back to \(defaultBranch)\(suffix).")
        } else if moved.count > 1 {
            var sentence = "Moved \(moved.count) repos back to \(defaultBranch)."
            if !notPulled.isEmpty { sentence += " \(notPulled.joined(separator: ", ")) not pulled." }
            sentences.append(sentence)
        } else if let failedSentence {
            sentences.append(failedSentence)
        }

        var held: [String] = []
        if !stashed.isEmpty { held.append("stashed \(stashed.joined(separator: ", "))") }
        if !skipped.isEmpty { held.append("skipped \(skipped.joined(separator: ", "))") }
        if !held.isEmpty {
            let text = held.joined(separator: ", ")
            sentences.append(text.prefix(1).uppercased() + text.dropFirst() + ".")
        }

        if !moved.isEmpty, let failedSentence { sentences.append(failedSentence) }
        return sentences.isEmpty ? "Nothing to move." : sentences.joined(separator: " ")
    }

    static func restored(files: Int, branch: String, repo: String) -> String {
        "Put \(files) \(files == 1 ? "file" : "files") back on \(branch) in \(repo)."
    }

    static func removedWorktree(branch: String, repo: String) -> String {
        "Removed the \(branch) worktree from \(repo)."
    }

    static func clearedStale(count: Int) -> String {
        "Cleared \(count) stale worktree \(count == 1 ? "entry" : "entries")."
    }

    static func deletedStash(branch: String, repo: String) -> String {
        "Deleted the stash from \(branch) in \(repo)."
    }

    static func couldNotMoveBack(repo: String, reason: String) -> String {
        "Couldn't move \(repo) back: \(reason)."
    }

    static func nothingToMoveBack(repo: String) -> String {
        "Nothing to move back in \(repo)."
    }

    static let waitingForSync = "A sync is running, so nothing changed. Try again when it finishes."
}

struct ActionHistoryStore {
    let url: URL

    func load() -> [ActionRun] {
        guard let data = try? Data(contentsOf: url),
              let runs = try? JSONDecoder().decode([ActionRun].self, from: data) else { return [] }
        return runs
    }

    func appending(_ run: ActionRun, to runs: [ActionRun], limit: Int) -> [ActionRun] {
        Array(([run] + runs).prefix(limit))
    }

    func save(_ runs: [ActionRun]) {
        if let data = try? JSONEncoder().encode(runs) {
            try? data.write(to: url, options: .atomic)
        }
    }

    static func merged(sync: [SyncRun], actions: [ActionRun]) -> [HistoryEntry] {
        let entries = sync.map(HistoryEntry.sync) + actions.map(HistoryEntry.action)
        return entries.sorted { $0.started > $1.started }
    }
}
