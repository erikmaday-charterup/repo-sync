import Foundation

struct CloneBookkeeping: Equatable {
    let knownPaths: Set<String>?
    let pendingDeletionPaths: [String]

    // Everything here is a path. `known`, `exclusions` and `pending` are the current values, so choices made while the run was in flight win over the plan.
    // `unlistedFolders` are the folders of orgs skipped or unlisted this run, whose pending deletions nothing re-checked.
    static func apply(
        result: CloneStepResult,
        present: Set<String>,
        known: Set<String>?,
        exclusions: Set<String>,
        pending: [String],
        unlistedFolders: Set<String> = []
    ) -> CloneBookkeeping {
        let stillPending = result.deleted.filter { path in
            known.map { RepoPaths.contains($0, path) } == true && !RepoPaths.contains(exclusions, path)
        }
        let unlistedKeys = Set(unlistedFolders.map(RepoPaths.key))
        let unchecked = pending.filter { path in
            unlistedKeys.contains(RepoPaths.key(RepoPaths.folder(of: path)))
                && !RepoPaths.contains(present, path) && !RepoPaths.contains(exclusions, path)
        }
        let updatedKnown = result.listed || known != nil
            ? RepoPaths.union(RepoPaths.union(known ?? [], present), result.clonedPaths)
            : known
        return CloneBookkeeping(
            knownPaths: updatedKnown,
            pendingDeletionPaths: result.listed ? RepoPaths.union(stillPending, unchecked).sorted() : pending
        )
    }
}

enum LastSeen {
    // Paths of repos that synced from a configured folder that's missing now, kept until the folder is back or no longer configured.
    // `missing` holds folder keys.
    static func kept<Paths: Sequence>(_ previous: Set<String>, synced: Paths, missing: Set<String>) -> Set<String> where Paths.Element == String {
        RepoPaths.union(previous, synced).filter { missing.contains(RepoPaths.key(RepoPaths.folder(of: $0))) }
    }
}

struct FollowUpSync {
    enum Next: Equatable {
        case none
        // `clonesAfterStop` when Choose repos asked for it, so it clones even if the sync before it was stopped.
        case sync(clonesAfterStop: Bool)
    }

    private var requested = false
    private var clonesAfterStop = false

    // Returns true when the caller should start a sync now.
    mutating func request(whileSyncing isSyncing: Bool, clonesAfterStop clones: Bool = false) -> Bool {
        if isSyncing {
            requested = true
            clonesAfterStop = clonesAfterStop || clones
            return false
        }
        return true
    }

    // Whether a sync was requested during the one that just finished.
    mutating func finishSync() -> Next {
        defer {
            requested = false
            clonesAfterStop = false
        }
        return requested ? .sync(clonesAfterStop: clonesAfterStop) : .none
    }
}

struct CloneActivity: Equatable {
    enum State: Equatable {
        case cloning, cloned, failed
    }

    // Two orgs can clone a repo with one name in the same run, so items are told apart by path.
    struct Item: Equatable, Identifiable {
        let path: String
        var state: State

        var id: String { path }
        var name: String { URL(fileURLWithPath: path).lastPathComponent }
    }

    private(set) var total = 0
    private(set) var items: [Item] = []
    // Stop was pressed; the repos it caught mid-clone leave the list, since nothing of them is left on disk.
    private(set) var stopped = false

    var current: String? { items.last { $0.state == .cloning }?.name }
    var finishedCount: Int { items.filter { $0.state != .cloning }.count }
    var failedCount: Int { items.filter { $0.state == .failed }.count }
    var clonedCount: Int { items.filter { $0.state == .cloned }.count }

    mutating func begin(total: Int) {
        self.total = total
        items = []
        stopped = false
    }

    mutating func stop() {
        stopped = true
    }

    mutating func started(_ path: String) {
        items.append(Item(path: path, state: .cloning))
    }

    mutating func finished(_ path: String, outcome: CloneOutcome) {
        guard let index = items.firstIndex(where: { $0.path == path }) else { return }
        switch outcome {
        case .failed: items[index].state = .failed
        case .stopped: items.remove(at: index)
        case .cloned, .alreadyExists: items[index].state = .cloned
        }
    }
}
