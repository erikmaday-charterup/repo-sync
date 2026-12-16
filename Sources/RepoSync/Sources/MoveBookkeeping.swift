import Foundation

// A move waiting for the person in the move pane.
struct PendingMove: Equatable {
    let plan: MovePlan
    // False when the org's folder stays as it is and only repos left in older folders would move.
    var changesFolder = true
}

struct MovePlanning: Equatable {
    let owner: String
    let folder: String
}

struct MoveResult: Equatable {
    let item: MoveItem
    let outcome: MoveOutcome
}

// Everything Repo Sync keeps per repo path except its history, which has to follow a repo to its new folder.
struct MovePathState {
    var statuses: [RepoStatus]
    var knownPaths: Set<String>?
    var pendingDeletionPaths: [String]
    var exclusions: Set<String>
    var resolvedOwners: [String: ResolvedOwner]
    var githubNames: [String: String]
    // Keys, like `AppModel.archivedPaths`.
    var archivedPaths: Set<String>
}

enum MoveBookkeeping {
    // Only a failed move leaves a repo where it was; a move without repaired worktrees still moved it.
    static func applying(_ results: [MoveResult], to state: MovePathState) -> MovePathState {
        results.reduce(state) { current, result in
            guard let newPath = result.outcome.newPath else { return current }
            return moving(result.item.repo.url.path, to: newPath, in: current)
        }
    }

    static func following(_ result: MoveResult, in actions: [ActionRun]) -> [ActionRun] {
        actions.map { run in
            var followed = run
            followed.deleted = run.deleted.map { Self.following(result, $0) }
            return followed
        }
    }

    static func following(_ result: MoveResult, _ deleted: DeletedBranch) -> DeletedBranch {
        guard let newPath = result.outcome.newPath, RepoPaths.key(deleted.repoPath) == RepoPaths.key(result.item.repo.url.path) else { return deleted }
        var followed = deleted
        followed.repoPath = newPath
        return followed
    }

    private static func moving(_ oldPath: String, to newPath: String, in state: MovePathState) -> MovePathState {
        let oldKey = RepoPaths.key(oldPath)
        let replace = { (path: String) in RepoPaths.key(path) == oldKey ? newPath : path }
        return MovePathState(
            statuses: state.statuses.map { status in
                RepoPaths.key(status.path) == oldKey
                    ? RepoStatus(
                        name: status.name, path: newPath, outcome: status.outcome, lastPulled: status.lastPulled,
                        failingSince: status.failingSince
                    )
                    : status
            },
            knownPaths: state.knownPaths.map { Set($0.map(replace)) },
            pendingDeletionPaths: state.pendingDeletionPaths.map(replace),
            exclusions: Set(state.exclusions.map(replace)),
            resolvedOwners: Dictionary(state.resolvedOwners.map { (replace($0.key), $0.value) }, uniquingKeysWith: { first, _ in first }),
            githubNames: Dictionary(state.githubNames.map { (replace($0.key), $0.value) }, uniquingKeysWith: { first, _ in first }),
            archivedPaths: Set(state.archivedPaths.map { $0 == oldKey ? RepoPaths.key(newPath) : $0 })
        )
    }
}

enum MoveRunner {
    // Quitting partway must leave every repo in a configured folder, so the folders are settled before the first rename and each result is recorded as it lands.
    // Cancelling lets the repo being moved finish and starts no more; the rest stay where they are, left there to move later.
    @MainActor
    static func run(
        _ plan: MovePlan, commitIntent: () -> Void, move: (MoveItem) async -> MoveOutcome, record: (MoveResult) -> Void
    ) async -> [MoveResult] {
        commitIntent()
        var results: [MoveResult] = []
        for item in plan.moving {
            guard !Task.isCancelled else { break }
            let result = MoveResult(item: item, outcome: await move(item))
            record(result)
            results.append(result)
        }
        return results
    }
}

enum MoveSummary {
    private static let namedLimit = 3

    static func text(plan: MovePlan, results: [MoveResult]) -> (text: String, failed: Bool) {
        let moved = results.filter { $0.outcome.newPath != nil }.map(\.item.repo.name)
        let failed = results.compactMap { result -> FailedRepo? in
            guard case .failed(let reason) = result.outcome else { return nil }
            return FailedRepo(name: result.item.repo.name, reason: reason)
        }
        let unrepaired = results.filter { if case .movedWithoutRepair = $0.outcome { return true } else { return false } }
        let failedFolders = results.filter { if case .failed = $0.outcome { return true } else { return false } }.map(\.item.repo.folder)
        let stayed = plan.staying.map(\.name) + failed.map(\.name)
        let to = RepoPaths.normalized(plan.to).abbreviatingHome

        var sentences: [String] = []
        if moved.count == 1 {
            sentences.append("Moved \(moved[0]) to \(to).")
        } else if moved.count > 1 {
            sentences.append("Moved \(moved.count) repos to \(to).")
        }
        if !stayed.isEmpty {
            let who = stayed.count <= namedLimit ? names(stayed) : "\(stayed.count) repos"
            sentences.append("\(who) stayed in \(folders(stayedFolders(plan, failed: failedFolders))).")
        }
        if let first = failed.first {
            let reason = trimmed(first.reason)
            sentences.append(failed.count == 1
                ? "\(first.name) couldn't move: \(reason)."
                : "\(failed.map(\.name).joined(separator: ", ")) couldn't move. \(first.name): \(reason).")
        }
        for result in unrepaired {
            sentences.append("\(result.item.repo.name): \(trimmed(result.outcome.description)).")
        }
        let text = sentences.isEmpty ? "Nothing moved." : sentences.joined(separator: " ")
        return (text, !failed.isEmpty || !unrepaired.isEmpty)
    }

    // Where the repos that didn't move are, which can be fewer folders than the plan started from.
    static func stayedFolders(_ plan: MovePlan, failed: [String]) -> [String] {
        let staying = plan.staying.isEmpty ? [] : (plan.stayingFrom.isEmpty ? plan.from : plan.stayingFrom)
        var seen = Set<String>()
        return (staying + failed).map(RepoPaths.normalized).filter { seen.insert(RepoPaths.key($0)).inserted }
    }

    static func folders(_ paths: [String]) -> String {
        names(paths.map { RepoPaths.normalized($0).abbreviatingHome })
    }

    static func names(_ items: [String]) -> String {
        guard let last = items.last else { return "" }
        guard items.count > 1 else { return last }
        return items.dropLast().joined(separator: ", ") + " and " + last
    }

    private static func trimmed(_ text: String) -> String {
        text.trimmingCharacters(in: CharacterSet(charactersIn: ".").union(.whitespaces))
    }
}
